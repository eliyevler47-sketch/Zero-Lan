import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_state.dart';
import 'journal.dart';
import 'models.dart';
import 'storage.dart';

const _writeBlock = 1 << 20;
final _idRe = RegExp(r'^[a-f0-9]{8,64}$');

class _Session {
  _Session(this.id, this.name, this.size, this.part, this.t);
  final String id, name;
  final int size;
  final File part;
  final Transfer t;
}

class Receiver {
  Receiver(this.app);
  final AppState app;
  HttpServer? _server;
  final _sessions = <String, _Session>{};
  final _canceled = <String, DateTime>{};
  final _locks = <String, Future<void>>{};

  Future<void> start() async {
    final s = await HttpServer.bind(InternetAddress.anyIPv4, kPort, shared: true);
    _server = s;
    s.listen((r) {
      _route(r).catchError((Object e) {
        try {
          r.response.statusCode = 500;
          r.response.close();
        } catch (_) {}
      });
    });
  }

  Future<void> stop() async => _server?.close(force: true);

  Future<void> _json(HttpRequest r, int code, Object body) async {
    r.response.statusCode = code;
    r.response.headers.contentType = ContentType.json;
    r.response.write(jsonEncode(body));
    await r.response.close();
  }

  bool _takeCanceled(String id) {
    final at = _canceled.remove(id);
    return at != null && DateTime.now().difference(at) < const Duration(minutes: 2);
  }

  Future<T> _withLock<T>(String id, Future<T> Function() fn) async {
    final prev = _locks[id] ?? Future.value();
    final c = Completer<void>();
    _locks[id] = c.future;
    try {
      await prev;
      return await fn();
    } finally {
      c.complete();
      if (identical(_locks[id], c.future)) _locks.remove(id);
    }
  }

  Future<void> _route(HttpRequest r) async {
    final seg = r.uri.pathSegments;
    if (r.method == 'GET' && r.uri.path == '/') return _statusPage(r);
    if (r.method == 'GET' && seg.length == 1 && seg[0] == 'info') {
      return _json(r, 200, app.selfInfo());
    }
    if (r.method == 'PUT' && seg.length == 1 && seg[0] == 'nettest') {
      return _netTest(r);
    }
    if (r.method == 'POST' && seg.length == 1 && seg[0] == 'prepare') {
      return _prepare(r);
    }
    if (r.method == 'PUT' && seg.length == 2 && seg[0] == 'chunk') {
      return _chunk(r, seg[1]);
    }
    if (r.method == 'POST' && seg.length == 2 && seg[0] == 'complete') {
      return _complete(r, seg[1]);
    }
    if (r.method == 'POST' && seg.length == 2 && seg[0] == 'cancel') {
      return _senderCancel(r, seg[1]);
    }
    return _json(r, 404, {'error': 'bulunamadı'});
  }

  Future<void> _netTest(HttpRequest r) async {
    var n = 0;
    await for (final c in r) {
      n += c.length;
    }
    await _json(r, 200, {'bytes': n});
  }

  Future<void> _statusPage(HttpRequest r) async {
    const esc = HtmlEscape();
    final b = StringBuffer(
        '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="2">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>Zero-Lan</title><body style="font-family:sans-serif;background:#0b1114;color:#e6f1f0;padding:16px">'
        '<h2>Zero-Lan • ${esc.convert(app.selfName)}</h2><p>Alıcı çalışıyor.</p>');
    for (final t in app.transfers.where((t) => t.incoming && !t.finished)) {
      b.write('<p><b>${esc.convert(t.name)}</b><br>'
          '%${(t.progress * 100).toStringAsFixed(1)} • ${fmtBytes(t.done)} / ${fmtBytes(t.size)} • '
          '${fmtBytes(t.speed)}/sn • ${esc.convert(t.state.name)}<br>'
          '<small>${esc.convert(t.note)}</small></p>');
    }
    r.response.headers.contentType = ContentType.html;
    r.response.write(b.toString());
    await r.response.close();
  }

