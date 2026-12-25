const int kPort = 53318;
const int kDiscoveryPort = 53319;

class Peer {
  Peer({
    required this.id,
    required this.name,
    required this.platform,
    required this.ip,
    required this.port,
    this.manual = false,
  }) : lastSeen = DateTime.now();

  final String id, name, platform, ip;
  final int port;
  final bool manual;
  DateTime lastSeen;

  Uri url(String path, [Map<String, String>? q]) =>
      Uri(scheme: 'http', host: ip, port: port, path: path, queryParameters: q);
}

enum TState { waiting, active, retrying, done, failed, canceled }

class Transfer {
  Transfer({
    required this.id,
    required this.name,
    required this.size,
    required this.incoming,
    required this.peerName,
  });

  final String id, name, peerName;
  final int size;
  final bool incoming;
  int done = 0;
  TState state = TState.waiting;
  String note = '';
  double speed = 0; // bayt/sn
  double peak = 0; // bu transferdeki en yuksek hiz (gonderici)
  double diskShare = 0; // 0..1: zamanin ne kadari diske yazmada gecti (alici)
  int retries = 0;
  bool cancelRequested = false;

  double get progress => size == 0 ? 1 : (done / size).clamp(0.0, 1.0).toDouble();
}

String fmtBytes(num b) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${u[i]}';
}
