import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:video_call_app/models/call_models.dart';
import 'package:video_call_app/services/lan_guest_socket.dart';
import 'package:video_call_app/services/lan_signaling_server.dart';
import 'package:video_call_app/services/online_signaling_service.dart';
import 'package:video_call_app/services/web_audio_helper.dart';

/// Đại diện cho 1 thành viên từ xa trong phòng gọi nhóm WebRTC Mesh
class RemotePeerSession {
  final String peerId;
  String displayName;
  final RTCVideoRenderer renderer = RTCVideoRenderer();
  final DateTime createdAt = DateTime.now();
  RTCPeerConnection? peerConnection;
  RTCDataChannel? dataChannel;
  MediaStream? remoteStream;
  final List<RTCIceCandidate> pendingIceCandidates = [];
  final List<Map<String, dynamic>> outgoingIceQueue = [];
  Timer? iceBatchTimer;
  Timer? connectWatchdog;
  int autoRetryCount = 0;
  DateTime? lastOfferSentAt;
  bool localDescriptionPublished = false;
  bool remoteDescriptionSet = false;
  bool isConnected = false;
  bool iceFailed = false;
  bool isMicEnabled = true;
  bool isCameraEnabled = true;
  bool isDisposed = false;

  RemotePeerSession({
    required this.peerId,
    required this.displayName,
  });

  bool get hasVideo => remoteStream != null && isCameraEnabled && isConnected;

  Future<void> dispose() async {
    isDisposed = true;
    iceBatchTimer?.cancel();
    iceBatchTimer = null;
    connectWatchdog?.cancel();
    connectWatchdog = null;
    outgoingIceQueue.clear();
    pendingIceCandidates.clear();
    await dataChannel?.close();
    dataChannel = null;
    await peerConnection?.close();
    peerConnection = null;
    remoteStream = null;
    renderer.srcObject = null;
    await renderer.dispose();
  }
}

/// Thông tin thống nhất để vẽ từng khung video trong lưới 1-1 / 3 người / 4 người / 6 người
class CallParticipantView {
  final String id;
  final String name;
  final RTCVideoRenderer renderer;
  final bool isLocal;
  final bool mirror;
  final bool isMicEnabled;
  final bool isCameraEnabled;
  final bool hasVideoStream;
  final bool isConnected;

  const CallParticipantView({
    required this.id,
    required this.name,
    required this.renderer,
    required this.isLocal,
    required this.mirror,
    required this.isMicEnabled,
    required this.isCameraEnabled,
    required this.hasVideoStream,
    required this.isConnected,
  });
}

/// Quản lý cuộc gọi Video Call nhóm WebRTC Mesh (hỗ trợ 2, 3, 4 đến tối đa 6 người chung 1 phòng):
/// - Mã phòng ngắn 6 ký tự + Mã QR (OnlineSignalingService)
/// - Tự động ghép nối P2P Mesh chống xung đột Offer (deterministic tie-breaker theo peerId)
/// - Trickle ICE theo lô cho từng thành viên + hỗ trợ STUN/TURN tự chia sẻ
/// - Đồng bộ trạng thái Mic/Camera và Chat nhóm qua RTCDataChannel
/// - Đo Ping (ms) & tuyến kết nối (P2P / TURN) thời gian thực + ICE Restart
class WebRtcCallService extends ChangeNotifier {
  static const int maxGroupParticipants = 6;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final Map<String, RemotePeerSession> _peers = {};
  final Map<String, List<Map<String, dynamic>>> _earlyIceByPeer = {};

  MediaStream? _localStream;
  OnlineSignalingService? _onlineSignaling;
  StreamSubscription<Map<String, dynamic>>? _onlineMsgSub;

  LanSignalingServer? _lanServer;
  LanGuestSocket? _guestClientSocket;
  StreamSubscription<Map<String, dynamic>>? _serverMsgSub;
  StreamSubscription<bool>? _serverGuestSub;
  StreamSubscription<Map<String, dynamic>>? _guestMsgSub;
  StreamSubscription<void>? _guestCloseSub;

  Timer? _statsTimer;
  final List<Timer> _announceRefreshTimers = [];
  final List<Map<String, dynamic>> _pendingEarlySignals = [];
  bool _localMediaReady = false;
  final List<ChatMessage> _messages = [];

  CallConnectionState _connectionState = CallConnectionState.initializing;
  String _statusMessage = 'Đang khởi tạo Camera & Micro...';
  String? _roomAddress;
  String? _shortRoomCode;
  String _localDisplayName = 'Bạn';
  String _myPeerId = 'local';
  CallNetworkStats? _networkStats;

  VideoQualityPreset _qualityPreset = VideoQualityPreset.smooth480p;
  TurnServerConfig _turnConfig = const TurnServerConfig();
  List<Map<String, dynamic>> _sessionExtraIceServers = [];

  bool _isMicEnabled = true;
  bool _isCameraEnabled = true;
  bool _isSpeakerOn = true;
  bool _isFrontCamera = true;
  bool _audioBlockedByBrowser = false;
  bool _micTrackEnded = false;
  bool _isDisposed = false;
  CallMode _mode = CallMode.selfPreview;

  // Cho phép chuyển xem thử 2 / 3 / 4 khung trong chế độ "Thử gọi 1 máy"
  int _previewParticipantCount = 1;

  CallConnectionState get connectionState => _connectionState;
  String get statusMessage => _statusMessage;
  String? get roomAddress => _roomAddress;
  String? get shortRoomCode => _shortRoomCode;
  String? get inviteUrl => _shortRoomCode == null
      ? null
      : SignalingCodeCodec.buildInviteUrl(_shortRoomCode!);
  String get localDisplayName => _localDisplayName;
  String get myPeerId => _myPeerId;
  CallNetworkStats? get networkStats => _networkStats;
  VideoQualityPreset get qualityPreset => _qualityPreset;
  bool get hasTurnConfigured =>
      _turnConfig.hasCustomTurn ||
      _sessionExtraIceServers.isNotEmpty ||
      TurnServerConfig.defaultTurnServers.isNotEmpty;
  bool get isMicEnabled => _isMicEnabled;
  bool get isCameraEnabled => _isCameraEnabled;
  bool get isSpeakerOn => _isSpeakerOn;
  bool get isFrontCamera => _isFrontCamera;
  bool get audioBlockedByBrowser => _audioBlockedByBrowser;
  bool get needsTurnWarning {
    if (_mode != CallMode.hostOnline && _mode != CallMode.joinOnline) {
      return false;
    }
    if (hasTurnConfigured || _peers.isEmpty) return false;
    final now = DateTime.now();
    return _peers.values.any(
      (p) =>
          p.iceFailed ||
          (!p.isConnected && now.difference(p.createdAt).inSeconds >= 5),
    );
  }
  int get previewParticipantCount => _previewParticipantCount;
  List<ChatMessage> get messages => List.unmodifiable(_messages);

