import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'models.dart';
import 'reader.dart';

class DiskSample {
  DiskSample(this.offset, this.mbps, this.timedOut);
  final int offset;
  final double mbps;
  final bool timedOut;
  bool get slow => timedOut || mbps < 5;
}

class DiskMap {
  DiskMap(this.size, this.samples, this.stepBytes, this.mode);
  final int size;
  final List<DiskSample> samples;
  final int stepBytes;
  final String mode;

  static String _gb(int v) => (v / 1073741824).toStringAsFixed(1);

  String verdict() {
    if (samples.isEmpty) return 'Örnek alınamadı.';
    final slowCount = samples.where((x) => x.slow).length;
    final ok = samples.where((x) => !x.timedOut).toList();
    final avg = ok.isEmpty
        ? 0.0
        : ok.map((x) => x.mbps).reduce((a, b) => a + b) / ok.length;
    if (slowCount == 0) {
      return 'Dosya boyunca okuma hızlı (ortalama ${avg.toStringAsFixed(0)} MB/s, mod: $mode). '
          'Yavaşlık dosyanın diskteki konumundan gelmiyor; başka bir işlem diski meşgul ediyor olabilir.';
    }
    if (slowCount * 2 > samples.length) {
      return 'Örneklerin çoğu yavaş ($slowCount/${samples.length}, mod: $mode). '
          'Disk genel olarak yavaş ya da başka bir işlem diski kullanıyor '
          '(Defender, arama dizini, SysMain). Görev Yöneticisi > Performans > Disk sekmesine bakın.';
    }
    final ranges = <String>[];
    int? a;
    int? b;
    for (final x in samples) {
      if (x.slow) {
        a ??= x.offset;
        b = x.offset + stepBytes;
      } else if (a != null) {
        ranges.add('${_gb(a)}–${_gb(min(b!, size))} GB');
        a = null;
        b = null;
      }
    }
    if (a != null) ranges.add('${_gb(a)}–${_gb(min(b!, size))} GB');
    return 'Yavaş bölgeler: ${ranges.join(', ')} (mod: $mode). Dosyanın bu kısmı diskte '
        'yavaş okunuyor: parçalanma veya zayıf sektör. Dosyayı aynı diskte yeni bir '
        'kopyaya çevirmek genellikle çözer.';
  }
}

class Diag {
  /// Dosyayı 64 MiB aralıklarla 2 MiB okuyarak yavaş bölgeleri çıkarır.
  static Future<DiskMap> scanFile(
    String path, {
    required int size,
    bool unbuffered = false,
    bool Function()? isCancelled,
    void Function(int done, int total)? onProgress,
  }) async {
    const step = 64 << 20;
    const probe = 2 << 20;
    const timeout = Duration(seconds: 5);
    final total = (size + step - 1) ~/ step;
    final samples = <DiskSample>[];
    RawReader? rr;
    var mode = 'normal';
    for (var off = 0; off < size; off += step) {
      if (isCancelled?.call() ?? false) break;
      final len = min(probe, size - off);
      final cur = rr ??= await openRawReader(path, probe + 8192, unbuffered);
      if (cur is WinReader) mode = 'önbelleksiz';
      final sw = Stopwatch()..start();
      final fut = cur.read(off, len);
      try {
        await fut.timeout(timeout);
        final sec = max(sw.elapsedMicroseconds / 1e6, 0.0005);
        samples.add(DiskSample(off, len / sec / 1048576, false));
      } on TimeoutException {
        samples.add(DiskSample(off, 0, true));
        rr = null; // bekleyen okuma bitince kapanır
        unawaited(fut.then((Uint8List _) => cur.close(), onError: (Object _) => cur.close()));
      } catch (_) {
        samples.add(DiskSample(off, 0, true));
        rr = null;
        unawaited(cur.close());
      }
      onProgress?.call(samples.length, total);
    }
    await rr?.close();
    return DiskMap(size, samples, step, mode);
  }

  /// Ağ testi: diske dokunmadan sıfır verisi gönderir. Sonuç bayt/sn.
  static Future<double> netTest(Peer p, int mb) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final total = mb << 20;
      final req = await c.putUrl(p.url('/nettest'));
      req.bufferOutput = false;
      req.contentLength = total;
      final chunk = Uint8List(256 << 10);
      Stream<List<int>> gen() async* {
        var s = 0;
        while (s < total) {
          final n = min(chunk.length, total - s);
          yield n == chunk.length ? chunk : Uint8List.sublistView(chunk, 0, n);
          s += n;
        }
      }

      final sw = Stopwatch()..start();
      await req.addStream(gen());
      final res = await req.close();
      await res.drain<void>();
      return total / (sw.elapsedMicroseconds / 1e6);
    } finally {
      c.close(force: true);
    }
  }
}
