import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orchard_mesh/main.dart';

/// Opens a page from the sidebar or the tab bar.
Future<void> go(WidgetTester tester, String page) async {
  final bar = find.byType(NavigationBar);
  final item = find
      .descendant(
        of: bar.evaluate().isEmpty
            ? find.byKey(const ValueKey('sidebar'))
            : bar,
        matching: bar.evaluate().isEmpty
            ? find.text(page)
            : find.byWidgetPredicate(
                (w) => w is NavigationDestination && w.label == page,
              ),
      )
      .first;
  await tester.ensureVisible(item);
  await tester.tap(item);
  // The model library shows an endless progress bar until storage is ready.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Finder pageScroll() => find
    .descendant(
      of: find.byWidgetPredicate(
        (w) => w is ListView && w.key != const ValueKey('sidebar'),
      ),
      matching: find.byType(Scrollable),
    )
    .first;

Finder send() => find.ancestor(
  of: find.byIcon(Icons.arrow_upward_rounded),
  matching: find.byType(IconButton),
);

void main() {
  testWidgets('Worker follows system appearance changes', (tester) async {
    final dispatcher = tester.platformDispatcher;
    dispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(const OrchardMeshApp());

    await go(tester, 'Worker');

    for (final brightness in [
      Brightness.light,
      Brightness.dark,
      Brightness.light,
    ]) {
      dispatcher.platformBrightnessTestValue = brightness;
      await tester.pumpAndSettle();

      final appTheme = Theme.of(tester.element(find.byType(Scaffold)));
      final workerTheme = Theme.of(tester.element(find.text('Start worker')));
      expect(appTheme.brightness, brightness);
      expect(workerTheme.colorScheme, appTheme.colorScheme);
    }
  });

  for (final size in [
    const Size(375, 750),
    const Size(820, 380),
    const Size(820, 1180),
    const Size(1280, 900),
  ]) {
    testWidgets('Every page fits at $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const OrchardMeshApp());
      expect(find.text('Message the model'), findsOneWidget);
      expect(find.text('Choose a model to get started'), findsOneWidget);
      expect(tester.widget<IconButton>(send()).onPressed, isNull);

      await go(tester, 'Models');
      expect(find.text('Open file'), findsOneWidget);

      await go(tester, 'Devices');
      expect(find.text('Add device'), findsOneWidget);
      expect(find.text('Benchmark devices'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Direct network'),
        80,
        scrollable: pageScroll(),
      );

      await go(tester, 'Settings');
      expect(find.text('Context tokens'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Technical details'),
        80,
        scrollable: pageScroll(),
      );
      await tester.ensureVisible(find.text('Technical details'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Technical details'));
      await tester.pumpAndSettle();

      await go(tester, 'Devices');
      await tester.scrollUntilVisible(
        find.text('Benchmark devices'),
        80,
        scrollable: pageScroll(),
      );

      await go(tester, 'Worker');
      expect(find.text('Start worker'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('The empty place on the map adds a device', (tester) async {
    await tester.pumpWidget(const OrchardMeshApp());
    await go(tester, 'Devices');
    await tester.tap(find.bySemanticsLabel('Add another device'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Add a device'), findsOneWidget);
  });

  testWidgets('Tapping outside a number field closes the keyboard', (
    tester,
  ) async {
    await tester.pumpWidget(const OrchardMeshApp());
    await go(tester, 'Settings');
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('Answers'));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('Back returns to the chat before leaving the app', (
    tester,
  ) async {
    await tester.pumpWidget(const OrchardMeshApp());
    await go(tester, 'Devices');
    expect(find.text('Message the model'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Message the model'), findsOneWidget);
  });

  testWidgets('Host actions fit with large text and reduced motion', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 750);
    addTearDown(tester.view.reset);
    final dispatcher = tester.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 2;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(const OrchardMeshApp());
    expect(send().hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (size, scale) in [
    (const Size(844, 180), 1.0),
    (const Size(700, 180), 1.0),
    (const Size(1180, 820), 3.1),
    (const Size(375, 750), 3.1),
  ]) {
    testWidgets('Nothing overflows at $size with text at $scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(const OrchardMeshApp());
      await tester.enterText(find.byType(TextField), 'A long message ' * 40);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final page in ['Models', 'Devices', 'Worker', 'Settings']) {
        await go(tester, page);
        expect(tester.takeException(), isNull, reason: page);
      }
    });
  }

  testWidgets('Typing survives a change of layout', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const OrchardMeshApp());
    await tester.enterText(find.byType(TextField), 'Half a thought');
    tester.view.physicalSize = const Size(700, 900);
    await tester.pumpAndSettle();
    expect(find.text('Half a thought'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(tester.takeException(), isNull);
  });
}
