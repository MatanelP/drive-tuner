import 'package:flutter/material.dart';

import '../core/formats.dart';
import '../update/updater.dart';
import '../theme/theme.dart';
import 'widgets.dart';

Future<void> showUpdateSheet(BuildContext context, UpdateController updates) =>
    showAppModalBottomSheet<void>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: updates,
        builder: (context, _) => _UpdateSheet(updates: updates),
      ),
    );

class _UpdateSheet extends StatelessWidget {
  const _UpdateSheet({required this.updates});

  final UpdateController updates;

  @override
  Widget build(BuildContext context) {
    final release = updates.release;
    final visibleRelease = updates.isNewerThanLatestRelease ? null : release;
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      child: SingleChildScrollView(
        padding: sheetInsets(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.system_update_alt, color: theme.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    release == null
                        ? 'DriveTuner updates'
                        : updates.updateAvailable
                        ? 'DriveTuner ${release.version}'
                        : 'DriveTuner ${updates.appInfo.versionName}',
                    style: TextStyle(
                      color: theme.ink,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _statusText(updates),
              style: TextStyle(color: theme.inkMuted, height: 1.35),
            ),
            if (visibleRelease != null) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 14,
                runSpacing: 6,
                children: [
                  Text(
                    formatBytes(visibleRelease.apkSize),
                    style: TextStyle(color: theme.inkMuted, fontSize: 12.5),
                  ),
                  if (visibleRelease.publishedAt != null)
                    Text(
                      _date(visibleRelease.publishedAt!),
                      style: TextStyle(color: theme.inkMuted, fontSize: 12.5),
                    ),
                ],
              ),
              if (visibleRelease.notes.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text(
                  'What changed',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Container(
                  constraints: const BoxConstraints(maxHeight: 220),
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.surface2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.hairline),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      visibleRelease.notes,
                      style: TextStyle(color: theme.ink, height: 1.4),
                    ),
                  ),
                ),
              ],
            ],
            if (updates.error != null) ...[
              const SizedBox(height: 14),
              Text(updates.error!, style: TextStyle(color: theme.danger)),
            ],
            if (updates.phase == UpdatePhase.permissionRequired) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.surface2,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'Android must allow DriveTuner to request package installs. '
                  'The system installer will still ask you to confirm the update.',
                ),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (updates.updateAvailable &&
                    updates.phase != UpdatePhase.installing)
                  TextButton(
                    onPressed: () async {
                      await updates.defer();
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: const Text('Later'),
                  ),
                const SizedBox(width: 8),
                _primaryAction(context),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _primaryAction(BuildContext context) => switch (updates.phase) {
    UpdatePhase.checking => const FilledButton(
      onPressed: null,
      child: Text('Checking…'),
    ),
    UpdatePhase.downloading => FilledButton.icon(
      onPressed: updates.cancelDownload,
      icon: const Icon(Icons.close),
      label: const Text('Cancel download'),
    ),
    UpdatePhase.verified => FilledButton.icon(
      onPressed: updates.install,
      icon: const Icon(Icons.install_mobile),
      label: const Text('Install'),
    ),
    UpdatePhase.permissionRequired => FilledButton.icon(
      onPressed: updates.openInstallPermissionSettings,
      icon: const Icon(Icons.settings),
      label: const Text('Open settings'),
    ),
    UpdatePhase.installing => const FilledButton(
      onPressed: null,
      child: Text('Continue in Android'),
    ),
    UpdatePhase.available => FilledButton.icon(
      onPressed: updates.download,
      icon: const Icon(Icons.download),
      label: const Text('Download update'),
    ),
    _ => FilledButton.icon(
      onPressed: () => updates.check(manual: true),
      icon: const Icon(Icons.refresh),
      label: const Text('Check again'),
    ),
  };
}

String _statusText(UpdateController updates) => switch (updates.phase) {
  UpdatePhase.idle => 'Check GitHub Releases for a newer stable version.',
  UpdatePhase.checking => 'Checking the latest stable GitHub release…',
  UpdatePhase.upToDate =>
    updates.isNewerThanLatestRelease
        ? 'This build is newer than the latest published release '
              '(${updates.release!.version}).'
        : 'Version ${updates.appInfo.versionName} is the latest stable release.',
  UpdatePhase.available =>
    'A newer stable version is available. Downloading starts only when you choose it.',
  UpdatePhase.downloading =>
    'The update is downloading in Activity. You can keep using DriveTuner.',
  UpdatePhase.verified =>
    'The checksum, package, version, and signing certificate are verified.',
  UpdatePhase.permissionRequired => 'Install permission is required.',
  UpdatePhase.installing =>
    'Follow Android’s installer confirmation to complete the update.',
  UpdatePhase.failed => 'The update could not be completed.',
};

String _date(DateTime value) {
  final local = value.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-'
      '${local.month.toString().padLeft(2, '0')}-'
      '${local.day.toString().padLeft(2, '0')}';
}
