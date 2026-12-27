import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Простое хранилище в приватной памяти приложения (SharedPreferences на Android).
class AppStorage {
  static const _channel = MethodChannel('volkov/vpn');

  Future<String?> load(String key) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('loadText', {'key': key});
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String key, String value) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('saveText', {'key': key, 'value': value});
    } catch (_) {}
  }
}
