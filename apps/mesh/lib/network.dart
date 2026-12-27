import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:dsrp/defaults.dart' as srp_defaults;
import 'package:dsrp/dsrp.dart' as srp;
import 'package:nsd/nsd.dart' as nsd;
import 'package:path_provider/path_provider.dart';

import 'benchmark.dart';
import 'runtime.dart';
import 'worker_session.dart';

part 'worker_link.dart';

const _benchmark = 7;
const _workerLink = 8;
const _openTimeout = Duration(seconds: 4);
const _authTimeout = Duration(seconds: 5);
const _keyLength = 64;
const _protocol = 2;
const _serviceType = '_orchard-mesh._tcp';
const _pair = 3;
const _maxPairFrame = 4096;
final _pairCodePattern = RegExp(r'^[0-9]{6}$');
final _pairKdf = srp.createArgon2idKdf(
  parallelism: 1,
  memoryInKB: 19456,
  iterations: 2,
);
const _probe = 1;
const _rpc = 2;
const _stats = 4;
const _rpcSession = 5;
const _sessionUpdate = 6;
final _loopback = InternetAddress.loopbackIPv4;

String _secret() {
  final random = Random.secure();
  return List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

bool _isHash(String value) => RegExp(r'^[a-f0-9]{64}$').hasMatch(value);

bool _equalKey(List<int> actual, String expected) {
  if (actual.length != expected.length) return false;
  var diff = 0;
  for (var i = 0; i < actual.length; i++) {
    diff |= actual[i] ^ expected.codeUnitAt(i);
  }
  return diff == 0;
}

typedef RouteAddress = ({String address, String interface});

class Pairing {
  Pairing(
    this.name,
    this.device,
    this.port,
    this.pin,
    this.key,
    this.addresses, {
    this.supportsSession = false,
    this.supportsMesh = false,
    this.platform,
  });
  String name;
  final bool supportsSession;
  final bool supportsMesh;
  final String? platform;
  final String device;
  final int port;
  final String pin;
  final String key;
  final List<RouteAddress> addresses;

  Map<String, Object> _toMessage() => {
    'name': name,
    'device': device,
    'key': key,
    'session': supportsSession,
    'mesh1': supportsMesh,
    'platform': ?platform,
    'addresses': [
      for (final route in addresses) [route.address, route.interface],
    ],
  };

  static Pairing _fromMessage(Map<String, dynamic> data, int port, String pin) {
    final key = data['key'] as String;
    final name = data['name'] as String;
    final device = data['device'] as String;
    final rows = data['addresses'] as List;
    if (!_isHash(key) ||
        name.isEmpty ||
        name.length > 80 ||
        device.length > 120 ||
        rows.length > 16) {
      throw const FormatException('The worker sent an invalid pairing reply.');
    }
    return Pairing(
      name,
      device,
      port,
      pin,
      key,
      [
        for (final route in rows)
          (
            address: parseAddress(route[0] as String),
            interface: (route[1] as String).substring(
              0,
              min(48, (route[1] as String).length),
            ),
          ),
      ],
      supportsSession: data['session'] == true,
      supportsMesh: data['mesh1'] == true,
      platform: data['platform'] as String?,
    );
  }
}

String parseAddress(String text) {
  final value = InternetAddress.tryParse(text.trim());
  if (value == null ||
      value.type != InternetAddressType.IPv4 ||
      value.address == '0.0.0.0' ||
      value.isMulticast ||
      value.address == '255.255.255.255') {
    throw const FormatException('Enter a reachable IPv4 address.');
  }
  return value.address;
}

Future<List<RouteAddress>> localRoutes() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  return [
    for (final nic in interfaces)
      for (final address in nic.addresses)
        (address: address.address, interface: nic.name),
  ].take(16).toList();
}

