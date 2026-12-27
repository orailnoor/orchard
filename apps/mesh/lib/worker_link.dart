part of 'network.dart';

// One endpoint of a unidirectional TLS stream joining two adjacent workers.
// Only the host chooses each tensor. The peer receives a one-session ticket,
// never another worker's pairing key or a native RPC endpoint.
class _WorkerLink {
  _WorkerLink(this._listener, this._sending);
  final ServerSocket _listener;
  final bool _sending;
  final _ready = Completer<bool>();
  final _closed = Completer<void>();
  Socket? _local;
  SecureSocket? _remote;
  _SocketInput? _remoteInput;
  static const _timeout = Duration(seconds: 15);

  int get port => _listener.port;
  static Future<_WorkerLink> start(String key, {required bool sending}) async {
    final lane = _WorkerLink(await ServerSocket.bind(_loopback, 0), sending);
    unawaited(lane._serve(key));
    return lane;
  }

  Future<void> attach(SecureSocket socket, _SocketInput input) {
    if (_ready.isCompleted || _closed.isCompleted) {
      socket.destroy();
      return Future.value();
    }
    _remote = socket;
    _remoteInput = input;
    _ready.complete(true);
    return _closed.future;
  }

  Future<void> connect(Map<String, dynamic> from) async {
    try {
      final pin = from['pin'] as String;
      final ticket = from['ticket'] as String;
      final port = from['port'] as int;
      final address = parseAddress(from['address'] as String);
      if (!_isHash(pin) || !_isHash(ticket) || port < 1 || port > 65535) {
        throw const FormatException('Invalid worker link.');
      }
      final socket = await _connectTls(address, port, pin: pin);
      try {
        final input = _SocketInput(socket);
        socket.add([_protocol, _workerLink, ...ascii.encode(ticket)]);
        await socket.flush().timeout(_authTimeout);
        if ((await input.read(1).timeout(_authTimeout)).single != 1) {
          throw const SocketException('Worker link unavailable.');
        }
        unawaited(attach(socket, input));
      } catch (_) {
        socket.destroy();
        rethrow;
      }
    } catch (_) {
      close(); // Both native dispatchers can fall back to the host.
    }
  }

  Future<void> _serve(String key) async {
    try {
      final socket = await _listener.first.timeout(_timeout);
      _local = socket;
      if (_closed.isCompleted) return;
      final input = _SocketInput(socket);
      socket.setOption(SocketOption.tcpNoDelay, true);
      if (!_equalKey(await input.read(_keyLength).timeout(_authTimeout), key))
        return;
      while (!_closed.isCompleted) {
        // Idle sessions have no pending transfer, so start the timeout only
        // once the local native backend requests a copy.
        final header = await input.read(8);
        final n = ByteData.sublistView(header).getUint64(0, Endian.little);
        if (n == 0 ||
            n > 16 * 1024 * 1024 ||
            !await _ready.future.timeout(const Duration(milliseconds: 500)))
          return;
        if (_sending) {
          _remote!.add(header);
          await _forward(input, _remote!, n).timeout(_timeout);
        } else {
          final size = await _remoteInput!.read(8).timeout(_timeout);
          if (ByteData.sublistView(size).getUint64(0, Endian.little) != n)
            return;
          await _forward(_remoteInput!, socket, n).timeout(_timeout);
        }
      }
    } catch (_) {
      // Closing the local channel signals a normal host-copy retry.
    } finally {
      socketCleanup();
      close();
    }
  }

  static Future<void> _forward(_SocketInput input, Socket to, int bytes) async {
    while (bytes > 0) {
      final size = min(bytes, 64 * 1024);
      to.add(await input.read(size));
      bytes -= size;
    }
    await to.flush();
  }

  void socketCleanup() {
    _local?.destroy();
    _remote?.destroy();
  }

  void close() {
    if (_closed.isCompleted) return;
    _closed.complete();
    if (!_ready.isCompleted) _ready.complete(false);
    unawaited(_listener.close());
    socketCleanup();
  }
}
