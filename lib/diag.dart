import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'models.dart';
import 'native.dart';
import 'tcp_stats.dart';

const _mib = 1048576;

/// 5 sn'lik alici penceresi (200 ms'lik orneklerle).
class RxWin {
  int rx = 0;
  int total = 0;
  int starve = 0; // kuyruk bos, yazma yok: ag veriyi bekliyor
  int write = 0; // disk yaziyor
  int pause = 0; // kuyruk doldu, soket durduruldu
  int maxWriteMs = 0;

  RxWin copy() => RxWin()
    ..rx = rx
    ..total = total
    ..starve = starve
    ..write = write
    ..pause = pause
    ..maxWriteMs = maxWriteMs;

  void reset() {
    rx = 0;
    total = 0;
    starve = 0;
    write = 0;
    pause = 0;
    maxWriteMs = 0;
  }
}

class Diag {
  static const _thermal = ['yok', 'hafif', 'orta', 'ciddi', 'kritik', 'acil', 'kapanma'];
  static List<int>? _prevTcp;

  static String _short(String n) => n.length > 28 ? '${n.substring(0, 28)}…' : n;

  // ------------------------------------------------------------ sistem bilgisi

  /// Android: tek satirlik durum (Wi-Fi, sicaklik, termal, ekran). Digerlerinde bos.
  static Future<String> sys() async {
    if (!Platform.isAndroid) return '';
    final m = await Native.sysinfo();
    if (m.isEmpty) return '';
    final p = <String>[];
    final link = (m['linkMbps'] as num?)?.toInt();
    final rx = (m['rxMbps'] as num?)?.toInt();
    final rssi = (m['rssi'] as num?)?.toInt();
    final freq = (m['freqMHz'] as num?)?.toInt();
    if (link != null && link > 0) {
      var s = 'Wi-Fi $link Mbps';
      if (rx != null && rx > 0) s += ' (↓$rx)';
      if (rssi != null && rssi > -127) s += ' $rssi dBm';
      if (freq != null && freq > 0) {
        s += freq >= 5925 ? ' 6 GHz' : (freq >= 4900 ? ' 5 GHz' : ' 2.4 GHz');
      }
      p.add(s);
    }
    final bt = (m['battTempC'] as num?)?.toDouble();
    if (bt != null && bt > 0) p.add('pil ${bt.toStringAsFixed(1)}°C');
    final th = (m['thermal'] as num?)?.toInt();
    if (th != null && th >= 0) {
      p.add('termal ${_thermal[min(th, _thermal.length - 1)]}');
    }
    if (m['screenOn'] == false) p.add('EKRAN KAPALI');
    if (m['powerSave'] == true) p.add('pil tasarrufu AÇIK');
    return p.join(' · ');
  }

