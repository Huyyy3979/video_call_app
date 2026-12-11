import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

enum CallMode {
  hostOnline,
  joinOnline,
  hostLan,
  joinLan,
  selfPreview,
}

enum CallConnectionState {
  initializing,
  waitingForPeer,
  connecting,
  connected,
  ended,
  failed,
}

/// Mức chất lượng video giúp chống giật/chập chờn khi gọi khác mạng
enum VideoQualityPreset {
  smooth480p(
    label: 'Mượt (480p)',
    subtitle: 'Khuyên dùng gọi khác mạng',
    width: 640,
    height: 480,
    frameRate: 24,
  ),
  hd720p(
    label: 'HD (720p)',
    subtitle: 'Sắc nét cho Wi-Fi mạnh',
    width: 1280,
    height: 720,
    frameRate: 30,
  ),
  saver360p(
    label: 'Tiết kiệm (360p)',
    subtitle: 'Ổn định trên mạng yếu / 4G',
    width: 480,
    height: 360,
    frameRate: 15,
  );

  final String label;
  final String subtitle;
  final int width;
  final int height;
  final int frameRate;

  const VideoQualityPreset({
    required this.label,
    required this.subtitle,
    required this.width,
    required this.height,
    required this.frameRate,
  });
}

/// Cấu hình máy chủ TURN chuyển tiếp (dùng khi 2 mạng khác nhau có tường lửa/NAT chặn P2P)
class TurnServerConfig {
  /// Máy chủ TURN ExpressTURN mặc định (đã kiểm chứng cấp phát relay 0x0103 thành công trên cả UDP & TCP 3478)
  static const List<Map<String, dynamic>> defaultTurnServers = [
    {
      'urls': 'turn:free.expressturn.com:3478?transport=udp',
      'username': '000000002112421874',
      'credential': 'qk4NkQoSoSpv6kvnS27lkO0yQj0=',
    },
    {
      'urls': 'turn:free.expressturn.com:3478?transport=tcp',
      'username': '000000002112421874',
      'credential': 'qk4NkQoSoSpv6kvnS27lkO0yQj0=',
    },
  ];

  final String turnUrl;
  final String username;
  final String credential;
  final String meteredApiUrl;
  final List<Map<String, dynamic>> extraIceServers;

  const TurnServerConfig({
    this.turnUrl = '',
    this.username = '',
    this.credential = '',
    this.meteredApiUrl = '',
    this.extraIceServers = const [],
  });

  bool get hasCustomTurn =>
      extraIceServers.isNotEmpty ||
      (turnUrl.trim().isNotEmpty &&
          username.trim().isNotEmpty &&
          credential.trim().isNotEmpty);

  List<Map<String, dynamic>> toIceServerEntries() {
    final list = <Map<String, dynamic>>[];
    if (extraIceServers.isNotEmpty) {
      list.addAll(extraIceServers);
    }
    if (turnUrl.trim().isNotEmpty &&
        username.trim().isNotEmpty &&
        credential.trim().isNotEmpty) {
      list.add({
        'urls': turnUrl.trim(),
        'username': username.trim(),
        'credential': credential.trim(),
      });
    }
    return prioritizeIceServers(list);
  }

