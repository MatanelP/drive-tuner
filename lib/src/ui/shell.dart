import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../domain/models.dart';
import '../net/downloader.dart';
import '../theme/theme.dart';
import 'drive_screen.dart';
import 'library_screen.dart';
import 'settings_screen.dart';
import 'transfer_screen.dart';
import 'update_sheet.dart';
import 'widgets.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _tab = 0;
  AppServices? _shareServices;
  StreamSubscription<String>? _shareSub;
  int _seenAttachSignal = 0;
  String? _promptedUpdateVersion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = AppScope.of(context);
    if (identical(_shareServices, services)) return;
    _shareSub?.cancel();
    _shareServices?.drive.removeListener(_handleDriveAttach);
    _shareServices?.updates.removeListener(_handleUpdateState);
    _shareServices = services;
    _shareSub = services.share.sharedText.listen(
      _handleSharedText,
      onError: (_) {},
    );
    services.drive.addListener(_handleDriveAttach);
    services.updates.addListener(_handleUpdateState);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_consumeInitialShare(services));
    _handleDriveAttach();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(services.updates.check());
    });
  }

  @override
  void dispose() {
    _shareSub?.cancel();
    _shareServices?.drive.removeListener(_handleDriveAttach);
    _shareServices?.updates.removeListener(_handleUpdateState);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_shareServices?.updates.resumeInstallAfterPermission());
    }
  }

  void _handleUpdateState() {
    if (!mounted) return;
    final updates = _shareServices!.updates;
    final version = updates.release?.version;
    if (!updates.shouldPrompt ||
        version == null ||
        version == _promptedUpdateVersion) {
      return;
    }
    _promptedUpdateVersion = version;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !updates.shouldPrompt) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentMaterialBanner();
      messenger.showMaterialBanner(
        MaterialBanner(
          leading: const Icon(Icons.system_update_alt),
          content: Text('DriveTuner $version is available.'),
          actions: [
            TextButton(
              onPressed: () async {
                messenger.hideCurrentMaterialBanner();
                await updates.defer();
              },
              child: const Text('Later'),
            ),
            TextButton(
              onPressed: () {
                messenger.hideCurrentMaterialBanner();
                showUpdateSheet(context, updates);
              },
              child: const Text('View update'),
            ),
          ],
        ),
      );
    });
  }

  void _handleDriveAttach() {
    if (!mounted) return;
    final signal = AppScope.of(context).drive.attachSignal;
    if (signal <= _seenAttachSignal) return;
    _seenAttachSignal = signal;
    setState(() => _tab = 1);
  }

  Future<void> _consumeInitialShare(AppServices services) async {
    final text = await services.share.consumeSharedText();
    if (!mounted || text == null || text.isEmpty) return;
    await _handleSharedText(text);
  }

  Future<void> _handleSharedText(String text) async {
    if (!mounted) return;
    final services = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final theme = Theme.of(context);
    void report(String message, {required bool isError}) =>
        showSnackOn(messenger, theme, message, isError: isError);
    try {
      await services.importLinkFromText(text, report: report);
      if (mounted) setState(() => _tab = 0);
    } on DownloadFailure catch (e) {
      report(e.message, isError: true);
    } catch (e) {
      report('Could not import shared link: $e', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return Scaffold(
      body: AnimatedSwitcher(
        duration: Tokens.motion,
        switchInCurve: Tokens.curve,
        switchOutCurve: Tokens.curve,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.015),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: switch (_tab) {
          0 => const LibraryScreen(key: ValueKey('media')),
          1 => const TransferScreen(key: ValueKey('transfer')),
          _ => const DriveScreen(key: ValueKey('drive')),
        },
      ),
      bottomNavigationBar: ListenableBuilder(
        listenable: Listenable.merge([services.library, services.transfer]),
        builder: (context, _) {
          final selected = services.library.selectedIds.length;
          return SafeArea(
            top: false,
            child: NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (index) => setState(() => _tab = index),
              destinations: [
                const NavigationDestination(
                  icon: Icon(Icons.library_music_outlined),
                  selectedIcon: Icon(Icons.library_music),
                  label: 'Media',
                ),
                NavigationDestination(
                  icon: Badge(
                    isLabelVisible: selected > 0,
                    label: Text('$selected'),
                    child: const Icon(Icons.swap_horiz_outlined),
                  ),
                  selectedIcon: Badge(
                    isLabelVisible: selected > 0,
                    label: Text('$selected'),
                    child: const Icon(Icons.swap_horiz),
                  ),
                  label: 'Transfer',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.usb_outlined),
                  selectedIcon: Icon(Icons.usb),
                  label: 'Drive',
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class SettingsButton extends StatelessWidget {
  const SettingsButton({super.key});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Settings',
      icon: const Icon(Icons.settings_outlined),
      onPressed: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
    );
  }
}

/// App-bar action showing background work with a live progress arc.
class ActivityButton extends StatelessWidget {
  const ActivityButton({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: services.activity,
      builder: (context, _) {
        final running = services.activity.tasks
            .where((t) => t.state == AppTaskState.running)
            .toList();
        return IconButton(
          tooltip: 'Activity',
          onPressed: () => _showActivitySheet(context),
          icon: running.isEmpty
              ? const Icon(Icons.notifications_none)
              : Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        value:
                            running.length == 1 && running.first.progress >= 0
                            ? running.first.progress
                            : null,
                      ),
                    ),
                    Text(
                      '${running.length}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: theme.accent,
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

void _showActivitySheet(BuildContext context) {
  final services = AppScope.of(context);
  showAppModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => ListenableBuilder(
      listenable: services.activity,
      builder: (context, _) {
        final tasks = services.activity.tasks;
        final theme = Theme.of(context);
        return Padding(
          padding: sheetInsets(context),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 0, 0, 4),
                  child: Row(
                    children: [
                      Text(
                        'Activity',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: theme.ink,
                        ),
                      ),
                      const Spacer(),
                      if (tasks.any((t) => t.state != AppTaskState.running))
                        TextButton(
                          onPressed: services.activity.clearFinished,
                          child: const Text('Clear finished'),
                        ),
                    ],
                  ),
                ),
                if (tasks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      'Nothing happening right now.',
                      style: TextStyle(color: theme.inkMuted),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(top: 4),
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) =>
                          _ActivityRow(task: tasks[index]),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.task});

  final AppTask task;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = switch (task.kind) {
      AppTaskKind.download => Icons.download_outlined,
      AppTaskKind.sync => Icons.usb,
      AppTaskKind.import => Icons.file_open_outlined,
      AppTaskKind.edit => Icons.graphic_eq,
      AppTaskKind.update => Icons.system_update_alt,
    };
    final (statusText, statusColor) = switch (task.state) {
      AppTaskState.running => ('', theme.inkMuted),
      AppTaskState.done => ('Done', theme.success),
      AppTaskState.failed => (task.error ?? 'Failed', theme.danger),
      AppTaskState.cancelled => ('Cancelled', theme.inkMuted),
    };
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.surface2,
        borderRadius: BorderRadius.circular(Tokens.radius),
        border: Border.all(color: theme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: theme.inkMuted),
              const SizedBox(width: 10),
              Expanded(
                child: BidiText(
                  task.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: theme.ink,
                  ),
                ),
              ),
              if (task.state == AppTaskState.running && task.cancel != null)
                TextButton(
                  onPressed: task.cancel,
                  child: Text('Cancel', style: TextStyle(color: theme.danger)),
                )
              else if (statusText.isNotEmpty)
                Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: statusColor,
                  ),
                ),
            ],
          ),
          if (task.state == AppTaskState.running) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: task.progress >= 0 ? task.progress : null,
              minHeight: 5,
              borderRadius: BorderRadius.circular(3),
            ),
            if (task.detail.isNotEmpty) ...[
              const SizedBox(height: 6),
              BidiText(
                task.detail,
                style: TextStyle(fontSize: 12, color: theme.inkMuted),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
