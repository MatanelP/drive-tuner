import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../theme/theme.dart';
import 'shell.dart';
import 'widgets.dart';

enum _SortBy { name, size, date }

/// Browser for the connected USB drive.
class DriveScreen extends StatefulWidget {
  const DriveScreen({super.key});

  @override
  State<DriveScreen> createState() => _DriveScreenState();
}

class _DriveScreenState extends State<DriveScreen> {
  /// Breadcrumb stack: (name, uri) of visited folders. Empty = root.
  final List<(String, String)> _path = [];
  List<DriveEntry>? _entries;
  String? _error;
  bool _loading = false;
  _SortBy _sortBy = _SortBy.name;
  String? _loadedForUri;

  String? _currentUri(AppServices services) =>
      _path.isNotEmpty ? _path.last.$2 : services.drive.drive?.rootUri;

  Future<void> _load(AppServices services) async {
    final uri = _currentUri(services);
    if (uri == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await services.drive.list(uri);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loadedForUri = uri;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not read the drive. Try reconnecting it.';
        _loading = false;
        _loadedForUri = uri;
      });
    }
  }

  List<DriveEntry> get _sorted {
    final entries = List.of(_entries ?? const <DriveEntry>[]);
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return switch (_sortBy) {
        _SortBy.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        _SortBy.size => b.sizeBytes.compareTo(a.sizeBytes),
        _SortBy.date => (b.lastModified ?? DateTime(0)).compareTo(
          a.lastModified ?? DateTime(0),
        ),
      };
    });
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: services.drive,
      builder: (context, _) {
        final info = services.drive.drive;
        if (info == null) {
          if (_path.isNotEmpty || _entries != null) {
            _path.clear();
            _entries = null;
            _loadedForUri = null;
          }
          return Scaffold(
            appBar: AppBar(
              title: const Text('Drive'),
              actions: const [ActivityButton(), SettingsButton()],
            ),
            body: services.drive.checkingAttach
                ? const EmptyState(
                    icon: Icons.usb,
                    title: 'USB drive detected',
                    message:
                        'Waiting for Android to finish mounting the drive. This can take a few seconds.',
                    actions: [CircularProgressIndicator()],
                  )
                : EmptyState(
                    icon: Icons.usb_off_outlined,
                    title: 'No drive connected',
                    message:
                        'Connect your USB drive in the Transfer tab to browse and manage its files here.',
                    actions: [
                      FilledButton.icon(
                        onPressed: () async {
                          final ok = await services.drive.connect();
                          if (!ok && context.mounted) {
                            showSnack(
                              context,
                              'No drive was selected',
                              isError: true,
                            );
                          }
                        },
                        icon: const Icon(Icons.usb),
                        label: const Text('Connect drive'),
                      ),
                    ],
                  ),
          );
        }

        final uri = _currentUri(services);
        if (uri != null && uri != _loadedForUri && !_loading) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _load(services));
        }
        final theme = Theme.of(context);

        return Scaffold(
          appBar: AppBar(
            title: const Text('Drive'),
            actions: [
              PopupMenuButton<_SortBy>(
                tooltip: 'Sort',
                icon: const Icon(Icons.sort),
                initialValue: _sortBy,
                onSelected: (v) => setState(() => _sortBy = v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: _SortBy.name, child: Text('By name')),
                  PopupMenuItem(value: _SortBy.size, child: Text('By size')),
                  PopupMenuItem(value: _SortBy.date, child: Text('By date')),
                ],
              ),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh),
                onPressed: () {
                  services.drive.refresh();
                  _load(services);
                },
              ),
              const ActivityButton(),
              const SettingsButton(),
            ],
          ),
          body: Column(
            children: [
              if (info.totalBytes > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Column(
                    children: [
                      CapacityBar(fraction: info.usedFraction),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            info.name,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: theme.ink,
                            ),
                          ),
                          Text(
                            '${formatBytes(info.freeBytes)} free',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: theme.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              _Breadcrumbs(
                driveName: info.name,
                path: _path,
                onTap: (index) => setState(() {
                  _path.removeRange(index + 1, _path.length);
                }),
              ),
              Expanded(child: _buildList(services, theme)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildList(AppServices services, ThemeData theme) {
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'Read error',
        message: _error!,
        actions: [
          OutlinedButton(
            onPressed: () => _load(services),
            child: const Text('Retry'),
          ),
        ],
      );
    }
    if (_entries == null || _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final entries = _sorted;
    if (entries.isEmpty) {
      return const EmptyState(
        icon: Icons.folder_open_outlined,
        title: 'Empty folder',
        message: 'Files you sync will show up here.',
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(services),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: entries.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final entry = entries[index];
          return ListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: theme.hairline),
            ),
            tileColor: theme.surface2,
            leading: Icon(
              entry.isDirectory
                  ? Icons.folder_outlined
                  : entry.name.toLowerCase().endsWith('.mp3')
                  ? Icons.music_note_outlined
                  : Icons.insert_drive_file_outlined,
              color: entry.isDirectory ? theme.accent : theme.inkMuted,
            ),
            title: BidiText(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: entry.isDirectory
                ? null
                : MetaText([
                    formatBytes(entry.sizeBytes),
                    if (entry.lastModified != null)
                      formatDate(entry.lastModified!),
                  ]),
            trailing: entry.isDirectory
                ? const Icon(Icons.chevron_right)
                : IconButton(
                    tooltip: 'Delete from drive',
                    icon: Icon(
                      Icons.delete_outline,
                      size: 20,
                      color: theme.danger,
                    ),
                    onPressed: () => _delete(services, entry),
                  ),
            onTap: entry.isDirectory
                ? () => setState(() => _path.add((entry.name, entry.uri)))
                : null,
          );
        },
      ),
    );
  }

  Future<void> _delete(AppServices services, DriveEntry entry) async {
    final ok = await confirm(
      context,
      title: 'Delete "${entry.name}"?',
      message:
          'This permanently removes the file from the USB drive. It cannot be undone.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final deleted = await services.drive.delete(entry.uri);
    if (!mounted) return;
    if (deleted) {
      showSnack(context, 'Deleted ${entry.name}');
      await _load(services);
    } else {
      showSnack(context, 'Could not delete the file', isError: true);
    }
  }
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({
    required this.driveName,
    required this.path,
    required this.onTap,
  });

  final String driveName;
  final List<(String, String)> path;
  final void Function(int index) onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          _crumb(theme, driveName, path.isEmpty, () => onTap(-1)),
          for (var i = 0; i < path.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Icon(Icons.chevron_right, size: 18, color: theme.inkMuted),
            ),
            _crumb(theme, path[i].$1, i == path.length - 1, () => onTap(i)),
          ],
        ],
      ),
    );
  }

  Widget _crumb(
    ThemeData theme,
    String label,
    bool active,
    VoidCallback onTapCrumb,
  ) {
    return Center(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: active ? null : onTapCrumb,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: BidiText(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? theme.ink : theme.accent,
            ),
          ),
        ),
      ),
    );
  }
}