({String cert, String privateKey, String pin}) _createIdentity() {
  final keys = CryptoUtils.generateRSAKeyPair();
  final privateKey = keys.privateKey as RSAPrivateKey;
  final request = X509Utils.generateRsaCsrPem(
    {'CN': 'Orchard Mesh'},
    privateKey,
    keys.publicKey as RSAPublicKey,
  );
  final cert = X509Utils.generateSelfSignedCertificate(
    privateKey,
    request,
    30,
    cA: false,
  );
  final der = base64.decode(
    const LineSplitter()
        .convert(cert)
        .where((line) => !line.startsWith('-----'))
        .join(),
  );
  return (
    cert: cert,
    privateKey: CryptoUtils.encodeRSAPrivateKeyToPem(privateKey),
    pin: sha256.convert(der).toString(),
  );
}

class _SocketInput {
  _SocketInput(Socket socket) : _iterator = StreamIterator(socket);
  final StreamIterator<Uint8List> _iterator;
  Uint8List _remaining = Uint8List(0);

  Future<Uint8List> read(int size) async {
    final result = Uint8List(size);
    var used = 0;
    while (used < size) {
      if (_remaining.isEmpty) {
        if (!await _iterator.moveNext()) {
          throw const SocketException('Connection closed.');
        }
        _remaining = _iterator.current;
      }
      final consumed = min(size - used, _remaining.length);
      result.setRange(used, used + consumed, _remaining);
      _remaining = Uint8List.sublistView(_remaining, consumed);
      used += consumed;
    }
    return result;
  }

  Stream<Uint8List> bytes([void Function(int)? onBytes]) async* {
    if (_remaining.isNotEmpty) {
      onBytes?.call(_remaining.length);
      yield _remaining;
    }
    while (await _iterator.moveNext()) {
      final chunk = _iterator.current;
      onBytes?.call(chunk.length);
      yield chunk;
    }
  }
}

Future<void> _pipe(
  Socket a,
  _SocketInput fromA,
  Socket b,
  _SocketInput fromB, {
  void Function(int)? onFromB,
}) async {
  try {
    await Future.any([
      a.addStream(fromB.bytes(onFromB)),
      b.addStream(fromA.bytes()),
    ]);
  } finally {
    a.destroy();
    b.destroy();
  }
}

Future<SecureSocket> _connectTls(
  String address,
  int port, {
  String? pin,
}) async {
  final transport = await Socket.connect(address, port, timeout: _openTimeout);
  transport.setOption(SocketOption.tcpNoDelay, true);
  SecureSocket? secure;
  bool accepted(X509Certificate cert) =>
      pin == null || sha256.convert(cert.der).toString() == pin;
  try {
    secure = await SecureSocket.secure(
      transport,
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: accepted,
    ).timeout(_authTimeout);
    final cert = secure.peerCertificate;
    if (cert == null || !accepted(cert)) {
      throw const SocketException('Worker certificate changed.');
    }
    return secure;
  } catch (_) {
    secure?.destroy();
    transport.destroy();
    rethrow;
  }
}

Future<({SecureSocket socket, _SocketInput input})> _open(
  Pairing peer,
  String address,
  int command,
) async {
  final secure = await _connectTls(address, peer.port, pin: peer.pin);
  try {
    final input = _SocketInput(secure);
    secure.add([_protocol, command, ...ascii.encode(peer.key)]);
    await secure.flush().timeout(_authTimeout);
    final response = (await input.read(1).timeout(_authTimeout)).single;
    if (response == 2) {
      throw const SocketException(
        'Worker is busy. Try again when its current run ends.',
      );
    }
    if (response != 1) {
      throw const SocketException(
        'Worker rejected the connection. Pair it again.',
      );
    }
    return (socket: secure, input: input);
  } catch (_) {
    secure.destroy();
    rethrow;
  }
}

Future<void> _sendPairFrame(Socket socket, Map<String, Object?> data) async {
  final payload = utf8.encode(jsonEncode(data));
  if (payload.length > _maxPairFrame) {
    throw const FormatException('Pairing frame is too large.');
  }
  socket.add([payload.length >> 8, payload.length & 0xff, ...payload]);
  await socket.flush().timeout(_authTimeout);
}

