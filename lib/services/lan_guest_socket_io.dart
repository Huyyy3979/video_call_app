import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_call_app/services/lan_guest_socket_stub.dart';

export 'package:video_call_app/services/lan_guest_socket_stub.dart'
    show LanGuestSocket;

class _IoLanGuestSocket implements LanGuestSocket {
  final WebSocket _socket;
  final StreamController<Map<String, dynamic>> _msgController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<void> _closeController =
      StreamController<void>.broadcast();

  _IoLanGuestSocket(this._socket) {
    _socket.listen(
      (dynamic raw) {
        try {
          final map = jsonDecode(raw.toString());
          if (map is Map<String, dynamic> && !_msgController.isClosed) {
            _msgController.add(map);
          }
        } catch (e) {
          debugPrint('Guest decode error: $e');
        }
      },
      onDone: () {
        if (!_closeController.isClosed) {
          _closeController.add(null);
        }
      },
      onError: (Object err) {
        debugPrint('Guest socket error: $err');
        if (!_closeController.isClosed) {
          _closeController.add(null);
        }
      },
    );
  }

  @override
  Stream<Map<String, dynamic>> get messages => _msgController.stream;

  @override
  Stream<void> get onClosed => _closeController.stream;

  @override
  void send(Map<String, dynamic> data) {
    if (_socket.readyState == WebSocket.open) {
      _socket.add(jsonEncode(data));
    }
  }

  @override
  Future<void> close() async {
    await _socket.close();
    await _msgController.close();
    await _closeController.close();
  }
}

Future<LanGuestSocket> connectLanGuestSocket(Uri uri) async {
  final socket = await WebSocket.connect(uri.toString())
      .timeout(const Duration(seconds: 8));
  return _IoLanGuestSocket(socket);
}
