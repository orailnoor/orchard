import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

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
  final ink = dark ? const Color(0xffedf2ee) : const Color(0xff131a15);
  final muted = dark ? const Color(0xff9daba2) : const Color(0xff58655c);
  final line = dark ? const Color(0xff26302a) : const Color(0xffe1e6e1);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff1f7a50),
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xff74d6a2) : const Color(0xff17603d),
        onPrimary: dark ? const Color(0xff06251a) : Colors.white,
        surface: dark ? const Color(0xff0e120f) : const Color(0xfff6f8f6),
        onSurface: ink,
        onSurfaceVariant: muted,
        surfaceContainerLow: dark
            ? const Color(0xff0a0d0b)
            : const Color(0xffeef1ee),
        // Cards and the message box sit above the page.
        surfaceContainerLowest: dark ? const Color(0xff161c18) : Colors.white,
        surfaceContainer: dark
            ? const Color(0xff1e2621)
            : const Color(0xffedf1ed),
        surfaceContainerHigh: dark
            ? const Color(0xff28322c)
            : const Color(0xffe0e7e1),
        outline: dark ? const Color(0xff7d8b82) : const Color(0xff748279),
        outlineVariant: line,
      );
  final base = ThemeData(colorScheme: scheme, brightness: brightness);
  final plain = base.textTheme.apply(bodyColor: ink, displayColor: ink);
  final text = plain.copyWith(
    headlineMedium: plain.headlineMedium?.copyWith(
      fontSize: 30,
      height: 1.15,
      letterSpacing: -0.8,
      fontWeight: FontWeight.w700,
    ),
    headlineSmall: plain.headlineSmall?.copyWith(
      fontSize: 21,
      height: 1.25,
      letterSpacing: -0.4,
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
    borderRadius: BorderRadius.circular(12),
  );
  const padding = EdgeInsets.symmetric(horizontal: 18, vertical: 13);
  OutlineInputBorder field(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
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
        backgroundColor: scheme.surfaceContainerLowest,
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
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      indicatorColor: scheme.primary.withValues(alpha: dark ? 0.2 : 0.13),
      elevation: 0,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => text.labelMedium?.copyWith(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: states.contains(WidgetState.selected) ? scheme.primary : muted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 23,
          color: states.contains(WidgetState.selected) ? scheme.primary : muted,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLowest,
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
      backgroundColor: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      titleTextStyle: text.headlineSmall,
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

/// Repeats an animation while the model runs, unless motion is turned off.
class RunAnimation extends StatefulWidget {
  const RunAnimation({
    super.key,
    required this.running,
    required this.period,
    required this.builder,
  });
  final bool running;
  final Duration period;
  final Widget Function(Animation<double> animation) builder;

  @override
  State<RunAnimation> createState() => _RunAnimationState();
}

class _RunAnimationState extends State<RunAnimation>
    with SingleTickerProviderStateMixin {
  late final _loop = AnimationController(vsync: this, duration: widget.period);

  void _update() {
    final run = widget.running && !MediaQuery.disableAnimationsOf(context);
    if (run && !_loop.isAnimating) {
      _loop.repeat();
    } else if (!run && _loop.isAnimating) {
      _loop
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
  void didUpdateWidget(RunAnimation old) {
    super.didUpdateWidget(old);
    _update();
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: widget.builder(_loop));
}

/// Every layer of the model as one cell, coloured by the device holding it.
/// While the model runs, a highlight follows the path each token takes.
class LayerStrip extends StatelessWidget {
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
  Widget build(BuildContext context) => Semantics(
    label: shares
        .map((share) => '${share.name}: ${layerCount(share.layers)}')
        .join(', '),
    child: RunAnimation(
      running: running,
      period: const Duration(milliseconds: 1600),
      builder: (sweep) => CustomPaint(
        size: Size(double.infinity, height),
        painter: _StripPainter(shares, running, sweep),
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

/// A raised card.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.onTap,
    this.selected = false,
  });
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(18);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: colors.brightness == Brightness.dark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x0a10301c),
                  blurRadius: 2,
                  offset: Offset(0, 1),
                ),
                BoxShadow(
                  color: Color(0x0d10301c),
                  blurRadius: 20,
                  spreadRadius: -6,
                  offset: Offset(0, 8),
                ),
              ],
      ),
      child: Material(
        color: colors.surfaceContainerLowest,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// A tinted square holding an icon, used for devices, models and actions.
class Glyph extends StatelessWidget {
  const Glyph(this.icon, {super.key, this.color, this.size = 42});
  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.primary;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(size * 0.29),
        ),
        child: Icon(icon, color: tint, size: size * 0.52),
      ),
    );
  }
}