Future<Map<String, dynamic>> _readPairFrame(_SocketInput input) async {
  final prefix = await input.read(2).timeout(_authTimeout);
  final size = (prefix.first << 8) | prefix.last;
  if (size == 0 || size > _maxPairFrame) {
    throw const FormatException('Invalid pairing frame.');
  }
  final payload = await input.read(size).timeout(_authTimeout);
  return jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
}

String _srpIdentity(String pin) => 'orchard-mesh-v2:$pin';

// The certificate fingerprint binds SRP authentication to this TLS connection.
// An intermediary presenting its own certificate cannot relay the same proof.
Future<Pairing> pairWorkerAt(String code, String address, int port) async {
  if (!_pairCodePattern.hasMatch(code)) {
    throw const FormatException(
      'Enter the six-digit number shown on the worker.',
    );
  }
  final secure = await _connectTls(parseAddress(address), port);
  try {
    final pin = sha256.convert(secure.peerCertificate!.der).toString();
    final input = _SocketInput(secure);
    secure.add([_protocol, _pair]);
    await secure.flush().timeout(_authTimeout);
    final challenge = srp.Challenge.fromJson(await _readPairFrame(input));
    if (challenge.generator != srp_defaults.defaultGenerator ||
        challenge.safePrime != srp_defaults.defaultSafePrime ||
        challenge.verifierKeySalt.length != 32 ||
        challenge.ephemeralServerPublicKey.isEmpty ||
        challenge.ephemeralServerPublicKey.length > 256 ||
        challenge.hashFunctionName != 'sha256' ||
        challenge.isCustomHashFunction) {
      throw const FormatException(
        'The worker sent an unsupported pairing challenge.',
      );
    }
    final user = await srp.User.fromUserCredsAndChallenge(
      userId: _srpIdentity(pin),
      password: code,
      challenge: challenge,
      customKdf: _pairKdf,
    );
    final proof = user.getUserSessionVerifiers();
    await _sendPairFrame(secure, proof.toJson());
    proof.erase();
    final reply = await _readPairFrame(input);
    if (reply['accepted'] != true) {
      throw const FormatException('The pairing number did not match.');
    }
    await user.verifySession(base64.decode(reply['proof'] as String));
    final paired = Pairing._fromMessage(
      reply['worker'] as Map<String, dynamic>,
      port,
      pin,
    );
    if (paired.addresses.any((route) => route.address == address)) {
      return paired;
    }
    return Pairing(
      paired.name,
      paired.device,
      port,
      pin,
      paired.key,
      [...paired.addresses, (address: address, interface: 'Discovered')],
      supportsSession: paired.supportsSession,
      supportsMesh: paired.supportsMesh,
      platform: paired.platform,
    );
  } finally {
    secure.destroy();
  }
}

/// Preferred worker port. Another copy on the same device falls back to any port.
const directPort = 47715;

/// Other addresses on a direct network's /24, starting with the device that
/// hosts it, which is always .1 on Android and Windows.
List<String> directNeighbors(String address) {
  final local = parseAddress(address);
  final subnet = local.substring(0, local.lastIndexOf('.') + 1);
  return [
    for (var i = 1; i < 255; i++)
      if ('$subnet$i' != local) '$subnet$i',
  ];
}

/// Finds a worker on a direct network by its known port. Bonjour is unreliable
/// on Wi-Fi Direct interfaces, so this checks the private subnet instead.
Future<Pairing?> findDirectWorker(
  String code,
  List<String> addresses, {
  int port = directPort,
  Set<(String, int)>? rejected,
}) async {
  if (!_pairCodePattern.hasMatch(code)) {
    throw const FormatException(
      'Enter the six-digit number shown on the worker.',
    );
  }
  const batch = 64;
  for (var start = 0; start < addresses.length; start += batch) {
    final open = await Future.wait(
      addresses.skip(start).take(batch).map((address) async {
        try {
          final socket = await Socket.connect(
            address,
            port,
            timeout: const Duration(milliseconds: 900),
          );
          socket.destroy();
          return address;
        } on SocketException {
          return null;
        }
      }),
    );
    for (final address in open.nonNulls) {
      try {
        return await pairWorkerAt(code, address, port);
      } on FormatException {
        // Another worker, or one that is already paired. Keep looking.
        rejected?.add((address, port));
      } catch (_) {
        // Something else is using this port.
      }
    }
  }
  return null;
}

