import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'benchmark.dart';
import 'direct_network.dart';
import 'direct_wifi.dart';
import 'rpc_metrics.dart';
import 'models.dart';
import 'models_view.dart';
import 'network.dart';
import 'placement.dart';
import 'runtime.dart';
import 'ui.dart';
import 'worker_identity.dart';
import 'worker_session.dart';
import 'worker_view.dart';

void main() => runApp(const OrchardMeshApp());

class OrchardMeshApp extends StatelessWidget {
  const OrchardMeshApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Orchard Mesh',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: orchardTheme(Brightness.light),
      darkTheme: orchardTheme(Brightness.dark),
      home: const ClusterScreen(),
    );
  }
}

typedef _Split = ({Map<String?, int> layers, int missing});

class _Peer {
  _Peer(this.pairing);
  final Pairing pairing;
  final weight = TextEditingController(text: '1');
  final extraRoutes = <RouteAddress>[];
  final benchmarks = <String, DeviceBenchmark>{};
  bool get direct =>
      pairing.addresses.any((r) => r.interface == DirectWifi.label);
  final results = <String, LinkResult>{};
  String? selected;
  bool testing = false;
  int availableMemory = 0;
  bool active = true;
  String? error;

  List<RouteAddress> get routes => [...pairing.addresses, ...extraRoutes];
}

class ClusterScreen extends StatefulWidget {
  const ClusterScreen({super.key});

  @override
  State<ClusterScreen> createState() => _ClusterScreenState();
}

