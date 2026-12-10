import 'dart:async';

/// Bản stub trên Web cho LanSignalingServer (trình duyệt không mở được TCP server)
class LanSignalingServer {
  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<bool> _guestConnectedController =
      StreamController<bool>.broadcast();

  Stream<Map<String, dynamic>> get incomingMessages =>
      _incomingController.stream;
  Stream<bool> get guestConnectionStream => _guestConnectedController.stream;
  String? get roomAddress => null;
  bool get isRunning => false;

  Future<String> start({int preferredPort = 8765}) {
    throw UnsupportedError(
      'Chế độ Tạo phòng LAN cần chạy trên Android. Trên Laptop/Web hãy dùng "Gọi P2P Internet"!',
    );
  }

  void sendToGuest(Map<String, dynamic> payload) {}

  Future<void> stop() async {}

  Future<void> dispose() async {
    await _incomingController.close();
    await _guestConnectedController.close();
  }
}