  /// Windows: bagdastirici adi + baglanti hizi. Konsol penceresi kisa sure gorunebilir;
  /// yalnizca "Sistem bilgisi" dugmesiyle cagrilir.
  static Future<String> adapters() async {
    if (!Platform.isWindows) return '';
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r"Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | ForEach-Object { $_.Name + ' ' + $_.LinkSpeed }",
      ]).timeout(const Duration(seconds: 15));
      final s = r.stdout.toString().trim().replaceAll(RegExp(r'[\r\n]+'), ' | ');
      return s.isEmpty ? '(okunamadı)' : s;
    } catch (_) {
      return '(okunamadı)';
    }
  }

  // ------------------------------------------------------------ TCP sayaclari

  /// Son cagridan beri [gonderilen segment, yeniden iletilen segment].
  /// Ilk cagri taban cizgisini kaydeder ve null doner.
  static List<int>? tcpDelta() {
    final now = readTcpStats();
    if (now == null) return null;
    final p = _prevTcp;
    _prevTcp = now;
    if (p == null) return null;
    return [now[0] - p[0], now[1] - p[1]];
  }

  static String tcpText(List<int>? tcp) {
    if (tcp == null || tcp[0] <= 0) return '';
    final pct = (tcp[1] * 100 / tcp[0]).toStringAsFixed(1);
    return ' · TCP yeniden iletim %$pct (${tcp[1]}/${tcp[0]} seg)';
  }

  // ------------------------------------------------------- aktarim satirlari

  static String rxLine(String name, RxWin w, int queued, String sys) {
    if (w.total == 0) return '';
    final secs = w.total * 0.2;
    final rate = w.rx / secs;
    String pc(int v) => '%${(v * 100 / w.total).round()}';
    final starve = w.starve * 100 / w.total;
    final busy = (w.write + w.pause) * 100 / w.total;
    String verdict;
    if (rate >= 4 * _mib) {
      verdict = 'normal';
    } else if (starve >= 70) {
      verdict = 'DARBOĞAZ: ağ (veri telefona ulaşmıyor, disk boşta)';
    } else if (busy >= 70) {
      verdict = 'DARBOĞAZ: depolama (yazma yetişmiyor)';
    } else {
      verdict = 'belirsiz';
    }
    return 'Alma [${_short(name)}] ağdan ${fmtBytes(rate)}/sn'
        ' · veri bekleme ${pc(w.starve)}'
        ' · disk ${pc(w.write)}'
        ' · durdurma ${pc(w.pause)}'
        ' · kuyruk ${fmtBytes(queued)}'
        ' · en uzun yazma ${w.maxWriteMs} ms'
        '${sys.isEmpty ? '' : ' · $sys'}'
        ' → $verdict';
  }

  static String txLine(String name, double rate, double rd, double bl, double th,
      List<int>? tcp, String? limit) {
    String pc(double v) => '%${(v * 100).clamp(0, 100).round()}';
    final seg = tcp == null ? 0 : tcp[0];
    final retr = tcp == null ? 0 : tcp[1];
    final loss = seg > 0 ? retr * 100 / seg : -1.0;
    String verdict;
    if (rate >= 4 * _mib) {
      verdict = 'normal';
    } else if (limit != null && th >= 0.5) {
      verdict = 'hız sınırı ($limit) yüzünden yavaş';
    } else if (rd >= 0.5) {
      verdict = 'DARBOĞAZ: PC dosya okuması (disk/dosya yavaş; SSD\'ye kopyalayın)';
    } else if (seg > 50 && loss >= 1.0) {
      verdict = 'DARBOĞAZ: ağda paket kaybı (kablo / Wi-Fi / telefon)';
    } else if (bl >= 0.6) {
      verdict = 'DARBOĞAZ: alıcı/ağ yavaş alıyor, kayıp yok (alıcı satırına bak)';
    } else {
      verdict = 'belirsiz';
    }
    return 'Gönderme [${_short(name)}] ${fmtBytes(rate)}/sn'
        ' · dosya okuma ${pc(rd)}'
        ' · soket bekleme ${pc(bl)}'
        '${limit == null ? '' : ' · hız sınırı bekleme ${pc(th)}'}'
        '${tcpText(tcp)}'
        ' → $verdict';
  }

  // ------------------------------------------------------------- test yardimcisi

  /// [baslangic ortalamasi, son ortalama, en dusuk] ya da null.
  static List<double>? stats(List<double> rates) {
    if (rates.length < 2) return null;
    final n = min(3, rates.length ~/ 2);
    double avg(Iterable<double> l) => l.fold(0.0, (a, b) => a + b) / l.length;
    return [
      avg(rates.take(n)),
      avg(rates.skip(rates.length - n)),
      rates.reduce(min),
    ];
  }

  static String statsText(String what, List<double>? st) {
    if (st == null) return '$what: test çok kısa sürdü';
    return '$what özet: başlangıç ${fmtBytes(st[0])}/sn → son ${fmtBytes(st[1])}/sn'
        ' · en düşük ${fmtBytes(st[2])}/sn';
  }

  static bool collapsed(List<double>? st) =>
      st != null && (st[1] < st[0] * 0.4 || st[2] < 3 * _mib);

  // -------------------------------------------------------------- disk yazma testi

  static Future<void> diskWrite(
    Directory dir,
    int mb, {
    required void Function(String) log,
    required bool Function() cancelled,
  }) async {
    final fs = await Native.freeSpace(dir.path);
    final free = (fs['free'] as num?)?.toInt();
    if (free != null) log('Boş alan: ${fmtBytes(free)}');
    if (free != null && free < (mb + 300) * _mib) {
      log('Disk testi iptal: boş alan yetersiz (${mb + 300} MB gerekir)');
      return;
    }
    final f = File('${dir.path}${Platform.pathSeparator}zl_disktest.tmp');
    final block = Uint8List(_mib);
    final rnd = Random();
    for (var i = 0; i < block.length; i++) {
      block[i] = rnd.nextInt(256);
    }
    final total = mb * _mib;
    final rates = <double>[];
    var done = 0;
    var win = 0;
    var sinceFlush = 0;
    var winMs = 0;
    final sw = Stopwatch()..start();
    final raf = await f.open(mode: FileMode.write);
    try {
      while (done < total && !cancelled()) {
        await raf.writeFrom(block);
        done += block.length;
        win += block.length;
        sinceFlush += block.length;
        if (sinceFlush >= 32 * _mib) {
          await raf.flush();
          sinceFlush = 0;
        }
        final ms = sw.elapsedMilliseconds;
        if (ms - winMs >= 5000) {
          final r = win * 1000 / (ms - winMs);
          rates.add(r);
          log('Disk yazma: ${fmtBytes(done)} / ${fmtBytes(total)} · ${fmtBytes(r)}/sn');
          win = 0;
          winMs = ms;
        }
      }
      await raf.flush();
    } catch (e) {
      log('Disk testi hatası: $e');
    } finally {
      await raf.close();
      try {
        await f.delete();
      } catch (_) {}
    }
    if (cancelled()) return;
    final st = stats(rates);
    log(statsText('Disk yazma', st));
    if (st == null) return;
    if (collapsed(st)) {
      log('SONUÇ: depolama yazma hızı ÇÖKÜYOR → takılmanın nedeni telefonun depolaması '
          '(önbellek dolması / ısınma / boş alan azlığı).');
    } else {
      log('SONUÇ: depolama bu transfer hızını rahat karşılıyor → disk sorunu değil.');
    }
  }

  // -------------------------------------------------------------- dosya okuma testi

  static Future<void> readTest(
    File f, {
    required void Function(String) log,
    required bool Function() cancelled,
  }) async {
    final size = await f.length();
    final raf = await f.open();
    final rates = <double>[];
    var done = 0;
    var win = 0;
    var winMs = 0;
    var slowAt = 0;
    var slowest = double.infinity;
    final sw = Stopwatch()..start();
    try {
      while (!cancelled()) {
        final b = await raf.read(_mib);
        if (b.isEmpty) break;
        done += b.length;
        win += b.length;
        final ms = sw.elapsedMilliseconds;
        if (ms - winMs >= 5000) {
          final r = win * 1000 / (ms - winMs);
          rates.add(r);
          if (r < slowest) {
            slowest = r;
            slowAt = done;
          }
          log('Dosya okuma: ${fmtBytes(done)} / ${fmtBytes(size)} · ${fmtBytes(r)}/sn');
          win = 0;
          winMs = ms;
        }
      }
    } catch (e) {
      log('Okuma testi hatası: $e');
    } finally {
      await raf.close();
    }
    if (cancelled()) return;
    log(statsText('Dosya okuma', stats(rates)));
    if (slowest < 3 * _mib) {
      log('SONUÇ: dosya ${fmtBytes(slowAt)} civarında çok yavaş okunuyor '
          '(${fmtBytes(slowest)}/sn) → sorun PC diski / dosyanın bulunduğu sürücü.');
    } else {
      log('SONUÇ: kaynak dosya hızlı okunuyor → PC diski sorun değil.');
    }
  }
}