class _ClusterScreenState extends State<ClusterScreen>
    with WidgetsBindingObserver {
  final _prompt = TextEditingController();
  final _context = TextEditingController(text: '2048');
  final _limit = TextEditingController(text: '128');
  final _hostWeight = TextEditingController(text: '2');
  final _outputScroll = ScrollController();
  final _peers = <_Peer>[];
  final _models = ModelLibrary();
  Worker? _worker;
  String? _model;
  ModelInfo? _modelInfo;
  int _hostMemory = 0;
  int _workerMemory = 0;
  String _workerName = 'This device';
  bool _readingModel = false;
  bool _autoPlacement = true;
  String? _error;
  bool _workerRole = false;
  bool _working = false;
  bool _stopRequested = false;
  bool _changingWorker = false;
  bool _pairing = false;
  bool _raw = false;
  bool _technical = false;
  bool _direct = false;
  DirectNetwork? _network;
  bool _networking = false;
  bool _forward = true;
  bool _measuring = false;
  double _hostGBs = 0;
  RpcMetrics? _stats;
  RpcMetrics? _decodeStats;
  String _output = '';
  String? _asked;

  /// On a phone the answer replaces the setup until the person returns to it.
  bool _showSetup = true;

  /// Whether new text keeps the view at the end of the answer.
  bool _follow = true;

  // Shared by both layouts, so resizing keeps the scroll position and typing.
  final _answerKey = GlobalKey();
  final _composerKey = GlobalKey();
  String? _stage;
  double? _firstToken;
  double? _tokenRate;
  int _tokens = 0;
  Duration _elapsed = Duration.zero;
  Timer? _runClock;
  String? _hostBackend;
  Map<String?, int>? _runningLayers;

  // A retained model owns the native RPC connections. Release the native
  // weights before closing their bridges, including on cancellation and errors.
  ModelSession? _session;
  final _bridges = <HostBridge>[];
  Timer? _idleTimer;
  bool _releasing = false;
  bool _background = false;

  bool get _busy =>
      _working ||
      _pairing ||
      _changingWorker ||
      _worker != null ||
      _releasing ||
      _networking ||
      _measuring ||
      _peers.any((p) => p.testing);

  Future<void> _releaseSession() async {
    _idleTimer?.cancel();
    final session = _session;
    _session = null;
    try {
      await session?.close();
    } finally {
      await Future.wait(_bridges.map((bridge) => bridge.close()));
      _bridges.clear();
      if (!mounted) await DirectWifi.dispose();
    }
  }

  Future<void> _unload() async {
    if (_working || _releasing || _session == null) return;
    setState(() => _releasing = true);
    try {
      await _releaseSession();
    } finally {
      if (mounted) setState(() => _releasing = false);
    }
  }

  void _reconfigure(VoidCallback change) {
    setState(change);
    unawaited(_unload());
  }

  @override
  void didHaveMemoryPressure() {
    unawaited(_unload());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (_background) unawaited(_unload());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DirectNetwork.listen(() {
      final network = _network;
      if (!mounted || network == null) return;
      setState(() {
        _network = null;
        _error = network.isHub
            ? 'The direct network closed. Create it again.'
            : 'The direct network was lost. Join it again.';
      });
    });
    unawaited(_models.initialize());
    unawaited(_loadWorkerName());
    try {
      _hostBackend = computeDevice();
    } catch (_) {
      // The runtime may be unavailable, for example in widget tests.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DirectNetwork.listen(null);
    if (_network case final network?) unawaited(DirectNetwork.leave(network));
    _idleTimer?.cancel();
    if (_working) {
      _stopRequested = true;
      cancelGeneration();
    } else if (!_releasing && _session != null) {
      unawaited(_releaseSession());
    }
    _runClock?.cancel();
    if (!_working && !_releasing && _session == null)
      unawaited(DirectWifi.dispose());
    _models.dispose();
    _prompt.dispose();
    _context.dispose();
    _limit.dispose();
    _hostWeight.dispose();
    _outputScroll.dispose();
    for (final peer in _peers) {
      peer.weight.dispose();
    }
    final worker = _worker;
    if (worker != null) {
      worker.onActivity = null;
      unawaited(worker.stop());
    }
    super.dispose();
  }

  Future<void> _keepAwake(bool enable) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        await WakelockPlus.toggle(enable: enable);
      } catch (_) {
        // The foreground session can still run if wake lock is unavailable.
      }
    }
  }

  Future<void> _pickModel() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['gguf'],
      );
      if (!mounted || _busy || result == null) return;
      final path = result.files.single.path;
      if (path == null || !await File(path).exists()) {
        throw const FileSystemException('Could not access the GGUF file.');
      }
      if (mounted && !_busy) await _selectModel(path);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _openModels() async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.82,
        child: ModelsView(
          library: _models,
          technical: _technical,
          offline: Platform.isAndroid && _network?.isHub == false,
        ),
      ),
    );
    if (mounted && !_busy && chosen != null) await _selectModel(chosen);
  }

  Future<void> _selectModel(String path) async {
    await _unload();
    if (!mounted || _busy) return;
    setState(() {
      _model = path;
      _modelInfo = null;
      _readingModel = true;
      _error = null;
    });
    ModelInfo? info;
    var available = 0;
    try {
      info = await readModelInfo(path);
      available = await Isolate.run(availableComputeMemory);
    } catch (_) {
      // A model the inspector cannot describe can still be placed manually.
    }
    if (!mounted || _model != path) return;
    setState(() {
      _modelInfo = info;
      _hostMemory = available;
      _readingModel = false;
    });
  }

  Placement? _placement() {
    final model = _modelInfo;
    final context = int.tryParse(_context.text.trim());
    if (model == null ||
        !model.canPlan ||
        _hostMemory <= 0 ||
        context == null ||
        context < 256 ||
        context > 32768) {
      return null;
    }
    return planPlacement(
      model,
      context,
      _hostMemory,
      [
        for (final peer in _peers)
          if (peer.active &&
              !peer.testing &&
              peer.availableMemory > 0 &&
              peer.results[peer.selected] != null)
            (
              id: peer.pairing.pin,
              memory: peer.availableMemory,
              latency: peer.results[peer.selected]!.p95,
            ),
      ],
      hostGBs: _hostGBs,
      benchmarks: {
        for (final peer in _peers)
          if (peer.benchmarks[peer.selected] case final b?) peer.pairing.pin: b,
      },
    );
  }

  Future<Pairing> _findWorker(String code, Set<String> pins) async {
    final network = _network;
    if (network == null) return findWorker(code, pairedPins: pins);
    final rejected = <(String, int)>{};
    if (await network.currentAddress() case final address?) {
      final peer = await findDirectWorker(
        code,
        directNeighbors(address),
        rejected: rejected,
      );
      if (peer != null) return peer;
    }
    try {
      return await findWorker(code, pairedPins: pins, rejected: rejected);
    } on SocketException {
      if (rejected.isNotEmpty) rethrow;
      throw const FormatException(
        'No workers found on the direct network. Start the worker first. On a Windows worker, allow Orchard Mesh through Windows Firewall for both private and public networks.',
      );
    }
  }

  Future<void> _changeNetwork(Future<DirectNetwork?> Function() change) async {
    if (_busy) return;
    setState(() {
      _networking = true;
      _error = null;
    });
    try {
      await _unload();
      final network = await change();
      if (!mounted) {
        await DirectNetwork.leave(network);
        return;
      }
      setState(() {
        _network = network;
        if (network != null) _direct = false;
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _networking = false);
    }
  }

  Future<void> _joinNetwork() async {
    final name = await _ask(
      title: 'Join a direct network',
      label: 'Network name',
      description:
          'On an Android or Windows device, open Orchard Mesh and choose Create network. Enter the name shown there. This device leaves its current Wi-Fi while joined.',
      action: 'Next',
      initial: 'DIRECT-OM-',
    );
    if (!mounted || _busy || name == null) return;
    final password = await _ask(
      title: 'Join a direct network',
      label: 'Password',
      description: 'Enter the password shown on the other device.',
      action: 'Join',
    );
    if (!mounted || password == null) return;
    await _changeNetwork(() => DirectNetwork.join(name, password));
  }

  Future<void> _addWorker() async {
    final code = await _ask(
      title: 'Add a device',
      label: 'Six-digit pairing code',
      description: _direct
          ? DirectWifi.help
          : 'On the other device, open Orchard Mesh, select Worker, and tap Start worker. Enter the code shown there.',
      action: 'Connect',
      numericCode: true,
    );
    if (!mounted || _busy || code == null) return;
    setState(() {
      _pairing = true;
      _error = null;
    });
    try {
      await _unload();
      if (!mounted) return;
      final pins = _peers.map((worker) => worker.pairing.pin).toSet();
      final peer = _direct
          ? await DirectWifi.pair(context, code, pins)
          : await _findWorker(code, pins);
      if (!mounted || peer == null) return;
      if (_peers.any((existing) => existing.pairing.pin == peer.pin)) {
        throw const FormatException('This worker is already paired.');
      }
      final entry = _Peer(peer);
      setState(() {
        _peers.add(entry);
        _error = null;
      });
      if (entry.routes.isNotEmpty) await _testRoutes(entry);
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _pairing = false);
    }
  }

  Future<void> _benchmarkAll() async {
    if (_busy) return;
    setState(() => _measuring = true);
    try {
      await _unload();
      final speed = await benchmarkCompute();
      if (!mounted) return;
      setState(() {
        _hostGBs = speed;
        _error = speed > 0
            ? null
            : 'Compute benchmark unavailable. Using memory and link measurements.';
      });
      for (final peer in _peers.where((p) => p.active).toList()) {
        if (!mounted) return;
        await _testRoutes(peer);
      }
    } finally {
      if (mounted) setState(() => _measuring = false);
    }
  }

  Future<void> _testRoutes(_Peer peer) async {
    if (peer.testing || _working) return;
    await _unload();
    if (!mounted || _working || !_peers.contains(peer)) return;
    setState(() {
      peer.testing = true;
      peer.error = null;
    });
    final results = await Future.wait(
      peer.routes.map((route) async {
        try {
          final measured = await probeLink(peer.pairing, route.address);
          return (route.address, measured);
        } catch (_) {
          return (route.address, null);
        }
      }),
    );
    final reachable = {
      for (final (address, result) in results) address: ?result,
    };
    // Run payload probes serially so routes don't compete for the same radio.
    final measured = <String, DeviceBenchmark>{};
    final hostGBs = await benchmarkCompute();
    if (peer.pairing.supportsMesh) {
      for (final address in reachable.keys) {
        if (!mounted) return;
        try {
          measured[address] = await benchmarkLink(peer.pairing, address);
        } catch (_) {
          // A missing bandwidth probe never invalidates a reachable route.
        }
      }
    }
    double cost(String address) {
      final latency = reachable[address]!.p95;
      return measured[address]?.routeCostMs(latency) ?? latency;
    }

    final sorted = reachable.keys.toList()
      ..sort((a, b) => cost(a).compareTo(cost(b)));
    final selected = sorted.firstOrNull;
    var memory = 0;
    if (selected != null) {
      try {
        memory = await workerMemory(peer.pairing, selected);
      } catch (_) {
        // Older workers can contribute with manual weights.
      }
    }
    if (!mounted || !_peers.contains(peer)) return;
    setState(() {
      _hostGBs = hostGBs;
      peer.benchmarks
        ..clear()
        ..addAll(measured);
      peer.results
        ..clear()
        ..addAll(reachable);
      peer.selected = selected;
      peer.availableMemory = memory;
      peer.error = selected == null
          ? 'No advertised route replied. Check the network and local-network permissions, or add an IPv4 address.'
          : null;
      peer.testing = false;
    });
  }

  Future<void> _addRoute(_Peer peer) async {
    final value = await _ask(
      title: 'Add an IP route',
      label: 'Worker IPv4 address',
      description:
          'Use the address shown on the worker for your Wi-Fi, Ethernet or USB network.',
      action: 'Test route',
    );
    if (!mounted || _busy || value == null || !_peers.contains(peer)) return;
    try {
      final address = parseAddress(value);
      setState(() {
        if (!peer.routes.any((route) => route.address == address)) {
          peer.extraRoutes.add((address: address, interface: 'Manual'));
        }
        peer.selected = address;
      });
      await _testRoutes(peer);
    } catch (error) {
      setState(() => peer.error = _message(error));
    }
  }

  Future<void> _loadWorkerName() async {
    final label = await defaultDeviceLabel();
    String? saved;
    try {
      saved = await readWorkerLabel();
    } catch (_) {
      // The default is available when the settings location is unavailable.
    }
    if (mounted && _workerName == 'This device') {
      setState(
        () => _workerName = _cleanLabel(saved ?? label, 'This device', 64),
      );
    }
  }

  Future<void> _renameWorker() async {
    final name = await _ask(
      title: 'Worker name',
      label: 'Device name',
      description: 'The host sees this name when pairing.',
      action: 'Save',
      initial: _workerName,
    );
    if (!mounted || name == null) return;
    if (name.isEmpty ||
        name.length > 64 ||
        name.contains(RegExp(r'[\x00-\x1f]'))) {
      setState(() => _error = 'Enter a name with 1–64 characters.');
      return;
    }
    try {
      await saveWorkerLabel(name);
      if (mounted) {
        setState(() {
          _workerName = name;
          _worker?.pairing.name = name;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  Future<void> _toggleWorker() async {
    setState(() {
      _changingWorker = true;
      _error = null;
    });
    try {
      final worker = _worker;
      if (worker != null) {
        worker.onActivity = null;
        if (_direct) await DirectWifi.stopAdvertising();
        await worker.stop();
        await _keepAwake(false);
        if (mounted) {
          setState(() {
            _worker = null;
            _workerMemory = 0;
          });
        }
      } else {
        final started = await Worker.start(
          _workerName,
          await Isolate.run(computeDevice),
          advertise: !_direct,
        );
        if (_direct && mounted) {
          try {
            await DirectWifi.advertise(started.pairing);
          } catch (_) {
            await DirectWifi.stopAdvertising();
            await started.stop();
            rethrow;
          }
        }
        if (!mounted) {
          if (_direct) await DirectWifi.stopAdvertising();
          await started.stop();
          return;
        }
        started.onActivity = () {
          if (mounted) setState(() {});
        };
        setState(() => _worker = started);
        final memory = await Isolate.run(availableComputeMemory);
        if (mounted && _worker == started) {
          setState(() => _workerMemory = memory);
        }
        await _keepAwake(true);
      }
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _changingWorker = false);
    }
  }

  Future<String?> _ask({
    required String title,
    required String label,
    required String description,
    required String action,
    bool numericCode = false,
    String initial = '',
  }) => showDialog<String>(
    context: context,
    builder: (context) => _InputDialog(
      title: title,
      label: label,
      description: description,
      action: action,
      numericCode: numericCode,
      initial: initial,
    ),
  );

  double _weight(TextEditingController controller) {
    final value = double.tryParse(controller.text);
    if (value == null || !value.isFinite || value < 0.1 || value > 100) {
      throw const FormatException('Enter a layer weight between 0.1 and 100.');
    }
    return value;
  }

  List<_Peer> _participants(Placement? automatic) => automatic == null
      ? _peers.where((peer) => peer.active).toList()
      : [
          for (final share in automatic.shares)
            if (share.id != null)
              _peers.firstWhere((peer) => peer.pairing.pin == share.id),
        ];

  List<double> _runWeights(Placement? automatic, List<_Peer> workers) =>
      automatic != null && automatic.fits
      ? automatic.shares.map((share) => share.weight).toList()
      : [
          ...workers.map((peer) => _weight(peer.weight)),
          workers.isEmpty ? 1 : _weight(_hostWeight),
        ];

  String? _runIssue(Placement? automatic, List<_Peer> workers) {
    if (_model == null) return 'Choose a model to get started';
    if (_readingModel) return 'Checking the model…';
    final context = int.tryParse(_context.text.trim()) ?? 0;
    final limit = int.tryParse(_limit.text.trim()) ?? 0;
    if (context < 256 || context > 32768 || limit < 1 || limit >= context) {
      return _technical
          ? 'Set context to 256–32768 and output below context in Model settings.'
          : 'Open Technical details to fix the model settings.';
    }
    if (automatic != null && !automatic.fits) {
      return 'This model may need more memory. Add a device or choose a smaller model.';
    }
    for (final peer in workers) {
      if (peer.testing) {
        return 'Checking the connection to ${peer.pairing.name}…';
      }
      if (peer.selected == null) {
        return 'Open ${peer.pairing.name} and tap Check connection.';
      }
    }
    try {
      _runWeights(automatic, workers);
    } on FormatException catch (error) {
      return _technical
          ? error.message
          : 'Open Technical details to fix the device settings.';
    }
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty) return 'Type a message to run the model';
    if (prompt.contains('\u0000') || prompt.length > 100000) {
      return 'Shorten your message or remove unsupported characters.';
    }
    return null;
  }

  Future<void> _run() async {
    if (_busy) return;
    final automatic = _autoPlacement ? _placement() : null;
    final hosts = _participants(automatic);
    if (_runIssue(automatic, hosts) != null) return;
    _idleTimer?.cancel();
    var completed = false;
    final model = _model!;
    final prompt = _prompt.text.trim();
    final maxContext = int.parse(_context.text.trim());
    final limit = int.parse(_limit.text.trim());
    final weights = _runWeights(automatic, hosts);
    final info = _modelInfo;
    final assignments = info == null ? null : describeLayerSplit(info, weights);
    final started = Stopwatch()..start();
    var firstSample = 0;
    RpcMetrics? startStats;
    RpcMetrics? startDecode;
    var sentGenerating = false;
    final buffer = StringBuffer();
    final decoder = const Utf8Decoder(
      allowMalformed: true,
    ).startChunkedConversion(StringConversionSink.fromStringSink(buffer));
    setState(() {
      _error = null;
      _working = true;
      _stopRequested = false;
      _stage = hosts.isEmpty
          ? 'Starting local inference'
          : 'Connecting to workers';
      _output = '';
      _asked = prompt;
      _prompt.clear();
      _firstToken = null;
      _stats = _decodeStats = null;
      _tokenRate = null;
      _tokens = 0;
      _elapsed = Duration.zero;
      _runningLayers = assignments == null
          ? const {}
          : {
              for (final (index, peer) in hosts.indexed)
                peer.pairing.pin: assignments[index].layers,
              null: assignments.last.layers,
            };
    });
    _runClock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed = started.elapsed);
    });
    await _keepAwake(true);
    try {
      // Pairings and routes may also change after asynchronous discovery.
      if (_session != null &&
          (_bridges.length != hosts.length ||
              hosts.indexed.any((entry) {
                final (index, peer) = entry;
                final bridge = _bridges[index];
                return bridge.peer != peer.pairing ||
                    bridge.address != peer.selected ||
                    !bridge.isConnected;
              }))) {
        await _releaseSession();
      }
      if (_session == null) {
        for (final (index, peer) in hosts.indexed) {
          final assignment = assignments?[index];
          final route = peer.selected!;
          final measured = peer.results[route];
          final bridge = await HostBridge.start(
            peer.pairing,
            route,
            session: WorkerSession(
              host: _cleanLabel(_workerName, 'Host', 80),
              model: _cleanLabel(
                model.split(Platform.pathSeparator).last,
                'GGUF model',
                200,
              ),
              layerCount: assignment?.layers,
              totalLayers: info?.layers.length,
              assignedBytes: assignment?.bytes,
              link: _linkLabel(peer, route),
              medianMs: measured?.median,
              p95Ms: measured?.p95,
            ),
          );
          _bridges.add(bridge);
        }
        if (_forward) HostBridge.connectAdjacent(_bridges);
        _session = ModelSession();
      }
      final configs = [
        for (final (index, bridge) in _bridges.indexed)
          bridge.config(weights[index]),
      ];
      if (_stopRequested) {
        if (mounted) setState(() => _stage = 'Stopped');
        return;
      }
      if (_bridges.isNotEmpty) startStats = RpcMetrics.read();
      await for (final event in generate((
        model: model,
        prompt: prompt,
        bridges: configs,
        hostWeight: weights.last,
        context: maxContext,
        limit: limit,
        raw: _raw,
        threads: hostThreads(Platform.numberOfProcessors),
      ), session: _session)) {
        if (!mounted) {
          cancelGeneration();
          continue;
        }
        switch (event) {
          case Token(:final bytes):
            if (!sentGenerating) {
              sentGenerating = true;
              if (startStats != null) startDecode = RpcMetrics.read();
              for (final bridge in _bridges) {
                unawaited(bridge.publishPhase(WorkerPhase.generating));
              }
            }
            decoder.add(bytes);
            final time = started.elapsedMicroseconds;
            setState(() {
              _output = buffer.toString();
              _tokens++;
              if (_tokens == 1) {
                firstSample = time;
                _firstToken = time / Duration.microsecondsPerSecond;
              } else if (time > firstSample) {
                _tokenRate =
                    (_tokens - 1) *
                    Duration.microsecondsPerSecond /
                    (time - firstSample);
              }
              if (!_stopRequested) _stage = 'Generating';
            });
            _scrollToEnd();
          case Stage(:final text):
            if (text == 'Processing prompt') {
              for (final bridge in _bridges) {
                unawaited(bridge.publishPhase(WorkerPhase.processingPrompt));
              }
            }
            if (!_stopRequested) setState(() => _stage = text);
          case Failed(:final text):
            setState(() {
              _error = text;
              _stage = 'Run failed';
            });
          case Finished(:final cancelled):
            completed = !cancelled;
            setState(() => _stage = cancelled ? 'Stopped' : 'Complete');
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _message(error);
          _stage = 'Run failed';
        });
      }
    } finally {
      started.stop();
      if (startStats != null) {
        final end = RpcMetrics.read();
        _stats = end.since(startStats);
        if (startDecode != null) _decodeStats = end.since(startDecode);
      }
      _runClock?.cancel();
      decoder.close();
      await _keepAwake(false);
      if (completed &&
          !_stopRequested &&
          mounted &&
          !_background &&
          _bridges.every((bridge) => bridge.isConnected)) {
        for (final bridge in _bridges) {
          unawaited(bridge.publishPhase(WorkerPhase.loaded));
        }
        _idleTimer = Timer(const Duration(minutes: 5), _unload);
      } else {
        await _releaseSession();
      }
      if (mounted) {
        setState(() {
          _working = false;
          _runningLayers = null;
          _elapsed = started.elapsed;
          _output = buffer.toString();
          // Keep the message ready to retry when it produced no answer.
          if (_output.isEmpty && _prompt.text.trim().isEmpty) {
            _prompt.text = prompt;
          }
        });
        _scrollToEnd();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = _workerRole ? null : _placement();
    final automatic = _autoPlacement ? plan : null;
    final participants = _participants(automatic);
    final issue = _workerRole || _working
        ? null
        : _runIssue(automatic, participants);
    final split = _workerRole
        ? (layers: const <String?, int>{}, missing: 0)
        : _split(automatic, participants);
    // The Mac window has no title bar of its own, so leave room for its buttons.
    final titleBar = Platform.isMacOS ? 28.0 : 0.0;
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, viewport) => viewport.maxWidth >= 800
            ? _wide(viewport, titleBar, plan, participants, issue, split)
            : _narrow(viewport, titleBar, plan, participants, issue, split),
      ),
    );
  }

  Widget _wide(
    BoxConstraints viewport,
    double titleBar,
    Placement? plan,
    List<_Peer> workers,
    String? issue,
    _Split split,
  ) {
    final colors = Theme.of(context).colorScheme;
    // Without room to spare, everything but the message box scrolls together.
    final roomy =
        viewport.maxHeight >= 600 &&
        MediaQuery.textScalerOf(context).scale(14) <= 19;
    final side = viewport.maxWidth >= 1100 ? 348.0 : 312.0;
    final inset = viewport.maxWidth >= 1100 ? 40.0 : 24.0;
    final strip = _layerHeader(split);
    final extras = [
      ..._notice(),
      if (strip != null) ...[strip, const SizedBox(height: 20)],
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: side,
          child: Material(
            color: colors.surfaceContainerLow,
            child: SafeArea(
              right: false,
              bottom: false,
              minimum: EdgeInsets.only(top: titleBar),
              child: ListView(
                key: const ValueKey('setup'),
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: [
                  _brand(),
                  const SizedBox(height: 16),
                  _rolePicker(),
                  const SizedBox(height: 20),
                  if (!_workerRole) ..._setup(plan, workers, split),
                  _networkSection(),
                ],
              ),
            ),
          ),
        ),
        VerticalDivider(width: 1, color: colors.outlineVariant),
        Expanded(
          child: SafeArea(
            left: false,
            child: Padding(
              padding: EdgeInsets.only(top: titleBar),
              child: _workerRole
                  ? Center(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.all(inset),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 560),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [..._notice(), _workerPanel()],
                          ),
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        if (strip != null && roomy)
                          _measure(
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                inset,
                                16,
                                inset,
                                16,
                              ),
                              child: strip,
                            ),
                          ),
                        Expanded(
                          child: _asked == null
                              ? _welcome(inset, roomy ? const [] : extras)
                              : _answerPage(
                                  EdgeInsets.symmetric(
                                    horizontal: inset,
                                    vertical: 16,
                                  ),
                                  roomy ? const [] : extras,
                                ),
                        ),
                        _dock(
                          viewport,
                          _measure(
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                inset,
                                0,
                                inset,
                                roomy ? 20 : 8,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (roomy) ..._notice(),
                                  _composer(
                                    issue,
                                    workers.length,
                                    roomy ? 6 : 1,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _narrow(
    BoxConstraints viewport,
    double titleBar,
    Placement? plan,
    List<_Peer> workers,
    String? issue,
    _Split split,
  ) {
    final colors = Theme.of(context).colorScheme;
    final strip = _layerHeader(split);
    final answering = !_workerRole && !_showSetup && _asked != null;
    Widget page(IconData icon, String label) => Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: OutlinedButton.icon(
          onPressed: () => setState(() => _showSetup = !_showSetup),
          icon: Icon(icon, size: 18),
          label: Text(label),
        ),
      ),
    );
    final header = [
      _brand(),
      const SizedBox(height: 14),
      if (answering)
        page(Icons.arrow_back, 'Setup')
      else ...[
        _rolePicker(),
        const SizedBox(height: 20),
        if (!_workerRole && _asked != null)
          page(Icons.arrow_forward, 'Back to the answer'),
      ],
      ..._notice(),
      if (strip != null) ...[strip, const SizedBox(height: 24)],
    ];
    const padding = EdgeInsets.fromLTRB(20, 12, 20, 28);
    // Android's Back gesture returns from the answer to the setup.
    return PopScope(
      canPop: !answering,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => _showSetup = true);
      },
      child: Column(
        children: [
          Expanded(
            child: SafeArea(
              bottom: _workerRole,
              minimum: EdgeInsets.only(top: titleBar),
              child: answering
                  ? _answerPage(padding, header)
                  : ListView(
                      padding: padding,
                      children: [
                        ...header,
                        if (_workerRole) ...[
                          _workerPanel(),
                          const SizedBox(height: 28),
                        ] else
                          ..._setup(plan, workers, split),
                        _networkSection(),
                      ],
                    ),
            ),
          ),
          if (!_workerRole)
            _dock(
              viewport,
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface,
                  border: Border(top: BorderSide(color: colors.outlineVariant)),
                ),
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: _composer(
                    issue,
                    workers.length,
                    viewport.maxHeight >= 500 ? 4 : 1,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Keeps the message box on screen when the keyboard leaves little height.
  Widget _dock(BoxConstraints viewport, Widget child) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: viewport.maxHeight * 0.75),
    child: SingleChildScrollView(reverse: true, child: child),
  );

  /// Keeps lines of text at a comfortable reading length on large screens.
  Widget _measure(Widget child) => Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 820),
      child: child,
    ),
  );

  Widget _brand() => Row(
    children: [
      const OrchardMark(size: 34),
      const SizedBox(width: 11),
      Expanded(
        child: Text(
          'Orchard Mesh',
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
      IconButton(
        tooltip: 'Technical details',
        isSelected: _technical,
        onPressed: () => setState(() => _technical = !_technical),
        icon: const Icon(Icons.tune),
        selectedIcon: Icon(
          Icons.tune,
          color: Theme.of(context).colorScheme.primary,
        ),
        style: IconButton.styleFrom(
          backgroundColor: _technical
              ? Theme.of(context).colorScheme.surfaceContainerHigh
              : null,
        ),
      ),
    ],
  );

  Widget _rolePicker() => SegmentedButton<bool>(
    expandedInsets: EdgeInsets.zero,
    showSelectedIcon: false,
    segments: const [
      ButtonSegment(value: false, label: Text('Host')),
      ButtonSegment(value: true, label: Text('Worker')),
    ],
    selected: {_workerRole},
    onSelectionChanged: _busy
        ? null
        : (value) => _reconfigure(() {
            _workerRole = value.single;
            _error = null;
          }),
  );

  List<Widget> _notice() => [
    if (_error case final error?)
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: NoticeBar(
          message: _displayError(error),
          onDismiss: () => setState(() => _error = null),
        ),
      ),
  ];

  List<Widget> _setup(Placement? plan, List<_Peer> workers, _Split split) => [
    _modelSection(),
    const SizedBox(height: 24),
    _deviceSection(_autoPlacement ? plan : null, workers, split),
    const SizedBox(height: 24),
    if (_technical) ...[_advanced(plan), const SizedBox(height: 24)],
  ];

  Widget _welcome(double inset, List<Widget> leading) {
    final theme = Theme.of(context);
    final ready = _model != null;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: inset, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ...leading,
              Text(
                ready
                    ? 'What would you like to ask?'
                    : 'One model, all your devices',
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineMedium,
              ),
              const SizedBox(height: 10),
              Text(
                ready
                    ? 'Your message and the answer stay on your own devices.'
                    : 'Orchard Mesh shares a model between your computers, tablets and phones, so you can run one too big for any of them alone.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (!ready) ...[
                const SizedBox(height: 22),
                FilledButton(
                  onPressed: _busy ? null : _openModels,
                  child: const Text('Browse models'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _modelSection() {
    final theme = Theme.of(context);
    final info = _modelInfo;
    return Section(
      title: 'Model',
      children: [
        if (_model case final model?) ...[
          Text(
            model.split(Platform.pathSeparator).last,
            style: theme.textTheme.bodyMedium,
          ),
          if (info != null)
            Text(
              [
                formatBytes(info.bytes),
                if (_technical) ...[
                  layerCount(info.layers.length),
                  info.architecture,
                ],
              ].join(' · '),
              style: theme.textTheme.bodySmall,
            ),
        ] else
          Text(
            'Download one, or open a GGUF file you already have.',
            style: theme.textTheme.bodySmall,
          ),
        if (_readingModel)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: LinearProgressIndicator(
              semanticsLabel: 'Checking the model',
            ),
          ),
        if (_releasing || (_session != null && !_working))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _releasing
                  ? 'Freeing memory…'
                  : 'Loaded. Memory is freed after 5 minutes without use.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              onPressed: _busy ? null : _openModels,
              child: const Text('Model library'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _pickModel,
              child: const Text('Open file'),
            ),
            if (_session != null && !_working)
              TextButton(
                onPressed: _busy ? null : _unload,
                child: const Text('Unload'),
              ),
          ],
        ),
      ],
    );
  }

  _Split _split(Placement? automatic, List<_Peer> workers) {
    final layers = <String?, int>{};
    final info = _modelInfo;
    if (_runningLayers case final running?) {
      layers.addAll(running);
    } else if (automatic != null && !automatic.fits) {
      layers.addEntries(
        automatic.shares.map((share) => MapEntry(share.id, share.layers)),
      );
    } else if (info != null) {
      try {
        final split = describeLayerSplit(info, _runWeights(automatic, workers));
        for (final (index, peer) in workers.indexed) {
          layers[peer.pairing.pin] = split[index].layers;
        }
        layers[null] = split.last.layers;
      } on FormatException {
        // The composer reports which settings need attention.
      }
    }
    return (
      layers: layers,
      missing: _working ? 0 : automatic?.missingLayers ?? 0,
    );
  }

  /// Workers hold the first layers and the host the last, as tokens travel.
  Widget? _layerHeader(_Split split) {
    final theme = Theme.of(context);
    final devices = DeviceColors.of(context);
    final shares = <LayerShare>[
      for (final (index, peer) in _peers.indexed)
        (
          name: peer.pairing.name,
          layers: split.layers[peer.pairing.pin] ?? 0,
          color: devices.worker(index),
        ),
      (name: _workerName, layers: split.layers[null] ?? 0, color: devices.host),
      (name: 'No room', layers: split.missing, color: theme.colorScheme.error),
    ].where((share) => share.layers > 0).toList();
    if (shares.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayerStrip(
          shares: shares,
          running:
              _working &&
              (_stage == 'Processing prompt' || _stage == 'Generating'),
        ),
        const SizedBox(height: 10),
        ExcludeSemantics(
          child: Wrap(
            spacing: 20,
            runSpacing: 4,
            children: [
              for (final share in shares)
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '●  ',
                        style: TextStyle(color: share.color, fontSize: 10),
                      ),
                      TextSpan(
                        text: share.name,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontSize: 13,
                        ),
                      ),
                      TextSpan(
                        text: '  ${layerCount(share.layers)}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _deviceSection(
    Placement? automatic,
    List<_Peer> workers,
    _Split split,
  ) {
    final devices = DeviceColors.of(context);
    final layers = split.layers;
    return Section(
      title: 'Devices',
      trailing: TextButton.icon(
        onPressed: _busy || _peers.length >= 8 ? null : _addWorker,
        icon: const Icon(Icons.add, size: 18),
        label: Text(_pairing ? 'Looking…' : 'Add device'),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: _deviceRow(
            icon: Platform.isAndroid || Platform.isIOS
                ? Icons.smartphone
                : Icons.laptop,
            name: _workerName,
            color: devices.host,
            details: [
              'This device',
              if (_technical && _hostGBs > 0)
                '${_hostGBs.toStringAsFixed(1)} GB/s compute',
              if (_technical && _hostBackend != null)
                _backendLabel(_hostBackend!),
              if (_technical && _hostMemory > 0)
                '${formatBytes(deviceBudget(_hostMemory))} budget',
            ],
          ),
        ),
        for (final (index, peer) in _peers.indexed)
          _peerPanel(
            peer,
            color: devices.worker(index),
            layers: layers.isEmpty && split.missing == 0
                ? null
                : layers[peer.pairing.pin] ?? 0,
            manual: automatic == null,
            selectedForRun: _runningLayers != null && _runningLayers!.isNotEmpty
                ? (_runningLayers![peer.pairing.pin] ?? 0) > 0
                : workers.contains(peer),
          ),
        if (_peers.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Add another device to run bigger models.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (_technical) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: _busy ? null : _benchmarkAll,
              child: Text(_measuring ? 'Benchmarking…' : 'Benchmark devices'),
            ),
          ),
          if (_peers.length > 1)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Direct worker transfers'),
              subtitle: const Text(
                'Send intermediate results between adjacent LAN workers when possible.',
              ),
              value: _forward,
              onChanged: _busy
                  ? null
                  : (on) => _reconfigure(() => _forward = on),
            ),
        ],
      ],
    );
  }

  Widget _deviceRow({
    required IconData icon,
    required String name,
    required Color color,
    required List<String> details,
  }) {
    final theme = Theme.of(context);
    return Row(
      children: [
        ExcludeSemantics(
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: theme.textTheme.titleSmall),
              Text(details.join(' · '), style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }

  Widget _networkSection() {
    final theme = Theme.of(context);
    final network = _network;
    return Section(
      title: 'Direct network',
      children: [
        Text(
          _networking
              ? 'Setting up the network…'
              : network == null
              ? DirectNetwork.canCreate
                    ? 'Link devices without a router. Create a network here, then join it on the others.'
                    : 'Link devices without a router. Create a network on an Android or Windows device, then join it here.'
              : network.isHub
              ? 'Join this network on your other devices, then add them as usual.'
              : 'Joined. Add devices as usual.',
          style: theme.textTheme.bodySmall,
        ),
        if (network?.password case final password?) ...[
          const SizedBox(height: 10),
          Tray(
            padding: 14,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Name', style: theme.textTheme.bodySmall),
                SelectableText(
                  network!.name,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text('Password', style: theme.textTheme.bodySmall),
                SelectableText(password, style: theme.textTheme.titleMedium),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (network != null)
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _changeNetwork(() async {
                        await DirectNetwork.leave(network);
                        return null;
                      }),
                child: Text(network.isHub ? 'Close network' : 'Leave'),
              )
            else ...[
              if (DirectNetwork.canCreate)
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _changeNetwork(DirectNetwork.create),
                  child: const Text('Create network'),
                ),
              if (DirectNetwork.canJoin)
                OutlinedButton(
                  onPressed: _busy ? null : _joinNetwork,
                  child: const Text('Join network'),
                ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _changeNetwork(DirectNetwork.detect),
                child: const Text('Already joined'),
              ),
            ],
          ],
        ),
        if (DirectWifi.supported && network == null)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(DirectWifi.label),
            subtitle: _direct ? Text(DirectWifi.help) : null,
            value: _direct,
            onChanged: _busy ? null : (on) => setState(() => _direct = on),
          ),
      ],
    );
  }

  Widget _advanced(Placement? plan) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text(
      'Model settings',
      style: Theme.of(context).textTheme.titleMedium,
    ),
    childrenPadding: const EdgeInsets.only(top: 10, bottom: 8),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 12,
        runSpacing: 16,
        children: [
          _number(_context, 'Context tokens'),
          _number(_limit, 'Output tokens'),
          if (_peers.isNotEmpty && (!_autoPlacement || plan == null))
            _number(_hostWeight, 'Host weight', decimal: true),
        ],
      ),
      const SizedBox(height: 8),
      if (_model != null && !_readingModel)
        SwitchListTile(
          title: const Text('Automatic placement'),
          subtitle: Text(
            plan == null
                ? 'A memory estimate is unavailable for this setup.'
                : 'Use memory, measured compute speed and link performance to assign layers.',
          ),
          contentPadding: EdgeInsets.zero,
          value: _autoPlacement && plan != null,
          onChanged: _busy || plan == null
              ? null
              : (value) => _reconfigure(() => _autoPlacement = value),
        ),
      SwitchListTile(
        title: const Text('Raw prompt'),
        subtitle: const Text('Skip the model’s chat template.'),
        contentPadding: EdgeInsets.zero,
        value: _raw,
        onChanged: _busy ? null : (value) => setState(() => _raw = value),
      ),
    ],
  );

  Widget _number(
    TextEditingController controller,
    String label, {
    bool decimal = false,
  }) => SizedBox(
    width: 130,
    child: TextField(
      controller: controller,
      onChanged: (_) {
        setState(() {});
        if (controller != _limit) unawaited(_unload());
      },
      enabled: !_busy || _releasing,
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      decoration: InputDecoration(labelText: label),
    ),
  );

  Widget _peerPanel(
    _Peer peer, {
    required Color color,
    required int? layers,
    required bool manual,
    required bool selectedForRun,
  }) {
    final route = peer.selected;
    final result = peer.results[route];
    final link = route == null ? null : _linkLabel(peer, route);
    final status = !peer.active
        ? 'Paused'
        : peer.testing
        ? 'Checking connection…'
        : route == null
        ? 'Check connection'
        : !selectedForRun || layers == 0
        ? 'On standby'
        : _working && (_stage == 'Processing prompt' || _stage == 'Generating')
        ? 'Helping'
        : 'Ready';
    return ExpansionTile(
      key: ObjectKey(peer),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: _deviceRow(
        icon: _workerIcon(peer.pairing),
        name: peer.pairing.name,
        color: color,
        details: [
          status,
          if (link != null &&
              (_technical || link == 'Wi-Fi' || link == 'Ethernet'))
            link,
          if (_technical) ...[
            _backendLabel(peer.pairing.device),
            if (!peer.testing && result != null)
              '${result.p95.toStringAsFixed(1)} ms p95',
          ],
        ],
      ),
      children: [
        SwitchListTile(
          title: const Text('Use this device'),
          contentPadding: EdgeInsets.zero,
          value: peer.active,
          onChanged: _busy
              ? null
              : (active) => _reconfigure(() => peer.active = active),
        ),
        if (_technical) ...[
          if (peer.benchmarks[route] case final b?)
            Text(
              '${b.transferMBs.toStringAsFixed(1)} MB/s link'
              '${b.computeGBs > 0 ? ' · ${b.computeGBs.toStringAsFixed(1)} GB/s compute' : ''}',
            ),
          if (peer.availableMemory > 0)
            Text(
              '${formatBytes(deviceBudget(peer.availableMemory))} estimated compute budget',
            ),
          if (peer.active && manual)
            _number(peer.weight, 'Layer weight', decimal: true),
          for (final route in peer.routes)
            if (peer.results[route.address] case final result?)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${route.address} · ${route.interface} · ${result.median.toStringAsFixed(1)} ms median · ${result.p95.toStringAsFixed(1)} ms p95',
                ),
              ),
          if (peer.results.isNotEmpty) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey((peer.pairing.pin, route)),
              isExpanded: true,
              initialValue: route,
              decoration: const InputDecoration(labelText: 'Connection route'),
              items: [
                for (final address in peer.results.keys)
                  DropdownMenuItem(value: address, child: Text(address)),
              ],
              onChanged: _busy || peer.testing
                  ? null
                  : (value) => _reconfigure(() => peer.selected = value),
            ),
          ],
        ],
        if (peer.error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _technical
                  ? error
                  : 'Couldn’t reach this device. Keep Orchard Mesh open on both devices, then check the connection again.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton(
              onPressed: _busy || peer.testing ? null : () => _testRoutes(peer),
              child: Text(peer.testing ? 'Checking…' : 'Check connection'),
            ),
            if (_technical && !peer.direct)
              TextButton(
                onPressed: _busy || peer.testing ? null : () => _addRoute(peer),
                child: const Text('Add IP address'),
              ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      setState(() => _peers.remove(peer));
                      unawaited(
                        _unload().then((_) => DirectWifi.close(peer.pairing)),
                      );
                      peer.weight.dispose();
                    },
              child: const Text('Remove device'),
            ),
          ],
        ),
      ],
    );
  }

  void _stop() {
    setState(() {
      _stopRequested = true;
      _stage = 'Stopping';
    });
    cancelGeneration();
  }

  void _start() {
    if (Platform.isAndroid || Platform.isIOS) FocusScope.of(context).unfocus();
    unawaited(_run());
    setState(() {
      _showSetup = false;
      _follow = true;
    });
    _scrollToEnd();
  }

  void _scrollToEnd() {
    if (!_follow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _follow && _outputScroll.hasClients) {
        _outputScroll.jumpTo(_outputScroll.position.maxScrollExtent);
      }
    });
  }

  Widget _answerPage(EdgeInsets padding, [List<Widget> leading = const []]) =>
      NotificationListener<ScrollUpdateNotification>(
        key: _answerKey,
        onNotification: (update) {
          if (update.depth == 0) _follow = update.metrics.extentAfter < 24;
          return false;
        },
        child: SingleChildScrollView(
          controller: _outputScroll,
          child: _measure(
            Padding(
              padding: padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [...leading, _conversation()],
              ),
            ),
          ),
        ),
      );

  Widget _composer(String? issue, int workers, int maxLines) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canRun = !_busy && issue == null;
    final status = _working
        ? _displayStage
        : _pairing
        ? 'Connecting to device…'
        : issue ??
              (workers == 0
                  ? 'Ready on this device'
                  : 'Ready with $workers helping ${workers == 1 ? 'device' : 'devices'}');
    final action = _working
        ? FilledButton.icon(
            onPressed: _stopRequested ? null : _stop,
            style: FilledButton.styleFrom(
              backgroundColor: colors.onSurface,
              foregroundColor: colors.surface,
            ),
            icon: const Icon(Icons.stop_rounded, size: 18),
            label: const Text('Stop'),
          )
        : FilledButton.icon(
            onPressed: canRun ? _start : null,
            icon: const Icon(Icons.arrow_upward_rounded, size: 18),
            label: const Text('Run model'),
          );
    final statusText = Semantics(
      liveRegion: true,
      child: Text(status, style: theme.textTheme.bodySmall),
    );
    final desktop = !Platform.isAndroid && !Platform.isIOS;
    return DecoratedBox(
      key: _composerKey,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) {
                // Return sends on a computer. Shift-Return adds a line.
                if (!desktop ||
                    event is KeyUpEvent ||
                    event.logicalKey != LogicalKeyboardKey.enter ||
                    HardwareKeyboard.instance.isShiftPressed ||
                    _prompt.value.isComposingRangeValid) {
                  return KeyEventResult.ignored;
                }
                // A held key repeats. Only the first press sends.
                if (canRun && event is KeyDownEvent) _start();
                return KeyEventResult.handled;
              },
              child: TextField(
                controller: _prompt,
                onChanged: (_) => setState(() {}),
                minLines: 1,
                maxLines: maxLines,
                style: theme.textTheme.bodyLarge,
                decoration: const InputDecoration(
                  hintText: 'Message the model',
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
            LayoutBuilder(
              builder: (context, box) =>
                  box.maxWidth < 300 ||
                      MediaQuery.textScalerOf(context).scale(14) > 21
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [statusText, action],
                    )
                  : Row(
                      children: [
                        Expanded(child: statusText),
                        const SizedBox(width: 12),
                        action,
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _conversation() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(left: 48),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainer,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: SelectableText(
                  _asked ?? '',
                  style: theme.textTheme.bodyLarge,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        if (_working && _firstToken == null)
          const LinearProgressIndicator(semanticsLabel: 'Preparing the answer'),
        if (_output.isNotEmpty)
          SelectableText(_output, style: theme.textTheme.bodyLarge),
        if (!_working && _output.isEmpty && _stage == 'Complete')
          Text(
            'The model finished without writing anything. Try rewording your message.',
            style: theme.textTheme.bodyLarge,
          ),
        if (_output.isNotEmpty || (!_working && _stage != null)) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    [
                      _displayStage,
                      if (_tokenRate case final rate?)
                        '${rate.toStringAsFixed(1)} tokens/s',
                      if (!_working && _stage == 'Complete')
                        'The next message starts a new conversation',
                    ].join(' · '),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ),
              if (_output.isNotEmpty)
                IconButton(
                  tooltip: 'Copy answer',
                  onPressed: () => _copy(_output, 'Answer copied'),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                ),
            ],
          ),
        ],
        if (_technical && _stage != null) ...[
          const SizedBox(height: 16),
          Tray(
            child: Wrap(
              spacing: 28,
              runSpacing: 14,
              children: [
                _metric(
                  'Elapsed',
                  '${(_elapsed.inMilliseconds / 1000).toStringAsFixed(1)} s',
                ),
                _metric(
                  'First token',
                  _firstToken == null
                      ? '—'
                      : '${_firstToken!.toStringAsFixed(2)} s',
                ),
                _metric('Tokens/s', _tokenRate?.toStringAsFixed(1) ?? '—'),
                _metric('Tokens', '$_tokens'),
                if (_stats case final stats?) ...[
                  _metric('RPC calls', '${stats.requests}'),
                  _metric('Combined requests', '${stats.combinedAllocations}'),
                  _metric('Graph reuses', '${stats.graphReuses}'),
                  _metric(
                    'Direct copies',
                    '${stats.directCopies} · ${formatBytes(stats.directBytes)}',
                  ),
                  if (stats.retries > 0)
                    _metric('Host fallbacks', '${stats.retries}'),
                ],
                if (_decodeStats case final decode?)
                  if (_tokens > 1) ...[
                    _metric(
                      'RPC replies/token',
                      (decode.replies / (_tokens - 1)).toStringAsFixed(1),
                    ),
                    _metric(
                      'RPC reply time¹',
                      '${decode.responseMs.toStringAsFixed(1)} ms',
                    ),
                  ],
              ],
            ),
          ),
          if (_decodeStats != null && _tokens > 1)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '¹ Summed across workers during generation. Includes remote compute and overlapping requests.',
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ],
    );
  }

  Widget _metric(String label, String value) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodySmall),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _workerPanel() => WorkerView(
    name: _workerName,
    worker: _worker,
    memory: _workerMemory,
    changing: _changingWorker,
    technical: _technical,
    onRename: _renameWorker,
    onToggle: _toggleWorker,
    onCopy: (code) => _copy(code, 'Pairing number copied'),
  );

  String get _displayStage {
    final stage = _stage ?? 'Starting…';
    if (_technical) return stage;
    if (stage.startsWith('Loading model weights')) {
      return stage.replaceFirst('Loading model weights', 'Loading model');
    }
    return switch (stage) {
      'Starting local inference' => 'Starting on this device…',
      'Connecting to workers' => 'Connecting to devices…',
      'Processing prompt' => 'Reading your message…',
      'Generating' => 'Writing an answer…',
      'Complete' => 'Done',
      'Run failed' => 'Couldn’t finish',
      _ => stage,
    };
  }

  String _displayError(String error) {
    if (_technical) return error;
    if (error.contains('unsupported chat template')) {
      return 'This model needs a custom message format. Try another model or see Raw prompt in Technical details.';
    }
    if (error.contains('exceed') && error.contains('context')) {
      return 'Your message is too long for this model. Try a shorter message.';
    }
    if (error.startsWith('SocketException') ||
        error.startsWith('HandshakeException') ||
        error.startsWith('Could not connect to worker')) {
      return 'Couldn’t connect. Keep Orchard Mesh open on both devices and check they’re on the same network.';
    }
    return error;
  }

  Future<void> _copy(String value, String confirmation) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) {
      // Keep the confirmation clear of the message box.
      final box = _composerKey.currentContext?.size?.height ?? 0;
      final width = MediaQuery.sizeOf(context).width;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(confirmation),
          duration: const Duration(seconds: 2),
          margin: EdgeInsets.fromLTRB(
            width > 380 ? width - 360 : 20,
            0,
            20,
            box == 0 ? 20 : box + 32,
          ),
        ),
      );
    }
  }
}

