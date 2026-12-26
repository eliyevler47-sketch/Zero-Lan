import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'app_state.dart';
import 'diag.dart';
import 'models.dart';

const _readChunk = 128 << 10;

/// Bu kadar saniye boyunca HİÇ bayt ilerlemezse bağlantı yenilenir.
/// (Yavaş ama ilerleyen bağlantı artık kesilmez.)
const _idleLimit = 20;

class _Fatal implements Exception {
  _Fatal(this.msg, [this.canceled = false]);
  final String msg;
  final bool canceled;
}

class _Stall implements Exception {
  _Stall(this.why);
  final String why;
}

/// Gönderen tarafın zaman dağılımı (mikrosaniye).
class _TxStats {
  int readUs = 0; // dosyadan okuma
  int blockUs = 0; // soket dolu, bekleme
  int throttleUs = 0; // hız sınırı beklemesi
}

class Sender {
  Sender(this.app);
  final AppState app;

  Future<Transfer> create(Peer peer, String path, String name,
      {bool tempCopy = false}) async {
    final file = File(path);
    final size = await file.length();
    final mtime = (await file.stat()).modified.millisecondsSinceEpoch;
    // Kararlı kimlik: uygulama yeniden açılsa bile aynı dosya kaldığı yerden devam eder.
    final id = md5
        .convert(utf8.encode('${app.selfId}|${peer.id}|$name|$size|$mtime'))
        .toString();
    final t = Transfer(
      id: id,
      name: name,
      size: size,
      incoming: false,
      peerName: peer.name,
      peer: peer,
      path: path,
      tempCopy: tempCopy,
    );
    t.note = 'sırada';
    return t;
  }