  /// Ưu tiên TURNS (TLS cổng 443) và cổng 3478 lên trước.
  /// Nếu đã có máy chủ TURN cổng 443/3478, tự động loại bỏ các dòng cổng 80
  /// để tránh mất thời gian đụng Squid Proxy / firewall chặn cổng 80.
  static List<Map<String, dynamic>> prioritizeIceServers(
    List<Map<String, dynamic>> servers,
  ) {
    if (servers.length <= 1) return servers;

    final hasFastNonPort80Turn = servers.any((entry) {
      final raw = entry['urls']?.toString().toLowerCase() ?? '';
      return (raw.startsWith('turn:') || raw.startsWith('turns:')) &&
          (raw.contains(':443') || raw.contains(':3478'));
    });

    final filtered = hasFastNonPort80Turn
        ? servers.where((entry) {
            final raw = entry['urls']?.toString().toLowerCase() ?? '';
            return !raw.contains(':80');
          }).toList()
        : List<Map<String, dynamic>>.from(servers);

    int score(Map<String, dynamic> entry) {
      final raw = entry['urls']?.toString().toLowerCase() ?? '';
      if (raw.startsWith('turns:') && raw.contains(':443')) return 0;
      if (raw.startsWith('turn:') && raw.contains(':443')) return 1;
      if (raw.startsWith('turn:') && raw.contains(':3478')) return 2;
      if (raw.startsWith('turns:')) return 3;
      if (raw.startsWith('turn:') && !raw.contains(':80')) return 4;
      if (raw.startsWith('stun:') && !raw.contains(':80')) return 5;
      if (raw.contains(':80')) return 9;
      return 6;
    }

    final indexed = filtered.asMap().entries.toList()
      ..sort((a, b) {
        final cmp = score(a.value).compareTo(score(b.value));
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    return indexed.map((e) => e.value).toList();
  }

  /// Trả về danh sách TURN mặc định ngay lập tức (0ms, không cần gọi HTTP API)
  static Future<List<Map<String, dynamic>>> fetchDefaultTurnServers({
    bool forceRefresh = false,
  }) async {
    return defaultTurnServers
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  String toJsonString() => jsonEncode({
        'turnUrl': turnUrl,
        'username': username,
        'credential': credential,
        'meteredApiUrl': meteredApiUrl,
        'extraIceServers': extraIceServers,
      });

  static TurnServerConfig fromJsonString(String raw) {
    if (raw.trim().isEmpty) return const TurnServerConfig();
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return const TurnServerConfig();
      final extras = <Map<String, dynamic>>[];
      final rawExtras = map['extraIceServers'];
      if (rawExtras is List) {
        for (final item in rawExtras) {
          if (item is Map) {
            extras.add(Map<String, dynamic>.from(item));
          }
        }
      }
      return TurnServerConfig(
        turnUrl: map['turnUrl']?.toString() ?? '',
        username: map['username']?.toString() ?? '',
        credential: map['credential']?.toString() ?? '',
        meteredApiUrl: map['meteredApiUrl']?.toString() ?? '',
        extraIceServers: extras,
      );
    } catch (_) {
      return const TurnServerConfig();
    }
  }

  /// Tải danh sách STUN/TURN từ API miễn phí của Metered.ca (hoặc endpoint trả mảng iceServers JSON)
  static Future<List<Map<String, dynamic>>> fetchFromApiUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const FormatException('URL API TURN không hợp lệ.');
    }
    final resp = await http.get(uri).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('API trả về lỗi HTTP ${resp.statusCode}.');
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! List) {
      throw const FormatException('Dữ liệu API phải là danh sách ICE servers.');
    }
    final servers = <Map<String, dynamic>>[];
    for (final item in decoded) {
      if (item is Map<String, dynamic> && item.containsKey('urls')) {
        servers.add(Map<String, dynamic>.from(item));
      }
    }
    if (servers.isEmpty) {
      throw const FormatException('Không tìm thấy máy chủ TURN nào trong API.');
    }
    return prioritizeIceServers(servers);
  }
}

/// Thông số mạng trực tiếp trong cuộc gọi (đo từ WebRTC getStats)
class CallNetworkStats {
  final String routeLabel; // Ví dụ: "P2P Trực tiếp" hoặc "TURN Chuyển tiếp"
  final int? rttMs; // Ping thực tế (mili-giây)
  final bool isRelay;

  const CallNetworkStats({
    required this.routeLabel,
    this.rttMs,
    this.isRelay = false,
  });

  String get displayBadge {
    if (rttMs != null) {
      return '$routeLabel • ${rttMs}ms';
    }
    return routeLabel;
  }
}

class ChatMessage {
  final String senderName;
  final String text;
  final bool isMe;
  final DateTime timestamp;

  const ChatMessage({
    required this.senderName,
    required this.text,
    required this.isMe,
    required this.timestamp,
  });
}

class CallHistoryItem {
  final String title;
  final String modeLabel;
  final DateTime startedAt;
  final int durationSeconds;

  const CallHistoryItem({
    required this.title,
    required this.modeLabel,
    required this.startedAt,
    required this.durationSeconds,
  });

