import 'dart:io';

import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../theme/theme.dart';
import 'widgets.dart';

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
      listenable: services.settings,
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
              const SectionLabel('Transfer defaults'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text(
                        'Convert to MP3',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        'Default for new syncs',
                        style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
                      ),
                      value: settings.convertToMp3,
                      onChanged: (on) => services.settings.update(
                        settings.copyWith(convertToMp3: on),
                      ),
                    ),
                    Divider(color: theme.hairline),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'MP3 bitrate',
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
                            onSelectionChanged: (values) =>
                                services.settings.update(
                                  settings.copyWith(bitrateKbps: values.first),
                                ),
                          ),
                        ],
                      ),
                    ),
                  ],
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
              const SectionLabel('About'),
              Card(
                child: Column(
                  children: [
                    const ListTile(
                      title: Text(
                        'DriveTuner',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        'Fetch, forge, and flash your audio — '
                        'no PC needed. Version 2.0.0',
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
                        applicationVersion: '2.0.0',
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
