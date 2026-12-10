/// Bản stub trên Android / VM test (không cần mở khóa Autoplay trình duyệt)
class WebAudioHelper {
  static void registerLocalTextureId(int? textureId) {}

  static Future<bool> unlockAndPlayRemoteAudio({
    required bool speakerEnabled,
  }) async => true;

  static bool hasBlockedRemoteAudio() => false;

  static void saveStorage(String key, String value) {}

  static String loadStorage(String key) => '';
}
