import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'runtime.dart';

@Native<Double Function(Int)>(
  symbol: 'orchard_benchmark',
  assetId: 'package:orchard_mesh/runtime.dart',
)
external double _measureCompute(int threads);

Future<double>? _current;
final _age = Stopwatch();

/// Share one short probe across simultaneous route checks. Missing backends,
/// constrained devices and older runtimes leave the placement estimate unset.
Future<double> benchmarkCompute() {
  if (_current == null || _age.elapsed >= const Duration(minutes: 1)) {
    _age
      ..reset()
      ..start();
    _current = _probe();
  }
  return _current!;
}

Future<double> _probe() async {
  try {
    final speed = await Isolate.run(
      () => _measureCompute(hostThreads(Platform.numberOfProcessors)),
    );
    return _valid(speed) ? speed : 0;
  } catch (_) {
    return 0;
  }
}

bool _valid(double value) => value.isFinite && value > 0;

class DeviceBenchmark {
  const DeviceBenchmark({required this.computeGBs, required this.transferMBs});

  /// Effective F16 matrix-vector throughput, or zero when unavailable.
  final double computeGBs;

  /// Aggregate payload rate over a request and its echo, in decimal MB/s.
  final double transferMBs;

  // Rank links with a representative 4096-wide F32 activation each way.
  // This is a comparison heuristic. Actual tensor shapes vary by model.
  double routeCostMs(double p95) =>
      p95 + (_valid(transferMBs) ? 2 * 4096 * 4 / (transferMBs * 1000) : 0);
}

const _payloadSize = 256 * 1024;
const _timeout = Duration(seconds: 5);
typedef BenchmarkRead = Future<Uint8List> Function(int);

/// Called after authenticating an idle worker. Both size and number of
/// transfers are fixed by the protocol, never supplied by the requester.
Future<void> serveBenchmark(Socket socket, BenchmarkRead read) async {
  socket.add([1]);
  await socket.flush().timeout(_timeout);
  final result = ByteData(8)..setFloat64(0, await benchmarkCompute());
  socket.add(result.buffer.asUint8List());
  await socket.flush().timeout(_timeout);
  final probe = await read(_payloadSize).timeout(_timeout);
  socket.add(probe);
  await socket.flush().timeout(_timeout);
}

Future<DeviceBenchmark> readBenchmark(Socket socket, BenchmarkRead read) async {
  final header = await read(8).timeout(_timeout);
  final compute = ByteData.sublistView(header).getFloat64(0);
  final data = Uint8List(_payloadSize);
  final timer = Stopwatch()..start();
  socket.add(data);
  await socket.flush().timeout(_timeout);
  await read(_payloadSize).timeout(_timeout);
  timer.stop();
  final us = timer.elapsedMicroseconds;
  return DeviceBenchmark(
    computeGBs: _valid(compute) ? compute : 0,
    transferMBs: us > 0 ? 2 * _payloadSize / us : 0,
  );
}
