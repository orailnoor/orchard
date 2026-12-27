import 'package:flutter/material.dart';

import 'models.dart';

class ModelsView extends StatelessWidget {
  const ModelsView({
    super.key,
    required this.library,
    required this.technical,
    this.offline = false,
  });
  final ModelLibrary library;
  final bool technical;

  /// Android sends all of the app's traffic to a joined direct network.
  final bool offline;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListenableBuilder(
      listenable: library,
      builder: (context, _) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        children: [
          Text('Models', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(
            'Saved on this device, so they work offline.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          if (offline)
            const Text('Leave the direct network to download models.'),
          if (!library.initialized)
            const LinearProgressIndicator()
          else if (library.error case final error?)
            Text(error)
          else
            for (final entry in library.entries)
              _ModelRow(library, entry, technical, offline),
        ],
      ),
    ),
  );
}

class _ModelRow extends StatelessWidget {
  const _ModelRow(this.library, this.entry, this.technical, this.offline);
  final ModelLibrary library;
  final ModelDownload entry;
  final bool technical;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final model = entry.model;
    final phase = entry.phase;
    final progress = entry.received / model.bytes;
    final status = switch (phase) {
      DownloadPhase.downloading when technical && entry.bytesPerSecond > 0 =>
        '${formatBytes(entry.received)} of ${formatBytes(model.bytes)} · ${formatBytes(entry.bytesPerSecond)}/s',
      DownloadPhase.downloading =>
        '${formatBytes(entry.received)} of ${formatBytes(model.bytes)}',
      DownloadPhase.paused => 'Paused at ${(progress * 100).floor()}%',
      DownloadPhase.verifying =>
        technical ? 'Checking SHA-256' : 'Checking download…',
      DownloadPhase.ready => 'Ready on this device',
      DownloadPhase.failed => entry.error ?? 'Download interrupted',
      DownloadPhase.available => '',
    };
    final action = switch (phase) {
      DownloadPhase.downloading => OutlinedButton(
        onPressed: () => library.pause(entry),
        child: const Text('Pause'),
      ),
      DownloadPhase.verifying => null,
      DownloadPhase.ready => FilledButton(
        onPressed: () => Navigator.of(context).pop(entry.path),
        child: const Text('Use model'),
      ),
      _ => FilledButton.tonal(
        onPressed: offline ? null : () => library.download(entry),
        child: Text(entry.received > 0 ? 'Resume' : 'Download'),
      ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(model.name, style: theme.textTheme.titleMedium),
                      Text(
                        '${technical ? 'Q4_K_M · ' : ''}${formatBytes(model.bytes)}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                ?action,
              ],
            ),
            if (status.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                status,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: phase == DownloadPhase.failed
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
            ],
            if (phase == DownloadPhase.downloading ||
                phase == DownloadPhase.verifying)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(
                  value: phase == DownloadPhase.downloading ? progress : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