/// A page with a large title, an optional main action, and scrolling content.
class PageLayout extends StatelessWidget {
  const PageLayout({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.action,
  });
  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final roomy = box.maxWidth >= 600;
        final edge = roomy ? 32.0 : 18.0;
        final side = box.maxWidth > 760 + edge * 2
            ? (box.maxWidth - 760) / 2
            : edge;
        final heading = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(title, style: theme.textTheme.headlineMedium),
            ),
            if (subtitle case final text?) ...[
              const SizedBox(height: 6),
              Text(
                text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        );
        // Large text needs the action on a line of its own.
        final stacked =
            MediaQuery.textScalerOf(context).scale(14) > 19 ||
            box.maxWidth < 500;
        return ListView(
          // A phone's number pad has no key that closes it.
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.fromLTRB(side, roomy ? 32 : 20, side, 32),
          children: [
            if (stacked) ...[
              heading,
              if (action case final button?) ...[
                const SizedBox(height: 16),
                Align(alignment: Alignment.centerLeft, child: button),
              ],
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: heading),
                  if (action case final button?) ...[
                    const SizedBox(width: 24),
                    button,
                  ],
                ],
              ),
            const SizedBox(height: 24),
            ...children,
          ],
        );
      },
    );
  }
}

/// The heading of a group of cards.
class GroupTitle extends StatelessWidget {
  const GroupTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 28, 2, 12),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}

typedef MeshNode = ({String name, String detail, IconData icon, Color color});

/// The devices in the order each token passes through them.
class MeshMap extends StatelessWidget {
  const MeshMap({
    super.key,
    required this.nodes,
    this.running = false,
    this.ghost = false,
    this.onAdd,
  });
  final List<MeshNode> nodes;
  final bool running;

