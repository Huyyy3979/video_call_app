import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_call_app/main.dart';
import 'package:video_call_app/models/call_models.dart';
import 'package:video_call_app/services/lan_signaling_server.dart';
import 'package:video_call_app/services/online_signaling_service.dart';
import 'package:video_call_app/services/webrtc_call_service.dart';

void main() {
  group('SignalingCodeCodec & TurnServerConfig', () {
    test('Sinh mã phòng 6 ký tự không có ký tự dễ nhầm', () {
      final code = SignalingCodeCodec.generateShortRoomCode();
      expect(code.length, 6);
      expect(RegExp(r'^[A-Z0-9]{6}$').hasMatch(code), isTrue);
      expect(code.contains('0'), isFalse);
      expect(code.contains('O'), isFalse);
      expect(code.contains('1'), isFalse);
      expect(code.contains('I'), isFalse);
    });

    test('Trích xuất mã 5–6 ký tự từ chuỗi nhập tay và link mã QR', () {
      expect(SignalingCodeCodec.extractShortRoomCode('k7m9p2'), 'K7M9P2');
      expect(SignalingCodeCodec.extractShortRoomCode('K7M-9P2'), 'K7M9P2');
      expect(SignalingCodeCodec.extractShortRoomCode('ab234'), 'AB234');
      expect(
        SignalingCodeCodec.extractShortRoomCode(
          'https://jade-dodol-4157bc.netlify.app/?room=k7m9p2',
        ),
        'K7M9P2',
      );
      expect(SignalingCodeCodec.extractShortRoomCode('ABC'), isNull);
      expect(SignalingCodeCodec.extractShortRoomCode('ABCDEFG'), isNull);

      // Khi chạy từ VS Code (localhost), mã QR phải tự dùng link HTTPS công khai (Netlify)
      expect(
        SignalingCodeCodec.buildInviteUrl(
          'fsxaa6',
          currentBase: Uri.parse('http://localhost:59803/'),
        ),
        'https://jade-dodol-4157bc.netlify.app/?room=FSXAA6',
      );
      expect(
        SignalingCodeCodec.buildInviteUrl(
          'fsxaa6',
          currentBase: Uri.parse('https://custom-app.netlify.app/'),
        ),
        'https://custom-app.netlify.app/?room=FSXAA6',
      );
    });

    test('TurnServerConfig tạo đúng iceServer entry và CallNetworkStats hiển thị chuẩn', () {
      const emptyTurn = TurnServerConfig();
      expect(emptyTurn.hasCustomTurn, isFalse);
      expect(emptyTurn.toIceServerEntries(), isEmpty);

      const customTurn = TurnServerConfig(
        turnUrl: 'turn:global.relay.metered.ca:80',
        username: 'demoUser',
        credential: 'demoPass',
      );
      expect(customTurn.hasCustomTurn, isTrue);
      expect(customTurn.toIceServerEntries().length, 1);
      expect(
        customTurn.toIceServerEntries().first['urls'],
        'turn:global.relay.metered.ca:80',
      );

      final restored = TurnServerConfig.fromJsonString(
        customTurn.toJsonString(),
      );
      expect(restored.hasCustomTurn, isTrue);
      expect(restored.turnUrl, customTurn.turnUrl);
      expect(restored.username, customTurn.username);
      expect(restored.credential, customTurn.credential);

      const stats = CallNetworkStats(
        routeLabel: 'P2P Trực tiếp',
        rttMs: 22,
      );
      expect(stats.displayBadge, 'P2P Trực tiếp • 22ms');
    });

    test('Chuẩn hóa địa chỉ phòng LAN thành WebSocket URI', () {
      expect(
        SignalingCodeCodec.normalizeWsUri('192.168.1.15').toString(),
        'ws://192.168.1.15:8765/ws',
      );
      expect(SignalingCodeCodec.normalizeWsUri('   '), isNull);
    });
  });

  test('OnlineSignalingService ghép chuẩn gói SDP lớn bị chia nhiều mảnh', () async {
    final service = OnlineSignalingService();
    final receivedFuture = service.incomingMessages.first;

    final largeSdp =
        'v=0\r\n${'a=candidate:1 1 UDP 2122252543 192.168.1.10 54321 typ host\r\n' * 80}';
    final payload = {
      'type': 'offer',
      'name': 'Lưu Nguyễn Gia Huy',
      'sdp': largeSdp,
    };
    final encoded = base64Url.encode(utf8.encode(jsonEncode(payload)));
    final chunks = OnlineSignalingService.splitIntoChunks(encoded, 2200);
    expect(chunks.length, greaterThan(1));

    for (var i = chunks.length - 1; i >= 0; i--) {
      service.processWireMessage(
        'VC1|peer1234|msg99999|${i + 1}/${chunks.length}|${chunks[i]}',
      );
    }

    final decoded = await receivedFuture.timeout(const Duration(seconds: 2));
    expect(decoded['type'], 'offer');
    expect(decoded['name'], 'Lưu Nguyễn Gia Huy');
    expect(decoded['sdp'], largeSdp);
    expect(service.clientId.length, greaterThanOrEqualTo(6));

    await service.dispose();
  });

  test('MqttPacketCodec đóng gói & tách gói PUBLISH lớn (SDP > 5 KB) kể cả khi bị chia mảnh TCP', () {
    final largePayload = 'VC1|peerA123|msg55555|1/1|${'A' * 6500}';
    final packet1 = MqttPacketCodec.encodePublish(
      topic: 'hutech/vc/r/4KTHDP',
      payloadText: largePayload,
    );
    final connAck = <int>[0x20, 0x02, 0x00, 0x00];
    final subAck = <int>[0x90, 0x03, 0x00, 0x01, 0x00];

    // Giả lập dòng byte nhận về bị cắt nửa chừng rồi ghép nối liên tiếp
    final combined = <int>[...connAck, ...subAck, ...packet1];
    final rxBuf = <int>[];

    rxBuf.addAll(combined.sublist(0, 200));
    final firstPass = MqttPacketCodec.extractPackets(rxBuf);
    expect(firstPass.length, 2); // CONNACK + SUBACK
    expect(firstPass[0].type, MqttPacketCodec.packetTypeConnAck);
    expect(firstPass[0].connAckCode, 0);
    expect(firstPass[1].type, MqttPacketCodec.packetTypeSubAck);

    rxBuf.addAll(combined.sublist(200));
    final secondPass = MqttPacketCodec.extractPackets(rxBuf);
    expect(secondPass.length, 1);
    expect(secondPass.first.type, MqttPacketCodec.packetTypePublish);
    expect(secondPass.first.topic, 'hutech/vc/r/4KTHDP');
    expect(secondPass.first.payload, largePayload);
    expect(rxBuf, isEmpty);
  });

  group('WebRTC Mesh gọi nhóm 2–6 người', () {
    test('Giới hạn tối đa 6 người và phân vai Offer chống xung đột trong phòng 4 người', () {
      expect(WebRtcCallService.maxGroupParticipants, 6);

      const peerIds = ['peer_a1b2', 'peer_c3d4', 'peer_e5f6', 'peer_g7h8'];
      var totalInitiatedPairs = 0;

      for (var i = 0; i < peerIds.length; i++) {
        expect(
          WebRtcCallService.shouldInitiateOffer(peerIds[i], peerIds[i]),
          isFalse,
        );
        for (var j = i + 1; j < peerIds.length; j++) {
          final aStarts = WebRtcCallService.shouldInitiateOffer(
            peerIds[i],
            peerIds[j],
          );
          final bStarts = WebRtcCallService.shouldInitiateOffer(
            peerIds[j],
            peerIds[i],
          );
          // Đảm bảo luôn có đúng 1 bên chủ động gửi Offer (không bao giờ xung đột glare)
          expect(aStarts != bStarts, isTrue);
          totalInitiatedPairs++;
        }
      }
      // Phòng 4 người có C(4, 2) = 6 kết nối P2P Mesh
      expect(totalInitiatedPairs, 6);
    });
  });

  test('LanSignalingServer khởi chạy và chuyển tiếp tin nhắn WebSocket', () async {
    final server = LanSignalingServer();
    final roomAddr = await server.start(preferredPort: 0);
    final port = int.parse(roomAddr.split(':').last);

    final receivedFuture = server.incomingMessages.first;
    final client = await WebSocket.connect('ws://127.0.0.1:$port/ws');
    client.add(jsonEncode({'type': 'join', 'name': 'Khách Test'}));

    final msg = await receivedFuture.timeout(const Duration(seconds: 3));
    expect(msg['type'], 'join');
    expect(msg['name'], 'Khách Test');

    await client.close();
    await server.dispose();
  });

  testWidgets('HomeScreen chọn chất lượng video, mở cài đặt TURN và kiểm tra mã rỗng', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const VideoCallApp());

    expect(find.text('Ứng Dụng Video Call'), findsOneWidget);
    expect(find.text('Nhập tên của bạn...'), findsOneWidget);
    expect(find.text('Lưu Nguyễn Gia Huy'), findsNothing);
    expect(
      find.text('Gọi nhóm 2–6 người khác mạng (6 ký tự / QR)'),
      findsOneWidget,
    );
    expect(find.text('Mượt (480p)'), findsOneWidget);
    expect(find.text('HD (720p)'), findsOneWidget);
    expect(find.text('Tiết kiệm (360p)'), findsOneWidget);
    expect(find.text('Tạo phòng mới (Mã 6 ký tự + QR)'), findsOneWidget);

    // Chọn chất lượng HD (720p)
    await tester.tap(find.text('HD (720p)'));
    await tester.pumpAndSettle();

    // Mở hộp thoại cài đặt gọi khác mạng (TURN)
    await tester.tap(find.byTooltip('Cài đặt gọi khác mạng (TURN)'));
    await tester.pumpAndSettle();
    expect(find.text('Cài đặt gọi khác mạng (TURN)'), findsOneWidget);
    await tester.tap(find.text('Đóng'));
    await tester.pumpAndSettle();

    // Bấm Vào phòng khi chưa nhập mã
    await tester.tap(find.text('Vào phòng'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Vui lòng nhập mã phòng gồm 5–6 ký tự'),
      findsOneWidget,
    );
  });
}
