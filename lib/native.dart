import 'dart:io';

import 'package:flutter/services.dart';

class Native {
  static const _ch = MethodChannel('zerolan/native');

  static Future<void> start() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('start');
    } catch (_) {}
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('stop');
    } catch (_) {}
  }

  /// Android: Wi-Fi hizi/sinyal/bant, pil sicakligi, termal durum, ekran, pil tasarrufu.
  static Future<Map<String, dynamic>> sysinfo() async {
    if (!Platform.isAndroid) return const <String, dynamic>{};
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('sysinfo');
      return r ?? const <String, dynamic>{};
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  /// Android: verilen yolun bulundugu depolamanin bos/toplam bayti.
  static Future<Map<String, dynamic>> freeSpace(String path) async {
    if (!Platform.isAndroid) return const <String, dynamic>{};
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('freeSpace', {'path': path});
      return r ?? const <String, dynamic>{};
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  /// Android: aktarim suresince ekrani acik tutar.
  static Future<void> keepScreen(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('keepScreen', {'on': on});
    } catch (_) {}
  }
}
