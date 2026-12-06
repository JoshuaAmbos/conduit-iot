import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/telemetry.dart';
import 'ws_client_stub.dart'
    if (dart.library.html) 'ws_client_web.dart';

class TelemetryBridgeClient {
  static String get _host {
    final String host = Uri.base.host;
    if (host.isEmpty || host == '0.0.0.0') {
      return 'localhost';
    }
    return host;
  }

  static String get httpBaseUrl => 'http://$_host:5000';
  static String get wsUrl => 'ws://$_host:8765';

  BridgeWebSocketHandle? _wsHandle;
  bool _wsConnected = false;

  bool get isWebSocketConnected => _wsConnected;

  void connectWebSocket({
    required void Function(TelemetrySnapshot snapshot) onSnapshot,
    required void Function(bool connected) onConnectionChanged,
  }) {
    _wsHandle?.close();
    _wsHandle = connectBridgeWebSocket(
      url: wsUrl,
      onOpen: () {
        _wsConnected = true;
        onConnectionChanged(true);
      },
      onMessage: (String message) {
        try {
          final Map<String, dynamic> decoded =
              jsonDecode(message) as Map<String, dynamic>;
          onSnapshot(TelemetrySnapshot.fromJson(decoded));
        } catch (_) {
          // Ignore malformed frames
        }
      },
      onClose: () {
        _wsConnected = false;
        onConnectionChanged(false);
      },
    );
  }

  void disconnectWebSocket() {
    _wsConnected = false;
    _wsHandle?.close();
    _wsHandle = null;
  }

  Future<TelemetrySnapshot?> fetchSnapshotHttp() async {
    try {
      final http.Response response = await http
          .get(Uri.parse('$httpBaseUrl/data'))
          .timeout(const Duration(milliseconds: 900));
      if (response.statusCode == 200) {
        final Map<String, dynamic> decoded =
            jsonDecode(response.body) as Map<String, dynamic>;
        return TelemetrySnapshot.fromJson(decoded);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<void> pushConfig(CalibrationConfig config) async {
    final Map<String, dynamic> payload = config.toJson();
    if (_wsConnected && _wsHandle != null) {
      _wsHandle!.send(jsonEncode({'type': 'config', 'config': payload}));
      return;
    }
    try {
      await http
          .post(
            Uri.parse('$httpBaseUrl/config'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(milliseconds: 900));
    } catch (_) {
      // Bridge offline or in Demo Mode
    }
  }
}
