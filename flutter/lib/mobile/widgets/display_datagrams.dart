import 'dart:convert';
import 'dart:io';

/// One transport per lease. A network change can invalidate the UDP socket
/// without ending the remote session. Retry only on the next heartbeat.
class DisplayDatagrams {
  DisplayDatagrams(String host, this.onReply,
      {this.onUnavailable,
      this.port = 41689,
      Future<RawDatagramSocket> Function()? open})
      : _peer = InternetAddress(host),
        _open =
            open ?? (() => RawDatagramSocket.bind(InternetAddress.anyIPv4, 0));

  final InternetAddress _peer;
  final int port;
  final void Function(String) onReply;
  final void Function()? onUnavailable;
  final Future<RawDatagramSocket> Function() _open;
  RawDatagramSocket? _socket;
  bool _opening = false;
  bool _closed = false;
  String? _pending;

  void send(String message) {
    if (_closed) return;
    final socket = _socket;
    if (socket == null) {
      // While binding, keep only the latest request, never replay an old style.
      _pending = message;
      if (!_opening) _bind();
      return;
    }
    try {
      socket.send(ascii.encode(message), _peer, port);
    } on SocketException {
      _lost(socket);
    }
  }

  Future<void> _bind() async {
    _opening = true;
    try {
      final socket = await _open();
      if (_closed) {
        socket.close();
        return;
      }
      _socket = socket;
      socket.listen((event) {
        if (_socket != socket || event != RawSocketEvent.read) return;
        Datagram? packet;
        try {
          packet = socket.receive();
        } on SocketException {
          _lost(socket);
          return;
        }
        if (packet == null ||
            packet.port != port ||
            packet.address != _peer ||
            packet.data.length > 128) return;
        onReply(ascii.decode(packet.data, allowInvalid: true));
      }, onError: (Object _) => _lost(socket), onDone: () => _lost(socket));
      final request = _pending;
      _pending = null;
      if (request != null) send(request);
    } on SocketException {
      if (!_closed) onUnavailable?.call();
    } finally {
      _opening = false;
    }
  }

  void _lost(RawDatagramSocket socket) {
    if (_socket != socket) return;
    _socket = null;
    socket.close();
    if (!_closed) onUnavailable?.call();
  }

  void close() {
    _closed = true;
    _pending = null;
    final socket = _socket;
    _socket = null;
    socket?.close();
  }
}
