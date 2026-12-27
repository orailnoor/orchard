import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orchard_mesh/direct_network.dart';
import 'package:orchard_mesh/network.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('orchard_mesh/direct_network');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  tearDown(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, null);
  });
  void answer(Object? Function(MethodCall) reply) =>
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return reply(call);
      });

  test('creating uses a valid name and strong password', () async {
    answer((call) => {...call.arguments as Map, 'address': '192.168.49.1'});
    final network = await DirectNetwork.create();
    // Android rejects names that do not match this pattern.
    expect(network.name, matches(RegExp(r'^DIRECT-[a-zA-Z0-9]{2}.*')));
    expect(network.name.length, lessThanOrEqualTo(32));
    expect(network.password!.length, 12);
    expect(network.address, '192.168.49.1');
    expect(network.isHub, isTrue);
  });

  test('joining rejects bad input before touching Wi-Fi', () async {
    answer((_) => null);
    await expectLater(DirectNetwork.join('', 'x' * 12), throwsFormatException);
    await expectLater(
      DirectNetwork.join('Hub', 'short'),
      throwsFormatException,
    );
    expect(calls, isEmpty);
  });

  test('native failures keep their explanation', () async {
    answer((_) => throw PlatformException(code: 'x', message: 'Wi-Fi is off'));
    await expectLater(
      DirectNetwork.join('Hub', 'x' * 12),
      throwsA(
        isA<FormatException>().having((e) => e.message, 'm', 'Wi-Fi is off'),
      ),
    );
  });

  test('picks the direct address over the router address', () {
    const lan = '192.168.1.20';
    String? pick(List<String> now, [Set<String> before = const {}]) =>
        DirectNetwork.pickAddress(now, before);
    expect(pick([lan, '192.168.49.7'], {lan}), '192.168.49.7');
    expect(pick([lan, '192.168.137.1']), '192.168.137.1');
    expect(pick([lan, '10.0.0.4'], {lan}), '10.0.0.4');
    expect(pick([lan]), isNull);
    expect(pick([lan], {lan}), isNull);
  });

  test('only a joined network that disappears is reported', () async {
    var lost = 0;
    DirectNetwork.listen(() => lost++);
    addTearDown(() => DirectNetwork.listen(null));
    Future<void> send(String method) => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method)),
      (_) {},
    );
    await send('other');
    expect(lost, 0);
    await send('lost');
    expect(lost, 1);
  });

  test('neighbors start at the hub and skip this device', () {
    final all = directNeighbors('192.168.49.7');
    expect(all.first, '192.168.49.1');
    expect(all, hasLength(253));
    expect(all, isNot(contains('192.168.49.7')));
    expect(directNeighbors('192.168.49.1').first, '192.168.49.2');
  });

  test('pairs by known port without Bonjour', () async {
    final cache = await Directory.systemTemp.createTemp('orchard-direct');
    final worker = await Worker.start(
      'Hub',
      'CPU',
      cache: cache.path,
      advertise: false,
    );
    try {
      final port = worker.pairing.port;
      final found = await findDirectWorker(worker.code, [
        '127.0.0.1',
      ], port: port);
      expect(found?.pin, worker.pairing.pin);
      final wrong = worker.code == '000000' ? '000001' : '000000';
      final rejected = <(String, int)>{};
      expect(
        await findDirectWorker(
          wrong,
          ['127.0.0.1'],
          port: port,
          rejected: rejected,
        ),
        isNull,
      );
      // Reported so the Bonjour fallback does not try the number twice.
      expect(rejected, {('127.0.0.1', port)});
    } finally {
      await worker.stop();
      await cache.delete(recursive: true);
    }
  });
}
