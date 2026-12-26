import 'dart:convert';
import 'dart:io';

class SkipRange {
  SkipRange(this.off, this.len);
  final int off;
  final int len;
  Map<String, dynamic> toJson() => {'off': off, 'len': len};
  static SkipRange fromJson(Map<String, dynamic> m) =>
      SkipRange((m['off'] as num).toInt(), (m['len'] as num).toInt());
}

class Journal {
  Journal({
    required this.id,
    required this.size,
    required this.partPath,
    required this.chunkSize,
    this.committed = 0,
    List<SkipRange>? skipped,
  }) : skipped = skipped ?? [];

  final String id;
  final int size;
  final String partPath;
  final int chunkSize;
  int committed;
  final List<SkipRange> skipped;

  File get stateFile => File('$partPath.zlstate');

  Map<String, dynamic> toJson() => {
        'v': 2,
        'id': id,
        'size': size,
        'committed': committed,
        'chunkSize': chunkSize,
        'skipped': skipped.map((e) => e.toJson()).toList(),
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      };

  static Future<Journal?> load(String partPath) async {
    final f = File('$partPath.zlstate');
    if (!await f.exists()) return null;
    try {
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return Journal(
        id: m['id'].toString(),
        size: (m['size'] as num).toInt(),
        partPath: partPath,
        chunkSize: (m['chunkSize'] as num?)?.toInt() ?? (8 << 20),
        committed: (m['committed'] as num?)?.toInt() ?? 0,
        skipped: (m['skipped'] as List<dynamic>?)
                ?.map((e) => SkipRange.fromJson(e as Map<String, dynamic>))
                .toList() ??
            [],
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save() async {
    final tmp = File('$partPath.zltmp');
    await tmp.writeAsString(jsonEncode(toJson()), flush: true);
    await tmp.rename(stateFile.path);
  }
}