  /// Adds an empty place for a device that could join.
  final bool ghost;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final count = nodes.length + (ghost ? 1 : 0);
    return LayoutBuilder(
      builder: (context, box) {
        final pitch = box.maxWidth / count;
        final size = (pitch * 0.5).clamp(18.0, 64.0);
        final labels =
            pitch >= 96 && MediaQuery.textScalerOf(context).scale(14) <= 19;
        return RunAnimation(
          running: running,
          period: Duration(milliseconds: 700 + 500 * count),
          builder: (flow) => CustomPaint(
            painter: _LinkPainter(
              nodes: nodes,
              count: count,
              size: size,
              running: running,
              idle: colors.outline,
              flow: flow,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final node in nodes)
                  Expanded(
                    // The device list says the same in words.
                    child: ExcludeSemantics(
                      child: Column(
                        children: [
                          Container(
                            width: size,
                            height: size,
                            decoration: BoxDecoration(
                              color: Color.alphaBlend(
                                node.color.withValues(alpha: 0.16),
                                colors.surfaceContainerLowest,
                              ),
                              border: Border.all(
                                color: node.color.withValues(alpha: 0.55),
                                width: 1.5,
                              ),
                              borderRadius: BorderRadius.circular(size * 0.3),
                            ),
                            child: Icon(
                              node.icon,
                              color: node.color,
                              size: size * 0.46,
                            ),
                          ),
                          if (labels) ...[
                            const SizedBox(height: 10),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Text(
                                node.name,
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall,
                              ),
                            ),
                            Text(
                              node.detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                if (ghost)
                  Expanded(
                    child: Column(
                      children: [
                        Material(
                          type: MaterialType.transparency,
                          child: Semantics(
                            container: true,
                            label: 'Add another device',
                            button: true,
                            child: InkWell(
                              onTap: onAdd,
                              borderRadius: BorderRadius.circular(size * 0.3),
                              child: SizedBox(
                                width: size,
                                height: size,
                                child: Icon(
                                  Icons.add_rounded,
                                  color: colors.primary,
                                  size: size * 0.42,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (labels) ...[
                          const SizedBox(height: 10),
                          ExcludeSemantics(
                            child: Text(
                              'Another device',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LinkPainter extends CustomPainter {
  _LinkPainter({
    required this.nodes,
    required this.count,
    required this.size,
    required this.running,
    required this.idle,
    required this.flow,
  }) : super(repaint: flow);
  final List<MeshNode> nodes;
  final int count;
  final double size;
  final bool running;
  final Color idle;
  final Animation<double> flow;

  @override
  void paint(Canvas canvas, Size box) {
    final pitch = box.width / count;
    final y = size / 2;
    final line = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i + 1 < count; i++) {
      final from = pitch * (i + 0.5) + size / 2 + 8;
      final to = pitch * (i + 1.5) - size / 2 - 8;
      if (to <= from) continue;
      final open = i + 1 >= nodes.length;
      final start = nodes[i].color;
      final end = open ? idle : nodes[i + 1].color;
      for (var x = from; x <= to; x += 7) {
        final t = (x - from) / (to - from);
        line.color = Color.lerp(
          start,
          end,
          t,
        )!.withValues(alpha: open ? 0.45 : 0.7);
        canvas.drawLine(Offset(x, y), Offset(x + 1.5, y), line);
      }
      if (!running || !flow.isAnimating || open) continue;
      // One token travels along each link in turn.
      final step = flow.value * (nodes.length - 1) - i;
      if (step < 0 || step > 1) continue;
      final at = Offset(from + (to - from) * step, y);
      final color = Color.lerp(start, end, step)!;
      canvas
        ..drawCircle(at, 9, Paint()..color = color.withValues(alpha: 0.22))
        ..drawCircle(at, 4.5, Paint()..color = color);
    }
    if (count > nodes.length) {
      // The empty place has a dashed outline.
      final outline = Path()
        ..addRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(pitch * (count - 0.5), y),
              width: size - 2,
              height: size - 2,
            ),
            Radius.circular(size * 0.3),
          ),
        );
      final dash = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = idle.withValues(alpha: 0.6);
      for (final metric in outline.computeMetrics()) {
        for (var d = 0.0; d < metric.length; d += 9) {
          canvas.drawPath(metric.extractPath(d, d + 5), dash);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) => true;
}

/// A setting that is on or off, with the platform's own switch.
class Toggle extends StatelessWidget {
  const Toggle({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });
  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Theme(
      data: theme.copyWith(
        highlightColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        focusColor: colors.primary.withValues(alpha: 0.07),
      ),
      child: _Bleed(
        10,
        child: SwitchListTile.adaptive(
          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          hoverColor: Colors.transparent,
          activeTrackColor: colors.primary,
          activeThumbColor: theme.brightness == Brightness.dark
              ? colors.onPrimary
              : Colors.white,
          title: title,
          subtitle: subtitle,
          value: value,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Lets a highlight reach past the text it surrounds, which stays aligned.
class _Bleed extends SingleChildRenderObjectWidget {
  const _Bleed(this.extent, {required super.child});
  final double extent;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBleed(extent);

  @override
  void updateRenderObject(BuildContext context, _RenderBleed object) =>
      object.extent = extent;
}

class _RenderBleed extends RenderShiftedBox {
  _RenderBleed(this._extent) : super(null);
  double _extent;
  set extent(double value) {
    if (value == _extent) return;
    _extent = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    child!.layout(
      BoxConstraints.tightFor(width: constraints.maxWidth + _extent * 2),
      parentUsesSize: true,
    );
    (child!.parentData! as BoxParentData).offset = Offset(-_extent, 0);
    size = constraints.constrain(
      Size(constraints.maxWidth, child!.size.height),
    );
  }
}

/// A short state with a coloured dot.
class StatusPill extends StatelessWidget {
  const StatusPill(this.text, {super.key, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: color.withValues(alpha: 0.13),
      shape: const StadiumBorder(),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(10, 5, 12, 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              text,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// A row in the desktop and tablet sidebar.
class NavItem extends StatelessWidget {
  const NavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Marks a page where something is running.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final color = selected ? colors.primary : colors.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected
              ? colors.primary.withValues(alpha: 0.11)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: color),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: selected ? colors.primary : colors.onSurface,
                      ),
                    ),
                  ),
                  if (active)
                    Semantics(
                      label: 'Running',
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: DeviceColors.of(context).worker(0),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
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
        borderRadius: BorderRadius.circular(14),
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
