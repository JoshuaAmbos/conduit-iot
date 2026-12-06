// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;

import 'ws_client_stub.dart';
export 'ws_client_stub.dart' show BridgeWebSocketHandle;

class _WebBridgeWebSocketHandle implements BridgeWebSocketHandle {
  final html.WebSocket _socket;

  _WebBridgeWebSocketHandle(this._socket);

  @override
  void send(String message) {
    if (_socket.readyState == html.WebSocket.OPEN) {
      _socket.sendString(message);
    }
  }

  @override
  void close() {
    _socket.close();
  }
}

BridgeWebSocketHandle? connectBridgeWebSocket({
  required String url,
  required void Function(String message) onMessage,
  required void Function() onOpen,
  required void Function() onClose,
}) {
  try {
    final html.WebSocket socket = html.WebSocket(url);
    socket.onOpen.listen((_) => onOpen());
    socket.onMessage.listen((html.MessageEvent event) {
      final dynamic data = event.data;
      if (data is String) {
        onMessage(data);
      }
    });
    socket.onClose.listen((_) => onClose());
    socket.onError.listen((_) => onClose());
    return _WebBridgeWebSocketHandle(socket);
  } catch (_) {
    return null;
  }
}