String _cleanLabel(String value, String fallback, int limit) {
  final clean = value.replaceAll(RegExp(r'[\x00-\x1f]'), ' ').trim();
  if (clean.isEmpty) return fallback;
  if (clean.length <= limit) return clean;
  final lastUnit = clean.codeUnitAt(limit - 1);
  return clean.substring(0, (lastUnit & 0xfc00) == 0xd800 ? limit - 1 : limit);
}

String _backendLabel(String device) =>
    device.startsWith('MTL') ? 'Metal' : device;

IconData _workerIcon(Pairing pairing) {
  final name = pairing.name.trim().toLowerCase();
  return switch (pairing.platform) {
    'android' when name.startsWith('pixel tablet') => Icons.tablet_android,
    'android' when name.startsWith('pixel ') => Icons.phone_android,
    'android' => Icons.android,
    'ios' when name.startsWith('ipad') => Icons.tablet_mac,
    'ios' when name.startsWith('iphone') => Icons.phone_iphone,
    'macos' || 'windows' || 'linux' => Icons.computer_outlined,
    _ => Icons.devices_outlined,
  };
}

String _linkLabel(_Peer peer, String address) {
  if (peer.direct) return DirectWifi.label;
  if (address.startsWith('127.')) return 'Forwarded link';
  final interface = peer.routes
      .where((route) => route.address == address)
      .firstOrNull
      ?.interface;
  if (interface != null &&
      (interface.startsWith('wlan') ||
          (interface == 'en0' && peer.pairing.platform == 'ios'))) {
    return 'Wi-Fi';
  }
  if (interface?.startsWith('eth') == true) return 'Ethernet';
  return 'Local network';
}

