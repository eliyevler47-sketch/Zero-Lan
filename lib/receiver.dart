import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_state.dart';
import 'models.dart';
import 'storage.dart';

const _writeChunk = 1 << 20; // 1 MiB'lik bloklarla yaz
const _flushEvery = 32 << 20; // her 32 MiB'da fsync (dirty-page birikmesini onler)
final _idRe = RegExp(r'^[a-f0-9]{8,64}$');

class _Session {
  _Session(this.id, this.name, this.size, this.part, this.t);
  final String id, name;
  final int size;
  final File part;
  final Transfer t;
  _Active? active;
}

class _Active {
  _Active(this.pos);
  int pos;
  String? error;
  final done = Completer<void>();
  final _wait = Completer<void>();
  StreamSubscription<List<int>>? _sub;

  void abort(String why) {
    error ??= why;
    _sub?.cancel();
    if (!_wait.isCompleted) _wait.complete();
  }

  Future<void> run(HttpRequest r, File part, Transfer t, AppState app) async {
    final f = await part.open(mode: FileMode.append);
    Timer? idle;
    Timer? tick;
    try {
      final buf = BytesBuilder(copy: false);
      var lastData = DateTime.now();
      var sinceFlush = 0;
      var diskUs = 0;
      var lastPos = pos;
      var lastDisk = 0;
      var lastClockUs = 0;
      final clock = Stopwatch()..start();
      Future<void>? inflight;

      Future<void> flushBuf() async {
        if (buf.isEmpty) return;
        final data = buf.takeBytes();
        final w = Stopwatch()..start();
        await f.writeFrom(data);
        pos += data.length;
        sinceFlush += data.length;
        if (sinceFlush >= _flushEvery) {
          await f.flush();
          sinceFlush = 0;
        }
        diskUs += w.elapsedMicroseconds;
        t.done = pos;
      }

      tick = Timer.periodic(const Duration(seconds: 1), (_) {
        final us = clock.elapsedMicroseconds;
        final span = us - lastClockUs;
        if (span <= 0) return;
        t.speed = (pos - lastPos) / (span / 1e6);
        t.diskShare = ((diskUs - lastDisk) / span).clamp(0.0, 1.0).toDouble();
        lastPos = pos;
        lastDisk = diskUs;
        lastClockUs = us;
        app.changed();
      });

      idle = Timer.periodic(const Duration(seconds: 3), (_) {
        if (DateTime.now().difference(lastData) > const Duration(seconds: 45)) {
          abort('zaman asimi');
        }
      });

      _sub = r.listen(
        (chunk) {
          lastData = DateTime.now();
          buf.add(chunk);
          if (buf.length >= _writeChunk) {
            final s = _sub!;
            s.pause(); // geri basinc: yazma bitene kadar soketten okuma
            inflight = flushBuf().then((_) {
              lastData = DateTime.now();
              if (!_wait.isCompleted) s.resume();
            }).catchError((Object e) {
              error ??= '$e';
              if (!_wait.isCompleted) _wait.complete();
            });
          }
        },
        onDone: () {
          if (!_wait.isCompleted) _wait.complete();
        },
        onError: (Object e) {
          error ??= '$e';
          if (!_wait.isCompleted) _wait.complete();
        },
        cancelOnError: true,
      );

      await _wait.future;
      try {
        await inflight;
      } catch (_) {}
      try {
        await flushBuf(); // alinmis ama yazilmamis veri kaybolmasin
      } catch (e) {
        error ??= '$e';
      }
    } finally {
      idle?.cancel();
      tick?.cancel();
      try {
        await f.flush();
      } catch (_) {}
      await f.close();
    }
  }
}

class Receiver {
  Receiver(this.app);
  final AppState app;
  HttpServer? _server;
  final _sessions = <String, _Session>{};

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

