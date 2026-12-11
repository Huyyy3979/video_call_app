import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Bộ mã hóa / giải mã gói tin MQTT 3.1.1 gọn nhẹ chạy trực tiếp trên WebSocket (WSS).
/// Không phụ thuộc thư viện ngoài, hoạt động đồng nhất trên Chrome, Safari iPhone và Android.
class MqttPacketCodec {
  static const int packetTypeConnect = 1;
  static const int packetTypeConnAck = 2;
  static const int packetTypePublish = 3;
  static const int packetTypeSubscribe = 8;
  static const int packetTypeSubAck = 9;
  static const int packetTypePingReq = 12;
  static const int packetTypePingResp = 13;
  static const int packetTypeDisconnect = 14;

  static Uint8List encodeConnect({
    required String clientId,
    int keepAliveSeconds = 60,
  }) {
    final variableHeader = <int>[
      0x00, 0x04, 0x4D, 0x51, 0x54, 0x54, // "MQTT"
      0x04, // MQTT 3.1.1
      0x02, // Clean Session = 1
      (keepAliveSeconds >> 8) & 0xFF,
      keepAliveSeconds & 0xFF,
    ];
    final payload = _encodeUtf8String(clientId);
    final body = <int>[...variableHeader, ...payload];
    return Uint8List.fromList([
      0x10,
      ...encodeRemainingLength(body.length),
      ...body,
    ]);
  }

  static Uint8List encodeSubscribe({
    required int packetId,
    required String topic,
  }) {
    final body = <int>[
      (packetId >> 8) & 0xFF,
      packetId & 0xFF,
      ..._encodeUtf8String(topic),
      0x00, // QoS 0
    ];
    return Uint8List.fromList([
      0x82,
      ...encodeRemainingLength(body.length),
      ...body,
    ]);
  }

  static Uint8List encodePublish({
    required String topic,
    required String payloadText,
  }) {
    final topicBytes = _encodeUtf8String(topic);
    final payloadBytes = utf8.encode(payloadText);
    final body = <int>[...topicBytes, ...payloadBytes];
    return Uint8List.fromList([
      0x30, // PUBLISH, QoS 0, DUP=0, RETAIN=0
      ...encodeRemainingLength(body.length),
      ...body,
    ]);
  }

  static Uint8List encodePingReq() => Uint8List.fromList(const [0xC0, 0x00]);

  static Uint8List encodeDisconnect() => Uint8List.fromList(const [0xE0, 0x00]);

  static List<int> encodeRemainingLength(int length) {
    final out = <int>[];
    var x = length;
    do {
      var encoded = x % 128;
      x ~/= 128;
      if (x > 0) {
        encoded |= 0x80;
      }
      out.add(encoded);
    } while (x > 0);
    return out;
  }

  static List<int> _encodeUtf8String(String value) {
    final bytes = utf8.encode(value);
    return [
      (bytes.length >> 8) & 0xFF,
      bytes.length & 0xFF,
      ...bytes,
    ];
  }

