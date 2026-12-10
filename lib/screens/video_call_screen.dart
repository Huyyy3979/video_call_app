import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:video_call_app/models/call_models.dart';
import 'package:video_call_app/services/webrtc_call_service.dart';

/// Màn hình gọi Video Call nhóm WebRTC Mesh (hỗ trợ 2, 3, 4 đến tối đa 6 người):
/// - 2 người: Video đối phương toàn màn hình + khung PiP bản thân kéo thả
/// - 3 người: Điện thoại dọc -> 3 khung chồng dọc bo góc; Máy tính ngang -> 2 trên + 1 dưới căn giữa (hoặc 3 cột siêu rộng)
/// - 4 người: Điện thoại dọc -> Lưới 2x2 tràn viền; Máy tính ngang -> Lưới 2x2 bo góc cân đối
/// - 5–6 người: Điện thoại dọc -> 2x3; Máy tính ngang -> 3x2
class VideoCallScreen extends StatefulWidget {
  final CallMode mode;
  final String displayName;
  final String? targetRoomInput;
  final VideoQualityPreset quality;
  final TurnServerConfig turnConfig;

  const VideoCallScreen({
    super.key,
    required this.mode,
    required this.displayName,
    this.targetRoomInput,
    this.quality = VideoQualityPreset.smooth480p,
    this.turnConfig = const TurnServerConfig(),
  });

  @override
  State<VideoCallScreen> createState() => _VideoCallScreenState();
}

class _VideoCallScreenState extends State<VideoCallScreen> {
  final WebRtcCallService _callService = WebRtcCallService();
  final DateTime _startedAt = DateTime.now();

  Timer? _durationTimer;
  int _elapsedSeconds = 0;
  int _seenMessageCount = 0;
  bool _chatOpen = false;
  bool _endedDialogShown = false;

  double _pipRight = 14;
  double _pipTop = 122;

