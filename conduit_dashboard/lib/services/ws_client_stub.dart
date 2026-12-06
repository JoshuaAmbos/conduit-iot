abstract class BridgeWebSocketHandle {
  void send(String message);
  void close();
}

BridgeWebSocketHandle? connectBridgeWebSocket({
  required String url,
  required void Function(String message) onMessage,
  required void Function() onOpen,
  required void Function() onClose,
}) {
  return null;
}