Future<Pairing> findWorker(
  String code, {
  Set<String> pairedPins = const {},
  Set<(String, int)> rejected = const {},
}) async {
  if (!_pairCodePattern.hasMatch(code)) {
    throw const FormatException(
      'Enter the six-digit number shown on the worker.',
    );
  }
  final discovery = await nsd.startDiscovery(_serviceType);
  final List<nsd.Service> services;
  try {
    await Future<void>.delayed(const Duration(seconds: 3));
    services = discovery.services;
  } finally {
    await nsd.stopDiscovery(discovery);
  }
  // Workers limit attempts, so never repeat a number one already refused.
  final endpoints = {...rejected};
  for (final service in services.take(16)) {
    final port = service.port;
    if (port == null ||
        port < 1 ||
        port > 65535 ||
        pairedPins.any((pin) => service.name == _serviceName(pin))) {
      continue;
    }
    final advertised = service.txt?['ipv4'];
    final addresses = {
      for (final address in service.addresses ?? const <InternetAddress>[])
        if (address.type == InternetAddressType.IPv4) address.address,
      if (advertised != null)
        ...ascii
            .decode(advertised, allowInvalid: true)
            .split(',')
            .where(
              (entry) =>
                  InternetAddress.tryParse(entry)?.type ==
                  InternetAddressType.IPv4,
            ),
    };
    // One refusal covers every address of the same worker.
    if (addresses.any((address) => rejected.contains((address, port)))) {
      continue;
    }
    for (final address in addresses.take(16)) {
      if (!endpoints.add((address, port))) continue;
      try {
        return await pairWorkerAt(code, address, port);
      } on FormatException {
        // One attempt per worker when a reachable endpoint rejects the code.
        break;
      } catch (_) {
        // Visit another route if this endpoint is unreachable.
      }
    }
  }
  throw SocketException(
    endpoints.isNotEmpty
        ? 'No nearby worker accepted that number. Check the number and try again.'
        : 'No workers found. Start a worker on the same network and allow Local Network access.',
  );
}

String _serviceName(String pin) => 'Orchard Mesh ${pin.substring(0, 16)}';

typedef LinkResult = ({double median, double p95});

