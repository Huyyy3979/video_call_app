import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_call_app/models/call_models.dart';

/// WebSocket Signaling Server chạy trực tiếp trên máy tạo phòng (Android/IO)
class LanSignalingServer {
  HttpServer? _server;
  WebSocket? _guestSocket;
  String? _roomAddress;

  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<bool> _guestConnectedController =
      StreamController<bool>.broadcast();

  Stream<Map<String, dynamic>> get incomingMessages =>
      _incomingController.stream;
  Stream<bool> get guestConnectionStream => _guestConnectedController.stream;
  String? get roomAddress => _roomAddress;
  bool get isRunning => _server != null;

  Future<String> start({
    int preferredPort = SignalingCodeCodec.defaultLanPort,
  }) async {
    await stop();

    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
    } catch (_) {
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _server = server;

    final ip = await _detectLocalIpv4();
    _roomAddress = '$ip:${server.port}';

    server.listen((HttpRequest request) async {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        try {
          final socket = await WebSocketTransformer.upgrade(request);
          await _guestSocket?.close();
          _guestSocket = socket;
          if (!_guestConnectedController.isClosed) {
            _guestConnectedController.add(true);
          }

          socket.listen(
            (dynamic raw) {
              try {
                final map = jsonDecode(raw.toString());
                if (map is Map<String, dynamic> &&
                    !_incomingController.isClosed) {
                  _incomingController.add(map);
                }
              } catch (e) {
                debugPrint('SignalingServer decode error: $e');
              }
            },
            onDone: () {
              if (_guestSocket == socket) {
                _guestSocket = null;
                if (!_guestConnectedController.isClosed) {
                  _guestConnectedController.add(false);
                }
              }
            },
            onError: (Object err) {
              debugPrint('SignalingServer socket error: $err');
            },
          );
        } catch (e) {
          debugPrint('SignalingServer upgrade error: $e');
        }
      } else {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.text
          ..write('Video Call Signaling Server is running at $_roomAddress');
        await request.response.close();
      }
    });

    return _roomAddress!;
  }

  void sendToGuest(Map<String, dynamic> payload) {
    final socket = _guestSocket;
    if (socket != null && socket.readyState == WebSocket.open) {
      socket.add(jsonEncode(payload));
    }
  }

  Future<String> _detectLocalIpv4() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('192.168.') || ip.startsWith('10.')) {
            return ip;
          }
          fallback ??= ip;
        }
      }
      return fallback ?? '127.0.0.1';
    } catch (_) {
      return '127.0.0.1';
    }
  }

  Future<void> stop() async {
    await _guestSocket?.close();
    _guestSocket = null;
    await _server?.close(force: true);
    _server = null;
    _roomAddress = null;
  }

  Future<void> dispose() async {
    await stop();
    await _incomingController.close();
    await _guestConnectedController.close();
  }
}
