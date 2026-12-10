import 'dart:async';

/// Giao diện WebSocket LAN client (dùng conditional import để tránh kéo dart:io lên Web)
abstract class LanGuestSocket {
  Stream<Map<String, dynamic>> get messages;
  Stream<void> get onClosed;
  void send(Map<String, dynamic> data);
  Future<void> close();
}

Future<LanGuestSocket> connectLanGuestSocket(Uri uri) {
  throw UnsupportedError(
    'Chế độ LAN WebSocket cần chạy trên Android. Trên trình duyệt Web hãy dùng chế độ Gọi P2P Internet!',
  );
}
