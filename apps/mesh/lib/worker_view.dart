import 'package:flutter/material.dart';

import 'models.dart';
import 'network.dart';
import 'placement.dart';
import 'ui.dart';
import 'worker_session.dart';

class WorkerView extends StatelessWidget {
  const WorkerView({
    super.key,
    required this.name,
    required this.worker,
    required this.memory,
    required this.changing,
    required this.technical,
    required this.onRename,
    required this.onToggle,
    required this.onCopy,
  });

  final String name;
  final Worker? worker;
  final int memory;
  final bool changing;
  final bool technical;
  final VoidCallback onRename;

  /// Null while something else is using this device.
  final VoidCallback? onToggle;
  final ValueChanged<String> onCopy;

  @override
  Widget build(BuildContext context) {
    final current = worker;
    final busy = current?.busy.value ?? false;
    final activity = current?.activity;
    final active = busy ? activity : null;
    final session = active?.session;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = changing
        ? (current == null ? 'Starting worker' : 'Stopping worker')
        : switch (active?.phase) {
            WorkerPhase.loaded => 'Model loaded · Waiting for next prompt',
            WorkerPhase.connecting => 'Connecting…',
            WorkerPhase.receivingWeights when session != null =>
              technical ? 'Receiving weights' : 'Getting the model ready…',
            WorkerPhase.receivingWeights => 'Connected',
            WorkerPhase.processingPrompt =>
              technical ? 'Processing prompt' : 'Working on the request…',
            WorkerPhase.generating =>
              technical ? 'Running inference' : 'Helping write the answer',
            null => current == null ? 'Worker stopped' : 'Ready to connect',
          };
    final backend = switch (current?.pairing.device) {
      final String name when name.startsWith('MTL') => 'Metal',
      final String name => name,
      _ => null,
    };

    final chips = [
      ?backend,
      if (memory > 0) '${formatBytes(deviceBudget(memory))} to share',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, style: theme.textTheme.headlineSmall),
                        const SizedBox(height: 8),
                        Semantics(
                          liveRegion: true,
                          child: StatusPill(
                            status,
                            color: current == null
                                ? colors.outline
                                : colors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Edit device name',
                    onPressed: busy || changing ? null : onRename,
                    icon: const Icon(Icons.edit_rounded, size: 19),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              if (active != null) ...[
                if (session != null || technical)
                  _ActiveWork(activity: active, technical: technical),
              ] else if (current != null)
                _PairingCode(
                  code: current.code,
                  onCopy: () => onCopy(current.code),
                )
              else
                Text(
                  'Start the worker to get a pairing number, then enter that number on the device you want to help. Keep this app open while it helps.',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 16,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (current == null)
                    FilledButton.icon(
                      onPressed: changing ? null : onToggle,
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text('Start worker'),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: busy || changing ? null : onToggle,
                      icon: const Icon(Icons.stop_rounded, size: 20),
                      label: const Text('Stop worker'),
                    ),
                  if (technical && chips.isNotEmpty)
                    Text(chips.join(' · '), style: theme.textTheme.bodySmall),
                ],
              ),
              if (current == null && !changing && onToggle == null) ...[
                const SizedBox(height: 12),
                Text(
                  'This device is busy. Stop the answer or wait for it to finish first.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (busy) ...[
                const SizedBox(height: 12),
                Text(
                  active?.phase == WorkerPhase.loaded
                      ? 'To stop, first free the model’s memory on the other device.'
                      : 'To stop, first stop the answer on the other device.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        if (technical && current != null) ...[
          const SizedBox(height: 12),
          Panel(
            padding: EdgeInsets.zero,
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 24),
              childrenPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              title: const Text('Connection details'),
              children: [
                if (session != null) ...[
                  _Detail('Link', session.link),
                  if (session.medianMs != null)
                    _Detail(
                      'Median round trip',
                      '${session.medianMs!.toStringAsFixed(1)} ms',
                    ),
                  if (session.p95Ms != null)
                    _Detail(
                      '95th percentile',
                      '${session.p95Ms!.toStringAsFixed(1)} ms',
                    ),
                ],
                if (active != null) _Detail('Host address', active.peer),
                _Detail('Listening port', '${current.pairing.port}'),
                for (final route in current.pairing.addresses)
                  _Detail(route.interface, route.address),
                if (current.pairing.addresses.isEmpty)
                  const Text('No local IPv4 interface detected.'),
                if (!busy && activity != null)
                  _Detail(
                    'Last session received',
                    formatBytes(activity.received),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _PairingCode extends StatelessWidget {
  const _PairingCode({required this.code, required this.onCopy});
  final String code;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final digit = theme.textTheme.headlineMedium?.copyWith(
      fontSize: 38,
      color: theme.colorScheme.primary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Tray(
      padding: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Pairing number',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                onPressed: onCopy,
                icon: const Icon(Icons.copy_rounded, size: 17),
                label: const Text('Copy'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Semantics(
            label: code,
            child: ExcludeSemantics(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (index, value) in code.split('').indexed)
                      Container(
                        width: 58,
                        height: 74,
                        alignment: Alignment.center,
                        // A wider gap in the middle makes it easier to read out.
                        margin: EdgeInsets.only(
                          right: index == 2
                              ? 18
                              : index == code.length - 1
                              ? 0
                              : 6,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerLowest,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        // Already large, and the boxes have a fixed size.
                        child: Text(
                          value,
                          style: digit,
                          textScaler: TextScaler.noScaling,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'On the other device, open Devices, tap Add device, and enter this number.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveWork extends StatelessWidget {
  const _ActiveWork({required this.activity, required this.technical});
  final WorkerActivity activity;
  final bool technical;

  @override
  Widget build(BuildContext context) {
    final session = activity.session;
    final theme = Theme.of(context);
    final loading =
        activity.phase == WorkerPhase.receivingWeights && session != null;
    final expected = session?.assignedBytes;
    final received = loading ? activity.receivedDuringLoad : activity.received;
    return Tray(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            session?.model ?? 'Active connection',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text('For ${session?.host ?? activity.peer}'),
          if (session?.layerCount != null) ...[
            const SizedBox(height: 6),
            Text(
              'Holding ${session!.layerCount} of ${session.totalLayers} layers',
            ),
          ],
          if (loading || activity.phase == WorkerPhase.connecting) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(
              semanticsLabel: 'Weight transfer',
              value: loading && expected != null && expected > 0
                  ? (received / expected).clamp(0.0, 1.0).toDouble()
                  : null,
            ),
            if (technical && loading && expected != null && expected > 0) ...[
              const SizedBox(height: 8),
              Text(
                '${formatBytes(expected)} assigned · cached weights may skip transfer',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
          if (technical) const SizedBox(height: 8),
          if (technical)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text('${formatBytes(received)} received'),
                if (activity.bytesPerSecond > 0)
                  Text(_transferRate(activity.bytesPerSecond)),
                if (session != null) Text(session.link),
              ],
            ),
        ],
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: SelectableText('$label · $value'),
  );
}

String _transferRate(double bytesPerSecond) => bytesPerSecond < 1 << 20
    ? '${(bytesPerSecond / 1024).toStringAsFixed(1)} KiB/s'
    : '${formatBytes(bytesPerSecond.round())}/s';
