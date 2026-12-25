import 'dart:io';

/// Sistemden [gonderilen TCP segmenti, yeniden iletilen segment] bilgisini okur.
/// Okunamazsa null doner.
List<int>? readTcpStats() {
  try {
    if (Platform.isAndroid || Platform.isLinux) {
      final f = File('/proc/net/snmp');
      if (!f.existsSync()) return null;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length - 1; i++) {
        if (lines[i].startsWith('Tcp:') && lines[i + 1].startsWith('Tcp:')) {
          final keys = lines[i].split(RegExp(r'\s+'));
          final vals = lines[i + 1].split(RegExp(r'\s+'));
          final outIdx = keys.indexOf('OutSegs');
          final retIdx = keys.indexOf('RetransSegs');
          if (outIdx > 0 &&
              retIdx > 0 &&
              outIdx < vals.length &&
              retIdx < vals.length) {
            final outSegs = int.tryParse(vals[outIdx]);
            final retSegs = int.tryParse(vals[retIdx]);
            if (outSegs != null && retSegs != null) {
              return [outSegs, retSegs];
            }
          }
        }
      }
    } else if (Platform.isWindows) {
      final res = Process.runSync('netstat', ['-s', '-p', 'TCP']);
      if (res.exitCode != 0) return null;
      final out = res.stdout.toString();
      final nums = <int>[];
      for (final line in out.split('\n')) {
        final m = RegExp(r'=\s*(\d+)').firstMatch(line);
        if (m != null) {
          final v = int.tryParse(m.group(1)!);
          if (v != null) nums.add(v);
        }
      }
      // Windows netstat TCP istatistik sirasi:
      // 0: Active Opens, 1: Passive Opens, 2: Failed, 3: Reset,
      // 4: Current, 5: Segments Received, 6: Segments Sent, 7: Segments Retransmitted
      if (nums.length >= 8) {
        return [nums[6], nums[7]];
      }
    }
  } catch (_) {}
  return null;
}