  /// Trích xuất tất cả các gói MQTT hoàn chỉnh từ bộ đệm byte nhận về
  static List<MqttParsedPacket> extractPackets(List<int> buffer) {
    final packets = <MqttParsedPacket>[];
    var offset = 0;

    while (offset + 2 <= buffer.length) {
      final headerByte = buffer[offset];
      final packetType = (headerByte >> 4) & 0x0F;

      var multiplier = 1;
      var remainingLen = 0;
      var lenBytes = 0;
      var hasFullLength = false;

      for (var i = 1; i <= 4; i++) {
        if (offset + i >= buffer.length) break;
        final encodedByte = buffer[offset + i];
        remainingLen += (encodedByte & 0x7F) * multiplier;
        lenBytes = i;
        if ((encodedByte & 0x80) == 0) {
          hasFullLength = true;
          break;
        }
        multiplier *= 128;
      }

      if (!hasFullLength) break;

      final totalPacketLen = 1 + lenBytes + remainingLen;
      if (offset + totalPacketLen > buffer.length) break;

      final bodyStart = offset + 1 + lenBytes;
      final bodyEnd = offset + totalPacketLen;

      if (packetType == packetTypeConnAck && remainingLen >= 2) {
        packets.add(
          MqttParsedPacket(
            type: packetTypeConnAck,
            connAckCode: buffer[bodyStart + 1],
          ),
        );
      } else if (packetType == packetTypeSubAck) {
        packets.add(const MqttParsedPacket(type: packetTypeSubAck));
      } else if (packetType == packetTypePingResp) {
        packets.add(const MqttParsedPacket(type: packetTypePingResp));
      } else if (packetType == packetTypePublish && remainingLen >= 2) {
        final qos = (headerByte >> 1) & 0x03;
        final topicLen = (buffer[bodyStart] << 8) | buffer[bodyStart + 1];
        var payloadStart = bodyStart + 2 + topicLen;
        if (qos > 0) {
          payloadStart += 2; // Bỏ qua Packet Identifier với QoS > 0
        }
        if (payloadStart <= bodyEnd) {
          final topic = utf8.decode(
            buffer.sublist(bodyStart + 2, bodyStart + 2 + topicLen),
            allowMalformed: true,
          );
          final payload = utf8.decode(
            buffer.sublist(payloadStart, bodyEnd),
            allowMalformed: true,
          );
          packets.add(
            MqttParsedPacket(
              type: packetTypePublish,
              topic: topic,
              payload: payload,
            ),
          );
        }
      }

      offset += totalPacketLen;
    }

    if (offset > 0) {
      buffer.removeRange(0, offset);
    }
    return packets;
  }
}

class MqttParsedPacket {
  final int type;
  final int? connAckCode;
  final String? topic;
  final String? payload;

  const MqttParsedPacket({
    required this.type,
    this.connAckCode,
    this.topic,
    this.payload,
  });
}

class _MqttBrokerConnection {
  final String url;
  final String clientPrefix;
  final String topic;
  final void Function(String payload) onPayload;
  final void Function() onReady;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  final List<int> _rxBuffer = [];

  bool _isSubscribed = false;
  bool _isConnecting = false;
  bool _isClosed = false;

  _MqttBrokerConnection({
    required this.url,
    required this.clientPrefix,
    required this.topic,
    required this.onPayload,
    required this.onReady,
  });

  bool get isReady => _isSubscribed && !_isClosed && _channel != null;

  void reconnectNow() {
    if (_isClosed || isReady || _isConnecting) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    unawaited(connect());
  }

  Future<void> connect() async {
    if (_isClosed || _isConnecting) return;
    _isConnecting = true;
    try {
      await _closeSocketOnly();
      if (_isClosed) return;

      final channel = WebSocketChannel.connect(
        Uri.parse(url),
        protocols: const ['mqtt'],
      );
      _channel = channel;

      await channel.ready.timeout(const Duration(seconds: 6));
      if (_isClosed) {
        await channel.sink.close();
        return;
      }

      _rxBuffer.clear();
      _sub = channel.stream.listen(
        _onData,
        onError: (Object err) {
          debugPrint('MQTT WS error ($url): $err');
          _handleDisconnect();
        },
        onDone: _handleDisconnect,
      );

      final uniqueId = '${clientPrefix}_${OnlineSignalingService.randomId(5)}';
      channel.sink.add(
        MqttPacketCodec.encodeConnect(
          clientId: uniqueId,
          keepAliveSeconds: 30,
        ),
      );
    } catch (e) {
      debugPrint('MQTT WS connect failed ($url): $e');
      _handleDisconnect();
    } finally {
      _isConnecting = false;
    }
  }