Future<LinkResult> probeLink(Pairing peer, String address) async {
  final link = await _open(peer, address, _probe);
  try {
    final samples = <double>[];
    for (var i = 0; i <= 20; i++) {
      final start = Stopwatch()..start();
      link.socket.add([i]);
      await link.socket.flush().timeout(_authTimeout);
      final echo = await link.input.read(1).timeout(_authTimeout);
      if (echo.single != i) {
        throw const SocketException('Unexpected probe response.');
      }
      if (i > 0) samples.add(start.elapsedMicroseconds / 1000);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    samples.sort();
    return (median: (samples[9] + samples[10]) / 2, p95: samples[18]);
  } finally {
    link.socket.destroy();
  }
}

Future<DeviceBenchmark> benchmarkLink(Pairing peer, String address) async {
  final link = await _open(peer, address, _benchmark);
  try {
    return await readBenchmark(link.socket, link.input.read);
  } finally {
    link.socket.destroy();
  }
}

Future<int> workerMemory(Pairing peer, String address) async {
  final link = await _open(peer, address, _stats);
  try {
    final memory = await link.input.read(8).timeout(_authTimeout);
    return ByteData.sublistView(memory).getUint64(0);
  } finally {
    link.socket.destroy();
  }
}

class Worker {
  Worker._(
    this._listener,
    this._context,
    this.pairing,
    this._cache,
    this.code,
    this._verifier,
  );
  final String code;
  final srp.SaltedVerificationKey _verifier;
  final _pairClock = Stopwatch()..start();
  final _pairAttempts = <int>[];
  nsd.Registration? _registration;
  final ServerSocket _listener;
  final SecurityContext _context;
  final String _cache;
  final Pairing pairing;
  final Set<Socket> _connections = {};
  final Set<Future<void>> _handlers = {};
  _WorkerLink? _outgoing;
  String? _ticket;
  bool _claimed = false;
  bool _stopped = false;
  final ValueNotifierBridge busy = ValueNotifierBridge();
  WorkerActivity? activity;
  void Function()? onActivity;

  static Future<Worker> start(
    String name,
    String device, {
    String? cache,
    bool advertise = true,
  }) async {
    final identity = await Isolate.run(_createIdentity);
    final context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(ascii.encode(identity.cert))
      ..usePrivateKeyBytes(ascii.encode(identity.privateKey));
    final cacheDir = Directory(
      cache ?? '${(await getApplicationSupportDirectory()).path}/rpc-tensors',
    );
    await cacheDir.create(recursive: true);
    final routes = await localRoutes();
    final code = Random.secure().nextInt(1000000).toString().padLeft(6, '0');
    final verifier = await srp.User.createSaltedVerificationKey(
      userId: _srpIdentity(identity.pin),
      password: code,
      customKdf: _pairKdf,
    );
    // A known port lets direct networks pair without Bonjour.
    ServerSocket listener;
    try {
      listener = await ServerSocket.bind(InternetAddress.anyIPv4, directPort);
    } on SocketException {
      listener = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    }
    final worker = Worker._(
      listener,
      context,
      Pairing(
        name,
        device,
        listener.port,
        identity.pin,
        _secret(),
        routes,
        supportsSession: true,
        supportsMesh: true,
        platform: Platform.operatingSystem,
      ),
      cacheDir.path,
      code,
      verifier,
    );
    listener.listen(
      worker._accept,
      onError: (Object error) {
        unawaited(worker.stop());
      },
    );
    if (advertise) {
      try {
        worker._registration = await nsd.register(
          nsd.Service(
            name: _serviceName(identity.pin),
            type: _serviceType,
            port: listener.port,
            txt: {
              'ipv4': Uint8List.fromList(
                ascii.encode(
                  routes.take(12).map((route) => route.address).join(','),
                ),
              ),
            },
          ),
        );
      } catch (_) {
        await worker.stop();
        rethrow;
      }
    }
    return worker;
  }

  void _accept(Socket transport) {
    if (_stopped || _handlers.length >= 16) {
      transport.destroy();
      return;
    }
    _connections.add(transport);
    final future = _handle(transport);
    _handlers.add(future);
    unawaited(future.whenComplete(() => _handlers.remove(future)));
  }

  Future<void> _handle(Socket transport) async {
    SecureSocket? secure;
    var ownsClaim = false;
    try {
      transport.setOption(SocketOption.tcpNoDelay, true);
      secure = await SecureSocket.secureServer(
        transport,
        _context,
      ).timeout(_authTimeout);
      _connections.add(secure);
      final input = _SocketInput(secure);
      final header = await input.read(2).timeout(_authTimeout);
      if (header[0] != _protocol || _stopped) return;
      if (header[1] == _pair) {
        await _pairWithHost(secure, input);
        return;
      }
      final credential = await input.read(_keyLength).timeout(_authTimeout);
      if (header[1] == _workerLink) {
        final link = _outgoing;
        final ticket = _ticket;
        if (link == null || ticket == null || !_equalKey(credential, ticket))
          return;
        _ticket = null;
        secure.add([1]);
        await secure.flush().timeout(_authTimeout);
        await link.attach(secure, input);
        return;
      }
      if (!_equalKey(credential, pairing.key)) {
        return;
      }
      switch (header[1]) {
        case _benchmark:
          if (_claimed) {
            secure.add([2]);
            await secure.flush().timeout(_authTimeout);
            return;
          }
          await serveBenchmark(secure, input.read);
        case _probe:
          secure.add([1]);
          await secure.flush();
          for (var i = 0; i <= 20; i++) {
            secure.add(await input.read(1).timeout(_authTimeout));
            await secure.flush().timeout(_authTimeout);
          }
        case _stats:
          final stats = ByteData(8)
            ..setUint64(0, _claimed ? 0 : availableComputeMemory());
          secure.add([1, ...stats.buffer.asUint8List()]);
          await secure.flush().timeout(_authTimeout);
        case _sessionUpdate:
          await _updateActivity(secure, input);
        case _rpc:
        case _rpcSession:
          if (_claimed) {
            secure.add([2]);
            await secure.flush().timeout(_authTimeout);
            return;
          }
          _claimed = ownsClaim = true;
          WorkerSession? session;
          String? id;
          Map<String, dynamic>? previous;
          if (header[1] == _rpcSession) {
            secure.add([1]);
            await secure.flush().timeout(_authTimeout);
            final message = await _readPairFrame(input);
            id = message['id'] as String;
            if (!_isHash(id)) return;
            session = WorkerSession.fromMessage(message);
            previous = message['previous'] as Map<String, dynamic>?;
            final ticket = message['ticket'];
            if (ticket is String && _isHash(ticket)) _ticket = ticket;
          }
          final current = WorkerActivity(
            sessionId: id,
            peer: secure.remoteAddress.address,
            session: session,
          );
          activity = current;
          busy.update(true);
          onActivity?.call();
          await _runRpc(secure, input, current, previous);
      }
    } catch (_) {
      // Transport failures end only the affected connection.
    } finally {
      if (ownsClaim) {
        _ticket = null;
        _outgoing?.close();
        _outgoing = null;
        _claimed = false;
        busy.update(false);
        onActivity?.call();
      }
      secure?.destroy();
      transport.destroy();
      _connections.remove(secure);
      _connections.remove(transport);
    }
  }

  Future<void> _pairWithHost(SecureSocket socket, _SocketInput input) async {
    final now = _pairClock.elapsed.inMilliseconds;
    _pairAttempts.removeWhere((time) => now - time >= 60000);
    if (_pairAttempts.length >= 10) return;
    _pairAttempts.add(now);
    final server = srp.Server(
      userId: _srpIdentity(pairing.pin),
      salt: _verifier.salt,
      verifierKey: _verifier.key,
      safePrime: srp_defaults.defaultSafePrime,
    );
    final challenge = await server.createChallenge();
    await _sendPairFrame(socket, challenge.toJson());
    final proof = srp.UserSessionVerifiers.fromJson(
      await _readPairFrame(input),
    );
    try {
      if (proof.ephemeralUserPublicKey.isEmpty ||
          proof.ephemeralUserPublicKey.length > 256 ||
          proof.sessionKeyVerifier.length != 32) {
        throw const FormatException('Invalid pairing proof.');
      }
      final serverProof = await server.verifySession(
        ephemeralUserPublicKey: proof.ephemeralUserPublicKey,
        userSessionKeyVerifier: proof.sessionKeyVerifier,
      );
      await _sendPairFrame(socket, {
        'accepted': true,
        'proof': base64.encode(serverProof),
        'worker': pairing._toMessage(),
      });
    } on srp.AuthenticationFailure {
      await _sendPairFrame(socket, {'accepted': false});
    } finally {
      proof.erase();
    }
  }

  Future<void> _updateActivity(SecureSocket socket, _SocketInput input) async {
    socket.add([1]);
    await socket.flush().timeout(_authTimeout);
    final message = await _readPairFrame(input);
    final current = activity;
    final phase = message['phase'];
    if (busy.value &&
        current != null &&
        current.sessionId != null &&
        current.sessionId == message['id'] &&
        current.peer == socket.remoteAddress.address &&
        phase is int &&
        phase >= WorkerPhase.processingPrompt.index &&
        phase < WorkerPhase.values.length &&
        (phase > current.phase.index ||
            (current.phase == WorkerPhase.loaded &&
                phase == WorkerPhase.processingPrompt.index))) {
      current.phase = WorkerPhase.values[phase];
      current.bytesPerSecond = 0;
      onActivity?.call();
    }
    socket.add([1]);
    await socket.flush().timeout(_authTimeout);
  }

  Future<void> _runRpc(
    SecureSocket secure,
    _SocketInput input,
    WorkerActivity current,
    Map<String, dynamic>? previous,
  ) async {
    _WorkerLink? incoming;
    final key = _secret();
    try {
      if (_ticket != null)
        _outgoing = await _WorkerLink.start(key, sending: true);
      if (previous != null) {
        incoming = await _WorkerLink.start(key, sending: false);
        // Optional: the host relays instead. It allows 5 s for the whole start,
        // so an unreachable neighbor must not use that up.
        await incoming
            .connect(previous)
            .timeout(
              const Duration(milliseconds: 1500),
              onTimeout: incoming.close,
            );
      }
    } catch (_) {
      incoming?.close();
      _outgoing?.close();
    }
    try {
      await _serveRpc(
        secure,
        input,
        current,
        '$key:${incoming?.port ?? 0}:${_outgoing?.port ?? 0}',
      );
    } finally {
      incoming?.close();
    }
  }

  Future<void> _serveRpc(
    SecureSocket secure,
    _SocketInput input,
    WorkerActivity current,
    String key,
  ) async {
    final listener = await ServerSocket.bind(_loopback, 0);
    final native = serveNativeWorker(
      listener.port,
      key,
      _cache,
      hostThreads(Platform.numberOfProcessors),
    );
    Socket? local;
    try {
      local = await Future.any<Socket>([
        listener.first,
        native.then<Socket>(
          (status) => throw StateError('Worker runtime exited ($status).'),
        ),
      ]).timeout(_openTimeout);
      _connections.add(local);
      local.setOption(SocketOption.tcpNoDelay, true);
      final localInput = _SocketInput(local);
      if (!_equalKey(
            await localInput.read(_keyLength).timeout(_authTimeout),
            key.split(':').first,
          ) ||
          _stopped) {
        return;
      }
      current.phase = WorkerPhase.receivingWeights;
      onActivity?.call();
      secure.add([1]);
      await secure.flush().timeout(_authTimeout);
      final clock = Stopwatch()..start();
      var lastTime = 0;
      var lastBytes = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 400), (_) {
        final now = clock.elapsedMicroseconds;
        current.bytesPerSecond =
            (current.received - lastBytes) *
            Duration.microsecondsPerSecond /
            (now - lastTime);
        lastTime = now;
        lastBytes = current.received;
        onActivity?.call();
      });
      try {
        await _pipe(local, localInput, secure, input, onFromB: current.receive);
      } finally {
        timer.cancel();
        current.bytesPerSecond = 0;
      }
    } finally {
      await listener.close();
      local?.destroy();
      _connections.remove(local);
      await native;
    }
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    await _listener.close();
    for (final client in _connections.toList()) {
      client.destroy();
    }
    await Future.wait(_handlers.toList());
    _verifier.erase();
    if (_registration case final registration?) {
      await nsd.unregister(registration);
    }
  }
}

