import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

class Storage {
  static Future<Directory> receiveDir() async {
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

  static String safeName(String n) {
    var s = n
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_')
        .trim();
    if (s.isEmpty || s == '.' || s == '..') s = 'file';
    return s;
  }

  /// Ayni isim varsa "dosya (1).ext" uretir; uzerine yazmaz.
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
