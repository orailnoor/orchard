import 'package:flutter/material.dart';

import 'models.dart';
import 'ui.dart';

/// The curated models, with what each needs and how far its download is.
class ModelCatalog extends StatelessWidget {
  const ModelCatalog({
    super.key,
    required this.library,
    required this.technical,
    required this.onUse,
    this.current,
    this.budget = 0,
    this.helped = false,
    this.offline = false,
  });
  final ModelLibrary library;
  final bool technical;

  /// Null while the model cannot be changed.
  final ValueChanged<String>? onUse;
  final String? current;

  /// The memory these devices can offer together, or 0 when it is unknown.
  final int budget;

  /// Whether other devices are part of the budget.
  final bool helped;

  /// Android sends all of the app's traffic to a joined direct network.
  final bool offline;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (offline)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text('Leave the direct network to download models.'),
          ),
        if (!library.initialized)
          const LinearProgressIndicator(semanticsLabel: 'Opening the library')
        else if (library.error case final error?)
          Text(error)
        else
          for (final entry in library.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _card(context, entry),
            ),
      ],
    ),
  );

  Widget _card(BuildContext context, ModelDownload entry) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final model = entry.model;
    final phase = entry.phase;
    final progress = entry.received / model.bytes;
    final using = entry.path != null && entry.path == current;
    // The weights need some room beside them for the conversation.
    final fits = model.bytes * 11 ~/ 10 <= budget;
    final fit = budget <= 0
        ? null
        : fits
        ? helped
              ? 'Should fit across your devices'
              : 'Should fit on this device'
        : 'Too big for now. Add a device to share it.';
    final status = switch (phase) {
      DownloadPhase.downloading when technical && entry.bytesPerSecond > 0 =>
        '${formatBytes(entry.received)} of ${formatBytes(model.bytes)} · ${formatBytes(entry.bytesPerSecond)}/s',
      DownloadPhase.downloading =>
        '${formatBytes(entry.received)} of ${formatBytes(model.bytes)}',
      DownloadPhase.paused => 'Paused at ${(progress * 100).floor()}%',
      DownloadPhase.verifying =>
        technical ? 'Checking SHA-256' : 'Checking download…',
      DownloadPhase.failed => entry.error ?? 'Download interrupted',
      DownloadPhase.ready || DownloadPhase.available => null,
    };
    final action = switch (phase) {
      DownloadPhase.downloading => OutlinedButton(
        onPressed: () => library.pause(entry),
        child: const Text('Pause'),
      ),
      DownloadPhase.verifying => null,
      DownloadPhase.ready when using => StatusPill(
        'In use',
        color: colors.primary,
      ),
      DownloadPhase.ready => FilledButton(
        onPressed: onUse == null ? null : () => onUse!(entry.path!),
        child: const Text('Use model'),
      ),
      _ => OutlinedButton.icon(
        onPressed: offline ? null : () => library.download(entry),
        icon: const Icon(Icons.download_rounded, size: 18),
        label: Text(entry.received > 0 ? 'Resume' : 'Download'),
      ),
    };
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(model.name, style: theme.textTheme.titleMedium),
        const SizedBox(height: 2),
        Text(
          [
            formatBytes(model.bytes),
            if (technical) 'Q4_K_M',
            if (phase == DownloadPhase.ready) 'Downloaded',
            ?fit,
          ].join(' · '),
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
    return Panel(
      selected: using,
      child: LayoutBuilder(
        builder: (context, box) {
          final stacked =
              box.maxWidth < 340 ||
              MediaQuery.textScalerOf(context).scale(14) > 19;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (!stacked) ...[
                    const Glyph(Icons.layers_rounded),
                    const SizedBox(width: 14),
                  ],
                  Expanded(child: title),
                  if (!stacked && action != null) ...[
                    const SizedBox(width: 12),
                    action,
                  ],
                ],
              ),
              if (status != null) ...[
                const SizedBox(height: 12),
                Text(
                  status,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: phase == DownloadPhase.failed ? colors.error : null,
                  ),
                ),
              ],
              if (phase == DownloadPhase.downloading ||
                  phase == DownloadPhase.verifying)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: LinearProgressIndicator(
                    semanticsLabel: 'Download progress',
                    value: phase == DownloadPhase.downloading ? progress : null,
                  ),
                ),
              if (stacked && action != null) ...[
                const SizedBox(height: 14),
                Align(alignment: Alignment.centerLeft, child: action),
              ],
            ],
          );
        },
      ),
    );
  }
}