// Avoids coupling the socket lifecycle to a Flutter widget.
class ValueNotifierBridge {
  bool value = false;
  void Function()? onChange;
  void update(bool next) {
    value = next;
    onChange?.call();
  }
}

class HostBridge {
  HostBridge._(this._listener, this.peer, this.address, this._session);
  final WorkerSession? _session;
  final String _sessionId = _secret();
  final ServerSocket _listener;
  final Pairing peer;
  final String address;
  final String _key = _secret();
  final Set<Socket> _sockets = {};
  bool _closed = false;
  bool _active = false;
  bool get isConnected => _active && !_closed;
  Future<void> _updates = Future.value();
  int _nextPort = 0;
  String? _ticket;
  Map<String, Object>? _previous;

  // The host contacts workers in layer order. Each new worker can therefore
  // open a pinned TLS stream back to its predecessor before model loading.
  static void connectAdjacent(
    List<HostBridge> workers, {
    bool allowLoopback = false,
  }) {
    for (var i = 1; i < workers.length; i++) {
      final a = workers[i - 1];
      final b = workers[i];
      if (!a.peer.supportsMesh ||
          !b.peer.supportsMesh ||
          a._session == null ||
          b._session == null ||
          (!allowLoopback &&
              (a.address.startsWith('127.') || b.address.startsWith('127.'))) ||
          a.peer.pin == b.peer.pin)
        continue;
      final ticket = _secret();
      a._nextPort = b._listener.port;
      a._ticket = ticket;
      b._previous = {
        'pin': a.peer.pin,
        'port': a.peer.port,
        'address': a.address,
        'ticket': ticket,
      };
    }
  }

