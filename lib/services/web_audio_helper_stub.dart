import 'dart:io';

/// Bản lưu cục bộ trên Android / VM (không cần mở khóa Autoplay trình duyệt)
class WebAudioHelper {
  static void registerLocalTextureId(int? textureId) {}

  static Future<bool> unlockAndPlayRemoteAudio({
    required bool speakerEnabled,
  }) async => true;

  static bool hasBlockedRemoteAudio() => false;

  static File _storageFile(String key) {
    final safeKey = key.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return File('${Directory.systemTemp.path}${Platform.pathSeparator}$safeKey.dat');
  }

  static void saveStorage(String key, String value) {
    try {
      final file = _storageFile(key);
      if (value.isEmpty) {
        if (file.existsSync()) file.deleteSync();
      } else {
        file.writeAsStringSync(value, flush: true);
      }
    } catch (_) {}
  }

  static String loadStorage(String key) {
    try {
      final file = _storageFile(key);
      if (file.existsSync()) {
        return file.readAsStringSync();
      }
    } catch (_) {}
    return '';
  }
}
