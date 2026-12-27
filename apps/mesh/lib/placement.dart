import 'dart:collection';
import 'dart:typed_data';

import 'benchmark.dart';
import 'runtime.dart';

const _mib = 1 << 20;

typedef PlacementWorker = ({String id, int memory, double latency});
typedef PlacementShare = ({String? id, int layers, int bytes, double weight});

class Placement {
  const Placement(this.shares, this.missingLayers);
  final List<PlacementShare> shares;
  final int missingLayers;
  bool get fits => missingLayers == 0;
}

int deviceBudget(int available) => available * 9 ~/ 10;

Placement planPlacement(
  ModelInfo model,
  int context,
  int availableHostMemory,
  List<PlacementWorker> workers, {
  double hostGBs = 0,
  Map<String, DeviceBenchmark> benchmarks = const {},
}) {
  final roundedContext = (context + 255) ~/ 256 * 256;
  final cache = model.kvBytesPerTokenPerLayer * roundedContext;
  final costs = model.layers.map((bytes) => bytes + cache).toList();
  final total = costs.length;
  final fixed =
      model.fixedBytes +
      model.vocabulary * (context < 256 ? context : 256) * 4 +
      640 * _mib;
  final hostBudget = deviceBudget(availableHostMemory);
  var hostFrom = total;
  var hostBytes = fixed;
  while (hostFrom > 0 && hostBytes + costs[hostFrom - 1] <= hostBudget) {
    hostFrom--;
    hostBytes += costs[hostFrom];
  }
  if (fixed > hostBudget) return Placement([], total);

  double linkCost(PlacementWorker device) =>
      benchmarks[device.id]?.routeCostMs(device.latency) ?? device.latency;
  final nearby = workers.toList()
    ..sort((a, b) => linkCost(a).compareTo(linkCost(b)));

  // Compare complete, memory-safe plans. Preserve the original memory-first
  // policy if no worker has a compute measurement or no plan fits.
  if (nearby.any((w) => _known(benchmarks[w.id]?.computeGBs))) {
    final plan = _fastPlan(
      model.layers,
      costs,
      nearby,
      benchmarks,
      hostGBs,
      hostFrom,
      fixed,
    );
    if (plan != null) return plan;
  }
  if (hostFrom == 0) {
    return Placement([
      (id: null, layers: total, bytes: hostBytes, weight: 1),
    ], 0);
  }
  final shares = <PlacementShare>[];
  var next = 0;
  for (final worker in nearby) {
    var bytes = 350 * _mib;
    final budget = deviceBudget(worker.memory);
    final start = next;
    while (next < hostFrom && bytes + costs[next] <= budget) {
      bytes += costs[next];
      next++;
    }
    if (next == start) continue;
    final count = next - start;
    // llama.cpp divides layer indexes by (layer count + output). Put each
    // boundary between indexes to keep float rounding away from a layer.
    shares.add((
      id: worker.id,
      layers: count,
      bytes: bytes,
      weight: count - (shares.isEmpty ? 0.5 : 0),
    ));
    if (next == hostFrom) break;
  }
  shares.add((
    id: null,
    layers: total - hostFrom,
    bytes: hostBytes,
    weight: total - hostFrom + (shares.isEmpty ? 1 : 1.5),
  ));
  return Placement(shares, hostFrom - next);
}

bool _known(double? rate) => rate != null && rate.isFinite && rate > 0;

