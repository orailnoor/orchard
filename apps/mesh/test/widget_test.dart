import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orchard_mesh/main.dart';

void main() {
  testWidgets('Worker follows system appearance changes', (tester) async {
    final dispatcher = tester.platformDispatcher;
    dispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(const OrchardMeshApp());

    await tester.tap(find.text('Worker'));
    await tester.pumpAndSettle();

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
    testWidgets('Host and worker controls fit at $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const OrchardMeshApp());
      expect(find.text('Open file'), findsOneWidget);
      expect(find.text('Model library'), findsOneWidget);
      expect(find.text('Message the model'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Run model'),
            )
            .onPressed,
        isNull,
      );
      expect(find.text('Choose a model to get started'), findsOneWidget);
      expect(find.text('Model settings'), findsNothing);
      expect(find.text('Context tokens'), findsNothing);
      final setup = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Add device'),
        80,
        scrollable: setup,
      );
      expect(find.text('Devices'), findsOneWidget);
      tester.state<ScrollableState>(setup).position.jumpTo(0);
      await tester.pumpAndSettle();
      final technical = find.byTooltip('Technical details');
      await tester.tap(technical);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Model settings'),
        120,
        scrollable: setup,
      );
      expect(find.text('Model settings'), findsOneWidget);
      await tester.ensureVisible(find.text('Model settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model settings'));
      await tester.pumpAndSettle();
      expect(find.text('Context tokens'), findsOneWidget);
      tester.state<ScrollableState>(setup).position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tap(technical);
      await tester.pumpAndSettle();
      expect(find.text('Model settings'), findsNothing);
      expect(find.text('Context tokens'), findsNothing);
      await tester.ensureVisible(find.text('Worker'));
      await tester.tap(find.text('Worker'));
      await tester.pumpAndSettle();
      expect(find.text('Start worker'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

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
    expect(find.text('Run model').hitTestable(), findsOneWidget);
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