  Future<void> _sleep(Transfer t, int seconds) async {
    for (var i = 0; i < seconds * 5; i++) {
      if (t.cancelRequested || t.pauseRequested) return;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  void _paused(Transfer t) {
    t.pauseRequested = false;
    t.mark(TState.paused, 'duraklatıldı');
    app.log('Duraklatıldı: ${t.name} @ ${fmtBytes(t.done)}');
    app.changed();
  }

  /// Tamamlanana, hata verene, iptal edilene veya duraklatılana kadar çalışır.
  Future<void> run(Peer peer, Transfer t) async {
    final file = File(t.path!);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 5);
    var fails = 0;
    t.mark(TState.waiting, 'Alıcıya bağlanılıyor…');
    app.log('Gönderim başladı: ${t.name} → ${peer.name}');
    app.changed();
    try {
      while (true) {
        if (t.cancelRequested) break;
        if (t.pauseRequested) {
          _paused(t);
          return;
        }
        final before = t.done;
        try {
          if (!await file.exists()) throw _Fatal('Kaynak dosya bulunamadı');
          final got = await _prepare(client, peer, t);
          if (got > t.size) throw _Fatal('Alıcıdaki dosya daha büyük');
          t.done = got;
          if (got < t.size) await _upload(client, peer, file, t, got);
          await _complete(client, peer, t);
          t
            ..done = t.size
            ..mark(TState.done, 'Gönderildi');
          app.log('Gönderim tamamlandı: ${t.name}');
          app.changed();
          return;
        } on _Fatal catch (e) {
          t.mark(e.canceled ? TState.canceled : TState.failed, e.msg);
          app.log('${t.name}: ${e.msg}');
          app.changed();
          return;
        } catch (e) {
          if (t.cancelRequested) break;
          if (t.pauseRequested) {
            _paused(t);
            return;
          }
          fails = t.done > before ? 1 : fails + 1;
          t.retries += 1;
          final reason = e is _Stall ? 'takıldı (${e.why})' : 'bağlantı hatası';
          var detail = e is _Stall ? '' : e.toString().replaceAll('\n', ' ');
          if (detail.length > 110) detail = '${detail.substring(0, 110)}…';
          t.mark(TState.retrying, '$reason → $fails. deneme ${detail.isEmpty ? '' : '· $detail'}');
          app.log('[${t.name}] @${fmtBytes(t.done)} $reason ${e is _Stall ? '' : e}');
          app.changed();
          await _sleep(t, min(2 * fails, 6));
        }
      }
      t.mark(TState.canceled, 'iptal edildi');
      app.log('Gönderim iptal edildi: ${t.name}');
      app.changed();
      await _cancel(client, peer, t);
    } finally {
      client.close(force: true);
    }
  }

  Future<int> _prepare(HttpClient c, Peer p, Transfer t) async {
    final req = await c.postUrl(p.url('/prepare'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'id': t.id,
      'name': t.name,
      'size': t.size,
      'from': app.selfName,
    }));
    final res = await req.close().timeout(const Duration(minutes: 2));
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode == 403) throw _Fatal('Alıcı reddetti');
    if (res.statusCode == 410) throw _Fatal('Alıcı iptal etti', true);
    if (res.statusCode != 200) throw HttpException('prepare ${res.statusCode}');
    return ((jsonDecode(body) as Map<String, dynamic>)['received'] as num).toInt();
  }

  Stream<List<int>> _chunks(File f, int start, _TxStats st) async* {
    final raf = await f.open();
    final clock = Stopwatch()..start();
    final rs = Stopwatch();
    final ys = Stopwatch();
    var counted = 0;
    var lastLimit = app.speedLimitMB;
    try {
      await raf.setPosition(start);
      while (true) {
        rs
          ..reset()
          ..start();
        final b = await raf.read(_readChunk);
        rs.stop();
        st.readUs += rs.elapsedMicroseconds;
        if (b.isEmpty) break;
        ys
          ..reset()
          ..start();
        yield b;
        ys.stop();
        st.blockUs += ys.elapsedMicroseconds;
        final limitMB = app.speedLimitMB;
        if (limitMB != lastLimit) {
          lastLimit = limitMB;
          clock.reset();
          counted = 0;
        }
        if (limitMB > 0) {
          counted += b.length;
          final due = (counted * 1e6 / (limitMB * 1048576)).round();
          final wait = due - clock.elapsedMicroseconds;
          if (wait > 2000) {
            await Future<void>.delayed(Duration(microseconds: wait));
            st.throttleUs += wait;
          }
        }
      }
    } finally {
      await raf.close();
    }
  }

  Future<void> _upload(HttpClient c, Peer p, File f, Transfer t, int offset) async {
    final req = await c.putUrl(p.url('/upload/${t.id}', {'offset': '$offset'}));
    req.bufferOutput = false;
    req.contentLength = t.size - offset;
    req.headers.contentType = ContentType.binary;
    t.mark(TState.active, '');
    t.smoothSpeed = 0;
    app.changed();
    Diag.tcpDelta(); // TCP sayaçları için taban çizgisi

    final st = _TxStats();
    var sent = offset;
    var sending = true;
    var aborted = false;
    var idle = 0;
    var sec = 0;
    var lastTick = offset;
    var lastSent = offset;
    var lastMs = 0;
    var lastRead = 0;
    var lastBlock = 0;
    var lastThr = 0;
    String? why;
    final clock = Stopwatch()..start();
    final stall = Completer<void>();

    // Bekçi: yalnızca hiç bayt ilerlemiyorsa bağlantıyı kes; her 5 sn'de teşhis yaz.
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      sec++;
      final speed = (sent - lastTick).toDouble();
      lastTick = sent;
      t.tickSpeed(speed);
      idle = speed == 0 ? idle + 1 : 0;
      if (t.cancelRequested) {
        why = 'iptal';
      } else if (t.pauseRequested) {
        why = 'duraklatıldı';
      } else if (sending && idle >= _idleLimit) {
        why = 'veri akmıyor ($_idleLimit sn)';
      }
      if (why != null && !aborted) {
        aborted = true;
        try {
          req.abort();
        } catch (_) {}
        if (!stall.isCompleted) stall.complete();
        return;
      }
      if (sec % 5 == 0) {
        final ms = clock.elapsedMilliseconds;
        final span = (ms - lastMs).toDouble();
        if (span > 0) {
          final rate = (sent - lastSent) * 1000 / span;
          final rd = (st.readUs - lastRead) / 1000 / span;
          final bl = (st.blockUs - lastBlock) / 1000 / span;
          final th = (st.throttleUs - lastThr) / 1000 / span;
          unawaited(app.diagTx(peer: p, t: t, rate: rate, rd: rd, bl: bl, th: th));
        }
        lastSent = sent;
        lastMs = ms;
        lastRead = st.readUs;
        lastBlock = st.blockUs;
        lastThr = st.throttleUs;
      }
      app.changed();
    });

    final upload = () async {
      final stream = _chunks(f, offset, st).map((b) {
        sent += b.length;
        t.done = sent;
        return b;
      });
      await req.addStream(stream);
      sending = false;
      final res = await req.close().timeout(const Duration(minutes: 10));
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode == 410) throw _Fatal('Alıcı iptal etti', true);
      if (res.statusCode != 200) {
        throw HttpException('yükleme ${res.statusCode}: $body');
      }
    }();
    unawaited(upload.catchError((Object _) {}));

    try {
      await Future.any<void>([upload, stall.future]);
    } catch (e) {
      final w = why;
      if (w != null) throw _Stall(w);
      rethrow;
    } finally {
      timer.cancel();
    }
    final w = why;
    if (w != null) throw _Stall(w);
  }

  Future<void> _complete(HttpClient c, Peer p, Transfer t) async {
    final req = await c.postUrl(p.url('/complete/${t.id}'));
    final res = await req.close().timeout(const Duration(minutes: 2));
    await res.drain<void>();
    if (res.statusCode != 200) throw HttpException('complete ${res.statusCode}');
  }

  Future<void> _cancel(HttpClient c, Peer p, Transfer t) async {
    try {
      final req = await c.postUrl(p.url('/cancel/${t.id}'));
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
    } catch (_) {}
  }

  /// Ağ testi: diske ve kaynak dosyaya dokunmadan [totalBytes] bayt gönderir.
  /// Hız zamanla çöküyorsa sorun ağ yolundadır (Wi-Fi / kablo / telefon ısısı).
  Future<void> speedTest(
    Peer peer,
    int totalBytes,
    int streams, {
    required bool Function() cancelled,
    required void Function(String) info,
  }) async {
    final per = totalBytes ~/ streams;
    final block = Uint8List(1 << 18);
    final rnd = Random();
    for (var i = 0; i < block.length; i++) {
      block[i] = rnd.nextInt(256);
    }
    var sent = 0;
    var lastB = 0;
    var lastMs = 0;
    final rates = <double>[];
    final sw = Stopwatch()..start();
    Diag.tcpDelta();
    final timer = Timer.periodic(const Duration(seconds: 5), (_) {
      final ms = sw.elapsedMilliseconds;
      final span = ms - lastMs;
      if (span <= 0) return;
      final rate = (sent - lastB) * 1000 / span;
      lastB = sent;
      lastMs = ms;
      rates.add(rate);
      final line = 'Ağ testi: ${fmtBytes(sent)} / ${fmtBytes(per * streams)}'
          ' · son 5 sn ${fmtBytes(rate)}/sn${Diag.tcpText(Diag.tcpDelta())}';
      app.log(line);
      info(line);
    });

    Future<void> one() async {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      try {
        final req = await c.putUrl(peer.url('/speedtest', {'bytes': '$per'}));
        req.bufferOutput = false;
        req.contentLength = per;
        req.headers.contentType = ContentType.binary;
        Stream<List<int>> gen() async* {
          var left = per;
          while (left > 0 && !cancelled()) {
            final n = left < block.length ? left : block.length;
            yield n == block.length ? block : Uint8List.sublistView(block, 0, n);
            sent += n;
            left -= n;
          }
        }

        try {
          await req.addStream(gen());
          final res = await req.close().timeout(const Duration(minutes: 2));
          await res.drain<void>();
        } catch (e) {
          if (!cancelled()) rethrow;
        }
      } finally {
        c.close(force: true);
      }
    }

    try {
      await Future.wait([for (var i = 0; i < streams; i++) one()]);
    } catch (e) {
      if (!cancelled()) app.log('Ağ testi hatası: $e');
    } finally {
      timer.cancel();
    }
    if (cancelled()) return;
    final secs = sw.elapsedMilliseconds / 1000;
    if (secs <= 0) return;
    app.log('Ağ testi bitti: ${fmtBytes(sent)} · ort. ${fmtBytes(sent / secs)}/sn ($streams akış)');
    final st = Diag.stats(rates);
    app.log(Diag.statsText('Ağ testi', st));
    if (st == null) return;
    if (Diag.collapsed(st)) {
      app.log('SONUÇ: ağ hızı test sırasında ÇÖKTÜ (disk ve dosya devrede değildi) → '
          'sorun ağ yolunda: Wi-Fi / telefon ısısı / kablo / router. '
          'Telefon günlüğündeki Wi-Fi ve termal satırlarına bakın.');
    } else {
      app.log('SONUÇ: ağ yolu kararlı → takılma ağdan gelmiyor. '
          'Telefonda "Disk yazma testi", PC\'de "Dosya okuma testi" çalıştırın.');
    }
  }
}
