import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orchard_mesh/direct_wifi.dart';
import 'package:orchard_mesh/network.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const direct = MethodChannel('orchard_mesh/direct_wifi');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final worker = Pairing('Studio', 'CPU', 47123, 'a' * 64, 'b' * 64, []);
  final calls = <MethodCall>[];
  late Object? Function(MethodCall) answer;
  setUp(() {
    calls.clear();
    answer = (_) => null;
    messenger.setMockMethodCallHandler(direct, (call) async {
      calls.add(call);
      return answer(call);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(direct, null));

  test('advertisement omits worker credentials', () async {
    await DirectWifi.advertise(worker);
    expect(calls.single.method, 'advertise');
    expect(calls.single.arguments, {
      'name': 'Studio',
      'id': 'aaaaaaaaaaaa',
      'port': 47123,
    });
  });

  testWidgets('a malformed pairing code never starts discovery', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    await expectLater(
      DirectWifi.pair(context, '123', {}),
      throwsFormatException,
    );
    expect(calls, isEmpty);
  });

  testWidgets('existing direct identities are skipped before connecting', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    answer = (_) => [
      {'id': worker.pin.substring(0, 12), 'name': worker.name},
    ];
    await expectLater(
      DirectWifi.pair(context, '123456', {worker.pin}),
      throwsFormatException,
    );
    expect(calls.single.method, 'discover');
  });

  testWidgets('a failed connection releases its native resources', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    answer = (call) => switch (call.method) {
      'discover' => [
        {'id': worker.pin.substring(0, 12), 'name': worker.name},
      ],
      'connect' => throw PlatformException(
        code: 'failed',
        message: 'Worker left',
      ),
      _ => null,
    };
    await expectLater(
      DirectWifi.pair(context, '123456', {}),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Worker left',
        ),
      ),
    );
    expect(calls.map((c) => c.method), [
      'discover',
      'connect',
      if (DirectWifi.supported) 'close',
    ]);
    expect(calls.last.arguments, worker.pin.substring(0, 12));
  });
}
