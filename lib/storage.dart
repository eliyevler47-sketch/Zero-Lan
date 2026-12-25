import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

class Storage {
  /// Kullanıcının seçtiği kayıt klasörü (null = varsayılan).
  static String? customDir;

  static Future<bool> canWrite(Directory d) async {
    try {
      await d.create(recursive: true);
      final f = File('${d.path}${Platform.pathSeparator}.zl_test');
      await f.writeAsString('1');
      await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<Directory> defaultDir() async {
    Directory d;
    if (Platform.isAndroid) {
      if (await Permission.manageExternalStorage.isGranted) {
        d = Directory('/storage/emulated/0/Download/Zero-Lan');
      } else {
        d = (await getExternalStorageDirectory()) ??
            await getApplicationDocumentsDirectory();
      }
    } else {
      final dl = await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      d = Directory('${dl.path}${Platform.pathSeparator}Zero-Lan');
    }
    try {
      await d.create(recursive: true);
    } catch (_) {
      d = await getApplicationDocumentsDirectory();
    }
    return d;
  }

  static Future<Directory> receiveDir() async {
    final c = customDir;
    if (c != null && c.isNotEmpty) {
      final d = Directory(c);
      if (await canWrite(d)) return d;
    }
    return defaultDir();
  }

  static String safeName(String n) {
    var s = n
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_')
        .trim();
    if (s.isEmpty || s == '.' || s == '..') s = 'file';
    return s;
  }

  /// Aynı isim varsa "dosya (1).ext" üretir; üzerine yazmaz.
  static Future<File> uniqueFile(Directory dir, String name) async {
    final sep = Platform.pathSeparator;
    var f = File('${dir.path}$sep$name');
    if (!await f.exists()) return f;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var i = 1;; i++) {
      f = File('${dir.path}$sep$base ($i)$ext');
      if (!await f.exists()) return f;
    }
  }
}
