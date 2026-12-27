import 'package:flutter/material.dart';

/// One colour per device. The same colour marks a device in the layer strip
/// and in the device list, so the strip can be read without a legend.
@immutable
class DeviceColors extends ThemeExtension<DeviceColors> {
  const DeviceColors(this.host, this.workers);
  final Color host;
  final List<Color> workers;

  Color worker(int index) => workers[index % workers.length];

  static DeviceColors of(BuildContext context) =>
      Theme.of(context).extension<DeviceColors>()!;

  @override
  DeviceColors copyWith({Color? host, List<Color>? workers}) =>
      DeviceColors(host ?? this.host, workers ?? this.workers);

  @override
  DeviceColors lerp(DeviceColors? other, double t) => other == null
      ? this
      : DeviceColors(Color.lerp(host, other.host, t)!, [
          for (var i = 0; i < workers.length; i++)
            Color.lerp(workers[i], other.workers[i], t)!,
        ]);
}

const _lightDevices = DeviceColors(Color(0xff1f7a50), [
  Color(0xffd9772b), // apricot
  Color(0xff8a4a8f), // plum
  Color(0xff3c6fc0), // blueberry
  Color(0xffc23f52), // cherry
  Color(0xff948a1c), // pear
  Color(0xff1f8a99), // teal
  Color(0xffb0588a), // fig
  Color(0xff7a5a3c), // walnut
]);

const _darkDevices = DeviceColors(Color(0xff63c791), [
  Color(0xfff2a261),
  Color(0xffc78fd0),
  Color(0xff83abec),
  Color(0xffee8391),
  Color(0xffd0c65a),
  Color(0xff62c4d2),
  Color(0xffe59ac2),
  Color(0xffc2a07f),
]);

