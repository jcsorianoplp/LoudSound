import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

typedef RelayMessageHandler = void Function(Map<String, dynamic> message);
typedef RelayStatusHandler = void Function(bool connected, String? error);

/// Persistent outbound WebSocket client connecting to loudsound_relay with
/// automatic exponential-backoff reconnect across Wi-Fi <-> Mobile Data handoffs.
class RelayClient {
  RelayClient({
    required this.onMessage,
    required this.onStatusChanged,
  });

  final RelayMessageHandler onMessage;
  final RelayStatusHandler onStatusChanged;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  Uri? _activeUri;
  bool _disposed = false;
  bool _connected = false;
  int _backoffSeconds = 1;

  bool get isConnected => _connected;

  static Uri buildWsUri({
    required String relayBaseUrl,
    required String roomCode,
    required String role,
    required String displayName,
    String passcode = '',
    String? hostMode,
  }) {
    var base = relayBaseUrl.trim();
    if (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.startsWith('https://')) {
      base = 'wss://${base.substring(8)}';
    } else if (base.startsWith('http://')) {
      base = 'ws://${base.substring(7)}';
    } else if (!base.startsWith('ws://') && !base.startsWith('wss://')) {
      base = 'wss://$base';
    }

    final cleanRoom = roomCode.trim().toUpperCase();
    final query = <String, String>{
      'role': role,
      'name': displayName.trim().isEmpty ? 'Listener' : displayName.trim(),
      if (passcode.trim().isNotEmpty) 'passcode': passcode.trim(),
      if (hostMode != null) 'hostMode': hostMode,
    };

    return Uri.parse('$base/ws/$cleanRoom').replace(queryParameters: query);
  }

  Future<void> connect(Uri uri) async {
    _disposed = false;
    _activeUri = uri;
    _backoffSeconds = 1;
    await _openSocket();
  }

  Future<void> _openSocket() async {
    final uri = _activeUri;
    if (_disposed || uri == null) return;

    await _closeSocketOnly();

    try {
      final channel = WebSocketChannel.connect(uri);
      _channel = channel;

      _sub = channel.stream.listen(
        (dynamic raw) {
          if (!_connected) {
            _connected = true;
            _backoffSeconds = 1;
            onStatusChanged(true, null);
            _startPingTimer();
          }
          if (raw is String) {
            try {
              final decoded = jsonDecode(raw);
              if (decoded is Map<String, dynamic>) {
                onMessage(decoded);
              }
            } catch (_) {
              // Ignore malformed message
            }
          }
        },
        onError: (Object err) {
          _handleDisconnect('Connection error: $err');
        },
        onDone: () {
          _handleDisconnect(null);
        },
        cancelOnError: true,
      );
    } catch (err) {
      _handleDisconnect('Unable to connect: $err');
    }
  }

  void send(Map<String, dynamic> payload) {
    final ch = _channel;
    if (ch == null) return;
    try {
      ch.sink.add(jsonEncode(payload));
    } catch (_) {
      // Reconnect loop handles broken channel
    }
  }

  void _startPingTimer() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      send({'type': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch});
    });
  }

  void _handleDisconnect(String? reason) {
    _connected = false;
    _pingTimer?.cancel();
    onStatusChanged(false, reason);

    if (_disposed) return;
    _reconnectTimer?.cancel();
    final delay = Duration(seconds: _backoffSeconds);
    _backoffSeconds = (_backoffSeconds * 2).clamp(1, 12);
    _reconnectTimer = Timer(delay, _openSocket);
  }

  Future<void> _closeSocketOnly() async {
    _pingTimer?.cancel();
    await _sub?.cancel();
    _sub = null;
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _connected = false;
  }

  Future<void> disconnect() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    await _closeSocketOnly();
    onStatusChanged(false, null);
  }
}