// Decode is sequential across devices. Charge a link handoff once per active
// worker, plus time proportional to the weight bytes read on each device.
// A worker may be skipped. Every selected worker owns one contiguous span.
Placement? _fastPlan(
  List<int> layers,
  List<int> costs,
  List<PlacementWorker> workers,
  Map<String, DeviceBenchmark> benchmarks,
  double hostGBs,
  int requiredRemote,
  int fixed,
) {
  final n = layers.length;
  final memory = List.filled(n + 1, 0);
  final weights = List.filled(n + 1, 0);
  for (var i = 0; i < n; i++) {
    memory[i + 1] = memory[i] + costs[i];
    weights[i + 1] = weights[i] + layers[i];
  }
  final hostKnown = _known(hostGBs);
  final knownRates = [
    if (hostKnown) hostGBs,
    for (final w in workers)
      if (_known(benchmarks[w.id]?.computeGBs)) benchmarks[w.id]!.computeGBs,
  ];
  // Keep unmeasured workers available for capacity, without speculatively
  // treating one as faster than a measured device.
  final fallback = knownRates.reduce((a, b) => a < b ? a : b);
  var best = List.filled(n + 1, double.infinity)..[0] = 0;
  final previous = <List<int>>[];
  for (final worker in workers) {
    final probe = benchmarks[worker.id];
    final measured = probe?.computeGBs;
    final rate = _known(measured) ? measured! : fallback;
    final handoff = probe?.routeCostMs(worker.latency) ?? worker.latency;
    final budget = deviceBudget(worker.memory) - 350 * _mib;
    final next = best.toList();
    final start = List.generate(n + 1, (i) => i);
    // Minimum-cost valid span ending at each boundary. The sliding minimum
    // avoids quadratic work when the dashboard replans during a rebuild.
    final queue = ListQueue<int>();
    double score(int i) => best[i] - weights[i] / (rate * 1e6);
    for (var end = 1; end <= n; end++) {
      final candidate = end - 1;
      if (best[candidate].isFinite) {
        while (queue.isNotEmpty && score(queue.last) >= score(candidate)) {
          queue.removeLast();
        }
        queue.addLast(candidate);
      }
      while (queue.isNotEmpty && memory[end] - memory[queue.first] > budget) {
        queue.removeFirst();
      }
      if (queue.isEmpty) continue;
      final from = queue.first;
      final ms =
          best[from] + handoff + (weights[end] - weights[from]) / (rate * 1e6);
      if (ms < next[end]) {
        next[end] = ms;
        start[end] = from;
      }
    }
    previous.add(start);
    best = next;
  }

  // Without a host measurement limit offload to the minimum necessary.
  // Otherwise require a margin before moving a locally fitting model.
  int? boundary;
  var fastest = double.infinity;
  for (var end = requiredRemote; end <= n; end++) {
    if (!best[end].isFinite) continue;
    final hostMs = hostKnown
        ? (weights[n] - weights[end]) / (hostGBs * 1e6)
        : 0.0;
    final ms = best[end] + hostMs;
    if (ms < fastest) {
      fastest = ms;
      boundary = end;
    }
    if (!hostKnown) break;
  }
  if (boundary == null) return null;
  if (requiredRemote == 0 &&
      (!hostKnown || fastest >= 0.9 * weights[n] / (hostGBs * 1e6))) {
    return Placement([
      (id: null, layers: n, bytes: fixed + memory[n], weight: 1),
    ], 0);
  }
  final reversed = <PlacementShare>[];
  var end = boundary;
  for (var i = workers.length - 1; i >= 0; i--) {
    final from = previous[i][end];
    if (from == end) continue;
    final count = end - from;
    reversed.add((
      id: workers[i].id,
      layers: count,
      bytes: 350 * _mib + memory[end] - memory[from],
      weight: count - (from == 0 ? 0.5 : 0.0),
    ));
    end = from;
  }
  return Placement([
    ...reversed.reversed,
    (
      id: null,
      layers: n - boundary,
      bytes: fixed + memory[n] - memory[boundary],
      weight: n - boundary + 1.5,
    ),
  ], 0);
}

// Mirror the pinned llama.cpp layer split, including its F32 boundaries
// and final output layer on the host. We only count repeating layers here.
List<({int layers, int? bytes})> describeLayerSplit(
  ModelInfo model,
  List<double> weights,
) {
  final splits = Float32List.fromList(weights);
  for (var i = 1; i < splits.length; i++) {
    splits[i] += splits[i - 1];
  }
  final total = splits.last;
  for (var i = 0; i < splits.length; i++) {
    splits[i] /= total;
  }
  final counts = List.filled(weights.length, 0);
  final bytes = List.filled(weights.length, 0);
  final ratio = Float32List(1);
  var device = 0;
  for (var index = 0; index < model.layers.length; index++) {
    ratio[0] = index / (model.layers.length + 1);
    while (device < splits.length - 1 && ratio[0] >= splits[device]) {
      device++;
    }
    counts[device]++;
    bytes[device] += model.layers[index];
  }
  return [
    for (var i = 0; i < weights.length; i++)
      (
        layers: counts[i],
        bytes: model.shards < 2 && model.layers.every((size) => size > 0)
            ? bytes[i]
            : null,
      ),
  ];
}
