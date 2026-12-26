import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_state.dart';
import 'diag.dart';
import 'models.dart';
import 'storage.dart';

const _writeBlock = 1 << 20; // diske 1 MiB'lık bloklarla yaz
const _highWater = 64 << 20; // bellek kuyruğu bu kadar dolarsa sokete dur de
const _lowWater = 24 << 20; // bu seviyenin altına inince devam et
const _flushEvery = 32 << 20; // her 32 MiB'da fsync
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
  bool aborted = false;
  final done = Completer<void>();
  StreamSubscription<List<int>>? _sub;
  void Function()? _onAbort;

  /// Bağlantıyı keser. Kuyruktaki yazılmamış veri ATILIR; gönderen,
  /// dosyanın gerçek uzunluğundan devam eder.
  void abort(String why) {
    if (aborted) return;
    aborted = true;
    error ??= why;
    _sub?.cancel();
    _onAbort?.call();
  }

  Future<void> run(HttpRequest r, File part, Transfer t, AppState app) async {
    final f = await part.open(mode: FileMode.append);
    Timer? idle;
    Timer? tick;
    try {
      final queue = Queue<Uint8List>();
      final win = RxWin();
      var queued = 0;
      var writing = false;
      var paused = false;
      var inputDone = false;
      var sinceFlush = 0;
      var lastAct = DateTime.now();
      var writeStart = DateTime.now();
      var lastPos = pos;
      var ticks = 0;
      var warned = false;
      final fin = Completer<void>();
      t.smoothSpeed = 0;

      void maybeFinish() {
        if (inputDone && !writing && (queue.isEmpty || aborted) && !fin.isCompleted) {
          fin.complete();
        }
      }

      _onAbort = () {
        queue.clear();
        queued = 0;
        inputDone = true;
        maybeFinish();
      };

      Future<void> writer() async {
        writing = true;
        try {
          while (queue.isNotEmpty && !aborted) {
            final bb = BytesBuilder(copy: false);
            while (queue.isNotEmpty && bb.length < _writeBlock) {
              bb.add(queue.removeFirst());
            }
            final data = bb.takeBytes();
            writeStart = DateTime.now();
            final sw = Stopwatch()..start();
            await f.writeFrom(data);
            pos += data.length;
            queued -= data.length;
            if (queued < 0) queued = 0;
            sinceFlush += data.length;
            if (sinceFlush >= _flushEvery) {
              await f.flush();
              sinceFlush = 0;
            }
            final ms = sw.elapsedMilliseconds;
            if (ms > win.maxWriteMs) win.maxWriteMs = ms;
            lastAct = DateTime.now();
            t.done = pos;
            if (warned) {
              warned = false;
              t.note = '';
            }
            if (paused && queued <= _lowWater && !aborted) {
              paused = false;
              _sub?.resume();
            }
          }
        } catch (e) {
          error ??= '$e';
          queue.clear();
          queued = 0;
          inputDone = true;
          _sub?.cancel();
        } finally {
          writing = false;
          maybeFinish();
        }
      }

      // 200 ms'lik örnekleme: ağ mı, disk mi bekliyor?
      tick = Timer.periodic(const Duration(milliseconds: 200), (_) {
        ticks++;
        win.total++;
        if (!writing) {
          win.starve++;
        } else if (paused) {
          win.pause++;
        } else {
          win.write++;
        }
        // Birikmiş küçük artık varsa 200 ms içinde yaz (birleştirme beklemesi).
        if (!writing && queue.isNotEmpty && !aborted) unawaited(writer());
        if (ticks % 5 == 0) {
          t.tickSpeed((pos - lastPos).toDouble());
          lastPos = pos;
          app.changed();
        }
        if (ticks % 25 == 0) {
          final snap = win.copy();
          win.reset();
          final q = queued;
          unawaited(() async {
            final sys = await Diag.sys();
            final line = Diag.rxLine(t.name, snap, q, sys);
            if (line.isNotEmpty) {
              app.rxDiag = line;
              app.rxDiagAt = DateTime.now();
              app.log(line);
            }
          }());
        }
      });

      idle = Timer.periodic(const Duration(seconds: 3), (_) {
        final now = DateTime.now();
        if (now.difference(lastAct) > const Duration(seconds: 45)) {
          abort('zaman aşımı');
        }
        if (writing && !warned && now.difference(writeStart) > const Duration(seconds: 10)) {
          warned = true;
          final sec = now.difference(writeStart).inSeconds;
          t.note = 'Depolama yazması $sec sn gecikti';
          app.log('UYARI: depolama yazması $sec sn takıldı (${t.name} @ ${fmtBytes(pos)})');
        }
      });

      if (aborted) {
        inputDone = true;
        maybeFinish();
      } else {
        _sub = r.listen(
          (chunk) {
            final c = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
            lastAct = DateTime.now();
            win.rx += c.length;
            queue.add(c);
            queued += c.length;
            if (!writing && queued >= _writeBlock) unawaited(writer());
            if (!paused && queued >= _highWater) {
              paused = true;
              _sub?.pause();
            }
          },
          onDone: () {
            inputDone = true;
            if (!writing && queue.isNotEmpty && !aborted) unawaited(writer());
            maybeFinish();
          },
          onError: (Object e) {
            error ??= '$e';
            inputDone = true;
            maybeFinish();
          },
          cancelOnError: true,
        );
      }

      await fin.future;
    } finally {
      _onAbort = null;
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
  final _canceled = <String, DateTime>{};

  int _testActive = 0;
  int _testBytes = 0;
  int _testLast = 0;
  Timer? _testTimer;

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

  /// Çalışan yüklemeyi durdurur ve tamamen bitmesini bekler.
  Future<void> _stop(_Session s, String why) async {
    final a = s.active;
    if (a == null) return;
    a.abort(why);
    await a.done.future.timeout(const Duration(seconds: 20), onTimeout: () {});
  }

  Future<void> _route(HttpRequest r) async {
    final seg = r.uri.pathSegments;
    if (r.method == 'GET' && r.uri.path == '/') return _statusPage(r);
    if (r.method == 'GET' && seg.length == 1 && seg[0] == 'info') {
      return _json(r, 200, app.selfInfo());
    }
    if (r.method == 'GET' && seg.length == 1 && seg[0] == 'diag') {
      final at = app.rxDiagAt;
      final age = at == null ? -1 : DateTime.now().difference(at).inSeconds;
      return _json(r, 200, {'line': app.rxDiag, 'age': age});
    }
    if (r.method == 'PUT' && seg.length == 1 && seg[0] == 'speedtest') {
      return _speedTest(r);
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
      return _senderCancel(r, seg[1]);
    }
    return _json(r, 404, {'error': 'bulunamadı'});
  }

  /// Tarayıcıdan canlı durum: http://CİHAZ_IP:53318/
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
    if (app.rxDiag.isNotEmpty) {
      b.write('<p><small>${esc.convert(app.rxDiag)}</small></p>');
    }
    r.response.headers.contentType = ContentType.html;
    r.response.write(b.toString());
    await r.response.close();
  }

  /// Ağ testi: gövdeyi okuyup atar. Disk ve kaynak dosya devrede değildir.
  Future<void> _speedTest(HttpRequest r) async {
    _testActive++;
    app.rxTestActive = true;
    if (_testActive == 1) {
      _testBytes = 0;
      _testLast = 0;
      app.log('Ağ testi alınıyor…');
      app.changed();
      _testTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
        final d = _testBytes - _testLast;
        _testLast = _testBytes;
        final sys = await Diag.sys();
        app.log('Ağ testi (alıcı): toplam ${fmtBytes(_testBytes)}'
            ' · son 5 sn ${fmtBytes(d / 5)}/sn${sys.isEmpty ? '' : ' · $sys'}');
      });
    }
    var got = 0;
    try {
      await for (final c in r) {
        got += c.length;
        _testBytes += c.length;
      }
    } catch (_) {}
    _testActive--;
    if (_testActive <= 0) {
      _testActive = 0;
      _testTimer?.cancel();
      _testTimer = null;
      app.rxTestActive = false;
      app.log('Ağ testi alındı: ${fmtBytes(_testBytes)}');
      app.changed();
    }
    try {
      await _json(r, 200, {'bytes': got});
    } catch (_) {}
  }

  Future<void> _prepare(HttpRequest r) async {
    final m = jsonDecode(await utf8.decoder.bind(r).join()) as Map<String, dynamic>;
    final id = m['id'].toString();
    final size = (m['size'] as num).toInt();
    if (!_idRe.hasMatch(id) || size < 0) return _json(r, 400, {'error': 'geçersiz'});
    if (_takeCanceled(id)) return _json(r, 410, {'error': 'alıcı iptal etti'});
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
    } else {
      // Eski bağlantı hâlâ yazıyorsa önce onu bitir ki dosya uzunluğu doğru okunsun.
      await _stop(s, 'yeni bağlantı');
    }
    final got = await s.part.exists() ? await s.part.length() : 0;
    s.t.done = got;
    if (s.t.state != TState.active) s.t.mark(TState.waiting);
    app.changed();
    await _json(r, 200, {'received': got});
  }

  Future<void> _upload(HttpRequest r, String id) async {
    final s = _sessions[id];
    if (s == null) return _json(r, 404, {'error': 'önce prepare gerekli'});
    final offset = int.tryParse(r.uri.queryParameters['offset'] ?? '') ?? -1;

    await _stop(s, 'yeni bağlantı');

    final have = await s.part.exists() ? await s.part.length() : 0;
    if (offset != have) {
      r.response.headers.set('connection', 'close');
      return _json(r, 409, {'received': have});
    }

    final a = _Active(have);
    s.active = a;
    s.t.mark(TState.active, '');
    app.log('Alma başladı: ${s.name} @ ${fmtBytes(have)}');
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
      if (_sessions[id] == s && !s.t.finished) {
        s.t.mark(TState.waiting, 'bağlantı kesildi, devam bekleniyor');
      }
      app.log('Alma kesildi: ${s.name} @ ${fmtBytes(a.pos)} (${a.error})');
      app.changed();
    }
    try {
      await _json(r, a.error == null ? 200 : 500, {'received': a.pos});
    } catch (_) {}
  }

  Future<void> _complete(HttpRequest r, String id) async {
    final s = _sessions[id];
    if (s == null) return _json(r, 404, {'error': 'oturum yok'});
    await _stop(s, 'tamamlandı');
    final len = await s.part.exists() ? await s.part.length() : 0;
    if (len != s.size) return _json(r, 409, {'received': len});
    final dest = await Storage.uniqueFile(s.part.parent, s.name);
    await s.part.rename(dest.path);
    s.t
      ..done = s.size
      ..savedPath = dest.path
      ..mark(TState.done, 'Kaydedildi');
    _sessions.remove(id);
    app.log('Alma tamamlandı: ${dest.path}');
    app.changed();
    await _json(r, 200, {'saved': dest.path});
  }

  /// Gönderen iptal etti.
  Future<void> _senderCancel(HttpRequest r, String id) async {
    final s = _sessions.remove(id);
    if (s != null) {
      await _stop(s, 'iptal');
      try {
        if (await s.part.exists()) await s.part.delete();
      } catch (_) {}
      s.t.mark(TState.canceled, 'gönderen iptal etti');
      app.log('Gönderen iptal etti: ${s.name}');
      app.changed();
    }
    await _json(r, 200, {'ok': true});
  }

  /// Alıcı (kullanıcı) iptal etti.
  Future<void> cancelIncoming(Transfer t) async {
    _canceled[t.id] = DateTime.now();
    final s = _sessions.remove(t.id);
    if (s != null) {
      await _stop(s, 'iptal');
      try {
        if (await s.part.exists()) await s.part.delete();
      } catch (_) {}
    }
    t.mark(TState.canceled, 'iptal edildi');
    app.log('Alma iptal edildi: ${t.name}');
    app.changed();
  }
}
