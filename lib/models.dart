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

enum TState { queued, waiting, active, retrying, paused, done, failed, canceled }

enum TFilter { all, running, completed, stopped }

class Transfer {
  Transfer({
    required this.id,
    required this.name,
    required this.size,
    required this.incoming,
    required this.peerName,
    this.peer,
    this.path,
    this.tempCopy = false,
  }) : createdAt = DateTime.now();

  final String id, name, peerName;
  final int size;
  final bool incoming;
  final Peer? peer; // gönderimde hedef cihaz
  final String? path; // gönderimde kaynak dosya
  final bool tempCopy; // Android picker'ın cache kopyası mı
  final DateTime createdAt;
  DateTime? finishedAt;

  int done = 0;
  TState state = TState.queued;
  String note = '';
  String? savedPath;
  double speed = 0; // bayt/sn (1 sn'lik)
  double smoothSpeed = 0; // kalan süre tahmini için yumuşatılmış hız
  double peak = 0;
  int retries = 0;
  bool cancelRequested = false;
  bool pauseRequested = false;
  bool sourceSlow = false; // gönderen taraf kaynak disk yavaş mı
  int skippedBytes = 0; // kurtarma modunda atlanan bayt

  bool get finished =>
      state == TState.done || state == TState.failed || state == TState.canceled;

  double get progress =>
      size == 0 ? 1 : (done / size).clamp(0.0, 1.0).toDouble();

  /// Sıralama: aktif en üstte, tamamlanan / hatalı / iptal en altta.
  int get rank => switch (state) {
        TState.active => 0,
        TState.retrying => 1,
        TState.waiting => 2,
        TState.queued => 3,
        TState.paused => 4,
        TState.done => 5,
        TState.failed => 6,
        TState.canceled => 7,
      };

  void mark(TState s, [String? n]) {
    state = s;
    if (n != null) note = n;
    if (s != TState.active) speed = 0;
    if (finished) {
      finishedAt ??= DateTime.now();
      smoothSpeed = 0;
    }
  }

  void tickSpeed(double sp) {
    speed = sp;
    smoothSpeed = smoothSpeed == 0 ? sp : smoothSpeed * 0.85 + sp * 0.15;
  }

  String get etaText {
    if (state != TState.active) return '—';
    if (smoothSpeed < 2048) return 'hesaplanıyor…';
    return fmtDuration(((size - done) / smoothSpeed).ceil());
  }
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

String fmtDuration(int s) {
  if (s < 60) return '$s sn';
  if (s < 3600) return '${s ~/ 60} dk ${s % 60} sn';
  return '${s ~/ 3600} sa ${(s % 3600) ~/ 60} dk';
}
