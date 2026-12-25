import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'app_state.dart';
import 'models.dart';

const _readChunk = 256 << 10;

class _Fatal implements Exception {
  _Fatal(this.msg);
  final String msg;
}

class _Stall implements Exception {
  _Stall(this.why);
  final String why;
}

class Sender {
  Sender(this.app);
  final AppState app;

  Future<void> sendFile(Peer peer, String path, {required String name}) async {
    final file = File(path);
    final size = await file.length();
    final mtime = (await file.stat()).modified.millisecondsSinceEpoch;
    // Kararli kimlik: uygulama yeniden acilsa bile ayni dosya kaldigi yerden devam eder.
    final id = md5
        .convert(utf8.encode('${app.selfId}|${peer.id}|$name|$size|$mtime'))
        .toString();
    final t = Transfer(id: id, name: name, size: size, incoming: false, peerName: peer.name);
    app.addTransfer(t);

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 5);
    var fails = 0;
    try {
      while (!t.cancelRequested) {
        final before = t.done;
        try {
          final got = await _prepare(client, peer, t);
          if (got > size) throw _Fatal('Alicidaki dosya daha buyuk');
          t.done = got;
          if (got < size) await _upload(client, peer, file, t, got);
          await _complete(client, peer, t);
          t
            ..done = size
            ..speed = 0
            ..state = TState.done
            ..note = 'tamamlandi';
          app.changed();
          return;
        } on _Fatal catch (e) {
          t
            ..state = TState.failed
            ..speed = 0
            ..note = e.msg;
          app.changed();
          return;
        } catch (e) {
          if (t.cancelRequested) break;
          fails = t.done > before ? 1 : fails + 1;
          if (fails > 60) {
            t
              ..state = TState.failed
              ..speed = 0
              ..note = 'cok fazla hata: $e';
            app.changed();
            return;
          }
          t
            ..state = TState.retrying
            ..speed = 0
            ..retries += 1
            ..note = e is _Stall
                ? 'takildi (${e.why}) -> yeniden baglaniyor'
                : 'baglanti hatasi -> yeniden deneniyor';
          app.changed();
          await Future<void>.delayed(Duration(seconds: min(2 * fails, 10)));
        }
      }
      t
        ..state = TState.canceled
        ..speed = 0
        ..note = 'iptal edildi';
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
    if (res.statusCode == 403) throw _Fatal('Alici reddetti');
    if (res.statusCode != 200) throw HttpException('prepare ${res.statusCode}');
    return ((jsonDecode(body) as Map<String, dynamic>)['received'] as num).toInt();
  }

  Stream<List<int>> _chunks(File f, int start) async* {
    final raf = await f.open();
    try {
      await raf.setPosition(start);
      while (true) {
        final b = await raf.read(_readChunk);
        if (b.isEmpty) break;
        yield b;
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
    t
      ..state = TState.active
      ..note = '';
    app.changed();

    var sent = offset;
    var sending = true;
    var aborted = false;
    String? why;
    final hist = <int>[offset];
    final stall = Completer<void>();

    // Hiz bekcisi: 20 sn ortalama hiz esigin altina inerse baglantiyi kes, devam et.
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      hist.add(sent);
      if (hist.length > 21) hist.removeAt(0);
      t.speed = (hist.last - hist[max(0, hist.length - 2)]).toDouble();
      if (hist.length >= 4) {
        t.peak = max(t.peak, (hist.last - hist[hist.length - 4]) / 3);
      }
      if (t.cancelRequested) {
        why = 'iptal';
      } else if (sending && hist.length == 21) {
        final avg = (hist.last - hist.first) / 20;
        if (avg < max(16 * 1024, t.peak * 0.08)) {
          why = 'hiz ${(avg / 1024).round()} KB/s';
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

    final upload = () async {
      final stream = _chunks(f, offset).map((b) {
        sent += b.length;
        t.done = sent;
        return b;
      });
      await req.addStream(stream);
      sending = false;
      final res = await req.close();
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode != 200) {
        throw HttpException('yukleme ${res.statusCode}: $body');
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
