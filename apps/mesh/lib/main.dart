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

enum _Page {
  chat('Chat', Icons.chat_bubble_rounded),
  models('Models', Icons.layers_rounded),
  devices('Devices', Icons.devices_rounded),
  worker('Worker', Icons.memory_rounded),
  settings('Settings', Icons.tune_rounded);

  const _Page(this.label, this.icon);
  final String label;
  final IconData icon;
}

const _emptyPrompt = 'Type a message';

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
  final _promptFocus = FocusNode();
  final _context = TextEditingController(text: '2048');
  final _limit = TextEditingController(text: '1024');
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
  _Page _page = _Page.chat;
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

  /// Whether new text keeps the view at the end of the answer.
  bool _follow = true;

  // Shared by all layouts, so resizing keeps the scroll position and typing.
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
    unawaited(_loadMemory());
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
    _promptFocus.dispose();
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
      if (available > 0) _hostMemory = available;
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
      label: 'Pairing number',
      description: _direct
          ? DirectWifi.help
          : 'On the other device, open Orchard Mesh, choose Worker, and tap Start worker. Enter the number shown there.',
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

  Future<void> _loadMemory() async {
    try {
      final available = await Isolate.run(availableComputeMemory);
      if (mounted && _hostMemory == 0) setState(() => _hostMemory = available);
    } catch (_) {
      // The size of a model still shows without a memory estimate.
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
      title: 'Device name',
      label: 'Name',
      description: 'Your other devices show this name.',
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
        // A device either runs a model or lends itself, never both at once.
        await _unload();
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
    if (_worker != null) {
      return 'This device is a worker now. Stop the worker to chat here.';
    }
    if (_model == null) return 'Choose a model to get started';
    if (_readingModel) return 'Checking the model…';
    final context = int.tryParse(_context.text.trim()) ?? 0;
    final limit = int.tryParse(_limit.text.trim()) ?? 0;
    if (context < 256 || context > 32768 || limit < 1 || limit >= context) {
      return 'In Settings, set context to 256–32768 and output below it.';
    }
    if (automatic != null && !automatic.fits) {
      return 'This model may need more memory. Add a device or choose a smaller model.';
    }
    for (final peer in workers) {
      if (peer.testing) {
        return 'Checking the connection to ${peer.pairing.name}…';
      }
      if (peer.selected == null) {
        return 'Check the connection to ${peer.pairing.name} in Devices.';
      }
    }
    try {
      _runWeights(automatic, workers);
    } on FormatException catch (error) {
      return '${error.message} Change it in Settings.';
    }
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty) return _emptyPrompt;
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
            setState(
              () => _stage = cancelled
                  ? 'Stopped'
                  : _tokens >= limit
                  ? 'Length limit'
                  : 'Complete',
            );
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

  void _go(_Page page) {
    if (page == _page) return;
    setState(() => _page = page);
    if (page == _Page.chat) _scrollToEnd();
  }

  @override
  Widget build(BuildContext context) {
    final plan = _placement();
    final automatic = _autoPlacement ? plan : null;
    final participants = _participants(automatic);
    final issue = _working ? null : _runIssue(automatic, participants);
    final split = _split(automatic, participants);
    // The Mac window has no title bar of its own, so leave room for its buttons.
    final titleBar = Platform.isMacOS ? 28.0 : 0.0;
    final screen = MediaQuery.sizeOf(context);
    final wide = screen.width >= 800;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final low = screen.height < 420;
    Widget page(BoxConstraints viewport) => switch (_page) {
      _Page.chat => _chat(viewport, participants, issue, split),
      _Page.models => _modelsPage(automatic),
      _Page.devices => _devicesPage(automatic, participants, split),
      _Page.worker => _workerPage(),
      _Page.settings => _settingsPage(plan),
    };
    final content = SafeArea(
      left: !wide,
      bottom: wide,
      minimum: EdgeInsets.only(top: titleBar),
      child: LayoutBuilder(builder: (context, viewport) => page(viewport)),
    );
    // Android's Back gesture returns to the chat before it leaves the app.
    return PopScope(
      canPop: _page == _Page.chat,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _go(_Page.chat);
      },
      child: Scaffold(
        bottomNavigationBar: wide || (typing && _page == _Page.chat)
            ? null
            : DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
                child: NavigationBar(
                  height: low ? 48 : 66,
                  labelBehavior: low
                      ? NavigationDestinationLabelBehavior.alwaysHide
                      : null,
                  selectedIndex: _page.index,
                  onDestinationSelected: (index) => _go(_Page.values[index]),
                  destinations: [
                    for (final page in _Page.values)
                      NavigationDestination(
                        icon: Semantics(
                          label: _isActive(page) ? 'Running' : null,
                          child: Badge(
                            isLabelVisible: _isActive(page),
                            smallSize: 8,
                            offset: const Offset(8, -3),
                            backgroundColor: DeviceColors.of(context).worker(0),
                            child: Icon(page.icon),
                          ),
                        ),
                        label: page.label,
                      ),
                  ],
                ),
              ),
        body: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sidebar(titleBar, screen),
                  Expanded(child: content),
                ],
              )
            : content,
      ),
    );
  }

  bool _isActive(_Page page) => switch (page) {
    _Page.chat => _working,
    _Page.worker => _worker != null,
    _ => false,
  };

  Widget _sidebar(double titleBar, Size screen) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final devices = DeviceColors.of(context);
    final roomy =
        screen.height >= 640 &&
        MediaQuery.textScalerOf(context).scale(14) <= 19;
    Widget device(String name, Color color, bool on) => Padding(
      padding: const EdgeInsets.only(top: 9),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: on ? color : color.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2.5),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
    return Container(
      width: 236 + MediaQuery.paddingOf(context).left,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(right: BorderSide(color: colors.outlineVariant)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          right: false,
          minimum: EdgeInsets.only(top: titleBar),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  key: const ValueKey('sidebar'),
                  padding: const EdgeInsets.fromLTRB(14, 18, 14, 14),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 22),
                      child: Row(
                        children: [
                          const OrchardMark(size: 30),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Text(
                              'Orchard Mesh',
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontSize: 17,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final page in _Page.values)
                      NavItem(
                        icon: page.icon,
                        label: page.label,
                        selected: page == _page,
                        active: _isActive(page),
                        onTap: () => _go(page),
                      ),
                  ],
                ),
              ),
              if (roomy)
                InkWell(
                  onTap: () => _go(_Page.devices),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(26, 14, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _peers.isEmpty
                              ? 'Running on'
                              : 'Your ${_peers.length + 1} devices',
                          style: theme.textTheme.labelMedium,
                        ),
                        device(_workerName, devices.host, true),
                        for (final (index, peer) in _peers.take(5).indexed)
                          device(
                            peer.pairing.name,
                            devices.worker(index),
                            peer.active && peer.selected != null,
                          ),
                        if (_peers.length > 5)
                          Padding(
                            padding: const EdgeInsets.only(top: 9, left: 18),
                            child: Text(
                              '${_peers.length - 5} more',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _notice() => [
    if (_error case final error?)
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: NoticeBar(
          message: _displayError(error),
          onDismiss: () => setState(() => _error = null),
        ),
      ),
  ];

  /// Says why the controls on a page cannot be used for now.
  List<Widget> _locked() => [
    if (_worker != null || _working)
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Tray(
          padding: 14,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _working
                      ? 'You can change this when the answer is finished.'
                      : 'This device is a worker now. Stop the worker to change this.',
                ),
              ),
              TextButton(
                onPressed: () => _go(_working ? _Page.chat : _Page.worker),
                child: Text(_working ? 'Open chat' : 'Open worker'),
              ),
            ],
          ),
        ),
      ),
  ];

  // Chat

  Widget _chat(
    BoxConstraints viewport,
    List<_Peer> workers,
    String? issue,
    _Split split,
  ) {
    // Without room to spare, everything but the message box scrolls together.
    final roomy =
        viewport.maxHeight >= 440 &&
        MediaQuery.textScalerOf(context).scale(14) <= 19;
    final inset = viewport.maxWidth >= 600 ? 32.0 : 16.0;
    final top = [
      _chatHeader(),
      if (_layerHeader(split) case final strip?)
        Padding(padding: const EdgeInsets.fromLTRB(4, 8, 4, 0), child: strip),
      const SizedBox(height: 14),
      if (!roomy) ..._notice(),
    ];
    return Column(
      children: [
        if (roomy)
          _measure(
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: top,
              ),
            ),
          ),
        Expanded(
          child: _asked == null
              ? _welcome(inset, roomy ? const [] : top)
              : _answerPage(
                  EdgeInsets.symmetric(horizontal: inset + 4, vertical: 12),
                  roomy ? const [] : top,
                ),
        ),
        // Keeps the message box on screen when the keyboard leaves little room.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: viewport.maxHeight * 0.75),
          child: SingleChildScrollView(
            reverse: true,
            child: _measure(
              Padding(
                padding: EdgeInsets.fromLTRB(inset, 4, inset, roomy ? 14 : 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (roomy) ..._notice(),
                    _composer(issue, workers.length, roomy ? 6 : 1),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Keeps lines of text at a comfortable reading length on large screens.
  Widget _measure(Widget child) => Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 820),
      child: child,
    ),
  );

  String get _modelName => _model!
      .split(Platform.pathSeparator)
      .last
      .replaceFirst(RegExp(r'\.gguf$', caseSensitive: false), '');

  Widget _chatHeader() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: 'Change model',
                child: TextButton(
                  onPressed: () => _go(_Page.models),
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onSurface,
                    padding: const EdgeInsets.fromLTRB(4, 8, 10, 8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          _model == null ? 'No model yet' : _modelName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_asked != null && !_working)
            IconButton(
              tooltip: 'New message',
              onPressed: () => setState(() {
                _asked = null;
                _output = '';
                _stage = null;
              }),
              icon: const Icon(Icons.edit_square, size: 20),
            ),
        ],
      ),
    );
  }

  static const _ideas = [
    (
      Icons.wb_twilight_rounded,
      'Explain simply why the sky turns red at sunset',
    ),
    (
      Icons.auto_stories_rounded,
      'Write a short story about a lighthouse keeper',
    ),
    (Icons.checklist_rounded, 'Make a packing list for a weekend in the hills'),
  ];

  Widget _welcome(double inset, List<Widget> leading) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ready = _model != null;
    Widget row(
      IconData icon,
      String title,
      String? detail,
      VoidCallback? tap,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Panel(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        onTap: tap,
        child: Row(
          children: [
            Glyph(icon, size: detail == null ? 34 : 42),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: detail == null
                        ? theme.textTheme.bodyMedium
                        : theme.textTheme.titleMedium,
                  ),
                  if (detail != null)
                    Text(detail, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              detail == null
                  ? Icons.north_west_rounded
                  : Icons.chevron_right_rounded,
              size: detail == null ? 16 : 20,
              color: colors.outline,
            ),
          ],
        ),
      ),
    );
    return Center(
      child: SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.symmetric(horizontal: inset, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...leading,
              if (!ready) ...[
                _meshMap(const {}, () => _go(_Page.devices)),
                const SizedBox(height: 32),
              ],
              Text(
                ready ? 'What’s on your mind?' : 'One model, all your devices',
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineMedium,
              ),
              const SizedBox(height: 10),
              Text(
                ready
                    ? 'Your message and the answer stay on your own devices.'
                    : 'Share models that are too big for one device.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 28),
              if (ready)
                for (final (icon, idea) in _ideas)
                  row(icon, idea, null, () {
                    _prompt.value = TextEditingValue(
                      text: idea,
                      selection: TextSelection.collapsed(offset: idea.length),
                    );
                    setState(() {});
                    _promptFocus.requestFocus();
                  })
              else ...[
                row(
                  Icons.layers_rounded,
                  'Choose a model',
                  'Download one or open a file you have',
                  () => _go(_Page.models),
                ),
                row(
                  Icons.add_link_rounded,
                  _peers.isEmpty ? 'Add a device' : 'Add another device',
                  'Optional, for bigger models',
                  () => _go(_Page.devices),
                ),
              ],
            ],
          ),
        ),
      ),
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

  bool get _finished =>
      !_working && (_stage == 'Complete' || _stage == 'Length limit');

  bool get _thinking =>
      _working && (_stage == 'Processing prompt' || _stage == 'Generating');

  /// Workers hold the first layers and the host the last, as tokens travel.
  List<LayerShare> _shares(_Split split) {
    final devices = DeviceColors.of(context);
    return [
      for (final (index, peer) in _peers.indexed)
        (
          name: peer.pairing.name,
          layers: split.layers[peer.pairing.pin] ?? 0,
          color: devices.worker(index),
        ),
      (name: _workerName, layers: split.layers[null] ?? 0, color: devices.host),
      (
        name: 'No room',
        layers: split.missing,
        color: Theme.of(context).colorScheme.error,
      ),
    ].where((share) => share.layers > 0).toList();
  }

  Widget _legend(List<LayerShare> shares) {
    final theme = Theme.of(context);
    return ExcludeSemantics(
      child: Wrap(
        spacing: 18,
        runSpacing: 4,
        children: [
          for (final share in shares)
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '●  ',
                    style: TextStyle(color: share.color, fontSize: 9),
                  ),
                  TextSpan(
                    text: share.name,
                    style: theme.textTheme.labelLarge?.copyWith(fontSize: 12.5),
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
    );
  }

  /// How the model is shared. One device alone needs no picture.
  Widget? _layerHeader(_Split split) {
    final shares = _shares(split);
    if (shares.length < 2 && split.missing == 0) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayerStrip(shares: shares, running: _thinking, height: 12),
        const SizedBox(height: 8),
        _legend(shares),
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
    setState(() => _follow = true);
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

  Widget _answerPage(EdgeInsets padding, List<Widget> leading) =>
      NotificationListener<ScrollUpdateNotification>(
        key: _answerKey,
        onNotification: (update) {
          if (update.depth == 0) _follow = update.metrics.extentAfter < 24;
          return false;
        },
        child: SingleChildScrollView(
          key: const PageStorageKey('answer'),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
    final sharing = workers == 0
        ? 'Running on this device only'
        : 'Shared with ${workers == 1 ? 'one other device' : '$workers other devices'}';
    final status = _working
        // The conversation shows the stage until the answer begins.
        ? _firstToken == null
              ? sharing
              : _displayStage
        : _pairing
        ? 'Connecting to device…'
        : _measuring
        ? 'Measuring your devices…'
        : _networking
        ? 'Setting up the network…'
        : _releasing
        ? 'Freeing memory…'
        : issue != null && issue != _emptyPrompt
        ? issue
        : _finished && _output.isNotEmpty
        ? 'The model won’t remember this answer in your next message'
        : sharing;
    final action = _working
        ? IconButton.filled(
            tooltip: 'Stop',
            onPressed: _stopRequested ? null : _stop,
            style: IconButton.styleFrom(
              backgroundColor: colors.onSurface,
              foregroundColor: colors.surface,
            ),
            icon: const Icon(Icons.stop_rounded, size: 22),
          )
        : IconButton.filled(
            tooltip: 'Send message',
            onPressed: canRun ? _start : null,
            icon: const Icon(Icons.arrow_upward_rounded, size: 22),
          );
    final desktop = !Platform.isAndroid && !Platform.isIOS;
    return Column(
      key: _composerKey,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListenableBuilder(
          listenable: _promptFocus,
          builder: (context, child) => DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: _promptFocus.hasFocus
                    ? colors.primary.withValues(alpha: 0.6)
                    : colors.outlineVariant,
                width: 1.5,
              ),
              boxShadow: theme.brightness == Brightness.dark
                  ? null
                  : const [
                      BoxShadow(
                        color: Color(0x1210301c),
                        blurRadius: 24,
                        spreadRadius: -8,
                        offset: Offset(0, 8),
                      ),
                    ],
            ),
            child: child,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 6, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Focus(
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
                      focusNode: _promptFocus,
                      onTapOutside: desktop
                          ? null
                          : (_) => _promptFocus.unfocus(),
                      onChanged: (_) => setState(() {}),
                      minLines: 1,
                      maxLines: maxLines,
                      style: theme.textTheme.bodyLarge,
                      decoration: InputDecoration(
                        hintText: 'Message the model',
                        hintStyle: theme.textTheme.bodyLarge?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                        filled: false,
                        isDense: true,
                        visualDensity: VisualDensity.standard,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                action,
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text(
            status,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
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
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(20),
                  topRight: Radius.circular(20),
                  bottomLeft: Radius.circular(20),
                  bottomRight: Radius.circular(6),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                child: SelectableText(
                  _asked ?? '',
                  style: theme.textTheme.bodyLarge,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 28),
        if (_working && _firstToken == null)
          Row(
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  semanticsLabel: 'Preparing the answer',
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  _displayStage,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        if (_output.isNotEmpty)
          SelectableText(
            _output.trimLeft(),
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.65),
          ),
        if (_output.isEmpty && _finished)
          Text(
            'The model finished without writing anything. Try rewording your message.',
            style: theme.textTheme.bodyLarge,
          ),
        if (!_working && _stage != null) ...[
          const SizedBox(height: 14),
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
                    ].join(' · '),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ),
              if (_output.isNotEmpty)
                IconButton(
                  tooltip: 'Copy answer',
                  onPressed: () => _copy(_output, 'Answer copied'),
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
            ],
          ),
        ],
        if (_technical && _stage != null) ...[
          const SizedBox(height: 20),
          Panel(
            child: Wrap(
              spacing: 32,
              runSpacing: 16,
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
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.titleLarge?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  // Models

  Widget _modelsPage(Placement? automatic) {
    final theme = Theme.of(context);
    final info = _modelInfo;
    final helpers = _peers.where((peer) => peer.active);
    final helped = helpers.fold(
      0,
      (sum, peer) => sum + deviceBudget(peer.availableMemory),
    );
    final fit = automatic == null
        ? null
        : automatic.fits
        ? automatic.shares.length > 1
              ? 'Fits across ${automatic.shares.length} devices'
              : 'Fits on this device'
        : 'Needs more memory. Add a device or choose a smaller model.';
    return PageLayout(
      key: const ValueKey('models'),
      title: 'Models',
      subtitle: 'Saved on this device, so they work without the internet.',
      action: OutlinedButton.icon(
        onPressed: _busy ? null : _pickModel,
        icon: const Icon(Icons.folder_open_rounded, size: 18),
        label: const Text('Open file'),
      ),
      children: [
        ..._notice(),
        ..._locked(),
        if (_model != null) ...[
          Panel(
            selected: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Glyph(Icons.layers_rounded),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_modelName, style: theme.textTheme.titleLarge),
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (info != null) ...[
                                formatBytes(info.bytes),
                                layerCount(info.layers.length),
                                if (_technical) info.architecture,
                              ],
                              ?fit,
                            ].join(' · '),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_readingModel)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: LinearProgressIndicator(
                      semanticsLabel: 'Checking the model',
                    ),
                  ),
                if (_releasing || (_session != null && !_working)) ...[
                  const SizedBox(height: 14),
                  Text(
                    _releasing
                        ? 'Freeing memory…'
                        : 'Loaded and ready. Its memory is freed after 5 minutes without use.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: () => _go(_Page.chat),
                      child: const Text('Start chatting'),
                    ),
                    if (_session != null && !_working)
                      OutlinedButton(
                        onPressed: _busy ? null : _unload,
                        child: const Text('Free memory'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const GroupTitle('Library'),
        ],
        ModelCatalog(
          library: _models,
          technical: _technical,
          current: _model,
          budget: _hostMemory <= 0 ? 0 : deviceBudget(_hostMemory) + helped,
          helped: helped > 0,
          offline: Platform.isAndroid && _network?.isHub == false,
          onUse: _busy ? null : _selectModel,
        ),
      ],
    );
  }

  // Devices

  IconData get _hostIcon => !Platform.isAndroid && !Platform.isIOS
      ? Icons.laptop_mac_rounded
      : MediaQuery.sizeOf(context).shortestSide >= 600
      ? Icons.tablet_mac_rounded
      : Icons.smartphone_rounded;

  Widget _meshMap(Map<String?, int> layers, VoidCallback? onAdd) {
    final devices = DeviceColors.of(context);
    String detail(String? id, String other) => switch (layers[id]) {
      final int count when count > 0 => layerCount(count),
      _ => other,
    };
    return MeshMap(
      running: _thinking,
      ghost: _peers.isEmpty,
      onAdd: onAdd,
      nodes: [
        for (final (index, peer) in _peers.indexed)
          (
            name: peer.pairing.name,
            detail: detail(peer.pairing.pin, 'On standby'),
            icon: _workerIcon(peer.pairing),
            color: devices.worker(index),
          ),
        (
          name: _workerName,
          detail: detail(null, 'This device'),
          icon: _hostIcon,
          color: devices.host,
        ),
      ],
    );
  }

  Widget _devicesPage(Placement? automatic, List<_Peer> workers, _Split split) {
    final theme = Theme.of(context);
    final devices = DeviceColors.of(context);
    final layers = split.layers;
    final shares = _shares(split);
    final details = [
      if (_hostBackend case final backend?) _backendLabel(backend),
      if (_hostMemory > 0)
        '${formatBytes(deviceBudget(_hostMemory))} for models',
      if (_technical && _hostGBs > 0)
        '${_hostGBs.toStringAsFixed(1)} GB/s compute',
    ];
    return PageLayout(
      key: const ValueKey('devices'),
      title: 'Devices',
      subtitle: 'Each one holds part of the model, so together they fit more.',
      action: FilledButton.icon(
        onPressed: _busy || _peers.length >= 8 ? null : _addWorker,
        icon: const Icon(Icons.add_rounded, size: 19),
        label: Text(_pairing ? 'Looking…' : 'Add device'),
      ),
      children: [
        ..._notice(),
        ..._locked(),
        Panel(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _meshMap(layers, _busy ? null : _addWorker),
              if (shares.isNotEmpty) ...[
                const SizedBox(height: 26),
                LayerStrip(shares: shares, running: _thinking, height: 22),
                // The map names each device while it has room for labels.
                if (_peers.length > 2 || split.missing > 0) ...[
                  const SizedBox(height: 12),
                  _legend(shares),
                ],
              ],
              const SizedBox(height: 16),
              Text(
                split.missing > 0
                    ? 'There’s no room for ${layerCount(split.missing)}. Add a device or choose a smaller model.'
                    : _peers.isEmpty
                    ? 'On another device, open Worker and tap Start worker. Then add it here.'
                    : _modelInfo == null
                    ? 'Choose a model to see how it’s shared.'
                    : shares.length > 1
                    ? 'Every word of an answer passes through these devices in this order.'
                    : 'This model runs best on one device, so the others are on standby.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Panel(
          child: _deviceRow(
            icon: _hostIcon,
            name: _workerName,
            color: devices.host,
            details: ['This device', ...details],
          ),
        ),
        for (final (index, peer) in _peers.indexed)
          Padding(
            key: ObjectKey(peer),
            padding: const EdgeInsets.only(top: 12),
            child: _peerPanel(
              peer,
              color: devices.worker(index),
              layers: layers.isEmpty && split.missing == 0
                  ? null
                  : layers[peer.pairing.pin] ?? 0,
              manual: automatic == null,
              selectedForRun:
                  _runningLayers != null && _runningLayers!.isNotEmpty
                  ? (_runningLayers![peer.pairing.pin] ?? 0) > 0
                  : workers.contains(peer),
            ),
          ),
        if (_technical) ...[
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_peers.length > 1)
                  Toggle(
                    title: const Text('Direct worker transfers'),
                    subtitle: const Text(
                      'Send intermediate results between adjacent LAN workers when possible.',
                    ),
                    value: _forward,
                    onChanged: _busy
                        ? null
                        : (on) => _reconfigure(() => _forward = on),
                  ),
                OutlinedButton(
                  onPressed: _busy ? null : _benchmarkAll,
                  child: Text(
                    _measuring ? 'Benchmarking…' : 'Benchmark devices',
                  ),
                ),
              ],
            ),
          ),
        ],
        const GroupTitle('Without a router'),
        _networkCard(),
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
        Glyph(icon, color: color),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: theme.textTheme.titleMedium),
              const SizedBox(height: 1),
              Text(details.join(' · '), style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }

  Widget _peerPanel(
    _Peer peer, {
    required Color color,
    required int? layers,
    required bool manual,
    required bool selectedForRun,
  }) {
    final theme = Theme.of(context);
    final route = peer.selected;
    final result = peer.results[route];
    final link = route == null ? null : _linkLabel(peer, route);
    final status = !peer.active
        ? 'Paused'
        : peer.testing
        ? 'Checking connection…'
        : route == null
        ? 'Not connected'
        : !selectedForRun || layers == 0
        ? 'On standby'
        : _thinking
        ? 'Helping'
        : 'Ready';
    return Panel(
      padding: EdgeInsets.zero,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.fromLTRB(20, 10, 18, 10),
        childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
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
            if (peer.availableMemory > 0)
              '${formatBytes(deviceBudget(peer.availableMemory))} for models',
            if (_technical) ...[
              _backendLabel(peer.pairing.device),
              if (!peer.testing && result != null)
                '${result.p95.toStringAsFixed(1)} ms p95',
            ],
          ],
        ),
        children: [
          Toggle(
            title: const Text('Use this device'),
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
            for (final route in peer.routes)
              if (peer.results[route.address] case final result?)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${route.address} · ${route.interface} · ${result.median.toStringAsFixed(1)} ms median · ${result.p95.toStringAsFixed(1)} ms p95',
                  ),
                ),
            if (peer.active && manual) ...[
              const SizedBox(height: 14),
              _number(peer.weight, 'Layer weight', decimal: true),
            ],
            if (peer.results.isNotEmpty) ...[
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                key: ValueKey((peer.pairing.pin, route)),
                isExpanded: true,
                initialValue: route,
                decoration: const InputDecoration(
                  labelText: 'Connection route',
                ),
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
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy || peer.testing
                    ? null
                    : () => _testRoutes(peer),
                child: Text(peer.testing ? 'Checking…' : 'Check connection'),
              ),
              if (_technical && !peer.direct)
                TextButton(
                  onPressed: _busy || peer.testing
                      ? null
                      : () => _addRoute(peer),
                  child: const Text('Add IP address'),
                ),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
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
      ),
    );
  }

  Widget _networkCard() {
    final theme = Theme.of(context);
    final network = _network;
    Widget credential(String label, String value) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodySmall),
        const SizedBox(height: 2),
        SelectableText(value, style: theme.textTheme.titleLarge),
      ],
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Glyph(Icons.wifi_tethering_rounded),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      network?.name ?? 'Direct network',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 1),
                    Text(
                      _worker != null && network == null
                          ? 'Stop the worker to change how this device connects.'
                          : _networking
                          ? 'Setting up the network…'
                          : network == null
                          ? DirectNetwork.canCreate
                                ? 'Create a private Wi-Fi network here, then join it on your other devices.'
                                : 'Create a network on an Android or Windows device, then join it here.'
                          : network.isHub
                          ? 'Join this network on your other devices, then add them as usual.'
                          : 'Joined. Add devices as usual.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (network?.password case final password?) ...[
            const SizedBox(height: 16),
            Tray(
              child: Wrap(
                spacing: 36,
                runSpacing: 12,
                children: [
                  credential('Network name', network!.name),
                  credential('Password', password),
                ],
              ),
            ),
          ],
          if (_worker == null || network != null) ...[
            const SizedBox(height: 16),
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
                    child: const Text('Find joined network'),
                  ),
                ],
              ],
            ),
          ],
          if (DirectWifi.supported && network == null && _worker == null) ...[
            const Divider(height: 28),
            Toggle(
              title: Text(DirectWifi.label),
              subtitle: Text(DirectWifi.help),
              value: _direct,
              onChanged: _busy ? null : (on) => setState(() => _direct = on),
            ),
          ],
        ],
      ),
    );
  }

  // Worker

  Widget _workerPage() => PageLayout(
    key: const ValueKey('worker'),
    title: 'Worker',
    subtitle: 'Lend this device’s memory and processor to another device.',
    children: [
      ..._notice(),
      WorkerView(
        name: _workerName,
        worker: _worker,
        memory: _workerMemory,
        changing: _changingWorker,
        technical: _technical,
        onRename: _renameWorker,
        onToggle: _worker == null && _busy ? null : _toggleWorker,
        onCopy: (code) => _copy(code, 'Pairing number copied'),
      ),
      const GroupTitle('Without a router'),
      _networkCard(),
    ],
  );

  // Settings

  Widget _settingsPage(Placement? plan) {
    final theme = Theme.of(context);
    return PageLayout(
      key: const ValueKey('settings'),
      title: 'Settings',
      children: [
        ..._notice(),
        ..._locked(),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Answers', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                'A token is about three quarters of a word. Context covers your message and the answer together, and more of it uses more memory.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 14,
                runSpacing: 18,
                children: [
                  _number(_limit, 'Output tokens'),
                  _number(_context, 'Context tokens'),
                ],
              ),
              const SizedBox(height: 12),
              Toggle(
                title: const Text('Raw prompt'),
                subtitle: const Text('Skip the model’s chat template.'),
                value: _raw,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _raw = value),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Sharing', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Toggle(
                title: const Text('Automatic placement'),
                subtitle: Text(
                  _model != null && !_readingModel && plan == null
                      ? 'A memory estimate is unavailable for this setup.'
                      : 'Share the model by each device’s memory, speed and connection.',
                ),
                value: _autoPlacement && (plan != null || _model == null),
                onChanged: _busy || (plan == null && _model != null)
                    ? null
                    : (value) => _reconfigure(() => _autoPlacement = value),
              ),
              if (_peers.isNotEmpty &&
                  _model != null &&
                  !_readingModel &&
                  (!_autoPlacement || plan == null)) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 14,
                  runSpacing: 18,
                  children: [
                    _number(_hostWeight, 'This device', decimal: true),
                    for (final peer in _peers)
                      if (peer.active)
                        _number(peer.weight, peer.pairing.name, decimal: true),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'A device with twice the number gets about twice the layers.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('This app', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Device name'),
                subtitle: Text(_workerName),
                trailing: TextButton(
                  onPressed: _changingWorker || (_worker?.busy.value ?? false)
                      ? null
                      : _renameWorker,
                  child: const Text('Change'),
                ),
              ),
              Toggle(
                title: const Text('Technical details'),
                subtitle: const Text(
                  'Show connection routes, latency and run statistics.',
                ),
                value: _technical,
                onChanged: (on) => setState(() => _technical = on),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _number(
    TextEditingController controller,
    String label, {
    bool decimal = false,
  }) => SizedBox(
    width: 160,
    child: TextField(
      controller: controller,
      onChanged: (_) {
        setState(() {});
        if (controller != _limit) unawaited(_unload());
      },
      enabled: !_busy || _releasing,
      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      decoration: InputDecoration(labelText: label),
    ),
  );

  String get _displayStage {
    final stage = _stage ?? 'Starting…';
    if (_technical) return stage;
    if (stage.startsWith('Loading model weights')) {
      if (stage.endsWith('100%')) return 'Almost ready…';
      return stage.replaceFirst('Loading model weights', 'Loading model');
    }
    return switch (stage) {
      'Starting local inference' => 'Starting on this device…',
      'Connecting to workers' => 'Connecting to devices…',
      'Processing prompt' => 'Reading your message…',
      'Generating' => 'Writing an answer…',
      'Complete' => 'Done',
      'Length limit' => 'Stopped at the length limit. Raise it in Settings.',
      'Run failed' => 'Couldn’t finish',
      _ => stage,
    };
  }

  String _displayError(String error) {
    if (_technical) return error;
    if (error.contains('unsupported chat template')) {
      return 'This model needs a custom message format. Try another model or turn on Raw prompt in Settings.';
    }
    if (error.contains('exceed') && error.contains('context')) {
      return 'Your message is too long for this model. Try a shorter message or fewer output tokens in Settings.';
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
    'android' when name.startsWith('pixel tablet') =>
      Icons.tablet_android_rounded,
    'android' when name.contains('tab') => Icons.tablet_android_rounded,
    'android' => Icons.phone_android_rounded,
    'ios' when name.startsWith('ipad') => Icons.tablet_mac_rounded,
    'ios' when name.startsWith('iphone') => Icons.phone_iphone_rounded,
    'macos' || 'windows' || 'linux' => Icons.laptop_mac_rounded,
    _ => Icons.devices_rounded,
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