  int get totalParticipants {
    if (_mode == CallMode.selfPreview) {
      return _previewParticipantCount;
    }
    return 1 + _peers.length;
  }

  String get peerSummaryTitle {
    if (_mode == CallMode.selfPreview) {
      return _previewParticipantCount <= 1
          ? '$_localDisplayName (Thử 1 máy)'
          : 'Xem thử bố cục $_previewParticipantCount người';
    }
    if (_peers.isEmpty) {
      return _shortRoomCode != null
          ? 'Phòng $_shortRoomCode (1 người)'
          : 'Đang chờ người tham gia...';
    }
    if (_peers.length == 1) {
      return _peers.values.first.displayName;
    }
    return 'Nhóm ${1 + _peers.length} người (${_shortRoomCode ?? "LAN"})';
  }

  /// Danh sách toàn bộ người tham gia để hiển thị dạng lưới (3–4–6 người) hoặc 1–1
  List<CallParticipantView> get participants {
    final localView = CallParticipantView(
      id: _myPeerId,
      name: '$_localDisplayName (Bạn)',
      renderer: localRenderer,
      isLocal: true,
      mirror: _isFrontCamera,
      isMicEnabled: _isMicEnabled,
      isCameraEnabled: _isCameraEnabled,
      hasVideoStream: _localStream != null && _isCameraEnabled,
      isConnected: true,
    );

    if (_mode == CallMode.selfPreview) {
      if (_previewParticipantCount <= 1) {
        return [localView];
      }
      const demoNames = ['Minh Anh', 'Tuấn Kiệt', 'Ngọc Linh'];
      return [
        localView,
        for (var i = 0; i < _previewParticipantCount - 1; i++)
          CallParticipantView(
            id: 'demo_$i',
            name: '${demoNames[i % demoNames.length]} (Mẫu)',
            renderer: localRenderer,
            isLocal: false,
            mirror: _isFrontCamera,
            isMicEnabled: i != 1,
            isCameraEnabled: _isCameraEnabled,
            hasVideoStream: _localStream != null && _isCameraEnabled,
            isConnected: true,
          ),
      ];
    }

    final remoteViews = _peers.values
        .map(
          (p) => CallParticipantView(
            id: p.peerId,
            name: p.displayName,
            renderer: p.renderer,
            isLocal: false,
            mirror: false,
            isMicEnabled: p.isMicEnabled,
            isCameraEnabled: p.isCameraEnabled,
            hasVideoStream: p.hasVideo,
            isConnected: p.isConnected,
          ),
        )
        .toList();

    return [localView, ...remoteViews];
  }

  /// Quy tắc phân vai Caller/Callee tất định (deterministic tie-breaker) tránh 2 máy gửi Offer cùng lúc
  static bool shouldInitiateOffer(String myId, String otherId) =>
      myId.compareTo(otherId) > 0;

  void setPreviewParticipantCount(int count) {
    if (_mode != CallMode.selfPreview) return;
    _previewParticipantCount = count.clamp(1, 4);
    _safeNotify();
  }

