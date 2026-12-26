import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'diag.dart';
import 'discovery.dart';
import 'models.dart';
import 'native.dart';
import 'receiver.dart';
import 'sender.dart';
import 'storage.dart';

class AppState extends ChangeNotifier {
  late String selfId;
  late String selfName;
  bool ready = false;
  bool autoAccept = true;
  bool rescueMode = false; // okunamayan sektörleri sıfırla doldurup atla
  bool unbuffered = false; // Windows: önbelleksiz okuma (deneysel)
  int speedLimitMB = 0; // 0 = sınırsız
  String? status;
  String receiveDir = '';
  List<String> ips = const [];
  Peer? selected;
  final peers = <String, Peer>{};
  final transfers = <Transfer>[];
  final logs = <String>[];

  // Tanılama
  bool diagBusy = false;
  String? diagStatus;
  String? netResult;
  DiskMap? diskMap;
  bool _diagCancel = false;

  Future<bool> Function(String from, String name, int size)? onAsk;
  void Function(String)? onMessage;

  late final Receiver _receiver = Receiver(this);
  late final Discovery _discovery = Discovery(this);
  late final Sender _sender = Sender(this);
  Timer? _prune;
  File? _settingsFile;
  bool _pumping = false;

  void changed() => notifyListeners();

  bool get hasCustomFolder => (Storage.customDir ?? '').isNotEmpty;

  void message(String m) => onMessage?.call(m);

  void log(String m) {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    logs.add('${two(n.hour)}:${two(n.minute)}:${two(n.second)}  $m');
    if (logs.length > 400) logs.removeRange(0, logs.length - 400);
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }

  Map<String, Object> selfInfo() => {
        'app': 'zerolan',
        'id': selfId,
        'name': selfName,
        'platform': Platform.operatingSystem,
        'port': kPort,
      };

  // ---------------------------------------------------------------- başlatma