  static Future<HostBridge> start(
    Pairing peer,
    String address, {
    WorkerSession? session,
  }) async {
    final route = parseAddress(address);
    final listener = await ServerSocket.bind(_loopback, 0);
    final bridge = HostBridge._(
      listener,
      peer,
      route,
      peer.supportsSession ? session : null,
    );
    listener.listen(bridge._connect);
    return bridge;
  }

  BridgeConfig config(double weight) => (
    port: _listener.port,
    key: peer.supportsMesh ? '$_key:$_nextPort' : _key,
    weight: weight,
  );

  Future<void> _connect(Socket local) async {
    if (_closed || _sockets.length >= 8) {
      local.destroy();
      return;
    }
    final input = _SocketInput(local);
    _sockets.add(local);
    Socket? peerSocket;
    var ownsActive = false;
    try {
      local.setOption(SocketOption.tcpNoDelay, true);
      if (!_equalKey(
            await input.read(_keyLength).timeout(_authTimeout),
            _key,
          ) ||
          _active ||
          _closed) {
        return;
      }
      _active = ownsActive = true;
      final session = _session;
      final remote = await _open(
        peer,
        address,
        session == null ? _rpc : _rpcSession,
      );
      peerSocket = remote.socket;
      if (_closed) return;
      _sockets.add(peerSocket);
      if (session != null) {
        await _sendPairFrame(peerSocket, {
          ...session.toMessage(),
          'ticket': ?_ticket,
          'previous': ?_previous,
          'id': _sessionId,
        });
        if ((await remote.input.read(1).timeout(_authTimeout)).single != 1) {
          return;
        }
      }
      await _pipe(local, input, peerSocket, remote.input);
    } catch (_) {
      // Closing the loopback socket informs the native caller of a failed link.
    } finally {
      if (ownsActive) _active = false;
      local.destroy();
      peerSocket?.destroy();
      _sockets.remove(local);
      _sockets.remove(peerSocket);
    }
  }

  Future<void> publishPhase(WorkerPhase phase) =>
      _updates = _updates.then((_) => _sendPhase(phase));

  Future<void> _sendPhase(WorkerPhase phase) async {
    if (_session == null || !_active || _closed) return;
    SecureSocket? socket;
    try {
      final link = await _open(peer, address, _sessionUpdate);
      socket = link.socket;
      await _sendPairFrame(socket, {'id': _sessionId, 'phase': phase.index});
      await link.input.read(1).timeout(_authTimeout);
    } catch (_) {
      // Optional telemetry never interrupts inference.
    } finally {
      socket?.destroy();
    }
  }

  Future<void> close() async {
    _closed = true;
    await _listener.close();
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
  }
}
