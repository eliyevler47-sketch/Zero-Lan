import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'app_state.dart';
import 'models.dart';
import 'reader.dart';

const _piece = 64 << 10;

class _Fatal implements Exception {
  _Fatal(this.msg, [this.canceled = false]);
  final String msg;
  final bool canceled;
}

class _Stall implements Exception {
  _Stall(this.why);
  final String why;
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
          if (got < t.size) await _upload(client, peer, t, got);
          await _complete(client, peer, t);
          final skipped = t.skippedBytes;
          t
            ..done = t.size
            ..mark(
                TState.done,
                skipped > 0
                    ? 'Gönderildi — ${fmtBytes(skipped)} okunamadı, sıfırla dolduruldu'
                    : 'Gönderildi');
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
          t.mark(TState.retrying,
              '$reason → $fails. deneme${detail.isEmpty ? '' : ' · $detail'}');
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

  /// Blokları 64 KB'lık parçalara böler; hız sınırını uygular.
  Stream<List<int>> _pieces(BlockReader reader) async* {
    final clock = Stopwatch()..start();
    var counted = 0;
    var lastLimit = app.speedLimitMB;
    await for (final block in reader.stream()) {
      for (var o = 0; o < block.length; o += _piece) {
        final e = min(o + _piece, block.length);
        yield Uint8List.sublistView(block, o, e);
        final limitMB = app.speedLimitMB;
        if (limitMB != lastLimit) {
          lastLimit = limitMB;
          clock.reset();
          counted = 0;
        }
        if (limitMB > 0) {
          counted += e - o;
          final due = (counted * 1e6 / (limitMB * 1048576)).round();
          final wait = due - clock.elapsedMicroseconds;
          if (wait > 2000) await Future<void>.delayed(Duration(microseconds: wait));
        }
      }
    }
  }

  Future<void> _upload(HttpClient c, Peer p, Transfer t, int offset) async {
    final req = await c.putUrl(p.url('/upload/${t.id}', {'offset': '$offset'}));
    req.bufferOutput = false;
    req.contentLength = t.size - offset;
    req.headers.contentType = ContentType.binary;
    t.mark(TState.active, '');
    t.smoothSpeed = 0;
    t.sourceSlow = false;
    app.changed();

    final reader = BlockReader(
      path: t.path!,
      size: t.size,
      start: offset,
      rescue: app.rescueMode,
      unbuffered: app.unbuffered,
      log: (m) => app.log('[${t.name}] $m'),
    );

    var sent = offset;
    var sending = true;
    var aborted = false;
    String? why;
    final hist = <int>[offset];
    final waitHist = <double>[];
    var lastWait = 0;
    var lastRead = 0;
    var modeLogged = false;
    final stall = Completer<void>();

    // Bekçi: veri akmıyorsa nedenini ayır. Kaynak disk yavaşsa bağlantıyı bozma;
    // ağ takılıyorsa bağlantıyı kes ve kaldığı yerden devam et.
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      hist.add(sent);
      if (hist.length > 16) hist.removeAt(0);
      final w = reader.waitedMicros();
      waitHist.add((w - lastWait) / 1e6);
      lastWait = w;
      if (waitHist.length > 8) waitHist.removeAt(0);
      final rb = reader.bytesRead;
      final readBps = (rb - lastRead).toDouble();
      lastRead = rb;
      t.tickSpeed((hist.last - hist[max(0, hist.length - 2)]).toDouble());
      if (hist.length >= 4) {
        t.peak = max(t.peak, (hist.last - hist[hist.length - 4]) / 3);
      }
      if (!modeLogged && reader.mode != 'normal' || (!modeLogged && hist.length > 2)) {
        modeLogged = true;
        app.log('[${t.name}] okuma modu: ${reader.mode}');
      }
      final srcShare = waitHist.isEmpty
          ? 0.0
          : waitHist.reduce((a, b) => a + b) / waitHist.length;

      if (t.cancelRequested) {
        why = 'iptal';
      } else if (t.pauseRequested) {
        why = 'duraklatıldı';
      } else if (sending) {
        final noFlow = hist.length >= 9 && hist.last == hist[hist.length - 9];
        final lowAvg = hist.length == 16 &&
            (hist.last - hist.first) / 15 < max(16 * 1024, t.peak * 0.08);
        if (noFlow || lowAvg) {
          if (srcShare >= 0.5) {
            if (!t.sourceSlow) {
              t.sourceSlow = true;
              app.log('[${t.name}] DARBOĞAZ: kaynak disk yavaş okuyor '
                  '@${fmtBytes(sent)} (okuma ≈ ${fmtBytes(readBps)}/sn) — ağ sağlam, bağlantı korunuyor');
            }
            t.note = 'PC diski yavaş okuyor (${fmtBytes(readBps)}/sn) — bekleniyor';
          } else {
            why = noFlow ? 'veri akmıyor (8 sn)' : 'hız düştü';
          }
        } else if (t.sourceSlow && srcShare < 0.2) {
          t.sourceSlow = false;
          t.note = '';
          app.log('[${t.name}] kaynak disk toparlandı @${fmtBytes(sent)}');
        }
      }
      if (why != null && !aborted) {
        aborted = true;
        try {
          req.abort();
        } catch (_) {}
        if (!stall.isCompleted) stall.complete();
      } else {
        app.changed();
      }
    });

    final stall0 = stall; // okunabilirlik için
    final upload = () async {
      final stream = _pieces(reader).map<List<int>>((b) {
        sent += b.length;
        t.done = sent;
        return b;
      });
      await req.addStream(stream);
      sending = false;
      final res = await req.close();
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode == 410) throw _Fatal('Alıcı iptal etti', true);
      if (res.statusCode != 200) {
        throw HttpException('yükleme ${res.statusCode}: $body');
      }
    }();
    unawaited(upload.catchError((Object _) {}));

    try {
      await Future.any<void>([upload, stall0.future]);
    } catch (e) {
      final w = why;
      if (w != null) throw _Stall(w);
      if (e is SourceReadException) {
        try {
          req.abort();
        } catch (_) {}
        throw _Fatal(e.message);
      }
      rethrow;
    } finally {
      timer.cancel();
      reader.dispose();
      t.skippedBytes = max(t.skippedBytes, reader.skippedBytes);
      t.sourceSlow = false;
    }
    final w = why;
    if (w != null) throw _Stall(w);
  }

  Future<void> _complete(HttpClient c, Peer p, Transfer t) async {
    final req = await c.postUrl(p.url('/complete/${t.id}'));
    final res = await req.close();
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
}
