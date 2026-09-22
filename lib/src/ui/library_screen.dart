import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../net/downloader.dart';
import '../theme/theme.dart';
import 'podcasts_screen.dart';
import 'shell.dart';
import 'audio_editor.dart';
import 'widgets.dart';

String _trackOriginLabel(Track track) {
  if (track.originLabel.isNotEmpty) return track.originLabel;
  final value = track.originUrl;
  if (value == null || value.isEmpty) return 'Local file';
  if (value.startsWith('yt:')) return 'YouTube';
  final host = Uri.tryParse(value)?.host.toLowerCase() ?? '';
  if (host.contains('youtube.com') || host == 'youtu.be') return 'YouTube';
  if (host.contains('spotify.com')) return 'Spotify';
  if (host.contains('eco99fm') ||
      host.contains('99fm') ||
      host.contains('mediacast')) {
    return 'Eco99fm';
  }
  return 'Direct link';
}

class _OriginLine extends StatelessWidget {
  const _OriginLine({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: Theme.of(context).inkMuted),
      ),
    ],
  );
}

enum _MediaView { tracks, sources }

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  _MediaView _view = _MediaView.tracks;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.library,
        services.player,
        services.podcasts,
      ]),
      builder: (context, _) {
        final library = services.library;
        final showingTracks = _view == _MediaView.tracks;
        final selectedCount = showingTracks
            ? library.selectedIds.length
            : services.podcasts.selectedFeedUrls.length;
        final selecting = selectedCount > 0;
        return Scaffold(
          appBar: AppBar(
            title: Text(selecting ? '$selectedCount selected' : 'Media'),
            leading: selecting
                ? IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Clear selection',
                    onPressed: () {
                      library.clearSelection();
                      services.podcasts.clearShowSelection();
                    },
                  )
                : null,
            actions: [
              if (selecting) ...[
                IconButton(
                  tooltip: 'Select all',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => showingTracks
                      ? library.selectAll()
                      : services.podcasts.selectAllShows(),
                ),
                IconButton(
                  tooltip: 'Delete selected',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => showingTracks
                      ? _deleteTracks(context, library.selectedTracks)
                      : _deleteShows(context, services.podcasts.selectedShows),
                ),
              ],
              const ActivityButton(),
              const SettingsButton(),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: showingTracks
                ? () => showImportSheet(context)
                : () => showAddSourceSheet(context),
            icon: const Icon(Icons.add),
            label: Text(showingTracks ? 'Add audio' : 'Add source'),
          ),
          body: Column(
            children: [
              _MediaSwitcher(
                view: _view,
                trackCount: library.tracks.length,
                sourceCount: services.podcasts.shows.length,
                onChanged: (view) {
                  library.clearSelection();
                  services.podcasts.clearShowSelection();
                  setState(() => _view = view);
                },
              ),
              Expanded(
                child: showingTracks
                    ? _TrackList(tracks: library.tracks)
                    : const SourceListPane(),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MediaSwitcher extends StatelessWidget {
  const _MediaSwitcher({
    required this.view,
    required this.trackCount,
    required this.sourceCount,
    required this.onChanged,
  });

  final _MediaView view;
  final int trackCount;
  final int sourceCount;
  final ValueChanged<_MediaView> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SegmentedButton<_MediaView>(
        selected: {view},
        onSelectionChanged: (values) => onChanged(values.single),
        style: ButtonStyle(
          visualDensity: VisualDensity.compact,
          side: WidgetStatePropertyAll(BorderSide(color: theme.hairline)),
        ),
        segments: [
          ButtonSegment(
            value: _MediaView.tracks,
            icon: const Icon(Icons.library_music_outlined),
            label: Text('Tracks ($trackCount)'),
          ),
          ButtonSegment(
            value: _MediaView.sources,
            icon: const Icon(Icons.source_outlined),
            label: Text('Sources ($sourceCount)'),
          ),
        ],
      ),
    );
  }
}

class _TrackList extends StatelessWidget {
  const _TrackList({required this.tracks});

  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    if (tracks.isEmpty) {
      return EmptyState(
        icon: Icons.library_music_outlined,
        title: 'Your library is empty',
        message:
            'Add audio from a link, import files from this phone, or download episodes and YouTube videos from Sources.',
        actions: [
          FilledButton.icon(
            onPressed: () => showImportSheet(context),
            icon: const Icon(Icons.add),
            label: const Text('Add audio'),
          ),
          OutlinedButton.icon(
            onPressed: () => showAddSourceSheet(context),
            icon: const Icon(Icons.source_outlined),
            label: const Text('Add source'),
          ),
        ],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      itemCount: tracks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) => TrackCard(track: tracks[index]),
    );
  }
}

Future<void> _deleteTracks(BuildContext context, List<Track> tracks) async {
  final services = AppScope.of(context);
  if (tracks.isEmpty) return;
  final ok = await confirm(
    context,
    title: 'Delete ${tracks.length} track${tracks.length == 1 ? '' : 's'}?',
    message:
        'The audio files are removed from this phone. Files already copied to a USB drive are not affected.',
    confirmLabel: 'Delete',
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  for (final t in tracks) {
    if (services.player.isCurrent(t)) await services.player.stop();
  }
  services.library.deleteTracks(tracks);
  if (!context.mounted) return;
  showSnack(
    context,
    'Deleted ${tracks.length} track${tracks.length == 1 ? '' : 's'}',
    action: SnackBarAction(
      label: 'Undo',
      onPressed: services.library.undoDelete,
    ),
  );
}

Future<void> _deleteShows(BuildContext context, List<PodcastShow> shows) async {
  final services = AppScope.of(context);
  if (shows.isEmpty) return;
  final ok = await confirm(
    context,
    title: 'Remove ${shows.length} source${shows.length == 1 ? '' : 's'}?',
    message:
        'Downloaded episodes stay in your library; only these sources are removed.',
    confirmLabel: 'Remove',
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  await services.podcasts.removeShows(shows);
  if (!context.mounted) return;
  showSnack(
    context,
    'Removed ${shows.length} source${shows.length == 1 ? '' : 's'}',
  );
}

class TrackCard extends StatelessWidget {
  const TrackCard({super.key, required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final library = services.library;
    final player = services.player;
    final selected = library.selectedIds.contains(track.id);
    final selecting = library.selectedIds.isNotEmpty;
    final isCurrent = player.isCurrent(track);
    final missing = track.status == TrackStatus.fileMissing;

    return AnimatedContainer(
      duration: Tokens.motion,
      curve: Tokens.curve,
      decoration: BoxDecoration(
        color: theme.surface2,
        borderRadius: BorderRadius.circular(Tokens.radius),
        border: Border.all(
          color: selected ? theme.accent : theme.hairline,
          width: selected ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radius),
        onTap: selecting
            ? () => library.toggleSelection(track.id)
            : missing
            ? null
            : () => player.toggle(track),
        onLongPress: () => library.toggleSelection(track.id),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              Row(
                children: [
                  _LeadingButton(
                    track: track,
                    selected: selected,
                    selecting: selecting,
                    missing: missing,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        BidiText(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: theme.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        _OriginLine(label: _trackOriginLabel(track)),
                        const SizedBox(height: 3),
                        Row(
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
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusChip(track.status),
                  _TrackMenu(track: track),
                ],
              ),
              if (isCurrent && !missing) _InlinePlayer(track: track),
            ],
          ),
        ),
      ),
    );
  }
}

class _LeadingButton extends StatelessWidget {
  const _LeadingButton({
    required this.track,
    required this.selected,
    required this.selecting,
    required this.missing,
  });

  final Track track;
  final bool selected;
  final bool selecting;
  final bool missing;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final player = services.player;
    final isCurrent = player.isCurrent(track);
    final playing = isCurrent && player.state.isPlaying;

    Widget child;
    if (selecting) {
      child = Icon(
        selected ? Icons.check_circle : Icons.radio_button_unchecked,
        key: ValueKey(selected),
        color: selected ? theme.accent : theme.inkMuted,
      );
    } else if (missing) {
      child = Icon(
        Icons.error_outline,
        key: const ValueKey('missing'),
        color: theme.danger,
      );
    } else {
      child = Icon(
        playing ? Icons.pause : Icons.play_arrow,
        key: ValueKey(playing),
        color: isCurrent ? theme.accent : theme.ink,
      );
    }

    return SizedBox(
      width: 52,
      height: 52,
      child: Stack(
        children: [
          Positioned.fill(
            child: ArtworkTile(
              name: track.title,
              imageUrl: track.artworkUrl,
              imagePath: track.artworkPath,
              size: 52,
              icon: Icons.music_note_outlined,
            ),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: theme.paper,
                shape: BoxShape.circle,
                border: Border.all(color: theme.hairline),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: AnimatedSwitcher(duration: Tokens.motion, child: child),
            ),
          ),
        ],
      ),
    );
  }
}

class _InlinePlayer extends StatelessWidget {
  const _InlinePlayer({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final state = services.player.state;
    final duration = state.durationMs > 0 ? state.durationMs : track.durationMs;
    final position = state.positionMs.clamp(0, duration);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Text(
            formatDuration(Duration(milliseconds: position)),
            style: TextStyle(fontSize: 12, color: theme.inkMuted),
          ),
          Expanded(
            child: Slider(
              value: duration > 0 ? position / duration : 0,
              onChanged: duration > 0
                  ? (v) => services.player.seek((v * duration).round())
                  : null,
            ),
          ),
          Text(
            formatDuration(Duration(milliseconds: duration)),
            style: TextStyle(fontSize: 12, color: theme.inkMuted),
          ),
          IconButton(
            tooltip: 'Stop preview',
            icon: const Icon(Icons.stop, size: 20),
            onPressed: services.player.stop,
          ),
        ],
      ),
    );
  }
}

class _TrackMenu extends StatelessWidget {
  const _TrackMenu({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final missing = track.status == TrackStatus.fileMissing;
    return MenuAnchor(
      builder: (context, controller, _) => IconButton(
        tooltip: 'Track options',
        icon: const Icon(Icons.more_vert, size: 20),
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.swap_horiz, size: 20),
          onPressed: missing
              ? null
              : () {
                  services.library.select(track.id);
                  showSnack(context, 'Added to the transfer queue');
                },
          child: const Text('Queue for transfer'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.edit_outlined, size: 20),
          onPressed: missing ? null : () => showTagEditor(context, track),
          child: const Text('Edit tags'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.content_cut, size: 20),
          onPressed: missing
              ? null
              : () {
                  services.player.stop();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => AudioEditorScreen(trackId: track.id),
                    ),
                  );
                },
          child: const Text('Edit audio'),
        ),
        if (missing && track.originUrl != null)
          MenuItemButton(
            leadingIcon: const Icon(Icons.refresh, size: 20),
            onPressed: () {
              services.library.deleteTracks([track]);
              services.library.downloadAudio(
                track.originUrl!,
                title: track.title,
                artist: track.artist,
                album: track.album,
                onDone: (message, {required bool isError}) {
                  if (context.mounted) {
                    showSnack(context, message, isError: isError);
                  }
                },
              );
            },
            child: const Text('Download again'),
          ),
        MenuItemButton(
          leadingIcon: Icon(
            Icons.delete_outline,
            size: 20,
            color: Theme.of(context).danger,
          ),
          onPressed: () => _deleteTracks(context, [track]),
          child: Text(
            'Delete',
            style: TextStyle(color: Theme.of(context).danger),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Import sheet
// ---------------------------------------------------------------------------

void showImportSheet(BuildContext context) {
  showAppModalBottomSheet<void>(
    context: context,
    builder: (_) => const _ImportSheet(),
  );
}

class _ImportSheet extends StatefulWidget {
  const _ImportSheet();

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  final _url = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _submitUrl() async {
    final services = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final theme = Theme.of(context);
    final input = _url.text.trim();
    if (input.isEmpty) {
      setState(() => _error = 'Paste a link first');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    void report(String message, {required bool isError}) =>
        showSnackOn(messenger, theme, message, isError: isError);
    try {
      await services.importLinkFromText(input, report: report);
      if (!mounted) return;
      Navigator.pop(context);
    } on DownloadFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Something went wrong: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: sheetInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Add audio',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: theme.ink,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _url,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _submitUrl(),
            decoration: InputDecoration(
              hintText:
                  'Audio URL, RSS, Spotify, YouTube, or Eco99fm program link',
              prefixIcon: const Icon(Icons.link, size: 20),
              errorText: _error,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _submitUrl,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_outlined),
              label: Text(_busy ? 'Resolving link…' : 'Fetch from link'),
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(child: Divider(color: theme.hairline)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'or',
                  style: TextStyle(color: theme.inkMuted, fontSize: 13),
                ),
              ),
              Expanded(child: Divider(color: theme.hairline)),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      Navigator.pop(context);
                      final message = await services.library
                          .importPickedFiles();
                      if (message != null && context.mounted) {
                        showSnack(context, message, isError: true);
                      }
                    },
              icon: const Icon(Icons.folder_open_outlined),
              label: const Text('Import audio or video from this phone'),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tag editor
// ---------------------------------------------------------------------------

void showTagEditor(BuildContext context, Track track) {
  showAppModalBottomSheet<void>(
    context: context,
    builder: (_) => _TagEditorSheet(track: track),
  );
}

class _TagEditorSheet extends StatefulWidget {
  const _TagEditorSheet({required this.track});

  final Track track;

  @override
  State<_TagEditorSheet> createState() => _TagEditorSheetState();
}

class _TagEditorSheetState extends State<_TagEditorSheet> {
  late final _title = TextEditingController(text: widget.track.title);
  late final _artist = TextEditingController(text: widget.track.artist);
  late final _album = TextEditingController(text: widget.track.album);
  late final _number = TextEditingController(
    text: widget.track.trackNumber > 0
        ? widget.track.trackNumber.toString()
        : '',
  );
  bool _saving = false;
  String? _titleError;

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _album.dispose();
    _number.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final services = AppScope.of(context);
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _titleError = 'A title is required');
      return;
    }
    setState(() {
      _saving = true;
      _titleError = null;
    });
    final ok = await services.library.updateTags(
      widget.track,
      title: title,
      artist: _artist.text.trim(),
      album: _album.text.trim(),
      trackNumber: (int.tryParse(_number.text.trim()) ?? 0).clamp(0, 255),
    );
    if (!mounted) return;
    Navigator.pop(context);
    showSnack(
      context,
      ok
          ? 'Tags saved — they\'ll show on your MP3 player'
          : 'Saved in library, but the file tags could not be written',
      isError: !ok,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: sheetInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Edit tags',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: theme.ink,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _title,
            decoration: InputDecoration(
              labelText: 'Title',
              errorText: _titleError,
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _artist,
            decoration: const InputDecoration(labelText: 'Artist'),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _album,
                  decoration: const InputDecoration(labelText: 'Album'),
                  textInputAction: TextInputAction.next,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _number,
                  decoration: const InputDecoration(labelText: 'Track #'),
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save tags'),
            ),
          ),
        ],
      ),
    );
  }
}
