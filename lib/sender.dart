import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'app_state.dart';
import 'models.dart';
import 'reader.dart';

class _Fatal implements Exception {
  _Fatal(this.msg, [this.canceled = false]);
  final String msg;
  final bool canceled;
}

class Sender {
  Sender(this.app);
  final AppState app;

  Future<Transfer> create(Peer peer, String path, String name,
      {bool tempCopy = false}) async {
    final file = File(path);
    final size = await file.length();
    final mtime = (await file.stat()).modified.millisecondsSinceEpoch;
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

  Future<void> run(Peer peer, Transfer t) async {
    final file = File(t.path!);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 30);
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
          final prep = await _prepare(client, peer, t);
          final got = prep.$1;
          final chunkSize = prep.$2;
          if (got > t.size) throw _Fatal('Alıcıdaki dosya daha büyük');
          t.done = got;
          t.committed = got;
          if (got < t.size) {
            await _sendAll(client, peer, t, got, chunkSize);
          }
          await _complete(client, peer, t);
          final skipped = t.skippedBytes;
          t
            ..done = t.size
            ..committed = t.size
            ..mark(
                TState.done,
                skipped > 0
                    ? 'Gönderildi — ${fmtBytes(skipped)} okunamadı, sıfırla dolduruldu'
                    : 'Gönderildi');
          app.log('Gönderim tamamlandı: ${t.name}');
          app.changed();
          return;
        } on SourceReadException catch (e) {
          t.mark(TState.failed, e.message);
          app.log('${t.name}: ${e.message}');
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
          var detail = e.toString().replaceAll('\n', ' ');
          if (detail.length > 110) detail = '${detail.substring(0, 110)}…';
          t.mark(TState.retrying,
              'bağlantı hatası → $fails. deneme${detail.isEmpty ? '' : ' · $detail'}');
          app.log('[${t.name}] @${fmtBytes(t.done)} hata: $e');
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

  Future<(int, int)> _prepare(HttpClient c, Peer p, Transfer t) async {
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
    final m = jsonDecode(body) as Map<String, dynamic>;
    return (
      (m['received'] as num).toInt(),
      (m['chunkSize'] as num?)?.toInt() ?? app.chunkSize,
    );
  }

  Future<void> _sendAll(
      HttpClient c, Peer p, Transfer t, int offset, int chunkSize) async {
    var sent = offset;
    while (sent < t.size) {
      if (t.cancelRequested || t.pauseRequested) return;
      final len = min(chunkSize, t.size - sent);
      await _sendChunk(c, p, t, sent, len);
      sent += len;
      t.done = sent;
      t.committed = sent;
      app.changed();
    }
  }

  Future<void> _sendChunk(
      HttpClient c, Peer p, Transfer t, int offset, int len) async {
    t.mark(TState.active, 'gönderiliyor');
    app.changed();

    final req = await c.putUrl(p.url('/chunk/${t.id}', {'offset': '$offset'}));
    req.bufferOutput = false;
    req.contentLength = len;
    req.headers.contentType = ContentType.binary;

    final reader = BlockReader(
      path: t.path!,
      size: offset + len,
      start: offset,
      block: 256 << 10,
      depth: 1,
      rescue: app.rescueMode,
      unbuffered: app.unbuffered,
      log: (m) => app.log('[${t.name}] $m'),
    );

    var sentInChunk = 0;
    var lastBytes = 0;
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final delta = sentInChunk - lastBytes;
      lastBytes = sentInChunk;
      t.tickSpeed(delta.toDouble());
      app.changed();
    });

    try {
      final stream = reader.stream().map<List<int>>((b) {
        sentInChunk += b.length;
        t.done = offset + sentInChunk;
        return b;
      });
      await req.addStream(stream);
      final res = await req.close().timeout(const Duration(minutes: 30));
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode == 409) {
        final m = jsonDecode(body) as Map<String, dynamic>;
        final rec = (m['received'] as num).toInt();
        throw HttpException('offset uyuşmadı: alıcı $rec');
      }
      if (res.statusCode == 410) throw _Fatal('Alıcı iptal etti', true);
      if (res.statusCode != 200) {
        throw HttpException('chunk ${res.statusCode}: $body');
      }
      t.skippedBytes = max(t.skippedBytes, reader.skippedBytes);
      if (reader.slowRanges.isNotEmpty) {
        app.log('[${t.name}] ${reader.slowRanges.length} yavaş blok @${fmtBytes(offset)}');
      }
    } finally {
      timer.cancel();
      reader.dispose();
      t.sourceSlow = false;
      app.changed();
    }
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
