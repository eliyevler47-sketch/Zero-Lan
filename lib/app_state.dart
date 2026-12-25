import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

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
  String? status;
  String receiveDir = '';
  List<String> ips = const [];
  Peer? selected;
  final peers = <String, Peer>{};
  final transfers = <Transfer>[];
  Future<bool> Function(String from, String name, int size)? onAsk;

  late final Receiver _receiver = Receiver(this);
  late final Discovery _discovery = Discovery(this);
  late final Sender _sender = Sender(this);
  Timer? _prune;

  void changed() => notifyListeners();

  Map<String, Object> selfInfo() => {
        'app': 'zerolan',
        'id': selfId,
        'name': selfName,
        'platform': Platform.operatingSystem,
        'port': kPort,
      };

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
    } catch (e) {
      status = 'Baslatma hatasi: $e';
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

  /// Basariliysa null, degilse hata metni doner.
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
      return 'Baglanilamadi: $e';
    } finally {
      c.close(force: true);
    }
  }

  void addTransfer(Transfer t) {
    transfers.insert(0, t);
    notifyListeners();
  }

  Future<bool> askAccept(String from, String name, int size) async {
    final h = onAsk;
    if (h == null) return true;
    return h(from, name, size);
  }

  Future<void> pickAndSend() async {
    final peer = selected;
    if (peer == null) return;
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null) return;
    final tmp = (await getTemporaryDirectory()).path;
    for (final f in res.files) {
      final p = f.path;
      if (p == null) continue;
      await _sender.sendFile(peer, p, name: f.name);
      // Android file picker dosyayi cache'e kopyalar; gonderim sonrasi temizle.
      if (Platform.isAndroid && p.startsWith(tmp)) {
        try {
          await File(p).delete();
        } catch (_) {}
      }
    }
  }
}
