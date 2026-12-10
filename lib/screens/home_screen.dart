import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_call_app/models/call_models.dart';
import 'package:video_call_app/screens/video_call_screen.dart';
import 'package:video_call_app/services/web_audio_helper.dart';

/// Màn hình chính Video Call:
/// - Gọi khác mạng / cùng mạng qua Internet bằng mã phòng 6 ký tự + Mã QR
/// - Chọn chất lượng video (480p mượt / 720p HD / 360p tiết kiệm) để không giật
/// - Cài đặt máy chủ TURN dự phòng (hỗ trợ API Metered.ca hoặc TURN thủ công) cho mạng có tường lửa chặt
/// - Tự nhận phòng từ link mã QR (`?room=K7M9P2`)
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _shortCodeController = TextEditingController();
  final TextEditingController _lanRoomController = TextEditingController();
  final List<CallHistoryItem> _history = [];

  VideoQualityPreset _selectedQuality = VideoQualityPreset.smooth480p;
  TurnServerConfig _turnConfig = const TurnServerConfig();
  String? _invitedRoomFromQr;

  @override
  void initState() {
    super.initState();
    final urlRoom = SignalingCodeCodec.readRoomCodeFromCurrentUrl();
    if (urlRoom != null) {
      _invitedRoomFromQr = urlRoom;
      _shortCodeController.text = urlRoom;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _shortCodeController.dispose();
    _lanRoomController.dispose();
    super.dispose();
  }

  Future<void> _launchCall(CallMode mode, {String? targetInput}) async {
    // Mở khóa phần cứng loa trên Safari iPhone ngay trong thao tác bấm vào phòng
    WebAudioHelper.unlockAndPlayRemoteAudio(speakerEnabled: true);

    final name = _nameController.text.trim().isEmpty
        ? 'Người dùng'
        : _nameController.text.trim();

    if (mode == CallMode.joinOnline) {
      final code = SignalingCodeCodec.extractShortRoomCode(targetInput ?? '');
      if (code == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Vui lòng nhập mã phòng gồm 5–6 ký tự (ví dụ: K7M9P2) hoặc dán link mã QR.',
            ),
          ),
        );
        return;
      }
      targetInput = code;
    } else if (mode == CallMode.joinLan) {
      final uri = SignalingCodeCodec.normalizeWsUri(targetInput ?? '');
      if (uri == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Vui lòng nhập địa chỉ IP LAN hợp lệ (ví dụ: 192.168.1.10:8765).',
            ),
          ),
        );
        return;
      }
    }

    final result = await Navigator.push<CallHistoryItem>(
      context,
      MaterialPageRoute(
        builder: (context) => VideoCallScreen(
          mode: mode,
          displayName: name,
          targetRoomInput: targetInput,
          quality: _selectedQuality,
          turnConfig: _turnConfig,
        ),
      ),
    );

    if (result != null && mounted) {
      setState(() {
        _invitedRoomFromQr = null;
        _history.insert(0, result);
      });
    }
  }

  /// Hộp thoại cài đặt máy chủ TURN cho trường hợp 2 mạng có tường lửa/NAT rất chặt
  Future<void> _openTurnSettingsDialog() async {
    var apiDraft = _turnConfig.meteredApiUrl;
    var urlDraft = _turnConfig.turnUrl;
    var userDraft = _turnConfig.username;
    var passDraft = _turnConfig.credential;
    var shareDraft = _turnConfig.shareWithPeers;
    var isLoadingApi = false;
    String? feedbackText;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.public, color: Color(0xFF1D4ED8)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Cài đặt gọi khác mạng (TURN)',
                      style: TextStyle(fontSize: 17),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Mặc định app đã dùng 5 STUN server (Google, Cloudflare, Metered) + Trickle ICE nên 2 Wi-Fi gia đình cách nhau 20km vẫn gọi thẳng P2P rất mượt.\n\nChỉ cần thêm TURN bên dưới nếu 1 trong 2 máy ở mạng tường lửa chặt (trường học / 4G). Chủ phòng cài 1 bên là máy kia tự nhận luôn!',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade700,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Cách 1: Dán link API TURN miễn phí (Metered.ca)',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextFormField(
                      initialValue: apiDraft,
                      onChanged: (v) => apiDraft = v,
                      decoration: const InputDecoration(
                        hintText:
                            'https://ten.metered.live/api/v1/turn/credentials?apiKey=...',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: isLoadingApi
                          ? null
                          : () async {
                              setModalState(() {
                                isLoadingApi = true;
                                feedbackText = 'Đang tải cấu hình TURN...';
                              });
                              try {
                                final servers =
                                    await TurnServerConfig.fetchFromApiUrl(
                                      apiDraft,
                                    );
                                if (!mounted) return;
                                setState(() {
                                  _turnConfig = TurnServerConfig(
                                    meteredApiUrl: apiDraft.trim(),
                                    extraIceServers: servers,
                                    shareWithPeers: shareDraft,
                                  );
                                });
                                if (dialogContext.mounted) {
                                  Navigator.pop(dialogContext);
                                }
                                ScaffoldMessenger.of(this.context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Đã nạp ${servers.length} máy chủ STUN/TURN từ API!',
                                    ),
                                  ),
                                );
                              } catch (e) {
                                setModalState(() {
                                  isLoadingApi = false;
                                  feedbackText = 'Lỗi: $e';
                                });
                              }
                            },
                      icon: isLoadingApi
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.cloud_download, size: 18),
                      label: const Text('Tải & kích hoạt từ API'),
                    ),
                    const Divider(height: 22),
                    const Text(
                      'Cách 2: Nhập TURN thủ công',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextFormField(
                      initialValue: urlDraft,
                      onChanged: (v) => urlDraft = v,
                      decoration: const InputDecoration(
                        labelText: 'TURN URL (vd: turn:global.relay.metered.ca:80)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      initialValue: userDraft,
                      onChanged: (v) => userDraft = v,
                      decoration: const InputDecoration(
                        labelText: 'Username',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      initialValue: passDraft,
                      onChanged: (v) => passDraft = v,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Credential / Password',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text(
                        'Chia sẻ TURN cho người cùng phòng',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      subtitle: const Text(
                        'Tắt mặc định để bảo mật (tránh gửi mật khẩu TURN qua kênh signaling công khai).',
                        style: TextStyle(fontSize: 11.5),
                      ),
                      value: shareDraft,
                      onChanged: (v) => setModalState(() => shareDraft = v),
                    ),
                    if (feedbackText != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        feedbackText!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.redAccent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                if (_turnConfig.hasCustomTurn)
                  TextButton(
                    onPressed: () {
                      setState(() => _turnConfig = const TurnServerConfig());
                      Navigator.pop(dialogContext);
                      ScaffoldMessenger.of(this.context).showSnackBar(
                        const SnackBar(
                          content: Text('Đã quay về chế độ mặc định (5 STUN).'),
                        ),
                      );
                    },
                    child: const Text(
                      'Tắt TURN',
                      style: TextStyle(color: Colors.redAccent),
                    ),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Đóng'),
                ),
                FilledButton(
                  onPressed: () {
                    if (urlDraft.trim().isEmpty ||
                        userDraft.trim().isEmpty ||
                        passDraft.trim().isEmpty) {
                      setModalState(() {
                        feedbackText =
                            'Vui lòng nhập đủ TURN URL, Username và Credential.';
                      });
                      return;
                    }
                    setState(() {
                      _turnConfig = TurnServerConfig(
                        turnUrl: urlDraft.trim(),
                        username: userDraft.trim(),
                        credential: passDraft.trim(),
                        shareWithPeers: shareDraft,
                      );
                    });
                    Navigator.pop(dialogContext);
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      const SnackBar(
                        content: Text('Đã lưu máy chủ TURN gọi khác mạng!'),
                      ),
                    );
                  },
                  child: const Text('Lưu TURN'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  String _formatClock(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF3F6FC),
      appBar: AppBar(
        title: const Text('Ứng Dụng Video Call'),
        centerTitle: true,
        backgroundColor: const Color(0xFF1D4ED8),
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                onPressed: _openTurnSettingsDialog,
                icon: const Icon(Icons.settings_ethernet),
                tooltip: 'Cài đặt gọi khác mạng (TURN)',
              ),
              if (_turnConfig.hasCustomTurn)
                const Positioned(
                  right: 10,
                  top: 10,
                  child: CircleAvatar(
                    radius: 4.5,
                    backgroundColor: Colors.greenAccent,
                  ),
                ),
            ],
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Banner tự động khi mở link từ mã QR (?room=K7M9P2)
            if (_invitedRoomFromQr != null) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.green.shade50,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.green.shade400, width: 1.5),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.qr_code_scanner,
                          color: Colors.green.shade700,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Bạn được mời vào phòng $_invitedRoomFromQr',
                            style: TextStyle(
                              color: Colors.green.shade900,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: () => _launchCall(
                        CallMode.joinOnline,
                        targetInput: _invitedRoomFromQr,
                      ),
                      icon: const Icon(Icons.video_call),
                      label: Text('Tham gia phòng $_invitedRoomFromQr ngay'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.green.shade700,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
            ],

            // Header + Tên hiển thị
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF1D4ED8), Color(0xFF0EA5E9)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF1D4ED8).withValues(alpha: 0.25),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const CircleAvatar(
                        radius: 22,
                        backgroundColor: Colors.white24,
                        child: Icon(
                          Icons.video_call,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'WebRTC Video Call',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              _turnConfig.hasCustomTurn
                                  ? 'Gọi nhóm 2–6 người khác mạng (STUN + TURN)'
                                  : 'Gọi nhóm 2–6 người khác mạng • Mã 6 ký tự & QR',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Tên hiển thị của bạn',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _nameController,
                    style: const TextStyle(color: Colors.white),
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      hintText: 'Nhập tên của bạn...',
                      hintStyle: const TextStyle(color: Colors.white60),
                      prefixIcon: const Icon(Icons.person, color: Colors.white),
                      filled: true,
                      fillColor: Colors.white.withValues(alpha: 0.16),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 1. CHẾ ĐỘ CHÍNH: Gọi Video Call khác mạng / cùng mạng (Mã 6 ký tự + Mã QR)
            Card(
              elevation: 3,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.public, color: Color(0xFF1D4ED8)),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Gọi nhóm 2–6 người khác mạng (6 ký tự / QR)',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _openTurnSettingsDialog,
                          icon: Icon(
                            _turnConfig.hasCustomTurn
                                ? Icons.verified_user
                                : Icons.tune,
                            size: 16,
                          ),
                          label: Text(
                            _turnConfig.hasCustomTurn ? 'TURN bật' : 'TURN',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Chọn chất lượng video (chống chập chờn khi gọi xa):',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: VideoQualityPreset.values.map((preset) {
                        final selected = preset == _selectedQuality;
                        return ChoiceChip(
                          label: Text(preset.label),
                          selected: selected,
                          onSelected: (_) {
                            setState(() => _selectedQuality = preset);
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: () => _launchCall(CallMode.hostOnline),
                      icon: const Icon(Icons.add_call),
                      label: const Text(
                        'Tạo phòng mới (Mã 6 ký tự + QR)',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF1D4ED8),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _shortCodeController,
                            textCapitalization: TextCapitalization.characters,
                            decoration: InputDecoration(
                              labelText: 'Nhập mã 5–6 ký tự (vd: K7M9P2)',
                              prefixIcon: const Icon(Icons.key),
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onSubmitted: (val) => _launchCall(
                              CallMode.joinOnline,
                              targetInput: val,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          onPressed: () => _launchCall(
                            CallMode.joinOnline,
                            targetInput: _shortCodeController.text,
                          ),
                          icon: const Icon(Icons.login, size: 18),
                          label: const Text('Vào phòng'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.teal,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 12),

            // 2. Chế độ Thử 1 máy & Host LAN offline (chỉ hiện LAN trên Android/IO, ẩn trên Web)
            if (kIsWeb)
              _quickActionCard(
                icon: Icons.videocam,
                color: Colors.orange.shade700,
                title: 'Thử gọi 1 máy',
                subtitle: 'Test Camera, Micro & xem thử bố cục 1–4 người',
                onTap: () => _launchCall(CallMode.selfPreview),
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: _quickActionCard(
                      icon: Icons.videocam,
                      color: Colors.orange.shade700,
                      title: 'Thử gọi 1 máy',
                      subtitle: 'Test Camera & UI ngay',
                      onTap: () => _launchCall(CallMode.selfPreview),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _quickActionCard(
                      icon: Icons.wifi_tethering,
                      color: Colors.deepPurple,
                      title: 'Host LAN (Android)',
                      subtitle: 'Gọi offline qua IP',
                      onTap: () => _launchCall(CallMode.hostLan),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Ô phụ vào phòng LAN bằng IP
              Card(
                elevation: 1,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                child: ExpansionTile(
                  leading: const Icon(Icons.lan, color: Colors.deepPurple),
                  title: const Text(
                    'Vào phòng LAN nội bộ bằng IP (Android)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _lanRoomController,
                            keyboardType: TextInputType.url,
                            decoration: InputDecoration(
                              labelText: 'Nhập IP phòng (vd: 192.168.1.10:8765)',
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () => _launchCall(
                            CallMode.joinLan,
                            targetInput: _lanRoomController.text,
                          ),
                          child: const Text('Vào'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 16),

            // 3. Lịch sử cuộc gọi gần đây
            const Text(
              'Cuộc gọi gần đây',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (_history.isEmpty)
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Text(
                  'Chưa có cuộc gọi nào. Bấm "Tạo phòng mới (Mã 6 ký tự + QR)" để gọi qua Internet với bạn ở xa!',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
              )
            else
              ..._history.map(
                (item) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const CircleAvatar(
                      backgroundColor: Color(0xFFDBEAFE),
                      child: Icon(Icons.video_call, color: Color(0xFF1D4ED8)),
                    ),
                    title: Text(
                      item.title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${item.modeLabel} • Lúc ${_formatClock(item.startedAt)}',
                    ),
                    trailing: Chip(
                      label: Text(item.formattedDuration),
                      backgroundColor: Colors.blue.shade50,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _quickActionCard({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: color.withValues(alpha: 0.14),
                child: Icon(icon, color: color),
              ),
              const SizedBox(height: 10),
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14.5,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