String _message(Object error) {
  return switch (error) {
    FormatException(:final message) => message,
    SocketException(:final message) => message,
    _ => error.toString(),
  };
}

class _InputDialog extends StatefulWidget {
  const _InputDialog({
    required this.title,
    required this.label,
    required this.description,
    required this.action,
    required this.numericCode,
    required this.initial,
  });
  final String title;
  final String label;
  final String description;
  final String action;
  final bool numericCode;
  final String initial;

  @override
  State<_InputDialog> createState() => _InputDialogState();
}

class _InputDialogState extends State<_InputDialog> {
  late final _input = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool get _canSubmit => !widget.numericCode || _input.text.length == 6;

  void _done() => Navigator.pop(context, _input.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    constraints: const BoxConstraints(maxWidth: 440),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.description),
        const SizedBox(height: 16),
        TextField(
          autofocus: true,
          controller: _input,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: widget.numericCode
              ? TextInputType.number
              : TextInputType.text,
          inputFormatters: widget.numericCode
              ? [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ]
              : null,
          onChanged: widget.numericCode ? (_) => setState(() {}) : null,
          textAlign: widget.numericCode ? TextAlign.center : TextAlign.start,
          style: widget.numericCode
              ? Theme.of(context).textTheme.headlineMedium?.copyWith(
                  letterSpacing: 10,
                  fontFeatures: const [FontFeature.tabularFigures()],
                )
              : null,
          decoration: InputDecoration(labelText: widget.label),
          onSubmitted: (_) {
            if (_canSubmit) _done();
          },
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _canSubmit ? _done : null,
        child: Text(widget.action),
      ),
    ],
  );
}