ThemeData orchardTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final ink = dark ? const Color(0xffe8ede9) : const Color(0xff16201a);
  final muted = dark ? const Color(0xffa3b0a7) : const Color(0xff55635a);
  final line = dark ? const Color(0xff2c3630) : const Color(0xffdce3dd);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff1f7a50),
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xff63c791) : const Color(0xff1b6d47),
        onPrimary: dark ? const Color(0xff06251a) : Colors.white,
        surface: dark ? const Color(0xff131815) : const Color(0xfffcfdfc),
        onSurface: ink,
        onSurfaceVariant: muted,
        surfaceContainerLow: dark
            ? const Color(0xff191f1b)
            : const Color(0xfff2f5f2),
        surfaceContainer: dark
            ? const Color(0xff202823)
            : const Color(0xffebf0ec),
        surfaceContainerHigh: dark
            ? const Color(0xff28312b)
            : const Color(0xffe2e9e4),
        outline: dark ? const Color(0xff7d8b82) : const Color(0xff748279),
        outlineVariant: line,
      );
  final base = ThemeData(colorScheme: scheme, brightness: brightness);
  final plain = base.textTheme.apply(bodyColor: ink, displayColor: ink);
  final text = plain.copyWith(
    headlineMedium: plain.headlineMedium?.copyWith(
      fontSize: 28,
      height: 1.2,
      letterSpacing: -0.5,
      fontWeight: FontWeight.w600,
    ),
    headlineSmall: plain.headlineSmall?.copyWith(
      fontSize: 22,
      height: 1.25,
      letterSpacing: -0.3,
      fontWeight: FontWeight.w600,
    ),
    titleLarge: plain.titleLarge?.copyWith(
      fontSize: 18,
      letterSpacing: -0.2,
      fontWeight: FontWeight.w600,
    ),
    titleMedium: plain.titleMedium?.copyWith(
      fontSize: 15,
      height: 1.35,
      letterSpacing: 0,
      fontWeight: FontWeight.w600,
    ),
    titleSmall: plain.titleSmall?.copyWith(
      fontSize: 14,
      letterSpacing: 0,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: plain.bodyLarge?.copyWith(
      fontSize: 16,
      height: 1.55,
      letterSpacing: 0,
    ),
    bodyMedium: plain.bodyMedium?.copyWith(
      fontSize: 14,
      height: 1.45,
      letterSpacing: 0,
    ),
    bodySmall: plain.bodySmall?.copyWith(
      fontSize: 12.5,
      height: 1.4,
      letterSpacing: 0,
      color: muted,
    ),
    labelLarge: plain.labelLarge?.copyWith(
      fontSize: 14,
      letterSpacing: 0,
      fontWeight: FontWeight.w600,
    ),
    labelMedium: plain.labelMedium?.copyWith(
      fontSize: 12.5,
      letterSpacing: 0,
      color: muted,
    ),
  );
  final corner = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(10),
  );
  const padding = EdgeInsets.symmetric(horizontal: 16, vertical: 11);
  OutlineInputBorder field(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: color, width: width),
      );

  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    extensions: [dark ? _darkDevices : _lightDevices],
    splashFactory: InkSparkle.splashFactory,
    dividerTheme: DividerThemeData(color: line, space: 1, thickness: 1),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: corner,
        padding: padding,
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: corner,
        padding: padding,
        foregroundColor: ink,
        backgroundColor: scheme.surface,
        side: BorderSide(
          color: dark ? const Color(0xff3a463f) : const Color(0xffcdd6cf),
        ),
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: corner,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        textStyle: text.labelLarge,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(corner),
        side: WidgetStatePropertyAll(BorderSide(color: line)),
        textStyle: WidgetStatePropertyAll(text.labelLarge),
        // The current choice stays visible while it cannot be changed.
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => !states.contains(WidgetState.selected)
              ? scheme.surface
              : states.contains(WidgetState.disabled)
              ? scheme.surfaceContainerHigh
              : scheme.primary,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? states.contains(WidgetState.disabled)
                    ? ink
                    : scheme.onPrimary
              : states.contains(WidgetState.disabled)
              ? muted.withValues(alpha: 0.6)
              : muted,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: text.bodyMedium?.copyWith(color: muted),
      border: field(line),
      enabledBorder: field(line),
      disabledBorder: field(line),
      focusedBorder: field(scheme.primary, 1.5),
      floatingLabelBehavior: FloatingLabelBehavior.always,
    ),
    listTileTheme: ListTileThemeData(
      titleTextStyle: text.titleSmall?.copyWith(color: ink),
      subtitleTextStyle: text.bodySmall,
    ),
    expansionTileTheme: ExpansionTileThemeData(
      shape: const RoundedRectangleBorder(),
      collapsedShape: const RoundedRectangleBorder(),
      iconColor: muted,
      collapsedIconColor: muted,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titleTextStyle: text.headlineSmall,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      constraints: const BoxConstraints(maxWidth: 680),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      trackColor: WidgetStateProperty.resolveWith((states) {
        final track = states.contains(WidgetState.selected)
            ? scheme.primary
            : scheme.outline;
        return states.contains(WidgetState.disabled)
            ? track.withValues(alpha: 0.35)
            : track;
      }),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => dark && states.contains(WidgetState.selected)
            ? scheme.onPrimary
            : Colors.white,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: corner,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHigh,
      linearMinHeight: 5,
      borderRadius: BorderRadius.circular(3),
    ),
    // Compact on desktop, full-size touch targets on phones and tablets.
    visualDensity: VisualDensity.adaptivePlatformDensity,
    materialTapTargetSize: MaterialTapTargetSize.padded,
  );
}

/// The app's mark: a model's layers, shared between two devices.
class OrchardMark extends StatelessWidget {
  const OrchardMark({super.key, this.size = 32});
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: const MarkPainter()),
  );
}

class MarkPainter extends CustomPainter {
  const MarkPainter({this.background = true, this.radius = 0.235});
  final bool background;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    if (background) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(s * radius),
        ),
        Paint()..color = const Color(0xff17593b),
      );
    }
    void slab(double left, double top, Color color) => canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(s * left, s * top, s * 0.40, s * 0.105),
        Radius.circular(s * 0.0525),
      ),
      Paint()..color = color,
    );
    const here = Color(0xfff3f7f2);
    const there = Color(0xfff2a261);
    slab(0.20, 0.2175, here);
    slab(0.20, 0.3700, here);
    slab(0.40, 0.5225, there);
    slab(0.40, 0.6750, there);
  }

  @override
  bool shouldRepaint(MarkPainter old) =>
      old.background != background || old.radius != radius;
}

