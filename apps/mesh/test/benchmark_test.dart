import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:orchard_mesh/benchmark.dart';
import 'package:orchard_mesh/placement.dart';
import 'package:orchard_mesh/runtime.dart';

const _mib = 1 << 20;
final _model = ModelInfo(
  bytes: 800 * _mib,
  architecture: 'llama',
  layers: List.filled(8, 100 * _mib),
  shards: 1,
  vocabulary: 0,
  kvBytesPerTokenPerLayer: 1,
);
const _slow = (id: 'a', memory: 2048 * _mib, latency: 1.0);
const _fast = (id: 'b', memory: 2048 * _mib, latency: 3.0);
const _scores = {
  'a': DeviceBenchmark(computeGBs: 4, transferMBs: 32),
  'b': DeviceBenchmark(computeGBs: 100, transferMBs: 32),
};

class _RecordingSocket implements Socket {
  final writes = <List<int>>[];
  @override
  void add(List<int> data) => writes.add(data);

  @override
  Future<void> flush() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('unmeasured host offloads only the layers it cannot fit', () {
    final plan = planPlacement(_model, 256, 1200 * _mib, [
      _slow,
      _fast,
    ], benchmarks: _scores);
    expect(plan.fits, isTrue);
    expect(plan.shares.map((s) => s.id), ['b', null]);
    expect(plan.shares.map((s) => s.layers), [4, 4]);
  });

  test('faster backend can outweigh a higher round trip time', () {
    final plan = planPlacement(
      _model,
      256,
      2048 * _mib,
      [_slow, _fast],
      hostGBs: 20,
      benchmarks: _scores,
    );
    expect(plan.shares.map((s) => s.id), ['b', null]);
    expect(plan.shares.map((s) => s.layers), [8, 0]);
  });

  test('avoid extra handoffs for marginal gains and unknown scores', () {
    for (final host in [0.0, 75.0, 120.0, double.nan]) {
      final plan = planPlacement(
        _model,
        256,
        2048 * _mib,
        [_fast],
        hostGBs: host,
        benchmarks: _scores,
      );
      expect(plan.shares.single.id, isNull);
    }
  });

  test('bandwidth penalties can change the preferred link or worker', () {
    const scores = {
      'a': DeviceBenchmark(computeGBs: 20, transferMBs: 1),
      'b': DeviceBenchmark(computeGBs: 20, transferMBs: 100),
    };
    expect(
      scores['a']!.routeCostMs(1),
      greaterThan(scores['b']!.routeCostMs(3)),
    );
    final plan = planPlacement(_model, 256, 1200 * _mib, [
      _slow,
      _fast,
    ], benchmarks: scores);
    expect(plan.shares.first.id, 'b');
  });

  test('capacity, context and native layer boundaries are preserved', () {
    for (final context in [256, 2048, 32768]) {
      final plan = planPlacement(
        _model,
        context,
        1200 * _mib,
        [
          for (final peer in [_slow, _fast])
            (id: peer.id, memory: 700 * _mib, latency: peer.latency),
        ],
        hostGBs: 80,
        benchmarks: _scores,
      );
      expect(plan.fits, isTrue);
      expect(plan.shares.map((s) => s.layers), [2, 2, 4]);
      for (final s in plan.shares) {
        final available = s.id == null ? 1200 : 700;
        expect(s.bytes, lessThanOrEqualTo(deviceBudget(available * _mib)));
      }
      final split = describeLayerSplit(
        _model,
        plan.shares.map((s) => s.weight).toList(),
      );
      expect(split.map((s) => s.layers), plan.shares.map((s) => s.layers));
    }
  });

  test('measurements cannot force a model over a device budget', () {
    final plan = planPlacement(
      _model,
      256,
      1200 * _mib,
      [(id: 'b', memory: 700 * _mib, latency: 1.0)],
      hostGBs: 10,
      benchmarks: _scores,
    );
    expect(plan.fits, isFalse);
    expect(plan.missingLayers, 2);
  });

  test('missing scores retain the original placement', () {
    final plan = planPlacement(_model, 256, 1200 * _mib, [_fast, _slow]);
    expect(plan.shares.first.id, 'a');
    expect(plan.shares.first.layers, 4);
  });

  test('bounded echo and non-finite remote score fallback', () async {
    final socket = _RecordingSocket();
    final probe = await readBenchmark(socket, (size) async {
      if (size == 8) {
        final data = ByteData(8)..setFloat64(0, double.nan);
        return data.buffer.asUint8List();
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
      expect(size, 256 * 1024);
      return Uint8List.fromList(socket.writes.single);
    });
    expect(socket.writes.single, hasLength(256 * 1024));
    expect(probe.computeGBs, 0);
    expect(probe.transferMBs, greaterThan(0));
  });

  test(
    'an idle worker sends one score and echoes a fixed-size block',
    () async {
      final socket = _RecordingSocket();
      final block = Uint8List(256 * 1024)..last = 127;
      await serveBenchmark(socket, (size) async {
        expect(size, block.length);
        return block;
      });
      expect(socket.writes, hasLength(3));
      expect(socket.writes.first, [1]);
      final score = ByteData.sublistView(
        Uint8List.fromList(socket.writes[1]),
      ).getFloat64(0);
      expect(score.isFinite && score >= 0, isTrue);
      expect(socket.writes.last, same(block));
    },
  );
}
