import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orchard_mesh/network.dart';
import 'package:orchard_mesh/rpc_metrics.dart';
import 'package:orchard_mesh/runtime.dart';
import 'package:orchard_mesh/worker_session.dart';

import 'support/tiny_gguf.dart';

void main() {
  late Directory folder;
  late String model;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('orchard-session-');
    model = await writeTinyGguf(folder);
  });
  tearDown(() async {
    await folder.delete(recursive: true);
  });

  Generation request(
    String prompt, {
    List<BridgeConfig> bridges = const [],
    int context = 256,
  }) => (
    model: model,
    prompt: prompt,
    bridges: bridges,
    hostWeight: 1.0,
    context: context,
    limit: 6,
    threads: 2,
    raw: true,
  );

  Future<void> run(
    ModelSession session,
    Generation generation, {
    required bool warm,
  }) async {
    final events = await generate(generation, session: session).toList();
    expect(events.whereType<Failed>().map((e) => e.text), isEmpty);
    expect((events.last as Finished).cancelled, isFalse);
    final stages = events.whereType<Stage>().map((e) => e.text);
    expect(stages.contains('Loading model weights'), !warm);
    expect(stages.contains('Reusing loaded model'), warm);
    expect(
      utf8.decode(events.whereType<Token>().expand((e) => e.bytes).toList()),
      'aaaaaa',
    );
  }

  test(
    'local prompts reuse weights, reject changed settings, and unload once',
    () async {
      final session = ModelSession();
      try {
        await run(session, request('a'), warm: false);
        await run(session, request('b'), warm: true);
        await expectLater(
          generate(request('a', context: 512), session: session).drain<void>(),
          throwsStateError,
        );
      } finally {
        await session.close();
      }
      await session.close();
      await expectLater(
        generate(request('b'), session: session).drain<void>(),
        throwsStateError,
      );
    },
  );

  test('cancelled stream releases its model before reuse', () async {
    final session = ModelSession();
    await generate(request('a'), session: session).first;
    await expectLater(
      generate(request('b'), session: session).drain<void>(),
      throwsStateError,
    );
    await session.close();
    final next = ModelSession();
    try {
      await run(next, request('b'), warm: false);
    } finally {
      await next.close();
    }
  });

  test(
    'two workers keep their bridges and pass activations directly',
    () async {
      final workers = <Worker>[];
      final bridges = <HostBridge>[];
      final session = ModelSession();
      try {
        for (var i = 0; i < 2; i++) {
          final worker = await Worker.start(
            'Worker $i',
            computeDevice(),
            cache: '${folder.path}/$i',
            advertise: false,
          );
          workers.add(worker);
          bridges.add(
            await HostBridge.start(
              worker.pairing,
              '127.0.0.1',
              session: const WorkerSession(
                host: 'Host',
                model: 'Test fixture',
                link: 'Loopback',
              ),
            ),
          );
        }
        HostBridge.connectAdjacent(bridges, allowLoopback: true);
        final configs = bridges.map((b) => b.config(1)).toList();
        for (final prompt in ['a', 'b']) {
          final before = RpcMetrics.read();
          await run(
            session,
            request(prompt, bridges: configs),
            warm: prompt == 'b',
          );
          final metrics = RpcMetrics.read().since(before);
          expect(metrics.directCopies, greaterThan(0));
          expect(metrics.directBytes, greaterThan(0));
          expect(metrics.retries, 0);
          for (final bridge in bridges) {
            expect(bridge.isConnected, isTrue);
            await bridge.publishPhase(WorkerPhase.processingPrompt);
            await bridge.publishPhase(WorkerPhase.loaded);
          }
          for (final worker in workers) {
            expect(worker.busy.value, isTrue);
            expect(worker.activity?.phase, WorkerPhase.loaded);
          }
        }
      } finally {
        await session.close();
        for (final bridge in bridges) {
          await bridge.close();
        }
        for (final worker in workers) {
          await worker.stop();
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