  Future<void> init() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}device_id');
      var id = await f.exists() ? (await f.readAsString()).trim() : '';
      if (id.length < 8) {
        final r = Random.secure();
        id = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
        await f.create(recursive: true);
        await f.writeAsString(id);
      }
      selfId = id;
      selfName =
          '${Platform.isAndroid ? 'Android' : Platform.localHostname}-${selfId.substring(0, 4)}';

      _settingsFile = File('${dir.path}${Platform.pathSeparator}settings.json');
      await _loadSettings();

      await Native.start();
      await _receiver.start();
      await _discovery.start();
      await refreshIps();
      receiveDir = (await Storage.receiveDir()).path;
      _prune = Timer.periodic(const Duration(seconds: 3), (_) {
        final now = DateTime.now();
        final before = peers.length;
        peers.removeWhere(
            (_, p) => !p.manual && now.difference(p.lastSeen) > const Duration(seconds: 10));
        if (selected != null && !peers.containsKey(selected!.id)) selected = null;
        if (peers.length != before) notifyListeners();
        refreshIps();
      });
      log('Zero-Lan başladı: $selfName, port $kPort');
    } catch (e) {
      status = 'Başlatma hatası: $e';
    }
    ready = true;
    notifyListeners();
    unawaited(_askPermissions());
  }

  Future<void> _askPermissions() async {
    if (!Platform.isAndroid) return;
    try {
      await Permission.notification.request();
      await Permission.ignoreBatteryOptimizations.request();
      await Permission.manageExternalStorage.request();
      receiveDir = (await Storage.receiveDir()).path;
      notifyListeners();
    } catch (_) {}
  }

  // ------------------------------------------------------------------ ayarlar

  Future<void> _loadSettings() async {
    try {
      final f = _settingsFile;
      if (f != null && await f.exists()) {
        final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        autoAccept = (m['autoAccept'] as bool?) ?? true;
        rescueMode = (m['rescueMode'] as bool?) ?? false;
        unbuffered = (m['unbuffered'] as bool?) ?? false;
        speedLimitMB = (m['speedLimitMB'] as num?)?.toInt() ?? 0;
        Storage.customDir = m['receiveDir'] as String?;
      }
    } catch (_) {}
  }

  Future<void> saveSettings() async {
    try {
      await _settingsFile?.writeAsString(jsonEncode({
        'autoAccept': autoAccept,
        'rescueMode': rescueMode,
        'unbuffered': unbuffered,
        'speedLimitMB': speedLimitMB,
        'receiveDir': Storage.customDir,
      }));
    } catch (_) {}
  }

  void setAutoAccept(bool v) {
    autoAccept = v;
    saveSettings();
    notifyListeners();
  }

  void setRescueMode(bool v) {
    rescueMode = v;
    saveSettings();
    log(v ? 'Kurtarma modu açık' : 'Kurtarma modu kapalı');
    notifyListeners();
  }

  void setUnbuffered(bool v) {
    unbuffered = v;
    saveSettings();
    log(v ? 'Önbelleksiz okuma açık (sonraki gönderimde geçerli)' : 'Önbelleksiz okuma kapalı');
    notifyListeners();
  }

  void setSpeedLimit(int mb) {
    speedLimitMB = mb;
    saveSettings();
    log(mb == 0 ? 'Hız sınırı: sınırsız' : 'Hız sınırı: $mb MB/s');
    notifyListeners();
  }

  Future<void> chooseFolder() async {
    if (Platform.isAndroid) await Permission.manageExternalStorage.request();
    final p = await FilePicker.platform
        .getDirectoryPath(dialogTitle: 'Alınan dosyaların kaydedileceği klasör');
    if (p == null) return;
    if (!await Storage.canWrite(Directory(p))) {
      message('Bu klasöre yazılamıyor: $p');
      return;
    }
    Storage.customDir = p;
    receiveDir = p;
    await saveSettings();
    log('Kayıt klasörü: $p');
    notifyListeners();
  }

  Future<void> resetFolder() async {
    Storage.customDir = null;
    receiveDir = (await Storage.receiveDir()).path;
    await saveSettings();
    notifyListeners();
  }

  // ------------------------------------------------------------------- ağ

  Future<void> refreshIps() async {
    final l = <String>[];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (!a.isLoopback) l.add(a.address);
        }
      }
    } catch (_) {}
    if (!listEquals(l, ips)) {
      ips = l;
      notifyListeners();
    }
  }

  void upsertPeer(Peer p) {
    final old = peers[p.id];
    if (old == null) {
      peers[p.id] = p;
      selected ??= p;
      notifyListeners();
    } else {
      old.lastSeen = DateTime.now();
      if (old.ip != p.ip || old.port != p.port) {
        peers[p.id] = p;
        if (selected?.id == p.id) selected = p;
        notifyListeners();
      }
    }
  }

  /// Başarılıysa null, değilse hata metni döner.
  Future<String?> addManualPeer(String ip) async {
    final host = ip.trim();
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await c.getUrl(Uri(scheme: 'http', host: host, port: kPort, path: '/info'));
      final res = await req.close().timeout(const Duration(seconds: 5));
      final m = jsonDecode(await utf8.decoder.bind(res).join()) as Map<String, dynamic>;
      final p = Peer(
        id: m['id'] as String,
        name: m['name'] as String,
        platform: m['platform'] as String,
        ip: host,
        port: kPort,
        manual: true,
      );
      peers[p.id] = p;
      selected = p;
      notifyListeners();
      return null;
    } catch (e) {
      return 'Bağlanılamadı: $e';
    } finally {
      c.close(force: true);
    }
  }

  // --------------------------------------------------------------- tanılama

  Future<void> runNetTest() async {
    final p = selected;
    if (p == null) {
      message('Önce bir cihaz seçin');
      return;
    }
    if (diagBusy) return;
    diagBusy = true;
    netResult = null;
    diagStatus = 'Ağ testi çalışıyor (512 MB, disk kullanılmaz)…';
    notifyListeners();
    try {
      final bps = await Diag.netTest(p, 512);
      netResult = 'Ağ → ${p.name}: ${fmtBytes(bps)}/sn';
      log('Ağ testi: $netResult');
    } catch (e) {
      netResult = 'Ağ testi başarısız: $e';
      log(netResult!);
    }
    diagBusy = false;
    diagStatus = null;
    notifyListeners();
  }

  Future<void> runDiskMap() async {
    if (diagBusy) return;
    final res = await FilePicker.platform.pickFiles();
    final path = res?.files.single.path;
    if (path == null) return;
    diagBusy = true;
    _diagCancel = false;
    diskMap = null;
    diagStatus = 'Disk taranıyor…';
    notifyListeners();
    try {
      final size = await File(path).length();
      final m = await Diag.scanFile(
        path,
        size: size,
        unbuffered: unbuffered,
        isCancelled: () => _diagCancel,
        onProgress: (d, t) {
          diagStatus = 'Disk taranıyor… $d / $t';
          notifyListeners();
        },
      );
      diskMap = m;
      log('Disk haritası: ${m.verdict()}');
    } catch (e) {
      log('Disk haritası hatası: $e');
      message('Disk haritası hatası: $e');
    }
    diagBusy = false;
    diagStatus = null;
    notifyListeners();
  }

  void cancelDiag() {
    _diagCancel = true;
    notifyListeners();
  }

  // --------------------------------------------------------------- transferler

  void addTransfer(Transfer t) {
    transfers.insert(0, t);
    notifyListeners();
  }

  Future<bool> askAccept(String from, String name, int size) async {
    final h = onAsk;
    if (h == null) return true;
    return h(from, name, size);
  }

  int openCount(bool incoming) =>
      transfers.where((t) => t.incoming == incoming && !t.finished).length;

  double totalSpeed(bool incoming) => transfers
      .where((t) => t.incoming == incoming && t.state == TState.active)
      .fold(0.0, (a, t) => a + t.speed);

  List<Transfer> listFor(bool incoming, TFilter f) {
    final l = transfers.where((t) {
      if (t.incoming != incoming) return false;
      return switch (f) {
        TFilter.all => true,
        TFilter.running => !t.finished,
        TFilter.completed => t.state == TState.done,
        TFilter.stopped => t.state == TState.failed || t.state == TState.canceled,
      };
    }).toList();
    l.sort((a, b) {
      final r = a.rank.compareTo(b.rank);
      if (r != 0) return r;
      if (a.finished) {
        return (b.finishedAt ?? b.createdAt).compareTo(a.finishedAt ?? a.createdAt);
      }
      return a.createdAt.compareTo(b.createdAt);
    });
    return l;
  }

  Future<void> pickAndSend() async {
    final peer = selected;
    if (peer == null) return;
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null) return;
    final tmp = (await getTemporaryDirectory()).path;
    var added = 0;
    for (final f in res.files) {
      final p = f.path;
      if (p == null) continue;
      final t = await _sender.create(peer, p, f.name,
          tempCopy: Platform.isAndroid && p.startsWith(tmp));
      if (transfers.any((x) => x.id == t.id && !x.finished)) {
        message('"${f.name}" zaten listede');
        continue;
      }
      transfers.insert(0, t);
      added++;
    }
    if (added > 0) {
      notifyListeners();
      unawaited(_pump());
    }
  }

  /// Gönderimleri sırayla çalıştırır: aynı anda tek akış.
  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (true) {
        Transfer? next;
        for (final t in transfers.reversed) {
          if (!t.incoming && t.state == TState.queued) {
            next = t;
            break;
          }
        }
        if (next == null) break;
        final peer = peers[next.peer!.id] ?? next.peer!;
        try {
          await _sender.run(peer, next);
        } catch (e) {
          next.mark(TState.failed, '$e');
          log('${next.name}: $e');
        }
        if (next.finished) _cleanTemp(next);
        notifyListeners();
      }
    } finally {
      _pumping = false;
    }
  }

  void _cleanTemp(Transfer t) {
    if (t.tempCopy && t.path != null) {
      File(t.path!).delete().catchError((Object _) => File(t.path!));
    }
  }

  void pauseTransfer(Transfer t) {
    if (t.incoming || t.finished) return;
    if (t.state == TState.queued) {
      t.mark(TState.paused, 'duraklatıldı');
    } else if (t.state != TState.paused) {
      t.pauseRequested = true;
      t.note = 'duraklatılıyor…';
    }
    notifyListeners();
  }

  void resumeTransfer(Transfer t) {
    if (t.incoming || t.state != TState.paused) return;
    t.pauseRequested = false;
    t.cancelRequested = false;
    t.mark(TState.queued, 'sırada');
    notifyListeners();
    unawaited(_pump());
  }

  void cancelTransfer(Transfer t) {
    if (t.finished) return;
    if (t.incoming) {
      unawaited(_receiver.cancelIncoming(t));
      return;
    }
    t.cancelRequested = true;
    if (t.state == TState.queued || t.state == TState.paused) {
      t.mark(TState.canceled, 'iptal edildi');
      _cleanTemp(t);
    } else {
      t.note = 'iptal ediliyor…';
    }
    notifyListeners();
  }

  void removeTransfer(Transfer t) {
    if (!t.finished) return;
    transfers.remove(t);
    notifyListeners();
  }

  void clearFinished(bool incoming) {
    transfers.removeWhere((t) => t.incoming == incoming && t.finished);
    notifyListeners();
  }
}
