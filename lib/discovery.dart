import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_state.dart';
import 'models.dart';

class Discovery {
  Discovery(this.app);
  final AppState app;
  RawDatagramSocket? _sock;
  Timer? _beacon;

  Future<void> start() async {
    final s = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      kDiscoveryPort,
      reuseAddress: true,
    );
    s.broadcastEnabled = true;
    _sock = s;
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      Datagram? d;
      while ((d = s.receive()) != null) {
        _onPacket(d!);
      }
    });
    _send();
    _beacon = Timer.periodic(const Duration(seconds: 2), (_) => _send());
  }

  void _onPacket(Datagram d) {
    try {
      final m = jsonDecode(utf8.decode(d.data)) as Map<String, dynamic>;
      if (m['app'] != 'zerolan' || m['id'] == app.selfId) return;
      app.upsertPeer(Peer(
        id: m['id'] as String,
        name: m['name'] as String,
        platform: m['platform'] as String,
        ip: d.address.address,
        port: (m['port'] as num).toInt(),
      ));
    } catch (_) {}
  }

  Future<void> _send() async {
    final s = _sock;
    if (s == null) return;
    final data = utf8.encode(jsonEncode(app.selfInfo()));
    final targets = <InternetAddress>{InternetAddress('255.255.255.255')};
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          final r = a.rawAddress;
          if (a.isLoopback || r.length != 4) continue;
          targets.add(InternetAddress.fromRawAddress(
              Uint8List.fromList([r[0], r[1], r[2], 255])));
        }
      }
    } catch (_) {}
    for (final t in targets) {
      try {
        s.send(data, t, kDiscoveryPort);
      } catch (_) {}
    }
  }

  void stop() {
    _beacon?.cancel();
    _sock?.close();
  }
}