  // Chỉ giữ 2 STUN phản hồi nhanh nhất (bỏ STUN cổng 80 vì hay bị Wi-Fi trường học / proxy chặn gây timeout)
  static const List<Map<String, dynamic>> _defaultStunServers = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun.cloudflare.com:3478'},
  ];

  List<Map<String, dynamic>> _effectiveTurnEntries() {
    final custom = <Map<String, dynamic>>[
      ..._turnConfig.toIceServerEntries(),
      ..._sessionExtraIceServers,
    ];
    if (custom.isNotEmpty) {
      return TurnServerConfig.prioritizeIceServers(custom);
    }
    return TurnServerConfig.defaultTurnServers
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Map<String, dynamic> _buildRtcConfig() {
    final turnEntries = _effectiveTurnEntries();
    final iceServers = <Map<String, dynamic>>[
      ..._defaultStunServers,
      ...turnEntries,
    ];
    return {
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 6,
    };
  }

  Future<void> startCall({
    required CallMode mode,
    required String displayName,
    String? targetRoomInput,
    VideoQualityPreset quality = VideoQualityPreset.smooth480p,
    TurnServerConfig turnConfig = const TurnServerConfig(),
  }) async {
    _mode = mode;
    _qualityPreset = quality;
    _turnConfig = turnConfig;
    _sessionExtraIceServers = [];
    _localDisplayName = displayName.trim().isEmpty ? 'Bạn' : displayName.trim();

    try {
      await localRenderer.initialize();
      WebAudioHelper.registerLocalTextureId(localRenderer.textureId);
      await WebAudioHelper.unlockAndPlayRemoteAudio(
        speakerEnabled: _isSpeakerOn,
      );

      // 1. Xin quyền Camera & Micro trên Android/iOS (trên Web trình duyệt tự hỏi)
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)) {
        final statuses = await [
          Permission.camera,
          Permission.microphone,
        ].request();
        if (statuses[Permission.camera]?.isGranted != true ||
            statuses[Permission.microphone]?.isGranted != true) {
          _setState(
            CallConnectionState.failed,
            'Bạn cần cấp quyền Camera và Microphone để gọi Video Call.',
          );
          return;
        }
      }

      // 2 & 3. Với chế độ Online, kết nối WebSocket SONG SONG với mở Camera/Micro để rút ngắn 1.5–3 giây lúc vào phòng
      if (mode == CallMode.hostOnline || mode == CallMode.joinOnline) {
        final String roomCode;
        final bool isHost = mode == CallMode.hostOnline;
        if (isHost) {
          roomCode = SignalingCodeCodec.generateShortRoomCode(length: 6);
        } else {
          final code =
              SignalingCodeCodec.extractShortRoomCode(targetRoomInput ?? '');
          if (code == null) {
            _setState(
              CallConnectionState.failed,
              'Mã phòng phải gồm 5–6 ký tự chữ/số (ví dụ: K7M9P2).',
            );
            return;
          }
          roomCode = code;
        }
        await _startOnlineGroupRoomParallel(
          roomCode: roomCode,
          isHost: isHost,
        );
        return;
      }

      // Các chế độ LAN / thử 1 máy
      await _openLocalMedia();

      switch (mode) {
        case CallMode.hostOnline:
        case CallMode.joinOnline:
          break;

        case CallMode.hostLan:
          await _startHostLan();
          break;

        case CallMode.joinLan:
          await _joinLanRoom(targetRoomInput ?? '');
          break;

        case CallMode.selfPreview:
          _previewParticipantCount = 1;
          _networkStats = const CallNetworkStats(
            routeLabel: 'Cục bộ (Thử giao diện)',
            rttMs: 0,
          );
          _setState(
            CallConnectionState.connected,
            'Đang chạy Camera & Micro trực tiếp (${_qualityPreset.label})',
          );
          break;
      }
    } catch (e) {
      _setState(
        CallConnectionState.failed,
        'Không thể khởi tạo cuộc gọi: $e',
      );
    }
  }

  Future<void> _openLocalMedia() async {
    final mediaConstraints = <String, dynamic>{
      'audio': {
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
      },
      'video': {
        'facingMode': 'user',
        'width': {'ideal': _qualityPreset.width},
        'height': {'ideal': _qualityPreset.height},
        'frameRate': {'ideal': _qualityPreset.frameRate},
      },
    };

    try {
      _localStream = await navigator.mediaDevices.getUserMedia(mediaConstraints);
    } catch (_) {
      try {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': true,
        });
      } catch (_) {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        _isCameraEnabled = false;
      }
    }

    localRenderer.srcObject = _localStream;
    if (kIsWeb) {
      localRenderer.muted = true;
    }
    _bindLocalAudioTrackEvents();

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      } catch (_) {}
    }
    _safeNotify();
  }

  // ===================== CHẾ ĐỘ NHÓM ONLINE (2–6 NGƯỜI • MÃ 6 KÝ TỰ + QR) =====================

  Future<void> _startOnlineGroupRoomParallel({
    required String roomCode,
    required bool isHost,
  }) async {
    _shortRoomCode = roomCode;
    _localMediaReady = false;
    _pendingEarlySignals.clear();
    _onlineSignaling = OnlineSignalingService();
    _myPeerId = _onlineSignaling!.clientId;

    _setState(
      CallConnectionState.connecting,
      isHost
          ? 'Đang mở phòng nhóm $roomCode (tối đa $maxGroupParticipants người)...'
          : 'Đang vào phòng nhóm $roomCode...',
    );

    // Lắng nghe tín hiệu ngay từ đầu; nếu tin đến lúc Camera đang khởi tạo sẽ lưu đệm và xử lý ngay khi Camera xong
    _onlineMsgSub = _onlineSignaling!.incomingMessages.listen((msg) {
      if (_localMediaReady) {
        _handleOnlineSignal(msg);
      } else {
        _pendingEarlySignals.add(msg);
      }
    });

    // Chạy SONG SONG: mở Camera/Micro + kết nối WebSocket MQTT (TURN ExpressTURN đã tích hợp sẵn 0ms)
    await Future.wait<void>([
      _openLocalMedia(),
      _onlineSignaling!.connectRoom(roomCode),
    ]);
    if (_isDisposed) return;

    _localMediaReady = true;

    // Xử lý ngay mọi tín hiệu đã đến trong lúc Camera đang khởi tạo
    if (_pendingEarlySignals.isNotEmpty) {
      final buffered = List<Map<String, dynamic>>.from(_pendingEarlySignals);
      _pendingEarlySignals.clear();
      for (final msg in buffered) {
        await _handleOnlineSignal(msg);
      }
    }

    // Thông báo sự hiện diện vào phòng ngay lập tức
    await _publishAnnounce();

    if (_peers.isEmpty) {
      if (isHost) {
        _setState(
          CallConnectionState.waitingForPeer,
          'Phòng $roomCode đã sẵn sàng (tối đa $maxGroupParticipants người)! Chia sẻ mã hoặc QR cho mọi người.',
        );
      } else {
        _setState(
          CallConnectionState.waitingForPeer,
          'Đã vào phòng $roomCode, đang tìm các thành viên...',
        );
      }
    } else {
      _syncGroupConnectionState();
    }

    // Dò lại nhanh đa chặng (450ms, 1.2s, 2.5s) để tránh lệch thời điểm giữa 2 broker MQTT
    _cancelAnnounceRefreshTimers();
    for (final delayMs in const [450, 1200, 2500]) {
      _announceRefreshTimers.add(
        Timer(Duration(milliseconds: delayMs), () {
          if (!_isDisposed && _peers.isEmpty) {
            _publishAnnounce().catchError((_) {});
          }
        }),
      );
    }
  }

  void _cancelAnnounceRefreshTimers() {
    for (final t in _announceRefreshTimers) {
      t.cancel();
    }
    _announceRefreshTimers.clear();
  }

  Future<void> _publishAnnounce({String? targetPeerId}) async {
    final payload = <String, dynamic>{
      'type': 'announce',
      'from': _myPeerId,
      'name': _localDisplayName,
      'mic': _isMicEnabled,
      'cam': _isCameraEnabled,
      'to': ?targetPeerId,
    };
    final turnEntries = _effectiveTurnEntries();
    if (turnEntries.isNotEmpty) {
      payload['turnServers'] = turnEntries;
    }
    await _onlineSignaling?.publish(payload);
  }

  Future<RemotePeerSession> _getOrCreatePeerSession({
    required String peerId,
    required String peerName,
    required bool isCaller,
  }) async {
    final existing = _peers[peerId];
    if (existing != null && existing.peerConnection != null) {
      existing.displayName = peerName;
      return existing;
    }

    final RemotePeerSession session;
    if (existing == null) {
      session = RemotePeerSession(peerId: peerId, displayName: peerName);
      await session.renderer.initialize();
      _peers[peerId] = session;
    } else {
      existing.displayName = peerName;
      session = existing;
    }

    final pc = await createPeerConnection(_buildRtcConfig());
    session.peerConnection = pc;
    session.localDescriptionPublished = false;
    session.remoteDescriptionSet = false;
    session.iceFailed = false;
    session.pendingIceCandidates.clear();

    // Nạp lại các ICE candidate đến sớm trước khi kịp tạo session
    final earlyList = _earlyIceByPeer.remove(peerId);
    if (earlyList != null) {
      for (final map in earlyList) {
        await _addOrQueuePeerIce(session, map);
      }
    }

    final local = _localStream;
    if (local != null) {
      for (final track in local.getTracks()) {
        await pc.addTrack(track, local);
      }
    }

    pc.onTrack = (RTCTrackEvent event) async {
      if (_isDisposed || session.isDisposed) return;
      if (event.streams.isNotEmpty) {
        session.remoteStream = event.streams.first;
      } else {
        final stream =
            session.remoteStream ?? await createLocalMediaStream('remote_$peerId');
        session.remoteStream = stream;
        await stream.addTrack(event.track);
      }
      if (event.track.kind == 'audio') {
        event.track.enabled = true;
      }
      session.renderer.srcObject = session.remoteStream;
      if (kIsWeb) {
        session.renderer.muted = !_isSpeakerOn;
      }
      await ensureRemoteAudioPlaying();
      _syncGroupConnectionState();
    };

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
      final candidateMap = {
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      };
      if (_mode == CallMode.hostLan || _mode == CallMode.joinLan) {
        _sendLanSignal({'type': 'ice', ...candidateMap});
      } else if (_mode == CallMode.hostOnline || _mode == CallMode.joinOnline) {
        _queuePeerIceCandidate(session, candidateMap);
      }
    };

    pc.onIceConnectionState = (RTCIceConnectionState state) {
      if (_isDisposed || session.isDisposed) return;
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        session.isConnected = true;
        session.iceFailed = false;
        session.connectWatchdog?.cancel();
        session.connectWatchdog = null;
        ensureRemoteAudioPlaying();
        _syncGroupConnectionState();
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        session.isConnected = false;
        session.iceFailed = true;
        _syncGroupConnectionState();
        unawaited(_triggerPeerAutoRecovery(session));
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        _safeNotify();
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (_isDisposed || session.isDisposed) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        session.isConnected = true;
        session.iceFailed = false;
        session.connectWatchdog?.cancel();
        session.connectWatchdog = null;
        ensureRemoteAudioPlaying();
        _syncGroupConnectionState();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        session.isConnected = false;
        session.iceFailed = true;
        _syncGroupConnectionState();
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          unawaited(_triggerPeerAutoRecovery(session));
        }
      }
    };

    if (isCaller) {
      final dc = await pc.createDataChannel('chat', RTCDataChannelInit());
      _bindPeerDataChannel(session, dc);
    } else {
      pc.onDataChannel = (RTCDataChannel channel) {
        _bindPeerDataChannel(session, channel);
      };
    }

    _schedulePeerWatchdog(session);
    _safeNotify();
    return session;
  }

  void _schedulePeerWatchdog(RemotePeerSession session) {
    if (_mode != CallMode.hostOnline && _mode != CallMode.joinOnline) return;
    session.connectWatchdog?.cancel();
    session.connectWatchdog = Timer(const Duration(milliseconds: 3500), () {
      if (_isDisposed || session.isDisposed || session.isConnected) return;
      unawaited(_triggerPeerAutoRecovery(session));
    });
  }

  Future<void> _triggerPeerAutoRecovery(RemotePeerSession session) async {
    if (_isDisposed ||
        session.isDisposed ||
        session.isConnected ||
        session.autoRetryCount >= 2) {
      _syncGroupConnectionState();
      return;
    }
    if (_mode != CallMode.hostOnline && _mode != CallMode.joinOnline) return;
    session.autoRetryCount++;
    try {
      if (shouldInitiateOffer(_myPeerId, session.peerId)) {
        await _sendOfferToPeer(session, isIceRestart: true);
      } else {
        await _onlineSignaling?.publish({
          'type': 'need_offer',
          'from': _myPeerId,
          'to': session.peerId,
          'name': _localDisplayName,
        });
      }
      _schedulePeerWatchdog(session);
    } catch (e) {
      debugPrint('Auto recovery error for ${session.peerId}: $e');
    }
  }

  void _bindPeerDataChannel(RemotePeerSession session, RTCDataChannel channel) {
    session.dataChannel = channel;
    channel.onDataChannelState = (RTCDataChannelState state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        // Đồng bộ trạng thái mic/camera hiện tại ngay khi mở kênh
        channel.send(
          RTCDataChannelMessage(
            jsonEncode({
              'kind': 'media_state',
              'mic': _isMicEnabled,
              'cam': _isCameraEnabled,
            }),
          ),
        );
      }
    };
    channel.onMessage = (RTCDataChannelMessage msg) {
      if (_isDisposed || session.isDisposed) return;
      try {
        final map = jsonDecode(msg.text);
        if (map is Map<String, dynamic>) {
          if (map['kind'] == 'media_state') {
            session.isMicEnabled = map['mic'] == true;
            session.isCameraEnabled = map['cam'] == true;
            _safeNotify();
            return;
          }
          _messages.add(
            ChatMessage(
              senderName: map['sender']?.toString() ?? session.displayName,
              text: map['text']?.toString() ?? msg.text,
              isMe: false,
              timestamp: DateTime.now(),
            ),
          );
          _safeNotify();
        }
      } catch (_) {
        _messages.add(
          ChatMessage(
            senderName: session.displayName,
            text: msg.text,
            isMe: false,
            timestamp: DateTime.now(),
          ),
        );
        _safeNotify();
      }
    };
  }

  void _queuePeerIceCandidate(
    RemotePeerSession session,
    Map<String, dynamic> candidateMap,
  ) {
    session.outgoingIceQueue.add(candidateMap);
    // Chỉ gửi Trickle ICE sau khi đã phát Offer/Answer để tránh máy kia nhận ICE sớm hơn SDP
    if (!session.localDescriptionPublished) return;

    session.iceBatchTimer ??= Timer(const Duration(milliseconds: 30), () async {
      session.iceBatchTimer = null;
      await _flushOutgoingIceQueue(session);
    });
  }

  Future<void> _flushOutgoingIceQueue(RemotePeerSession session) async {
    if (_isDisposed ||
        session.isDisposed ||
        !session.localDescriptionPublished ||
        session.outgoingIceQueue.isEmpty) {
      return;
    }
    final batch = List<Map<String, dynamic>>.from(session.outgoingIceQueue);
    session.outgoingIceQueue.clear();
    try {
      await _onlineSignaling?.publish({
        'type': 'ice_batch',
        'from': _myPeerId,
        'to': session.peerId,
        'candidates': batch,
      });
    } catch (e) {
      debugPrint('Peer ICE batch publish error: $e');
    }
  }

  Future<void> _sendOfferToPeer(
    RemotePeerSession session, {
    required bool isIceRestart,
  }) async {
    final pc = session.peerConnection;
    if (pc == null) return;

    session.localDescriptionPublished = false;
    session.lastOfferSentAt = DateTime.now();

    final offer = await pc.createOffer(
      isIceRestart ? {'iceRestart': true} : <String, dynamic>{},
    );
    await pc.setLocalDescription(offer);

    // Gửi Offer ngay lập tức (0ms chờ) kết hợp Trickle ICE đẩy candidate mỗi 30ms
    final fullDesc = await pc.getLocalDescription() ?? offer;
    final payload = <String, dynamic>{
      'type': isIceRestart ? 'reoffer' : 'offer',
      'from': _myPeerId,
      'to': session.peerId,
      'sdp': fullDesc.sdp ?? '',
      'name': _localDisplayName,
      'mic': _isMicEnabled,
      'cam': _isCameraEnabled,
    };
    final turnEntries = _effectiveTurnEntries();
    if (turnEntries.isNotEmpty) {
      payload['turnServers'] = turnEntries;
    }

    await _onlineSignaling?.publish(payload);
    session.localDescriptionPublished = true;
    await _flushOutgoingIceQueue(session);
  }

  Future<void> _handleOnlineSignal(Map<String, dynamic> msg) async {
    if (_isDisposed) return;

    final type = msg['type']?.toString();
    final fromId = msg['from']?.toString();
    final toId = msg['to']?.toString();

    if (fromId == null || fromId == _myPeerId) return;
    if (toId != null && toId != _myPeerId) return;

    // Nạp thêm TURN nếu thành viên khác chia sẻ trong phòng
    final sharedTurns = msg['turnServers'];
    if (sharedTurns is List && _sessionExtraIceServers.isEmpty) {
      _sessionExtraIceServers = sharedTurns
          .whereType<Map<String, dynamic>>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    }

    switch (type) {
      case 'announce':
        final peerName = msg['name']?.toString() ?? 'Thành viên';
        if (!_peers.containsKey(fromId) &&
            (1 + _peers.length) >= maxGroupParticipants) {
          return;
        }

        final existing = _peers[fromId];
        if (existing != null && existing.peerConnection != null) {
          existing.displayName = peerName;
          if (!existing.isConnected) {
            if (shouldInitiateOffer(_myPeerId, fromId)) {
              final sinceLastOffer = existing.lastOfferSentAt == null
                  ? const Duration(seconds: 99)
                  : DateTime.now().difference(existing.lastOfferSentAt!);
              if (sinceLastOffer.inMilliseconds >= 1200) {
                await _sendOfferToPeer(existing, isIceRestart: true);
              }
            } else if (toId == null) {
              await _publishAnnounce(targetPeerId: fromId);
            }
          }
          _safeNotify();
          return;
        }

        if (shouldInitiateOffer(_myPeerId, fromId)) {
          // Tôi có ID lớn hơn -> Tôi chủ động tạo Offer gửi tới người mới
          final session = await _getOrCreatePeerSession(
            peerId: fromId,
            peerName: peerName,
            isCaller: true,
          );
          session.isMicEnabled = msg['mic'] != false;
          session.isCameraEnabled = msg['cam'] != false;
          await _sendOfferToPeer(session, isIceRestart: false);
        } else {
          // Tôi có ID nhỏ hơn -> Phản hồi lại announce để bên kia gửi Offer ngay
          if (toId == null) {
            await _publishAnnounce(targetPeerId: fromId);
          }
        }
        break;

      case 'need_offer':
        final existing = _peers[fromId];
        if (existing != null &&
            existing.peerConnection != null &&
            shouldInitiateOffer(_myPeerId, fromId)) {
          await _sendOfferToPeer(existing, isIceRestart: true);
        } else if (shouldInitiateOffer(_myPeerId, fromId)) {
          final session = await _getOrCreatePeerSession(
            peerId: fromId,
            peerName: msg['name']?.toString() ?? 'Thành viên',
            isCaller: true,
          );
          await _sendOfferToPeer(session, isIceRestart: false);
        }
        break;

      case 'offer':
      case 'reoffer':
        final peerName = msg['name']?.toString() ?? 'Thành viên';
        if (!_peers.containsKey(fromId) &&
            (1 + _peers.length) >= maxGroupParticipants) {
          return;
        }

        final session = await _getOrCreatePeerSession(
          peerId: fromId,
          peerName: peerName,
          isCaller: false,
        );
        session.isMicEnabled = msg['mic'] != false;
        session.isCameraEnabled = msg['cam'] != false;

        final pc = session.peerConnection!;

        await pc.setRemoteDescription(
          RTCSessionDescription(msg['sdp'] as String, 'offer'),
        );
        session.remoteDescriptionSet = true;
        await _flushPeerPendingIce(session);

        session.localDescriptionPublished = false;
        final answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);

        // Gửi Answer ngay lập tức (0ms chờ) kết hợp Trickle ICE
        final fullDesc = await pc.getLocalDescription() ?? answer;
        final answerPayload = <String, dynamic>{
          'type': 'answer',
          'from': _myPeerId,
          'to': fromId,
          'sdp': fullDesc.sdp ?? '',
          'name': _localDisplayName,
          'mic': _isMicEnabled,
          'cam': _isCameraEnabled,
        };
        final turnEntries = _effectiveTurnEntries();
        if (turnEntries.isNotEmpty) {
          answerPayload['turnServers'] = turnEntries;
        }
        await _onlineSignaling?.publish(answerPayload);
        session.localDescriptionPublished = true;
        await _flushOutgoingIceQueue(session);
        _syncGroupConnectionState();
        break;

      case 'answer':
        final session = _peers[fromId];
        final pc = session?.peerConnection;
        if (session == null || pc == null) return;

        session.displayName = msg['name']?.toString() ?? session.displayName;
        session.isMicEnabled = msg['mic'] != false;
        session.isCameraEnabled = msg['cam'] != false;
        await pc.setRemoteDescription(
          RTCSessionDescription(msg['sdp'] as String, 'answer'),
        );
        session.remoteDescriptionSet = true;
        await _flushPeerPendingIce(session);
        _safeNotify();
        break;

      case 'ice_batch':
        final list = msg['candidates'];
        if (list is List) {
          final session = _peers[fromId];
          for (final item in list) {
            if (item is Map<String, dynamic>) {
              if (session != null) {
                await _addOrQueuePeerIce(session, item);
              } else {
                _earlyIceByPeer.putIfAbsent(fromId, () => []).add(item);
              }
            }
          }
        }
        break;

      case 'ice':
        final session = _peers[fromId];
        if (session != null) {
          await _addOrQueuePeerIce(session, msg);
        } else {
          _earlyIceByPeer.putIfAbsent(fromId, () => []).add(msg);
        }
        break;

      case 'chat':
        _messages.add(
          ChatMessage(
            senderName: msg['sender']?.toString() ??
                (_peers[fromId]?.displayName ?? 'Thành viên'),
            text: msg['text']?.toString() ?? '',
            isMe: false,
            timestamp: DateTime.now(),
          ),
        );
        _safeNotify();
        break;

      case 'leave':
      case 'hangup':
        final removed = _peers.remove(fromId);
        if (removed != null) {
          await removed.dispose();
          _syncGroupConnectionState();
        }
        break;
    }
  }

  Future<void> _addOrQueuePeerIce(
    RemotePeerSession session,
    Map<String, dynamic> map,
  ) async {
    final candStr = map['candidate']?.toString();
    if (candStr == null || candStr.isEmpty) return;
    final rawLineIdx = map['sdpMLineIndex'];
    final lineIdx = rawLineIdx is num ? rawLineIdx.toInt() : null;
    final candidate = RTCIceCandidate(
      candStr,
      map['sdpMid']?.toString(),
      lineIdx,
    );
    if (session.remoteDescriptionSet && session.peerConnection != null) {
      try {
        await session.peerConnection!.addCandidate(candidate);
      } catch (e) {
        debugPrint('addCandidate ignored: $e');
      }
    } else {
      session.pendingIceCandidates.add(candidate);
    }
  }

  Future<void> _flushPeerPendingIce(RemotePeerSession session) async {
    final pc = session.peerConnection;
    if (pc == null) return;
    for (final c in session.pendingIceCandidates) {
      try {
        await pc.addCandidate(c);
      } catch (_) {}
    }
    session.pendingIceCandidates.clear();
  }

  void _syncGroupConnectionState() {
    if (_isDisposed) return;
    if (_peers.isNotEmpty) {
      _startStatsMonitor();
    }
    final connectedCount = _peers.values.where((p) => p.isConnected).length;
    if (connectedCount > 0) {
      _setState(
        CallConnectionState.connected,
        'Đang gọi nhóm ${1 + _peers.length} người (${_qualityPreset.label})',
      );
    } else if (_peers.isNotEmpty) {
      _setState(
        CallConnectionState.connecting,
        needsTurnWarning
            ? 'Mạng đang chặn P2P (cần bật TURN cho 4G/Wi-Fi chặt)'
            : 'Đang kết nối video với ${_peers.length} thành viên...',
      );
    } else {
      _setState(
        CallConnectionState.waitingForPeer,
        _shortRoomCode != null
            ? 'Phòng $_shortRoomCode đang mở — chờ thành viên tham gia...'
            : 'Đang chờ người tham gia...',
      );
    }
  }

  /// Khôi phục đường truyền với mọi thành viên khi mạng chập chờn (ICE Restart & WebSocket Reconnect)
  Future<void> reconnectCall() async {
    if (_mode != CallMode.hostOnline && _mode != CallMode.joinOnline) return;
    _setState(
      CallConnectionState.connecting,
      'Đang kết nối lại kênh tín hiệu & đường truyền...',
    );
    try {
      final roomCode = _shortRoomCode;
      if (_onlineSignaling == null && roomCode != null) {
        _onlineSignaling = OnlineSignalingService();
        _myPeerId = _onlineSignaling!.clientId;
      }
      if (_onlineSignaling != null) {
        _onlineMsgSub ??=
            _onlineSignaling!.incomingMessages.listen(_handleOnlineSignal);
        if (!_onlineSignaling!.hasReadyBroker) {
          if (roomCode != null) {
            await _onlineSignaling!.connectRoom(roomCode);
          } else {
            await _onlineSignaling!.ensureConnected();
          }
        }
      }

      if (_peers.isEmpty) {
        await _publishAnnounce();
        _syncGroupConnectionState();
      } else {
        for (final session in _peers.values) {
          await _sendOfferToPeer(session, isIceRestart: true);
        }
      }
    } catch (e) {
      _setState(CallConnectionState.failed, 'Không thể kết nối lại: $e');
    }
  }

  // ===================== ĐO PING & TUYẾN KẾT NỐI TRỰC TIẾP =====================

  void _startStatsMonitor() {
    if (_statsTimer != null || _mode == CallMode.selfPreview) return;
    _pollConnectionStats();
    _statsTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _pollConnectionStats(),
    );
  }

  Future<void> _pollConnectionStats() async {
    if (_isDisposed || _peers.isEmpty) return;
    final activePeer = _peers.values.firstWhere(
      (p) => p.isConnected && p.peerConnection != null,
      orElse: () => _peers.values.first,
    );
    final pc = activePeer.peerConnection;
    if (pc == null) return;

    try {
      final reports = await pc.getStats();
      final candidateTypes = <String, String>{};
      int? rttMs;
      bool isRelay = false;
      bool hasSucceededPair = false;

      for (final report in reports) {
        if (report.type == 'local-candidate' ||
            report.type == 'remote-candidate') {
          final cType = report.values['candidateType']?.toString();
          if (cType != null) candidateTypes[report.id] = cType;
        }
      }

      for (final report in reports) {
        if (report.type == 'candidate-pair') {
          final state = report.values['state']?.toString();
          final nominated = report.values['nominated'] == true;
          if (state == 'succeeded' && (nominated || !hasSucceededPair)) {
            hasSucceededPair = true;
            final rawRtt = report.values['currentRoundTripTime'];
            if (rawRtt is num) {
              rttMs = (rawRtt * 1000).round();
            } else if (rawRtt is String) {
              final parsed = double.tryParse(rawRtt);
              if (parsed != null) rttMs = (parsed * 1000).round();
            }
            final localId = report.values['localCandidateId']?.toString();
            final remoteId = report.values['remoteCandidateId']?.toString();
            final lType = localId != null ? candidateTypes[localId] : null;
            final rType = remoteId != null ? candidateTypes[remoteId] : null;
            isRelay = (lType == 'relay' || rType == 'relay');
          }
        }
      }

      if (_isDisposed) return;
      if (hasSucceededPair && !activePeer.isConnected) {
        activePeer.isConnected = true;
        activePeer.iceFailed = false;
        _syncGroupConnectionState();
      }
      _audioBlockedByBrowser = kIsWeb &&
          _isSpeakerOn &&
          _peers.isNotEmpty &&
          WebAudioHelper.hasBlockedRemoteAudio();
      _networkStats = hasSucceededPair
          ? CallNetworkStats(
              routeLabel: isRelay ? 'TURN Chuyển tiếp' : 'P2P Trực tiếp',
              rttMs: rttMs,
              isRelay: isRelay,
            )
          : null;
      _safeNotify();
    } catch (e) {
      debugPrint('Stats poll error: $e');
    }
  }

  // ===================== CHẾ ĐỘ LAN OFFLINE (2 MÁY ANDROID CÙNG WI-FI) =====================

  static const String _lanPeerKey = 'lan_peer';

  Future<void> _startHostLan() async {
    _lanServer = LanSignalingServer();
    _roomAddress = await _lanServer!.start();
    _setState(
      CallConnectionState.waitingForPeer,
      'Đang chờ máy khác nhập IP phòng: $_roomAddress',
    );

    _serverGuestSub = _lanServer!.guestConnectionStream.listen((connected) async {
      if (!connected && !_isDisposed) {
        final removed = _peers.remove(_lanPeerKey);
        await removed?.dispose();
        _setState(
          CallConnectionState.waitingForPeer,
          'Đối phương đã rời phòng. Đang chờ kết nối mới ($_roomAddress)...',
        );
      }
    });

    _serverMsgSub = _lanServer!.incomingMessages.listen(_handleLanSignal);
  }

  Future<void> _joinLanRoom(String rawAddress) async {
    final uri = SignalingCodeCodec.normalizeWsUri(rawAddress);
    if (uri == null) {
      _setState(
        CallConnectionState.failed,
        'Địa chỉ phòng không hợp lệ. Ví dụ đúng: 192.168.1.10:8765',
      );
      return;
    }

    _roomAddress = '${uri.host}:${uri.port}';
    _setState(
      CallConnectionState.connecting,
      'Đang kết nối tới phòng $_roomAddress...',
    );

    try {
      final socket = await connectLanGuestSocket(uri);
      _guestClientSocket = socket;

      _guestMsgSub = socket.messages.listen(_handleLanSignal);
      _guestCloseSub = socket.onClosed.listen((_) {
        if (!_isDisposed && _connectionState != CallConnectionState.ended) {
          _setState(
            CallConnectionState.ended,
            'Chủ phòng đã kết thúc cuộc gọi.',
          );
        }
      });

      _sendLanSignal({
        'type': 'join',
        'name': _localDisplayName,
      });
    } catch (e) {
      _setState(
        CallConnectionState.failed,
        'Không kết nối được tới $_roomAddress: $e',
      );
    }
  }

  void _sendLanSignal(Map<String, dynamic> data) {
    if (_mode == CallMode.hostLan) {
      _lanServer?.sendToGuest(data);
    } else if (_mode == CallMode.joinLan) {
      _guestClientSocket?.send(data);
    }
  }

  Future<void> _handleLanSignal(Map<String, dynamic> msg) async {
    final type = msg['type']?.toString();
    switch (type) {
      case 'join':
        final guestName = msg['name']?.toString() ?? 'Khách';
        final session = await _getOrCreatePeerSession(
          peerId: _lanPeerKey,
          peerName: guestName,
          isCaller: true,
        );
        final offer = await session.peerConnection!.createOffer();
        await session.peerConnection!.setLocalDescription(offer);
        _sendLanSignal({
          'type': 'offer',
          'sdp': offer.sdp,
          'name': _localDisplayName,
        });
        break;

      case 'offer':
        final hostName = msg['name']?.toString() ?? 'Chủ phòng';
        final session = await _getOrCreatePeerSession(
          peerId: _lanPeerKey,
          peerName: hostName,
          isCaller: false,
        );
        await session.peerConnection!.setRemoteDescription(
          RTCSessionDescription(msg['sdp'] as String, 'offer'),
        );
        session.remoteDescriptionSet = true;
        await _flushPeerPendingIce(session);

        final answer = await session.peerConnection!.createAnswer();
        await session.peerConnection!.setLocalDescription(answer);
        _sendLanSignal({
          'type': 'answer',
          'sdp': answer.sdp,
          'name': _localDisplayName,
        });
        break;

      case 'answer':
        final session = _peers[_lanPeerKey];
        if (session?.peerConnection != null) {
          await session!.peerConnection!.setRemoteDescription(
            RTCSessionDescription(msg['sdp'] as String, 'answer'),
          );
          session.remoteDescriptionSet = true;
          await _flushPeerPendingIce(session);
        }
        break;

      case 'ice':
        final session = _peers[_lanPeerKey];
        if (session != null) {
          await _addOrQueuePeerIce(session, msg);
        }
        break;

      case 'chat':
        _messages.add(
          ChatMessage(
            senderName: msg['sender']?.toString() ?? 'Đối phương',
            text: msg['text']?.toString() ?? '',
            isMe: false,
            timestamp: DateTime.now(),
          ),
        );
        _safeNotify();
        break;

      case 'hangup':
        _setState(CallConnectionState.ended, 'Đối phương đã kết thúc cuộc gọi.');
        break;
    }
  }

  // ===================== ĐIỀU KHIỂN TRONG CUỘC GỌI =====================

  void _broadcastMediaState() {
    final payload = jsonEncode({
      'kind': 'media_state',
      'mic': _isMicEnabled,
      'cam': _isCameraEnabled,
    });
    for (final peer in _peers.values) {
      if (peer.dataChannel != null &&
          peer.dataChannel!.state == RTCDataChannelState.RTCDataChannelOpen) {
        peer.dataChannel!.send(RTCDataChannelMessage(payload));
      }
    }
  }

  void _bindLocalAudioTrackEvents() {
    _micTrackEnded = false;
    final audioTracks = _localStream?.getAudioTracks() ?? [];
    for (final track in audioTracks) {
      track.onEnded = () {
        _micTrackEnded = true;
        if (!_isDisposed && _isMicEnabled) {
          _recoverMicrophoneTrack();
        }
      };
    }
  }

  /// Tự lấy lại quyền Micro nếu ứng dụng khác (như Zalo) vừa chiếm/ngắt track micro
  Future<void> _recoverMicrophoneTrack() async {
    if (_isDisposed) return;
    try {
      final freshStream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': false,
      });
      final newAudioTracks = freshStream.getAudioTracks();
      if (newAudioTracks.isEmpty) return;

      final newTrack = newAudioTracks.first;
      newTrack.enabled = _isMicEnabled;

      if (_localStream != null) {
        for (final oldTrack in List<MediaStreamTrack>.from(
          _localStream!.getAudioTracks(),
        )) {
          await _localStream!.removeTrack(oldTrack);
          await oldTrack.stop();
        }
        await _localStream!.addTrack(newTrack);
      } else {
        _localStream = freshStream;
      }

      for (final peer in _peers.values) {
        final pc = peer.peerConnection;
        if (pc == null) continue;
        final senders = await pc.getSenders();
        for (final sender in senders) {
          if (sender.track?.kind == 'audio') {
            await sender.replaceTrack(newTrack);
          }
        }
      }
      _bindLocalAudioTrackEvents();
      _safeNotify();
    } catch (e) {
      debugPrint('Recover microphone error: $e');
    }
  }

  /// Mở khóa & kích hoạt phát âm thanh loa cho mọi thành viên trên Safari iPhone / trình duyệt di động
  Future<bool> ensureRemoteAudioPlaying() async {
    if (_isDisposed) return true;
    WebAudioHelper.registerLocalTextureId(localRenderer.textureId);
    if (kIsWeb) {
      for (final peer in _peers.values) {
        if (!peer.isDisposed) {
          peer.renderer.muted = !_isSpeakerOn;
        }
      }
    }
    if (!kIsWeb) {
      if (_audioBlockedByBrowser) {
        _audioBlockedByBrowser = false;
        _safeNotify();
      }
      return true;
    }

    final playing = await WebAudioHelper.unlockAndPlayRemoteAudio(
      speakerEnabled: _isSpeakerOn,
    );
    final blocked = _isSpeakerOn && _peers.isNotEmpty && !playing;
    if (blocked != _audioBlockedByBrowser) {
      _audioBlockedByBrowser = blocked;
      _safeNotify();
    }
    return playing;
  }

  Future<void> toggleMic() async {
    _isMicEnabled = !_isMicEnabled;
    final audioTracks = _localStream?.getAudioTracks() ?? [];
    if (_isMicEnabled && (_micTrackEnded || audioTracks.isEmpty)) {
      await _recoverMicrophoneTrack();
    } else {
      for (final track in audioTracks) {
        track.enabled = _isMicEnabled;
      }
    }
    _broadcastMediaState();
    _safeNotify();
  }

  void toggleCamera() {
    _isCameraEnabled = !_isCameraEnabled;
    final videoTracks = _localStream?.getVideoTracks() ?? [];
    for (final track in videoTracks) {
      track.enabled = _isCameraEnabled;
    }
    _broadcastMediaState();
    _safeNotify();
  }

  Future<void> switchCamera() async {
    final videoTracks = _localStream?.getVideoTracks() ?? [];
    if (videoTracks.isEmpty) return;
    try {
      await Helper.switchCamera(videoTracks.first);
      _isFrontCamera = !_isFrontCamera;
      _safeNotify();
    } catch (e) {
      debugPrint('Switch camera error: $e');
    }
  }

  Future<void> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;
    if (kIsWeb) {
      for (final peer in _peers.values) {
        if (!peer.isDisposed) {
          peer.renderer.muted = !_isSpeakerOn;
        }
      }
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      } catch (e) {
        debugPrint('Toggle speaker error: $e');
      }
    } else if (kIsWeb) {
      await ensureRemoteAudioPlaying();
    }
    _safeNotify();
  }

  void sendChatMessage(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    _messages.add(
      ChatMessage(
        senderName: _localDisplayName,
        text: trimmed,
        isMe: true,
        timestamp: DateTime.now(),
      ),
    );

    final payload = jsonEncode({
      'sender': _localDisplayName,
      'text': trimmed,
    });

    var sentViaDataChannel = false;
    for (final peer in _peers.values) {
      if (peer.dataChannel != null &&
          peer.dataChannel!.state == RTCDataChannelState.RTCDataChannelOpen) {
        peer.dataChannel!.send(RTCDataChannelMessage(payload));
        sentViaDataChannel = true;
      }
    }

    if (!sentViaDataChannel) {
      if (_mode == CallMode.hostLan || _mode == CallMode.joinLan) {
        _sendLanSignal({
          'type': 'chat',
          'sender': _localDisplayName,
          'text': trimmed,
        });
      } else if (_mode == CallMode.hostOnline || _mode == CallMode.joinOnline) {
        _onlineSignaling?.publish({
          'type': 'chat',
          'from': _myPeerId,
          'sender': _localDisplayName,
          'text': trimmed,
        }).catchError((_) {});
      } else if (_mode == CallMode.selfPreview) {
        Future.delayed(const Duration(milliseconds: 500), () {
          if (_isDisposed) return;
          _messages.add(
            ChatMessage(
              senderName: 'Hệ thống (Demo)',
              text: 'Đã nhận tin nhắn: "$trimmed"',
              isMe: false,
              timestamp: DateTime.now(),
            ),
          );
          _safeNotify();
        });
      }
    }
    _safeNotify();
  }

  Future<void> endCall() async {
    if (_mode == CallMode.hostLan || _mode == CallMode.joinLan) {
      _sendLanSignal({'type': 'hangup'});
    } else if (_mode == CallMode.hostOnline || _mode == CallMode.joinOnline) {
      try {
        await _onlineSignaling?.publish({
          'type': 'leave',
          'from': _myPeerId,
          'name': _localDisplayName,
        });
      } catch (_) {}
    }
    await _cleanupResources();
    _setState(CallConnectionState.ended, 'Đã kết thúc cuộc gọi.');
  }

  Future<void> _cleanupResources() async {
    _statsTimer?.cancel();
    _statsTimer = null;
    _cancelAnnounceRefreshTimers();
    _pendingEarlySignals.clear();
    _localMediaReady = false;

    await _onlineMsgSub?.cancel();
    _onlineMsgSub = null;
    await _onlineSignaling?.dispose();
    _onlineSignaling = null;

    await _serverMsgSub?.cancel();
    _serverMsgSub = null;
    await _serverGuestSub?.cancel();
    _serverGuestSub = null;
    await _guestMsgSub?.cancel();
    _guestMsgSub = null;
    await _guestCloseSub?.cancel();
    _guestCloseSub = null;

    await _guestClientSocket?.close();
    _guestClientSocket = null;
    await _lanServer?.dispose();
    _lanServer = null;

    final sessions = List<RemotePeerSession>.from(_peers.values);
    _peers.clear();
    _earlyIceByPeer.clear();
    for (final s in sessions) {
      await s.dispose();
    }

    final local = _localStream;
    _localStream = null;
    if (local != null) {
      for (final t in local.getTracks()) {
        await t.stop();
      }
      await local.dispose();
    }
    localRenderer.srcObject = null;
  }

  void _setState(CallConnectionState state, String message) {
    _connectionState = state;
    _statusMessage = message;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cleanupResources().whenComplete(() {
      localRenderer.dispose();
    });
    super.dispose();
  }
}
