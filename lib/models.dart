const int kPort = 53318;
const int kDiscoveryPort = 53319;

/// Kurtarma modunda atlanan aralık (offset + uzunluk).
class SkipRange {
  SkipRange(this.off, this.len);
  final int off;
  final int len;
  Map<String, dynamic> toJson() => {'off': off, 'len': len};
  static SkipRange fromJson(Map<String, dynamic> m) =>
      SkipRange((m['off'] as num).toInt(), (m['len'] as num).toInt());
}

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
  final Peer? peer;
  final String? path;
  final bool tempCopy;
  final DateTime createdAt;
  DateTime? finishedAt;

  int done = 0;
  int committed = 0; // alıcının fsync ettiği offset
  List<SkipRange> skippedRanges = []; // kurtarma modunda atlanan aralıklar
  TState state = TState.queued;
  String note = '';
  String? savedPath;
  double speed = 0;
  double smoothSpeed = 0;
  double peak = 0;
  int retries = 0;
  bool cancelRequested = false;
  bool pauseRequested = false;
  bool sourceSlow = false;
  int skippedBytes = 0;

  bool get finished =>
      state == TState.done || state == TState.failed || state == TState.canceled;

  double get progress =>
      size == 0 ? 1 : (done / size).clamp(0.0, 1.0).toDouble();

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