  Future<void> _prepare(HttpRequest r) async {
    final m = jsonDecode(await utf8.decoder.bind(r).join()) as Map<String, dynamic>;
    final id = m['id'].toString();
    final size = (m['size'] as num).toInt();
    if (!_idRe.hasMatch(id) || size < 0) return _json(r, 400, {'error': 'geçersiz'});
    if (_takeCanceled(id)) return _json(r, 410, {'error': 'alıcı iptal etti'});

    return _withLock(id, () async {
      var s = _sessions[id];
      if (s == null) {
        final from = (m['from'] ?? 'Cihaz').toString();
        final name = Storage.safeName(m['name'].toString());
        if (!app.autoAccept && !await app.askAccept(from, name, size)) {
          return _json(r, 403, {'error': 'reddedildi'});
        }
        final dir = await Storage.receiveDir();
        final part = File('${dir.path}${Platform.pathSeparator}$name.$id.zlpart');
        final t = Transfer(id: id, name: name, size: size, incoming: true, peerName: from);
        t.mark(TState.waiting, 'gönderen bekleniyor');
        s = _Session(id, name, size, part, t);
        _sessions[id] = s;
        app.addTransfer(t);
        app.log('Gelen dosya: $name (${fmtBytes(size)}) ← $from');
      }

      // Journal'dan committed'ı yükle; part dosyası daha uzunsa truncate et.
      final j = await Journal.load(s.part.path);
      int committed;
      if (j != null) {
        committed = j.committed;
        if (await s.part.exists()) {
          final len = await s.part.length();
          if (len > committed) {
            final raf = await s.part.open(mode: FileMode.append);
            await raf.truncate(committed);
            await raf.close();
          }
        }
      } else {
        committed = await s.part.exists() ? await s.part.length() : 0;
        final nj = Journal(
          id: id,
          size: size,
          partPath: s.part.path,
          chunkSize: app.chunkSize,
          committed: committed,
        );
        await nj.save();
      }

      s.t.done = committed;
      s.t.committed = committed;
      if (s.t.state != TState.active) s.t.mark(TState.waiting);
      app.changed();
      await _json(r, 200, {'received': committed, 'chunkSize': app.chunkSize});
    });
  }

  Future<void> _chunk(HttpRequest r, String id) async {
    final s = _sessions[id];
    if (s == null) return _json(r, 404, {'error': 'oturum yok'});
    final offset = int.tryParse(r.uri.queryParameters['offset'] ?? '') ?? -1;
    if (offset < 0) return _json(r, 400, {'error': 'offset yok'});

    return _withLock(id, () async {
      final j = await Journal.load(s.part.path);
      final committed = j?.committed ?? 0;

      if (offset > committed) {
        await r.drain<void>();
        return _json(r, 409, {'received': committed});
      }
      if (offset < committed) {
        // Zaten yazılmış; gövdeyi boşalt, mevcut committed'ı döndür (idempotent).
        await r.drain<void>();
        return _json(r, 200, {'received': committed});
      }

      final f = await s.part.open(mode: FileMode.append);
      var written = 0;
      final sw = Stopwatch()..start();
      s.t.mark(TState.active, '');
      app.changed();
      try {
        await for (final chunk in r) {
          await f.writeFrom(chunk);
          written += chunk.length;
          s.t.done = offset + written;
          app.changed();
        }
        await f.flush();
      } catch (e) {
        try {
          await f.close();
        } catch (_) {}
        app.log('Chunk yazma hatası @${fmtBytes(offset)}: $e');
        try {
          r.response.statusCode = 500;
          await r.response.close();
        } catch (_) {}
        return;
      }
      await f.close();

      final newCommitted = offset + written;
      final newJ = Journal(
        id: id,
        size: s.size,
        partPath: s.part.path,
        chunkSize: written,
        committed: newCommitted,
        skipped: j?.skipped ?? [],
      );
      await newJ.save();

      s.t.done = newCommitted;
      s.t.committed = newCommitted;
      sw.stop();
      if (written > 0 && sw.elapsedMilliseconds > 0) {
        final bps = written / (sw.elapsedMilliseconds / 1000.0);
        s.t.tickSpeed(bps);
      }
      app.changed();
      await _json(r, 200, {'received': newCommitted});
    });
  }

  Future<void> _complete(HttpRequest r, String id) async {
    return _withLock(id, () async {
      final s = _sessions[id];
      if (s == null) return _json(r, 404, {'error': 'oturum yok'});
      final j = await Journal.load(s.part.path);
      final committed = j?.committed ?? 0;
      if (committed != s.size) {
        return _json(r, 409, {'received': committed});
      }
      final dest = await Storage.uniqueFile(s.part.parent, s.name);
      await s.part.rename(dest.path);
      try {
        await File('${s.part.path}.zlstate').delete();
      } catch (_) {}
      s.t
        ..done = s.size
        ..committed = s.size
        ..savedPath = dest.path
        ..mark(TState.done, 'Kaydedildi');
      _sessions.remove(id);
      app.log('Alma tamamlandı: ${dest.path}');
      app.changed();
      await _json(r, 200, {'saved': dest.path});
    });
  }

  Future<void> _senderCancel(HttpRequest r, String id) async {
    final s = _sessions.remove(id);
    if (s != null) {
      try {
        if (await s.part.exists()) await s.part.delete();
      } catch (_) {}
      try {
        await File('${s.part.path}.zlstate').delete();
      } catch (_) {}
      s.t.mark(TState.canceled, 'gönderen iptal etti');
      app.log('Gönderen iptal etti: ${s.name}');
      app.changed();
    }
    await _json(r, 200, {'ok': true});
  }

  Future<void> cancelIncoming(Transfer t) async {
    _canceled[t.id] = DateTime.now();
    final s = _sessions.remove(t.id);
    if (s != null) {
      try {
        if (await s.part.exists()) await s.part.delete();
      } catch (_) {}
      try {
        await File('${s.part.path}.zlstate').delete();
      } catch (_) {}
    }
    t.mark(TState.canceled, 'iptal edildi');
    app.log('Alma iptal edildi: ${t.name}');
    app.changed();
  }
}