  String get formattedDuration {
    final m = (durationSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// Tiện ích tạo mã phòng ngắn 5–6 ký tự, tạo link QR tự động vào phòng và chuẩn hóa địa chỉ LAN
class SignalingCodeCodec {
  static const int defaultLanPort = 8765;
  static const String defaultWebBaseUrl =
      'https://jade-dodol-4157bc.netlify.app/';

  // Bỏ các ký tự dễ nhìn nhầm (0, O, 1, I, L) để dễ đọc và nhập tay
  static const String _roomAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

  /// Tạo mã phòng ngẫu nhiên 6 ký tự (ví dụ: K7M9P2)
  static String generateShortRoomCode({int length = 6}) {
    final rng = Random.secure();
    return List.generate(
      length,
      (_) => _roomAlphabet[rng.nextInt(_roomAlphabet.length)],
    ).join();
  }

  /// Trích xuất mã phòng 5–6 ký tự từ chuỗi nhập tay hoặc từ URL mã QR (`?room=K7M9P2`)
  static String? extractShortRoomCode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final uri = Uri.tryParse(trimmed);
    final queryRoom = uri?.queryParameters['room'];
    final candidate =
        (queryRoom != null && queryRoom.isNotEmpty) ? queryRoom : trimmed;

    final cleaned = candidate
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]'), '');

    if (cleaned.length < 5 || cleaned.length > 6) {
      return null;
    }
    return cleaned;
  }

  /// Kiểm tra xem host có phải máy cục bộ (localhost / IP nội bộ) hay không
  static bool isLocalHost(String host) {
    final h = host.trim().toLowerCase();
    return h.isEmpty ||
        h == 'localhost' ||
        h == '127.0.0.1' ||
        h == '::1' ||
        h == '0.0.0.0' ||
        h.endsWith('.local');
  }

  /// Tạo đường dẫn mời gắn trong mã QR để Camera iPhone/Android quét vào thẳng phòng.
  /// Nếu đang chạy thử trên VS Code (`localhost`), tự động trỏ sang link web công khai (Netlify)
  /// để điện thoại quét QR mở được ngay trên Safari/Chrome!
  static String buildInviteUrl(String roomCode, {Uri? currentBase}) {
    final code = roomCode.trim().toUpperCase();
    final effectiveBase = currentBase ?? (kIsWeb ? Uri.base : null);
    if (effectiveBase != null &&
        (effectiveBase.scheme == 'http' || effectiveBase.scheme == 'https') &&
        !isLocalHost(effectiveBase.host)) {
      final cleanPath = effectiveBase.path.isEmpty ? '/' : effectiveBase.path;
      return Uri(
        scheme: effectiveBase.scheme,
        host: effectiveBase.host,
        port: effectiveBase.hasPort ? effectiveBase.port : null,
        path: cleanPath,
        queryParameters: {'room': code},
      ).toString();
    }
    final base = Uri.parse(defaultWebBaseUrl);
    return base.replace(queryParameters: {'room': code}).toString();
  }

  /// Đọc mã phòng từ thanh địa chỉ trình duyệt nếu mở từ mã QR (`?room=K7M9P2`)
  static String? readRoomCodeFromCurrentUrl() {
    if (!kIsWeb) return null;
    final room = Uri.base.queryParameters['room'];
    if (room == null || room.isEmpty) return null;
    return extractShortRoomCode(room);
  }

  /// Tên kênh tín hiệu duy nhất gắn với mã phòng 6 ký tự
  static String topicForRoom(String roomCode) =>
      'hutech_vc_r_${roomCode.trim().toUpperCase()}';

  /// Chuẩn hóa địa chỉ phòng LAN (ví dụ `192.168.1.15` -> `ws://192.168.1.15:8765/ws`)
  static Uri? normalizeWsUri(String raw) {
    var input = raw.trim();
    if (input.isEmpty) return null;

    if (!input.startsWith('ws://') && !input.startsWith('wss://')) {
      input = 'ws://$input';
    }

    final parsed = Uri.tryParse(input);
    if (parsed == null || parsed.host.isEmpty) return null;

    final port = parsed.hasPort ? parsed.port : defaultLanPort;
    final path =
        parsed.path.isEmpty || parsed.path == '/' ? '/ws' : parsed.path;
    return parsed.replace(port: port, path: path);
  }

  /// Mã hóa & giải mã JSON gói tin gọn (dùng nội bộ cho kênh tín hiệu)
  static String encodeSignalPayload({
    required String type,
    required String sdp,
    required String senderName,
  }) {
    final jsonStr = jsonEncode({
      't': type,
      's': sdp,
      'n': senderName,
    });
    return base64Url.encode(utf8.encode(jsonStr));
  }

  static Map<String, String>? decodeSignalPayload(String encoded) {
    try {
      final cleaned = encoded.trim().replaceAll(RegExp(r'\s+'), '');
      if (cleaned.isEmpty) return null;
      final normalized = base64Url.normalize(cleaned);
      final jsonStr = utf8.decode(base64Url.decode(normalized));
      final data = jsonDecode(jsonStr);
      if (data is! Map<String, dynamic>) return null;
      final type = data['t']?.toString();
      final sdp = data['s']?.toString();
      if (type == null || sdp == null || sdp.isEmpty) return null;
      return {
        'type': type,
        'sdp': sdp,
        'senderName': data['n']?.toString() ?? 'Người dùng',
      };
    } catch (_) {
      return null;
    }
  }
}