  void _onData(dynamic raw) {
    if (_isClosed) return;
    if (raw is List<int>) {
      _rxBuffer.addAll(raw);
    } else if (raw is String) {
      _rxBuffer.addAll(utf8.encode(raw));
    } else {
      return;
    }

    final packets = MqttPacketCodec.extractPackets(_rxBuffer);
    for (final packet in packets) {
      switch (packet.type) {
        case MqttPacketCodec.packetTypeConnAck:
          if (packet.connAckCode == 0) {
            _channel?.sink.add(
              MqttPacketCodec.encodeSubscribe(packetId: 1, topic: topic),
            );
            _pingTimer?.cancel();
            _pingTimer = Timer.periodic(const Duration(seconds: 15), (_) {
              if (!_isClosed && _channel != null) {
                try {
                  _channel!.sink.add(MqttPacketCodec.encodePingReq());
                } catch (_) {}
              }
            });
          } else {
            _handleDisconnect();
          }
          break;

        case MqttPacketCodec.packetTypeSubAck:
          _isSubscribed = true;
          onReady();
          break;

        case MqttPacketCodec.packetTypePublish:
          final text = packet.payload;
          if (text != null && text.isNotEmpty) {
            onPayload(text);
          }
          break;
      }
    }
  }

  bool sendPublish(String wireMessage) {
    if (!isReady) return false;
    try {
      _channel!.sink.add(
        MqttPacketCodec.encodePublish(topic: topic, payloadText: wireMessage),
      );
      return true;
    } catch (e) {
      debugPrint('MQTT publish error ($url): $e');
      _handleDisconnect();
      return false;
    }
  }

  void _handleDisconnect() {
    _isSubscribed = false;
    _pingTimer?.cancel();
    _pingTimer = null;
    if (_isClosed) return;

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 1), () {
      if (!_isClosed) {
        connect();
      }
    });
  }

  Future<void> _closeSocketOnly() async {
    final wasSubscribed = _isSubscribed;
    _isSubscribed = false;
    _pingTimer?.cancel();
    _pingTimer = null;
    await _sub?.cancel();
    _sub = null;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      if (wasSubscribed) {
        try {
          ch.sink.add(MqttPacketCodec.encodeDisconnect());
        } catch (_) {}
      }
      try {
        await ch.sink.close().timeout(
          const Duration(milliseconds: 400),
          onTimeout: () {},
        );
      } catch (_) {}
    }
    _rxBuffer.clear();
  }

  Future<void> dispose() async {
    _isClosed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _closeSocketOnly();
  }
}

/// Kênh truyền tín hiệu WebRTC nhóm qua Internet (mã phòng 5–6 ký tự) dùng **WebSocket MQTT song song**
/// trên 2 cụm máy chủ công cộng tốc độ cao (EMQX + HiveMQ):
/// - Không bao giờ gặp lỗi HTTP 429 (Too Many Requests) khi gọi nhóm 3–6 người
/// - Gửi trọn gói SDP lớn trong 1 gói WebSocket duy nhất (<50ms), không cần chia mảnh HTTP POST
/// - Tự động dự phòng & khử trùng lặp theo `msgId` nếu 1 máy chủ gián đoạn
class OnlineSignalingService {
  static const List<String> defaultBrokerUrls = [
    'wss://broker.hivemq.com:8884/mqtt',
    'wss://broker.emqx.io:8084/mqtt',
  ];

  final List<String> _brokerUrls;
  final String _clientId = randomId(8);
  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();

  final Map<String, Map<int, String>> _chunkBuffers = {};
  final Map<String, int> _chunkTotals = {};
  final Set<String> _deliveredMessageIds = {};
  final List<_MqttBrokerConnection> _brokers = [];

  String? _roomCode;
  String? _topic;
  String? _lastAnnounceWireMessage;
  bool _isDisposed = false;

  OnlineSignalingService({List<String>? brokerUrls})
      : _brokerUrls = brokerUrls ?? defaultBrokerUrls;

  Stream<Map<String, dynamic>> get incomingMessages =>
      _incomingController.stream;
  String get clientId => _clientId;
  bool get hasReadyBroker => _brokers.any((b) => b.isReady);

  static String mqttTopicForRoom(String roomCode) =>
      'hutech/vc/r/${roomCode.trim().toUpperCase()}';

