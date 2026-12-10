import 'dart:js_interop';

@JS('__vcAudio.setLocalTextureId')
external void _jsSetLocalTextureId(int? id);

@JS('__vcAudio.unlockAndPlay')
external JSPromise<JSBoolean> _jsUnlockAndPlay(bool speakerEnabled);

@JS('__vcAudio.hasBlockedRemoteAudio')
external bool _jsHasBlockedRemoteAudio();

@JS('__vcAudio.saveStorage')
external void _jsSaveStorage(String key, String value);

@JS('__vcAudio.loadStorage')
external String _jsLoadStorage(String key);

/// Điều khiển mở khóa loa WebRTC & gỡ lỗi tự tắt tiếng trên Safari iPhone / trình duyệt di động
class WebAudioHelper {
  static void registerLocalTextureId(int? textureId) {
    try {
      _jsSetLocalTextureId(textureId);
    } catch (_) {}
  }

  static Future<bool> unlockAndPlayRemoteAudio({
    required bool speakerEnabled,
  }) async {
    try {
      final result = await _jsUnlockAndPlay(speakerEnabled).toDart;
      return result.toDart;
    } catch (_) {
      return true;
    }
  }

  static bool hasBlockedRemoteAudio() {
    try {
      return _jsHasBlockedRemoteAudio();
    } catch (_) {
      return false;
    }
  }

  static void saveStorage(String key, String value) {
    try {
      _jsSaveStorage(key, value);
    } catch (_) {}
  }

  static String loadStorage(String key) {
    try {
      return _jsLoadStorage(key);
    } catch (_) {
      return '';
    }
  }
}
