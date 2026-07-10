import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../sync/sync_engine.dart';
import '../theme/theme.dart';
import 'shell.dart';
import 'widgets.dart';

class TransferScreen extends StatelessWidget {
  const TransferScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.drive,
        services.library,
        services.transfer,
        services.settings,
      ]),
      builder: (context, _) {
        final transfer = services.transfer;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Transfer'),
            actions: const [ActivityButton(), SettingsButton()],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _DriveCard(),
              const SizedBox(height: 20),
              if (transfer.phase == TransferPhase.idle) ...[
                const SectionLabel('Queue'),
                _QueueCard(),
                const SizedBox(height: 20),
                const SectionLabel('Options'),
                _OptionsCard(),
                const SizedBox(height: 20),
                _StartButton(),
              ] else ...[
                const SectionLabel('Sync progress'),
                _SyncRunCard(),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _DriveCard extends StatelessWidget {
  const _DriveCard();

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final drive = services.drive;
    final info = drive.drive;

    if (info == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Icon(
                drive.justEjected
                    ? Icons.check_circle_outline
                    : drive.checkingAttach
                    ? Icons.usb
                    : Icons.usb_off_outlined,
                size: 36,
                color: drive.justEjected
                    ? theme.success
                    : drive.checkingAttach
                    ? theme.accent
                    : theme.inkMuted,
              ),
              const SizedBox(height: 12),
              Text(
                drive.justEjected
                    ? 'Safe to remove the drive'
                    : drive.checkingAttach
                    ? 'USB drive detected'
                    : 'No USB drive connected',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: theme.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                drive.justEjected
                    ? 'You can unplug it now, or connect it again below.'
                    : drive.checkingAttach
                    ? 'Android is mounting the drive. This can take a few seconds, especially with larger MP3 players or USB sticks.'
                    : 'Plug an MP3 player or USB stick into this phone with an OTG adapter, then pick its root folder.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  color: theme.inkMuted,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              if (drive.checkingAttach) ...[
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
              ],
              FilledButton.icon(
                onPressed: () async {
                  final bool ok;
                  if (drive.justEjected) {
                    await drive.refresh();
                    ok = drive.drive != null;
                  } else {
                    ok = await drive.connect();
                  }
                  if (!ok && context.mounted) {
                    showSnack(
                      context,
                      drive.justEjected
                          ? 'Reconnect the USB drive and try again'
                          : 'No drive was selected',
                      isError: true,
                    );
                  }
                },
                icon: const Icon(Icons.usb),
                label: Text(
                  drive.justEjected ? 'Reconnect drive' : 'Connect drive',
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: theme.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.usb, color: theme.success),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        info.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: theme.ink,
                        ),
                      ),
                      Text(
                        'Connected',
                        style: TextStyle(fontSize: 12.5, color: theme.success),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: drive.refresh,
                ),
                OutlinedButton(
                  onPressed:
                      drive.ejecting ||
                          services.transfer.phase == TransferPhase.running
                      ? null
                      : () async {
                          final ok = await confirm(
                            context,
                            title: 'Eject drive?',
                            message:
                                'All completed files have been flushed and verified. DriveTuner will remember this drive for the next connection.',
                            confirmLabel: 'Eject',
                          );
                          if (ok) await drive.eject();
                        },
                  child: drive.ejecting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Eject'),
                ),
              ],
            ),
            if (info.totalBytes > 0) ...[
              const SizedBox(height: 16),
              CapacityBar(fraction: info.usedFraction),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${formatBytes(info.freeBytes)} free',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: theme.ink,
                    ),
                  ),
                  Text(
                    '${formatBytes(info.totalBytes)} total',
                    style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _QueueCard extends StatelessWidget {
  const _QueueCard();

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final selected = services.library.selectedTracks;
    if (selected.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            children: [
              Text(
                'Nothing queued yet',
                style: TextStyle(fontWeight: FontWeight.w600, color: theme.ink),
              ),
              const SizedBox(height: 6),
              Text(
                'Select tracks in the Library tab (long-press to start selecting), and they will appear here.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  color: theme.inkMuted,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final totalBytes = selected.fold<int>(0, (sum, t) => sum + t.sizeBytes);
    return Card(
      child: Column(
        children: [
          for (final track in selected)
            ListTile(
              dense: true,
              title: BidiText(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Row(
                children: [
                  Expanded(
                    child: MetaText([
                      track.artist,
                      trackMeta(track, includeDuration: false),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  MediaLength(track.durationMs),
                ],
              ),
              trailing: IconButton(
                tooltip: 'Remove from queue',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => services.library.toggleSelection(track.id),
              ),
            ),
          Divider(color: theme.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(
              children: [
                Text(
                  '${selected.length} track${selected.length == 1 ? '' : 's'}  ·  ~${formatBytes(totalBytes)}',
                  style: TextStyle(fontSize: 13, color: theme.inkMuted),
                ),
                const Spacer(),
                TextButton(
                  onPressed: services.library.clearSelection,
                  child: const Text('Clear all'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OptionsCard extends StatelessWidget {
  const _OptionsCard();

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final settings = services.settings.settings;
    return Card(
      child: Column(
        children: [
          SwitchListTile(
            title: const Text(
              'Convert to MP3',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              'Transcode FLAC, WAV, AAC and M4A files during transfer so any player can read them',
              style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
            ),
            value: settings.convertToMp3,
            onChanged: (on) =>
                services.settings.update(settings.copyWith(convertToMp3: on)),
          ),
          if (settings.convertToMp3) ...[
            Divider(color: theme.hairline),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'MP3 quality',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: theme.ink,
                      ),
                    ),
                  ),
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 128, label: Text('128')),
                      ButtonSegment(value: 192, label: Text('192')),
                      ButtonSegment(value: 320, label: Text('320')),
                    ],
                    selected: {settings.bitrateKbps},
                    onSelectionChanged: (values) => services.settings.update(
                      settings.copyWith(bitrateKbps: values.first),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StartButton extends StatelessWidget {
  const _StartButton();

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final drive = services.drive.drive;
    final queued = services.library.selectedIds.length;
    final missingCount = services.library.selectedTracks
        .where((t) => t.status == TrackStatus.fileMissing)
        .length;
    final settings = services.settings.settings;

    String? blocker;
    if (drive == null) {
      blocker = 'Connect a USB drive to start';
    } else if (queued == 0) {
      blocker = 'Queue at least one track to start';
    } else if (missingCount == queued) {
      blocker = 'All queued tracks are missing their files';
    }

    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton.icon(
            onPressed: blocker != null
                ? null
                : () => services.transfer.start(
                    SyncOptions(
                      convertToMp3: settings.convertToMp3,
                      bitrateKbps: settings.bitrateKbps,
                    ),
                  ),
            icon: const Icon(Icons.swap_horiz),
            label: Text(
              queued > 0
                  ? 'Sync $queued track${queued == 1 ? '' : 's'} to drive'
                  : 'Sync to drive',
            ),
          ),
        ),
        if (blocker != null) ...[
          const SizedBox(height: 8),
          Text(
            blocker,
            style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
          ),
        ] else if (missingCount > 0) ...[
          const SizedBox(height: 8),
          Text(
            '$missingCount missing track(s) will be skipped',
            style: TextStyle(fontSize: 12.5, color: theme.danger),
          ),
        ],
      ],
    );
  }
}

class _SyncRunCard extends StatelessWidget {
  const _SyncRunCard();

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final transfer = services.transfer;
    final running = transfer.phase == TransferPhase.running;
    final verifying = transfer.items.any(
      (item) => item.state == SyncItemState.verifying,
    );
    final result = transfer.result;

    return Column(
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        running
                            ? verifying
                                  ? 'Verifying copy integrity…'
                                  : 'Copying to drive…'
                            : result?.cancelled == true
                            ? 'Sync cancelled'
                            : (result?.failed ?? 0) > 0
                            ? 'Finished with problems'
                            : 'Sync complete',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: theme.ink,
                        ),
                      ),
                    ),
                    if (running) ...[
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Text(
                      '${(transfer.overall * 100).round()}%',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: theme.accent,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: transfer.overall,
                  minHeight: 7,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 16),
                for (final item in transfer.items) _SyncItemRow(item: item),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: running
                      ? OutlinedButton.icon(
                          onPressed: () async {
                            final ok = await confirm(
                              context,
                              title: 'Cancel sync?',
                              message:
                                  'The file currently copying will be removed from the drive; finished files stay.',
                              confirmLabel: 'Cancel sync',
                              destructive: true,
                            );
                            if (ok) transfer.cancel();
                          },
                          icon: const Icon(Icons.stop, size: 18),
                          label: const Text('Cancel'),
                        )
                      : FilledButton(
                          onPressed: () {
                            services.library.clearSelection();
                            transfer.reset();
                          },
                          child: const Text('Done'),
                        ),
                ),
              ],
            ),
          ),
        ),
        if (!running && result != null) ...[
          const SizedBox(height: 12),
          Text(
            '${result.succeeded} copied · ${result.failed} failed · ${result.items.length - result.succeeded - result.failed} skipped',
            style: TextStyle(fontSize: 13, color: theme.inkMuted),
          ),
        ],
      ],
    );
  }
}

class _SyncItemRow extends StatelessWidget {
  const _SyncItemRow({required this.item});

  final SyncItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, color, detail) = switch (item.state) {
      SyncItemState.pending => (Icons.schedule, theme.inkMuted, 'Waiting'),
      SyncItemState.preparing => (Icons.autorenew, theme.accent, 'Preparing'),
      SyncItemState.copying => (
        Icons.usb,
        theme.accent,
        'Copying ${(item.progress * 100).round()}%',
      ),
      SyncItemState.verifying => (
        Icons.verified_outlined,
        theme.accent,
        'Verifying file integrity',
      ),
      SyncItemState.done => (
        Icons.check_circle,
        theme.success,
        item.finalName ?? 'Done',
      ),
      SyncItemState.failed => (
        Icons.error,
        theme.danger,
        item.error ?? 'Failed',
      ),
      SyncItemState.skipped => (
        Icons.remove_circle_outline,
        theme.inkMuted,
        item.error ?? 'Skipped',
      ),
    };
    final active =
        item.state == SyncItemState.preparing ||
        item.state == SyncItemState.copying ||
        item.state == SyncItemState.verifying;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (active)
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              else
                Icon(icon, size: 18, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  item.track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: theme.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: color),
                ),
              ),
            ],
          ),
          if (active) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: item.progress > 0 ? item.progress : null,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
            ),
          ],
        ],
      ),
    );
  }
}