  /// Kết nối song song tới các máy chủ WebSocket MQTT cho phòng `roomCode`.
  /// Hoàn tất ngay khi ít nhất 1 máy chủ sẵn sàng (SUBACK).
  Future<void> connectRoom(String roomCode) async {
    await disconnect();
    if (_isDisposed) return;

    _roomCode = roomCode;
    final topic = mqttTopicForRoom(roomCode);
    _topic = topic;

    final firstReady = Completer<void>();

    for (final url in _brokerUrls) {
      late final _MqttBrokerConnection broker;
      broker = _MqttBrokerConnection(
        url: url,
        clientPrefix: 'hvc_$_clientId',
        topic: topic,
        onPayload: processWireMessage,
        onReady: () {
          if (!firstReady.isCompleted) {
            firstReady.complete();
          }
          // Nếu máy chủ dự phòng kết nối sau hoặc tự nối lại, gửi lại gói announce mới nhất trên đúng kênh đó
          final cachedAnnounce = _lastAnnounceWireMessage;
          if (cachedAnnounce != null) {
            broker.sendPublish(cachedAnnounce);
          }
        },
      );
      _brokers.add(broker);
      unawaited(broker.connect());
    }

    try {
      await firstReady.future.timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw Exception(
        'Không thể kết nối máy chủ tín hiệu WebSocket. Vui lòng kiểm tra kết nối Internet và thử lại.',
      );
    }
  }

  /// Đảm bảo ít nhất 1 kênh WebSocket đang sẵn sàng; chủ động kết nối lại ngay nếu đang ngắt
  Future<void> ensureConnected({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (_isDisposed) return;
    if (hasReadyBroker) return;

    if (_brokers.isEmpty) {
      final code = _roomCode;
      if (code == null) {
        throw StateError('Chưa kết nối phòng tín hiệu.');
      }
      await connectRoom(code);
      return;
    }

    for (final broker in _brokers) {
      broker.reconnectNow();
    }

    final deadline = DateTime.now().add(timeout);
    while (!_isDisposed && !hasReadyBroker && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  /// Gửi bản tin tín hiệu JSON tới tất cả thành viên trong phòng qua WebSocket (không giới hạn 429)
  Future<void> publish(Map<String, dynamic> payload) async {
    if (_topic == null) {
      throw StateError('Chưa kết nối phòng tín hiệu.');
    }

    // Nếu mạng vừa chập chờn tạm thời, chủ động kết nối lại WebSocket ngay thay vì chỉ chờ thụ động
    if (!hasReadyBroker) {
      await ensureConnected(timeout: const Duration(seconds: 6));
    }

    final encoded = base64Url.encode(utf8.encode(jsonEncode(payload)));
    final msgId = randomId(8);
    final wireMessage = 'VC1|$_clientId|$msgId|1/1|$encoded';
    if (payload['type'] == 'announce' && payload['to'] == null) {
      _lastAnnounceWireMessage = wireMessage;
    }

    var sentCount = 0;
    for (final broker in _brokers) {
      if (broker.sendPublish(wireMessage)) {
        sentCount++;
      }
    }

    if (sentCount == 0) {
      throw Exception(
        'Kênh tín hiệu WebSocket đang tạm ngắt. Vui lòng bấm "Thử kết nối lại".',
      );
    }
  }

  /// Xử lý, khử trùng lặp & ghép lại các gói `VC1|sender|msgId|part/total|chunk` (public để dễ unit test)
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
      if (_deliveredMessageIds.length > 500) {
        _deliveredMessageIds.remove(_deliveredMessageIds.first);
      }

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

  static String randomId(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final rng = Random.secure();
    return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  Future<void> disconnect() async {
    final oldBrokers = List<_MqttBrokerConnection>.from(_brokers);
    _brokers.clear();
    for (final broker in oldBrokers) {
      await broker.dispose();
    }
    _roomCode = null;
    _topic = null;
    _lastAnnounceWireMessage = null;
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
