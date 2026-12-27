import 'dart:ffi';

@Native<Uint64 Function(Int)>(
  symbol: 'orchard_rpc_metric',
  assetId: 'package:orchard_mesh/runtime.dart',
)
external int _metric(int i);

/// Process-wide monotonic counters. Timings across parallel workers can
/// overlap and include remote computation, so are not pure network latency.
class RpcMetrics {
  RpcMetrics._(this._values);
  final List<int> _values;
  factory RpcMetrics.read() => RpcMetrics._(List.generate(8, _metric));
  RpcMetrics since(RpcMetrics start) =>
      RpcMetrics._(List.generate(8, (i) => _values[i] - start._values[i]));
  int get requests => _values[0];
  int get replies => _values[1];
  double get responseMs => _values[2] / 1000;
  int get combinedAllocations => _values[3];
  int get graphReuses => _values[4];
  int get directCopies => _values[5];
  int get directBytes => _values[6];
  int get retries => _values[7];
}
