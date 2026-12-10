import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:video_call_app/models/call_models.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Kênh truyền tín hiệu WebRTC qua Internet gắn với mã phòng 5–6 ký tự (hoạt động trên cả Web & Android).
/// Tự động chia mảnh và ghép lại các gói SDP lớn để không bao giờ bị cắt xén.
class OnlineSignalingService {
  static const String _baseHost = 'ntfy.sh';
  static const int _maxChunkSize = 2200;

  final String _clientId = _randomId(8);
  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();

  final Map<String, Map<int, String>> _chunkBuffers = {};
  final Map<String, int> _chunkTotals = {};
  final Set<String> _deliveredMessageIds = {};

  WebSocketChannel? _wsChannel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _fallbackPollTimer;
  String? _topic;
  int? _lastEventTimeSec;
  int _connectedAtMs = 0;
  bool _isDisposed = false;

  Stream<Map<String, dynamic>> get incomingMessages =>
      _incomingController.stream;
  String get clientId => _clientId;

  /// Tham gia lắng nghe phòng theo mã 5–6 ký tự (chỉ nhận tín hiệu mới, tránh phát lại tin cũ 5 phút)
  Future<void> connectRoom(String roomCode) async {
    await disconnect();
    _topic = SignalingCodeCodec.topicForRoom(roomCode);
    _connectedAtMs = DateTime.now().millisecondsSinceEpoch;
    _lastEventTimeSec = (_connectedAtMs ~/ 1000) - 10;

    // 1. Mở WebSocket thời gian thực (chỉ lấy 10s gần nhất để tránh xung đột tin cũ & peer đã rời phòng)
    final wsUri = Uri.parse('wss://$_baseHost/$_topic/ws?since=10s');
    try {
      _wsChannel = WebSocketChannel.connect(wsUri);
      _wsSub = _wsChannel!.stream.listen(
        (dynamic raw) {
          _handleRawEnvelope(raw.toString());
        },
        onError: (Object err) {
          debugPrint('OnlineSignaling WS error: $err');
          _startFallbackPolling();
        },
        onDone: () {
          if (!_isDisposed && _topic != null) {
            _startFallbackPolling();
          }
        },
      );
    } catch (e) {
      debugPrint('OnlineSignaling WS connect fallback: $e');
      _startFallbackPolling();
    }
  }