  Future<void> _route(HttpRequest r) async {
    final seg = r.uri.pathSegments;
    if (r.method == 'GET' && seg.length == 1 && seg[0] == 'info') {
      return _json(r, 200, app.selfInfo());
    }
    if (r.method == 'POST' && seg.length == 1 && seg[0] == 'prepare') {
      return _prepare(r);
    }
    if (r.method == 'PUT' && seg.length == 2 && seg[0] == 'upload') {
      return _upload(r, seg[1]);
    }
    if (r.method == 'POST' && seg.length == 2 && seg[0] == 'complete') {
      return _complete(r, seg[1]);
    }
    if (r.method == 'POST' && seg.length == 2 && seg[0] == 'cancel') {
      return _cancel(r, seg[1]);
    }
    return _json(r, 404, {'error': 'bulunamadi'});
  }

  Future<void> _prepare(HttpRequest r) async {
    final m = jsonDecode(await utf8.decoder.bind(r).join()) as Map<String, dynamic>;
    final id = m['id'].toString();
    final size = (m['size'] as num).toInt();
    if (!_idRe.hasMatch(id) || size < 0) return _json(r, 400, {'error': 'gecersiz'});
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
      s = _Session(id, name, size, part, t);
      _sessions[id] = s;
      app.addTransfer(t);
    }
    final got = await s.part.exists() ? await s.part.length() : 0;
    s.t
      ..done = got
      ..state = TState.waiting;
    app.changed();
    await _json(r, 200, {'received': got});
  }

  Future<void> _upload(HttpRequest r, String id) async {
    final s = _sessions[id];
    if (s == null) return _json(r, 404, {'error': 'once prepare gerekli'});
    final offset = int.tryParse(r.uri.queryParameters['offset'] ?? '') ?? -1;

    final prev = s.active;
    if (prev != null) {
      prev.abort('yeni baglanti');
      await prev.done.future.timeout(const Duration(seconds: 15), onTimeout: () {});
    }

    final have = await s.part.exists() ? await s.part.length() : 0;
    if (offset != have) {
      r.response.headers.set('connection', 'close');
      return _json(r, 409, {'received': have});
    }

    final a = _Active(have);
    s.active = a;
    s.t
      ..state = TState.active
      ..note = '';
    app.changed();
    try {
      await a.run(r, s.part, s.t, app);
    } catch (e) {
      a.error ??= '$e';
    } finally {
      if (!a.done.isCompleted) a.done.complete();
      if (identical(s.active, a)) s.active = null;
    }
    if (a.error != null) {
      s.t
        ..state = TState.waiting
        ..speed = 0
        ..note = 'baglanti kesildi, devam bekleniyor';
      app.changed();
    }
    try {
      await _json(r, a.error == null ? 200 : 500, {'received': a.pos});
    } catch (_) {}
  }

  Future<void> _complete(HttpRequest r, String id) async {
    final s = _sessions[id];
    if (s == null) return _json(r, 404, {'error': 'oturum yok'});
    final a = s.active;
    if (a != null) {
      a.abort('tamamlandi');
      await a.done.future.timeout(const Duration(seconds: 15), onTimeout: () {});
    }
    final len = await s.part.exists() ? await s.part.length() : 0;
    if (len != s.size) return _json(r, 409, {'received': len});
    final dest = await Storage.uniqueFile(s.part.parent, s.name);
    await s.part.rename(dest.path);
    s.t
      ..done = s.size
      ..speed = 0
      ..state = TState.done
      ..note = dest.path;
    _sessions.remove(id);
    app.changed();
    await _json(r, 200, {'saved': dest.path});
  }

  Future<void> _cancel(HttpRequest r, String id) async {
    final s = _sessions.remove(id);
    if (s != null) {
      final a = s.active;
      if (a != null) {
        a.abort('iptal');
        await a.done.future.timeout(const Duration(seconds: 15), onTimeout: () {});
      }
      try {
        if (await s.part.exists()) await s.part.delete();
      } catch (_) {}
      s.t
        ..state = TState.canceled
        ..speed = 0
        ..note = 'gonderen iptal etti';
      app.changed();
    }
    await _json(r, 200, {'ok': true});
  }
}
