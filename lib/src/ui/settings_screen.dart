import 'dart:io';

import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../theme/theme.dart';
import '../update/updater.dart';
import 'widgets.dart';
import 'update_sheet.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int? _cacheBytes;
  bool _measured = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_measured) {
      _measured = true;
      _measureCache();
    }
  }

  Future<void> _measureCache() async {
    final services = AppScope.of(context);
    var total = 0;
    try {
      final dir = Directory(services.library.audioDir);
      if (await dir.exists()) {
        await for (final f in dir.list()) {
          if (f is File) total += await f.length();
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _cacheBytes = total);
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.settings, services.updates]),
      builder: (context, _) {
        final settings = services.settings.settings;
        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              const SectionLabel('Appearance'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Theme',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: theme.ink,
                          ),
                        ),
                      ),
                      SegmentedButton<ThemeModeSetting>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(
                            value: ThemeModeSetting.system,
                            label: Text('Auto'),
                          ),
                          ButtonSegment(
                            value: ThemeModeSetting.light,
                            label: Text('Light'),
                          ),
                          ButtonSegment(
                            value: ThemeModeSetting.dark,
                            label: Text('Dark'),
                          ),
                        ],
                        selected: {settings.themeMode},
                        onSelectionChanged: (values) => services.settings
                            .update(settings.copyWith(themeMode: values.first)),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const SectionLabel('Editor'),
              Card(
                child: SwitchListTile.adaptive(
                  key: const Key('showAdvancedEditorToolsSwitch'),
                  title: const Text(
                    'Advanced editor tools',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Show clipboard, effects, markers, metadata, and clip arrangement tools',
                    style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
                  ),
                  value: settings.showAdvancedEditorTools,
                  onChanged: (value) => services.settings.update(
                    settings.copyWith(showAdvancedEditorTools: value),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const SectionLabel('Storage'),
              Card(
                child: ListTile(
                  title: const Text(
                    'Audio stored on this phone',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    _cacheBytes == null
                        ? 'Measuring…'
                        : '${formatBytes(_cacheBytes!)} across ${services.library.tracks.length} track(s)',
                    style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
                  ),
                  trailing: TextButton(
                    onPressed: services.library.tracks.isEmpty
                        ? null
                        : () async {
                            final ok = await confirm(
                              context,
                              title: 'Delete all library audio?',
                              message:
                                  'Every track and its audio file is removed from this phone. Files on USB drives are kept.',
                              confirmLabel: 'Delete all',
                              destructive: true,
                            );
                            if (ok && context.mounted) {
                              await services.player.stop();
                              services.library.deleteTracks(
                                List.of(services.library.tracks),
                              );
                              await _measureCache();
                              if (context.mounted) {
                                showSnack(
                                  context,
                                  'Library cleared',
                                  action: SnackBarAction(
                                    label: 'Undo',
                                    onPressed: services.library.undoDelete,
                                  ),
                                );
                              }
                            }
                          },
                    child: Text('Clear', style: TextStyle(color: theme.danger)),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const SectionLabel('Updates'),
              Card(
                child: ListTile(
                  key: const Key('appUpdatesTile'),
                  leading: Icon(
                    services.updates.updateAvailable
                        ? Icons.system_update_alt
                        : Icons.verified_outlined,
                    color: services.updates.updateAvailable
                        ? theme.accent
                        : theme.inkMuted,
                  ),
                  title: Text(
                    services.updates.updateAvailable
                        ? 'DriveTuner ${services.updates.release!.version} available'
                        : 'App updates',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    _updateSummary(services),
                    style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (services.updates.phase == UpdatePhase.checking)
                        const SizedBox(
                          width: 32,
                          height: 32,
                          child: Padding(
                            padding: EdgeInsets.all(6),
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      else
                        TextButton.icon(
                          key: const Key('checkForUpdatesButton'),
                          onPressed:
                              services.updates.phase == UpdatePhase.downloading
                              ? null
                              : () => services.updates.check(manual: true),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 36),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('Check'),
                        ),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                  onTap: () => showUpdateSheet(context, services.updates),
                ),
              ),
              const SizedBox(height: 20),
              const SectionLabel('About'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      isThreeLine: true,
                      title: const Text(
                        'DriveTuner',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Fetch, forge, and flash your audio — no PC needed.',
                            key: Key('aboutDescription'),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Version ${services.updates.appInfo.versionName} '
                            '(${services.updates.appInfo.versionCode})',
                            key: const Key('aboutVersion'),
                            style: TextStyle(
                              color: theme.inkMuted,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(color: theme.hairline),
                    ListTile(
                      title: const Text(
                        'Open-source licenses',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => showLicensePage(
                        context: context,
                        applicationName: 'DriveTuner',
                        applicationVersion:
                            services.updates.appInfo.versionName,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String _updateSummary(AppServices services) {
  final updates = services.updates;
  if (updates.error != null) return '${updates.error} Tap for details.';
  if (updates.phase == UpdatePhase.downloading) {
    return 'Downloading in Activity';
  }
  if (updates.phase == UpdatePhase.verified) return 'Downloaded and verified';
  if (updates.updateAvailable) return 'Tap to review and install';
  final checked = updates.lastCheckedAt;
  if (checked != null) {
    final local = checked.toLocal();
    return 'Version ${updates.appInfo.versionName} · checked '
        '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }
  return 'Version ${updates.appInfo.versionName} · stable GitHub releases';
}