  @override
  void initState() {
    super.initState();
    _callService.addListener(_onServiceChanged);
    _callService.startCall(
      mode: widget.mode,
      displayName: widget.displayName,
      targetRoomInput: widget.targetRoomInput,
      quality: widget.quality,
      turnConfig: widget.turnConfig,
    );
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    _callService.removeListener(_onServiceChanged);
    _callService.dispose();
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;

    if (_callService.connectionState == CallConnectionState.connected &&
        _durationTimer == null) {
      _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsedSeconds++);
      });
    }

    if (_chatOpen) {
      _seenMessageCount = _callService.messages.length;
    }

    if (_callService.connectionState == CallConnectionState.ended &&
        !_endedDialogShown) {
      _endedDialogShown = true;
      _popWithHistory();
      return;
    }

    setState(() {});
  }

  void _popWithHistory() {
    if (!mounted) return;
    final modeLabel = switch (widget.mode) {
      CallMode.hostOnline => 'Gọi nhóm (Chủ phòng)',
      CallMode.joinOnline => 'Gọi nhóm (Tham gia)',
      CallMode.hostLan => 'Tạo phòng LAN',
      CallMode.joinLan => 'Tham gia phòng LAN',
      CallMode.selfPreview => 'Thử giao diện 1 máy',
    };
    final title = _callService.shortRoomCode != null
        ? 'Phòng ${_callService.shortRoomCode} (${_callService.totalParticipants} người)'
        : (_callService.roomAddress ?? _callService.peerSummaryTitle);

    Navigator.of(context).pop(
      CallHistoryItem(
        title: title,
        modeLabel: modeLabel,
        startedAt: _startedAt,
        durationSeconds: _elapsedSeconds,
      ),
    );
  }

  Future<void> _hangUp() async {
    _endedDialogShown = true;
    await _callService.endCall();
    _popWithHistory();
  }

  String _formatElapsed(int totalSeconds) {
    final m = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _copyText(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Đã sao chép $label!')),
    );
  }

  void _showQrInviteDialog() {
    final shortCode = _callService.shortRoomCode;
    final inviteUrl = _callService.inviteUrl;
    final lanAddr = _callService.roomAddress;

    final qrData = inviteUrl ?? lanAddr;
    if (qrData == null || qrData.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang tạo phòng, vui lòng đợi vài giây...')),
      );
      return;
    }

    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: const Color(0xFF161B2E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Icon(Icons.qr_code_2, color: Colors.cyanAccent),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Mã QR mời vào phòng nhóm',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Tối đa 6 người (mượt nhất 3–4 người). Quét mã QR hoặc gửi link để vào chung phòng!',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: QrImageView(
                  data: qrData,
                  version: QrVersions.auto,
                  size: 210,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 16),
              if (shortCode != null) ...[
                const Text(
                  'Hoặc nhập mã phòng 6 ký tự:',
                  style: TextStyle(color: Colors.white70, fontSize: 12.5),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.cyanAccent.withValues(alpha: 0.6),
                    ),
                  ),
                  child: SelectableText(
                    shortCode,
                    style: const TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 26,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 4,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            _copyText(shortCode, 'mã phòng $shortCode'),
                        icon: const Icon(Icons.copy, size: 17),
                        label: const Text('Copy mã'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.cyanAccent,
                          side: const BorderSide(color: Colors.cyanAccent),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () =>
                            _copyText(qrData, 'link mời phòng $shortCode'),
                        icon: const Icon(Icons.link, size: 17),
                        label: const Text('Copy link'),
                      ),
                    ),
                  ],
                ),
              ] else if (lanAddr != null) ...[
                SelectableText(
                  lanAddr,
                  style: const TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => _copyText(lanAddr, 'IP phòng $lanAddr'),
                  icon: const Icon(Icons.copy, size: 17),
                  label: const Text('Sao chép IP phòng'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _openChatSheet() {
    setState(() {
      _chatOpen = true;
      _seenMessageCount = _callService.messages.length;
    });

    final msgController = TextEditingController();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF161B2E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.52,
            child: AnimatedBuilder(
              animation: _callService,
              builder: (context, _) {
                final msgs = _callService.messages;
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.chat_bubble,
                            color: Colors.cyanAccent,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Trò chuyện nhóm trong cuộc gọi',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.pop(sheetContext),
                            icon: const Icon(Icons.close, color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                    const Divider(color: Colors.white12, height: 1),
                    Expanded(
                      child: msgs.isEmpty
                          ? const Center(
                              child: Text(
                                'Chưa có tin nhắn nào.',
                                style: TextStyle(color: Colors.white54),
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: msgs.length,
                              itemBuilder: (context, idx) {
                                final m = msgs[idx];
                                return Align(
                                  alignment: m.isMe
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Container(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: m.isMe
                                          ? Colors.blueAccent
                                          : Colors.white12,
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: m.isMe
                                          ? CrossAxisAlignment.end
                                          : CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          m.senderName,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          m.text,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 14.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: msgController,
                              style: const TextStyle(color: Colors.white),
                              decoration: InputDecoration(
                                hintText: 'Nhập tin nhắn cho cả nhóm...',
                                hintStyle:
                                    const TextStyle(color: Colors.white54),
                                filled: true,
                                fillColor: Colors.white10,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(24),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                              onSubmitted: (val) {
                                if (val.trim().isNotEmpty) {
                                  _callService.sendChatMessage(val);
                                  msgController.clear();
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            onPressed: () {
                              if (msgController.text.trim().isNotEmpty) {
                                _callService.sendChatMessage(msgController.text);
                                msgController.clear();
                              }
                            },
                            icon: const Icon(Icons.send),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    ).whenComplete(() {
      if (mounted) {
        setState(() {
          _chatOpen = false;
          _seenMessageCount = _callService.messages.length;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = _callService.connectionState;
    final participants = _callService.participants;
    final count = participants.length;
    final isGroupGrid = count >= 3;
    final isOneToOne = count == 2;
    final isSelfSingle = widget.mode == CallMode.selfPreview && count == 1;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _hangUp();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        body: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) {
            if (kIsWeb && _callService.isSpeakerOn) {
              _callService.ensureRemoteAudioPlaying();
            }
          },
          child: LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape = constraints.maxWidth >= constraints.maxHeight;
            final aspectRatio = constraints.maxWidth /
                (constraints.maxHeight > 0 ? constraints.maxHeight : 1);

            // Với 3 người trên điện thoại dọc (hoặc màn hình máy tính ngang 3–6 người),
            // dùng khung SafeArea + thanh trên/dưới tách rõ như ảnh mẫu 1 & Google Meet;
            // Riêng 4 người trên điện thoại dọc: tràn viền 2x2 full-bleed như ảnh mẫu 2!
            final isPortraitFourFullBleed = !isLandscape && count == 4;

            if (isGroupGrid && !isPortraitFourFullBleed) {
              return SafeArea(
                child: Column(
                  children: [
                    _buildTopBar(state, compactOverlay: false),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: isLandscape ? 16 : 10,
                          vertical: 4,
                        ),
                        child: _buildGroupVideoGrid(
                          participants: participants,
                          isLandscape: isLandscape,
                          aspectRatio: aspectRatio,
                          fullBleed: false,
                        ),
                      ),
                    ),
                    _buildBottomControlsBar(floating: false),
                  ],
                ),
              );
            }

            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. Nền video:
                // - 4 người dọc: lưới 2x2 tràn viền (đúng mẫu ảnh 2)
                // - 2 người: video đối phương toàn màn hình
                // - 1 máy demo: video chính mình toàn màn hình
                // - 1 người đang chờ: màn hình chờ kèm mã 6 ký tự + nút QR
                if (isPortraitFourFullBleed)
                  _buildGroupVideoGrid(
                    participants: participants,
                    isLandscape: false,
                    aspectRatio: aspectRatio,
                    fullBleed: true,
                  )
                else if (isOneToOne)
                  _buildParticipantTile(
                    participants[1],
                    borderRadius: 0,
                    showOverlayLabel: true,
                    labelBottomOffset: 108,
                  )
                else if (isSelfSingle)
                  _buildParticipantTile(
                    participants[0],
                    borderRadius: 0,
                    showOverlayLabel: false,
                  )
                else
                  _buildWaitingOrErrorView(state),

                // 2. Thanh trạng thái phía trên nổi (overlay)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: _buildTopBar(state, compactOverlay: true),
                  ),
                ),

                // 3. Khung Camera bản thân (PiP kéo thả) khi ở chế độ chờ hoặc 1–1
                if (!isGroupGrid)
                  Positioned(
                    right: _pipRight,
                    top: _pipTop,
                    child: GestureDetector(
                      onPanUpdate: (details) {
                        setState(() {
                          _pipRight = (_pipRight - details.delta.dx)
                              .clamp(8.0, constraints.maxWidth - 122);
                          _pipTop = (_pipTop + details.delta.dy)
                              .clamp(64.0, constraints.maxHeight - 260);
                        });
                      },
                      child: Container(
                        width: 112,
                        height: 156,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A2238),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.65),
                            width: 2,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black54,
                              blurRadius: 12,
                              offset: Offset(0, 6),
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: _buildParticipantTile(
                          participants[0],
                          borderRadius: 14,
                          showOverlayLabel: false,
                          compactAvatar: true,
                        ),
                      ),
                    ),
                  ),

                // 4. Thanh điều khiển phía dưới nổi (overlay)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 16,
                  child: SafeArea(
                    child: _buildBottomControlsBar(floating: true),
                  ),
                ),
              ],
            );
          },
        ),
        ),
      ),
    );
  }

  /// Bố cục lưới video thích ứng tự động cho 3 / 4 / 5–6 người trên cả Điện thoại dọc & Máy tính ngang
  Widget _buildGroupVideoGrid({
    required List<CallParticipantView> participants,
    required bool isLandscape,
    required double aspectRatio,
    required bool fullBleed,
  }) {
    final count = participants.length;
    final gap = fullBleed ? 2.0 : (isLandscape ? 10.0 : 8.0);
    final radius = fullBleed ? 0.0 : (isLandscape ? 16.0 : 14.0);

    // === 3 NGƯỜI ===
    if (count == 3) {
      if (!isLandscape) {
        // Điện thoại dọc: 3 khung xếp dọc đều nhau bo góc (đúng ảnh mẫu 1)
        return Column(
          children: [
            Expanded(
              child: _buildParticipantTile(participants[0], borderRadius: radius),
            ),
            SizedBox(height: gap),
            Expanded(
              child: _buildParticipantTile(participants[1], borderRadius: radius),
            ),
            SizedBox(height: gap),
            Expanded(
              child: _buildParticipantTile(participants[2], borderRadius: radius),
            ),
          ],
        );
      }

      // Máy tính siêu rộng: 3 cột ngang song song
      if (aspectRatio >= 2.05) {
        return Row(
          children: [
            Expanded(
              child: _buildParticipantTile(participants[0], borderRadius: radius),
            ),
            SizedBox(width: gap),
            Expanded(
              child: _buildParticipantTile(participants[1], borderRadius: radius),
            ),
            SizedBox(width: gap),
            Expanded(
              child: _buildParticipantTile(participants[2], borderRadius: radius),
            ),
          ],
        );
      }

      // Laptop / PC chuẩn (16:9, 16:10): 2 khung hàng trên + 1 khung căn giữa hàng dưới (giữ đúng tỉ lệ webcam!)
      return Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: _buildParticipantTile(
                    participants[0],
                    borderRadius: radius,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  child: _buildParticipantTile(
                    participants[1],
                    borderRadius: radius,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: gap),
          Expanded(
            child: Row(
              children: [
                const Spacer(flex: 1),
                Expanded(
                  flex: 2,
                  child: _buildParticipantTile(
                    participants[2],
                    borderRadius: radius,
                  ),
                ),
                const Spacer(flex: 1),
              ],
            ),
          ),
        ],
      );
    }

    // === 4 NGƯỜI ===
    if (count == 4) {
      // Cả điện thoại dọc (full-bleed đúng ảnh mẫu 2) lẫn máy tính ngang (bo góc cân đối) đều chia lưới 2×2
      return Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: _buildParticipantTile(
                    participants[0],
                    borderRadius: radius,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  child: _buildParticipantTile(
                    participants[1],
                    borderRadius: radius,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: gap),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: _buildParticipantTile(
                    participants[2],
                    borderRadius: radius,
                    labelAtTop: fullBleed,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  child: _buildParticipantTile(
                    participants[3],
                    borderRadius: radius,
                    labelAtTop: fullBleed,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // === 5–6 NGƯỜI ===
    // Điện thoại dọc: 2 cột x 3 hàng; Máy tính ngang: 3 cột x 2 hàng
    final cols = isLandscape ? 3 : 2;
    final rows = (count / cols).ceil();
    return Column(
      children: List.generate(rows, (r) {
        final start = r * cols;
        final end = (start + cols < count) ? start + cols : count;
        final rowItems = participants.sublist(start, end);
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: r < rows - 1 ? gap : 0),
            child: Row(
              children: List.generate(rowItems.length, (c) {
                return Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: c < rowItems.length - 1 ? gap : 0,
                    ),
                    child: _buildParticipantTile(
                      rowItems[c],
                      borderRadius: radius,
                    ),
                  ),
                );
              }),
            ),
          ),
        );
      }),
    );
  }

  /// Vẽ từng khung thành viên (Video + Avatar dự phòng + nhãn Mic & Tên góc trái như ảnh mẫu)
  Widget _buildParticipantTile(
    CallParticipantView participant, {
    required double borderRadius,
    bool showOverlayLabel = true,
    bool compactAvatar = false,
    bool labelAtTop = false,
    double labelBottomOffset = 10,
  }) {
    final showVideo = participant.hasVideoStream &&
        participant.renderer.srcObject != null;
    final initial = participant.name.trim().isNotEmpty
        ? participant.name.trim()[0].toUpperCase()
        : '?';

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Container(
        color: const Color(0xFF1E222D),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (showVideo)
              RTCVideoView(
                participant.renderer,
                mirror: participant.mirror,
                objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
              )
            else
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(
                      radius: compactAvatar ? 22 : 34,
                      backgroundColor: Colors.blueGrey.shade700,
                      child: Text(
                        initial,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: compactAvatar ? 18 : 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (!compactAvatar) ...[
                      const SizedBox(height: 8),
                      Text(
                        participant.isConnected
                            ? (participant.isCameraEnabled
                                ? 'Đang tải hình...'
                                : 'Camera đang tắt')
                            : (_callService.needsTurnWarning
                                ? 'Mạng chặn P2P (cần TURN)'
                                : 'Đang kết nối video...'),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),

            // Nhãn tên + trạng thái Mic (không bị che bởi thanh điều khiển nổi)
            if (showOverlayLabel)
              Positioned(
                left: 10,
                right: 10,
                top: labelAtTop ? 10 : null,
                bottom: labelAtTop ? null : labelBottomOffset,
                child: Align(
                  alignment:
                      labelAtTop ? Alignment.topLeft : Alignment.bottomLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.52),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          participant.isMicEnabled ? Icons.mic : Icons.mic_off,
                          size: 14,
                          color: participant.isMicEnabled
                              ? Colors.white
                              : Colors.redAccent,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            participant.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Thanh tiêu đề phía trên (số người, thời lượng, nút Copy mã 6 ký tự, nút Mã QR, Ping, hoặc chọn xem thử 1/2/3/4 người)
  Widget _buildTopBar(
    CallConnectionState state, {
    required bool compactOverlay,
  }) {
    final shortCode = _callService.shortRoomCode;
    final hasShareableCode =
        shortCode != null || _callService.roomAddress != null;
    final stats = _callService.networkStats;
    final isOnlineMode =
        widget.mode == CallMode.hostOnline || widget.mode == CallMode.joinOnline;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: compactOverlay ? 8 : 6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(
                      alpha: compactOverlay ? 0.58 : 0.45,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: state == CallConnectionState.connected
                              ? Colors.greenAccent
                              : state == CallConnectionState.failed
                                  ? Colors.redAccent
                                  : Colors.amberAccent,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _callService.peerSummaryTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 13.5,
                              ),
                            ),
                            Text(
                              state == CallConnectionState.connected
                                  ? '${_formatElapsed(_elapsedSeconds)} • ${widget.quality.label}'
                                  : _callService.statusMessage,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (shortCode != null) ...[
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => _copyText(shortCode, 'mã phòng $shortCode'),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.copy, color: Colors.white, size: 15),
                        const SizedBox(width: 4),
                        Text(
                          shortCode,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (hasShareableCode) ...[
                const SizedBox(width: 6),
                InkWell(
                  onTap: _showQrInviteDialog,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.teal.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.qr_code_2, color: Colors.white, size: 17),
                        SizedBox(width: 4),
                        Text(
                          'Mã QR',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),

          // Trong chế độ Thử 1 máy: thêm thanh chọn nhanh xem thử bố cục 1 / 2 / 3 / 4 người!
          if (widget.mode == CallMode.selfPreview) ...[
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final n in [1, 2, 3, 4])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(
                          n == 1 ? '1 máy' : '$n người',
                          style: TextStyle(
                            fontSize: 12,
                            color: _callService.previewParticipantCount == n
                                ? Colors.black
                                : Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        selected: _callService.previewParticipantCount == n,
                        selectedColor: Colors.cyanAccent,
                        backgroundColor: Colors.black54,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            _callService.setPreviewParticipantCount(n),
                      ),
                    ),
                ],
              ),
            ),
          ] else if (stats != null ||
              (isOnlineMode && state == CallConnectionState.connected)) ...[
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (stats != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: stats.isRelay
                            ? Colors.cyanAccent.withValues(alpha: 0.6)
                            : Colors.greenAccent.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          stats.isRelay ? Icons.cloud_sync : Icons.bolt,
                          size: 13,
                          color: stats.isRelay
                              ? Colors.cyanAccent
                              : Colors.greenAccent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          stats.displayBadge,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (isOnlineMode && state == CallConnectionState.connected) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: _callService.reconnectCall,
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.refresh, size: 13, color: Colors.white70),
                          SizedBox(width: 3),
                          Text(
                            'Làm mới mạng',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (_callService.needsTurnWarning) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.amber.shade900.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.6)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.wifi_tethering_error,
                    color: Colors.amberAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Mạng 4G / Wi-Fi khác đang chặn P2P trực tiếp. Hãy bật TURN miễn phí (nút TURN ở màn hình chính — chỉ cần 1 bên cài).',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _callService.reconnectCall,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.amberAccent,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                    ),
                    child: const Text(
                      'Thử lại',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_callService.audioBlockedByBrowser) ...[
            const SizedBox(height: 8),
            Center(
              child: FilledButton.icon(
                onPressed: () async {
                  final ok = await _callService.ensureRemoteAudioPlaying();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        ok
                            ? 'Đã bật âm thanh loa thành công!'
                            : 'Hãy kiểm tra nút gạt im lặng trên điện thoại và chạm lại nút này.',
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.volume_up, size: 18),
                label: const Text(
                  'Chạm để bật âm thanh loa',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.orange.shade700,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Thanh nút điều khiển phía dưới (tự gọn đẹp trên cả điện thoại lẫn máy tính)
  Widget _buildBottomControlsBar({required bool floating}) {
    final unread =
        (_callService.messages.length - _seenMessageCount).clamp(0, 99);

    final bar = Container(
      constraints: const BoxConstraints(maxWidth: 520),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: floating
            ? Colors.black.withValues(alpha: 0.72)
            : const Color(0xFF1B1D24),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _controlButton(
            icon: _callService.isMicEnabled ? Icons.mic : Icons.mic_off,
            label: _callService.isMicEnabled ? 'Mic' : 'Tắt mic',
            active: _callService.isMicEnabled,
            onTap: _callService.toggleMic,
          ),
          _controlButton(
            icon:
                _callService.isCameraEnabled ? Icons.videocam : Icons.videocam_off,
            label: _callService.isCameraEnabled ? 'Cam' : 'Tắt cam',
            active: _callService.isCameraEnabled,
            onTap: _callService.toggleCamera,
          ),
          _controlButton(
            icon: Icons.cameraswitch,
            label: 'Đổi cam',
            active: true,
            onTap: _callService.switchCamera,
          ),
          _controlButton(
            icon: _callService.isSpeakerOn
                ? Icons.volume_up
                : (kIsWeb ? Icons.volume_off : Icons.hearing),
            label: _callService.isSpeakerOn
                ? 'Loa ngoài'
                : (kIsWeb ? 'Đã tắt loa' : 'Loa trong'),
            active: _callService.isSpeakerOn,
            onTap: _callService.toggleSpeaker,
          ),
          _controlButton(
            icon: Icons.chat,
            label: 'Chat',
            active: true,
            badgeCount: unread,
            onTap: _openChatSheet,
          ),
          _controlButton(
            icon: Icons.call_end,
            label: 'Kết thúc',
            active: false,
            isDestructive: true,
            onTap: _hangUp,
          ),
        ],
      ),
    );

    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: floating ? 0 : 12,
          vertical: floating ? 0 : 8,
        ),
        child: bar,
      ),
    );
  }

  Widget _buildWaitingOrErrorView(CallConnectionState state) {
    final isFailed = state == CallConnectionState.failed;
    final shortCode = _callService.shortRoomCode;
    final lanAddr = _callService.roomAddress;
    final isOnlineMode =
        widget.mode == CallMode.hostOnline || widget.mode == CallMode.joinOnline;

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 44,
            backgroundColor: isFailed
                ? Colors.redAccent.withValues(alpha: 0.2)
                : Colors.blueAccent.withValues(alpha: 0.2),
            child: Icon(
              isFailed ? Icons.error_outline : Icons.groups,
              size: 42,
              color: isFailed ? Colors.redAccent : Colors.cyanAccent,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _callService.statusMessage,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15.5,
              height: 1.4,
            ),
          ),
          if (isFailed && isOnlineMode) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _callService.reconnectCall,
              icon: const Icon(Icons.refresh),
              label: const Text('Thử kết nối lại'),
            ),
          ],
          if (shortCode != null && !isFailed) ...[
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.white10,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Colors.cyanAccent.withValues(alpha: 0.55),
                ),
              ),
              child: Column(
                children: [
                  Text(
                    'Mã phòng nhóm (2–6 người • ${widget.quality.label}):',
                    style:
                        const TextStyle(color: Colors.white70, fontSize: 12.5),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    shortCode,
                    style: const TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _copyText(shortCode, 'mã phòng $shortCode'),
                  icon: const Icon(Icons.copy),
                  label: const Text('Sao chép mã'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.cyanAccent,
                    side: const BorderSide(color: Colors.cyanAccent),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                ),
                FilledButton.icon(
                  onPressed: _showQrInviteDialog,
                  icon: const Icon(Icons.qr_code_2),
                  label: const Text('Tạo mã QR vào phòng'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.teal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                  ),
                ),
              ],
            ),
          ] else if (lanAddr != null && !isFailed) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white10,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.cyanAccent.withValues(alpha: 0.5),
                ),
              ),
              child: Column(
                children: [
                  const Text(
                    'Địa chỉ phòng LAN:',
                    style: TextStyle(color: Colors.white70, fontSize: 12.5),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    lanAddr,
                    style: const TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _showQrInviteDialog,
              icon: const Icon(Icons.qr_code_2),
              label: const Text('Tạo mã QR'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _controlButton({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    bool isDestructive = false,
    int badgeCount = 0,
  }) {
    final bgColor = isDestructive
        ? Colors.redAccent
        : active
            ? Colors.white.withValues(alpha: 0.16)
            : Colors.white;
    final fgColor = isDestructive
        ? Colors.white
        : active
            ? Colors.white
            : Colors.black87;

    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: bgColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: fgColor, size: 22),
              ),
              if (badgeCount > 0)
                Positioned(
                  right: -2,
                  top: -2,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(
                      color: Colors.redAccent,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '$badgeCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 10.5),
          ),
        ],
      ),
    );
  }
}