typedef LayerShare = ({String name, int layers, Color color});

/// Every layer of the model as one cell, coloured by the device holding it.
/// While the model runs, a highlight follows the path each token takes.
class LayerStrip extends StatefulWidget {
  const LayerStrip({
    super.key,
    required this.shares,
    this.running = false,
    this.height = 24,
  });
  final List<LayerShare> shares;
  final bool running;
  final double height;

  @override
  State<LayerStrip> createState() => _LayerStripState();
}

class _LayerStripState extends State<LayerStrip>
    with SingleTickerProviderStateMixin {
  late final _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  void _update() {
    final run = widget.running && !MediaQuery.disableAnimationsOf(context);
    if (run && !_sweep.isAnimating) {
      _sweep.repeat();
    } else if (!run && _sweep.isAnimating) {
      _sweep
        ..stop()
        ..value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(LayerStrip old) {
    super.didUpdateWidget(old);
    _update();
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.shares
        .map((share) => '${share.name}: ${layerCount(share.layers)}')
        .join(', '),
    child: RepaintBoundary(
      child: CustomPaint(
        size: Size(double.infinity, widget.height),
        painter: _StripPainter(widget.shares, widget.running, _sweep),
      ),
    ),
  );
}

class _StripPainter extends CustomPainter {
  _StripPainter(this.shares, this.running, this.sweep) : super(repaint: sweep);
  final List<LayerShare> shares;
  final bool running;
  final Animation<double> sweep;

  @override
  void paint(Canvas canvas, Size size) {
    final total = shares.fold(0, (sum, share) => sum + share.layers);
    if (total == 0) return;
    // A wider gap marks each handoff between devices.
    final handoff = shares.length > 1 ? 7.0 : 0.0;
    final room = size.width - handoff * (shares.length - 1);
    final pitch = room / total;
    final gap = pitch > 5 ? 2.0 : pitch * 0.25;
    final moving = running && sweep.isAnimating;
    final head = sweep.value * (total + 8) - 4;
    var x = 0.0;
    var index = 0;
    for (final share in shares) {
      for (var i = 0; i < share.layers; i++, index++) {
        final near = (1 - (index - head).abs() / 4).clamp(0.0, 1.0);
        final alpha = moving ? 0.38 + 0.62 * near : 1.0;
        final inset = moving ? (1 - near) * size.height * 0.12 : 0.0;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, inset, pitch - gap, size.height - inset * 2),
            const Radius.circular(2.5),
          ),
          Paint()..color = share.color.withValues(alpha: alpha),
        );
        x += pitch;
      }
      x += handoff;
    }
  }

  @override
  bool shouldRepaint(_StripPainter old) => true;
}

String layerCount(int layers) => '$layers ${layers == 1 ? 'layer' : 'layers'}';

/// A titled group. Spacing separates groups, so they need no boxes.
class Section extends StatelessWidget {
  const Section({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
  });
  final String title;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final heading = Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleMedium),
    );
    // Large text needs the action on a line of its own.
    final stacked = MediaQuery.textScalerOf(context).scale(14) > 21;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (stacked) ...[
          heading,
          if (trailing case final action?)
            Align(alignment: Alignment.centerLeft, child: action),
        ] else
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(
              children: [
                Expanded(child: heading),
                ?trailing,
              ],
            ),
          ),
        const SizedBox(height: 4),
        ...children,
      ],
    );
  }
}

/// An error or notice that stays until it is dismissed or resolved.
class NoticeBar extends StatelessWidget {
  const NoticeBar({super.key, required this.message, required this.onDismiss});
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Material(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    message,
                    style: TextStyle(color: colors.onErrorContainer),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Dismiss',
                onPressed: onDismiss,
                color: colors.onErrorContainer,
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A quiet filled surface for something the person needs to read or copy.
class Tray extends StatelessWidget {
  const Tray({super.key, required this.child, this.padding = 16});
  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Padding(padding: EdgeInsets.all(padding), child: child),
  );
}