  /// Dự phòng HTTP polling nếu mạng có tường lửa chặn WebSocket
  void _startFallbackPolling() {
    if (_isDisposed || _fallbackPollTimer != null || _topic == null) return;
    _pollOnce();
    _fallbackPollTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _pollOnce(),
    );
  }

  Future<void> _pollOnce() async {
    final topic = _topic;
    if (_isDisposed || topic == null) return;
    try {
      final sinceParam =
          _lastEventTimeSec != null ? '$_lastEventTimeSec' : '15s';
      final resp = await http
          .get(
            Uri.parse('https://$_baseHost/$topic/json?poll=1&since=$sinceParam'),
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        for (final line in resp.body.split('\n')) {
          final trimmed = line.trim();
          if (trimmed.isNotEmpty) {
            _handleRawEnvelope(trimmed);
          }
        }
      }
    } catch (e) {
      debugPrint('OnlineSignaling poll error: $e');
    }
  }

  /// Gửi bản tin tín hiệu JSON tới phòng (tự động chia nhỏ nếu vượt quá 2.2 KB, có retry khi gặp HTTP 429)
  Future<void> publish(Map<String, dynamic> payload) async {
    final topic = _topic;
    if (topic == null) {
      throw StateError('Chưa kết nối phòng tín hiệu.');
    }

    final enrichedPayload = <String, dynamic>{
      ...payload,
      'ts': DateTime.now().millisecondsSinceEpoch,
    };
    final encoded = base64Url.encode(utf8.encode(jsonEncode(enrichedPayload)));
    final msgId = _randomId(8);
    final chunks = splitIntoChunks(encoded, _maxChunkSize);
    final postUri = Uri.parse('https://$_baseHost/$topic');

    for (var i = 0; i < chunks.length; i++) {
      final wireMessage =
          'VC1|$_clientId|$msgId|${i + 1}/${chunks.length}|${chunks[i]}';

      http.Response? resp;
      for (var attempt = 0; attempt < 3; attempt++) {
        resp = await http
            .post(
              postUri,
              headers: const {'Content-Type': 'text/plain; charset=utf-8'},
              body: wireMessage,
            )
            .timeout(const Duration(seconds: 10));

        if (resp.statusCode == 429 && attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 600 * (attempt + 1)),
          );
          continue;
        }
        break;
      }

      if (resp == null || resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception(
          'Không thể gửi tín hiệu kết nối (HTTP ${resp?.statusCode ?? "unknown"}).',
        );
      }
    }
  }

  void _handleRawEnvelope(String jsonLine) {
    if (_isDisposed) return;
    try {
      final event = jsonDecode(jsonLine);
      if (event is! Map<String, dynamic>) return;
      if (event['event'] != 'message') return;

      final eventTime = event['time'];
      if (eventTime is int) {
        if (_lastEventTimeSec == null || eventTime > _lastEventTimeSec!) {
          _lastEventTimeSec = eventTime;
        }
        // Bỏ qua các tin nhắn cũ hơn thời điểm vào phòng quá 15 giây
        if (_connectedAtMs > 0 && (eventTime * 1000) < (_connectedAtMs - 15000)) {
          return;
        }
      }

      final text = event['message']?.toString();
      if (text == null || !text.startsWith('VC1|')) return;

      processWireMessage(text);
    } catch (e) {
      debugPrint('OnlineSignaling parse error: $e');
    }
  }

  /// Xử lý & ghép lại các mảnh `VC1|sender|msgId|part/total|chunk` (public để dễ unit test)
  @visibleForTesting
  void processWireMessage(String wireMessage) {
    final parts = wireMessage.split('|');
    if (parts.length < 5 || parts[0] != 'VC1') return;

    final senderId = parts[1];
    final msgId = parts[2];
    final fraction = parts[3].split('/');
    final chunkData = parts.sublist(4).join('|');

    if (senderId == _clientId) return;
    if (_deliveredMessageIds.contains(msgId)) return;
    if (fraction.length != 2) return;

    final partIdx = int.tryParse(fraction[0]);
    final totalParts = int.tryParse(fraction[1]);
    if (partIdx == null || totalParts == null || totalParts <= 0) return;

    _chunkTotals[msgId] = totalParts;
    final bucket = _chunkBuffers.putIfAbsent(msgId, () => <int, String>{});
    bucket[partIdx] = chunkData;

    if (bucket.length == totalParts) {
      final buffer = StringBuffer();
      for (var i = 1; i <= totalParts; i++) {
        final piece = bucket[i];
        if (piece == null) return;
        buffer.write(piece);
      }

      _chunkBuffers.remove(msgId);
      _chunkTotals.remove(msgId);
      _deliveredMessageIds.add(msgId);

      try {
        final normalized = base64Url.normalize(buffer.toString());
        final decodedJson = utf8.decode(base64Url.decode(normalized));
        final map = jsonDecode(decodedJson);
        if (map is Map<String, dynamic> && !_incomingController.isClosed) {
          _incomingController.add(map);
        }
      } catch (e) {
        debugPrint('OnlineSignaling reassembly decode error: $e');
      }
    }
  }

  static List<String> splitIntoChunks(String text, int maxLen) {
    if (text.isEmpty) return [''];
    final result = <String>[];
    for (var i = 0; i < text.length; i += maxLen) {
      final end = (i + maxLen < text.length) ? i + maxLen : text.length;
      result.add(text.substring(i, end));
    }
    return result;
  }

  static String _randomId(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final rng = Random.secure();
    return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  Future<void> disconnect() async {
    _fallbackPollTimer?.cancel();
    _fallbackPollTimer = null;
    await _wsSub?.cancel();
    _wsSub = null;
    await _wsChannel?.sink.close();
    _wsChannel = null;
    _topic = null;
    _lastEventTimeSec = null;
    _connectedAtMs = 0;
    _chunkBuffers.clear();
    _chunkTotals.clear();
    _deliveredMessageIds.clear();
  }

  Future<void> dispose() async {
    _isDisposed = true;
    await disconnect();
    await _incomingController.close();
  }
}
