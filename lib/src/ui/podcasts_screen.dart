import 'package:flutter/material.dart';

import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../net/downloader.dart';
import '../net/eco99.dart';
import '../net/podcast_resolver.dart';
import '../net/rss.dart';
import '../net/youtube.dart';
import '../theme/theme.dart';
import 'widgets.dart';

class PodcastsScreen extends StatelessWidget {
  const PodcastsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: services.podcasts,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text('Podcasts'), actions: const []),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () => showAddSourceSheet(context),
            icon: const Icon(Icons.add),
            label: const Text('Add source'),
          ),
          body: const SourceListPane(),
        );
      },
    );
  }
}

class SourceListPane extends StatelessWidget {
  const SourceListPane({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: services.podcasts,
      builder: (context, _) {
        final podcasts = services.podcasts;
        return podcasts.shows.isEmpty
            ? EmptyState(
                icon: Icons.source_outlined,
                title: 'No sources yet',
                message:
                    'Add podcast feeds, Spotify links, YouTube channels, or Eco99fm program links. Shared program links start downloading immediately.',
                actions: [
                  FilledButton.icon(
                    onPressed: () => showAddSourceSheet(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Add source'),
                  ),
                ],
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                itemCount: podcasts.shows.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) =>
                    _ShowCard(show: podcasts.shows[index]),
              );
      },
    );
  }
}

class _ShowCard extends StatelessWidget {
  const _ShowCard({required this.show});

  final PodcastShow show;

  String get originLabel {
    if (show.sourceLabel != 'Podcast') return show.sourceLabel;
    final host = Uri.tryParse(show.feedUrl)?.host.toLowerCase() ?? '';
    if (host.contains('youtube')) return 'YouTube';
    if (host.contains('spotify')) return 'Spotify';
    if (host.contains('eco99fm')) return 'Eco99fm';
    return 'Podcast';
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final selecting = services.podcasts.selectedFeedUrls.isNotEmpty;
    final selected = services.podcasts.selectedFeedUrls.contains(show.feedUrl);
    final fresh = services.podcasts.newEpisodeCount(show);
    return Card(
      color: selected ? theme.accent.withValues(alpha: 0.10) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Tokens.radius),
        side: BorderSide(
          color: selected ? theme.accent : theme.hairline,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radius),
        onTap: selecting
            ? () => services.podcasts.toggleShowSelection(show.feedUrl)
            : () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ShowScreen(feedUrl: show.feedUrl),
                ),
              ),
        onLongPress: () => services.podcasts.toggleShowSelection(show.feedUrl),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              ArtworkTile(
                name: show.name,
                imageUrl: show.artworkUrl,
                size: 54,
                icon: Icons.podcasts_outlined,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    BidiText(
                      show.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: theme.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    MetaText([
                      originLabel,
                      show.author,
                      '${services.podcasts.downloadedEpisodeCount(show)} saved',
                    ]),
                  ],
                ),
              ),
              if (selecting)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  child: Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    color: selected ? theme.accent : theme.inkMuted,
                  ),
                ),
              if (fresh > 0)
                Container(
                  margin: const EdgeInsetsDirectional.only(start: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: theme.accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$fresh new',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
              if (!selecting) Icon(Icons.chevron_right, color: theme.inkMuted),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Show page
// ---------------------------------------------------------------------------

class ShowScreen extends StatefulWidget {
  const ShowScreen({super.key, required this.feedUrl});

  final String feedUrl;

  @override
  State<ShowScreen> createState() => _ShowScreenState();
}

class _ShowScreenState extends State<ShowScreen> {
  var _visibleCount = 30;
  bool _initialLoadStarted = false;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: services.podcasts,
      builder: (context, _) {
        final podcasts = services.podcasts;
        final theme = Theme.of(context);
        final show = podcasts.shows
            .where((s) => s.feedUrl == widget.feedUrl)
            .firstOrNull;
        if (show == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Show')),
            body: const EmptyState(
              icon: Icons.podcasts,
              title: 'Show removed',
              message: 'This show is no longer in your favorites.',
            ),
          );
        }
        final feed = podcasts.feeds[show.feedUrl];
        final refreshing = podcasts.refreshing.contains(show.feedUrl);
        if (feed == null && !refreshing && !_initialLoadStarted) {
          _initialLoadStarted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            final error = await podcasts.refresh(show);
            if (error != null && context.mounted) {
              showSnack(context, error, isError: true);
            }
          });
        }
        if (feed != null) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => podcasts.markSeen(show),
          );
        }
        final episodes = feed?.episodes ?? const <FeedEpisode>[];
        return Scaffold(
          appBar: AppBar(
            title: BidiText(
              show.name,
              style: const TextStyle(fontSize: 19),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              IconButton(
                tooltip: 'Remove from favorites',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  final ok = await confirm(
                    context,
                    title: 'Remove "${show.name}"?',
                    message:
                        'Downloaded episodes stay in your library; only the favorite is removed.',
                    confirmLabel: 'Remove',
                    destructive: true,
                  );
                  if (ok && context.mounted) {
                    await podcasts.removeShow(show);
                    if (context.mounted) Navigator.pop(context);
                  }
                },
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: () async {
              final error = await podcasts.refresh(show);
              if (error != null && context.mounted) {
                showSnack(context, error, isError: true);
              }
            },
            child: episodes.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 80),
                      if (refreshing || feed == null)
                        const Center(child: CircularProgressIndicator())
                      else
                        const EmptyState(
                          icon: Icons.podcasts,
                          title: 'No episodes',
                          message:
                              'The feed did not list any downloadable episodes. Pull down to try again.',
                        ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    cacheExtent: 900,
                    itemCount:
                        episodes.length.clamp(0, _visibleCount) +
                        (episodes.length > _visibleCount ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      if (index >= _visibleCount) {
                        return Center(
                          child: TextButton(
                            onPressed: () =>
                                setState(() => _visibleCount += 30),
                            child: Text(
                              'Show more (${episodes.length - _visibleCount} left)',
                            ),
                          ),
                        );
                      }
                      final episode = episodes[index];
                      return _EpisodeRow(
                        key: ValueKey(episode.audioUrl),
                        show: show,
                        episode: episode,
                      );
                    },
                  ),
          ),
          bottomNavigationBar: refreshing && episodes.isNotEmpty
              ? LinearProgressIndicator(
                  minHeight: 3,
                  backgroundColor: theme.paper,
                )
              : null,
        );
      },
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({super.key, required this.show, required this.episode});

  final PodcastShow show;
  final FeedEpisode episode;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    final libraryDurationMs = services.podcasts
        .downloadedTrackFor(show, episode)
        ?.durationMs;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            ArtworkTile(
              name: episode.title,
              imageUrl: episode.imageUrl.isEmpty
                  ? show.artworkUrl
                  : episode.imageUrl,
              size: 48,
              icon: Icons.play_circle_outline,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BidiText(
                    episode.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: theme.ink,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: MetaText([
                          if (episode.publishedAt != null)
                            formatDate(episode.publishedAt!.toLocal()),
                          if (episode.sizeBytes != null)
                            formatBytes(episode.sizeBytes!),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      MediaLength(episode.durationMs ?? libraryDurationMs),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _EpisodeAction(show: show, episode: episode),
          ],
        ),
      ),
    );
  }
}

class _EpisodeAction extends StatelessWidget {
  const _EpisodeAction({required this.show, required this.episode});

  final PodcastShow show;
  final FeedEpisode episode;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.podcasts, services.activity]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final podcasts = services.podcasts;
        final currentShow = podcasts.shows
            .where((s) => s.feedUrl == show.feedUrl)
            .firstOrNull;
        final downloaded =
            currentShow != null && podcasts.isDownloaded(currentShow, episode);
        final downloading = podcasts.downloadingEpisodeUrls.contains(
          episode.audioUrl,
        );
        final task = services.activity.tasks
            .where(
              (t) =>
                  t.state == AppTaskState.running && t.label == episode.title,
            )
            .firstOrNull;

        if (downloaded) {
          return Tooltip(
            message: 'In your library',
            child: Icon(Icons.check_circle, color: theme.success),
          );
        }
        if (downloading) {
          return SizedBox(
            width: 36,
            height: 36,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircularProgressIndicator(
                  strokeWidth: 3,
                  value: task != null && task.progress >= 0
                      ? task.progress
                      : null,
                ),
                if (task?.cancel != null)
                  IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 14,
                    tooltip: 'Cancel download',
                    icon: const Icon(Icons.close),
                    onPressed: task!.cancel,
                  ),
              ],
            ),
          );
        }
        return IconButton.outlined(
          tooltip: 'Download episode',
          style: IconButton.styleFrom(side: BorderSide(color: theme.hairline)),
          icon: Icon(Icons.download_outlined, color: theme.accent),
          onPressed: currentShow == null
              ? null
              : () => podcasts.downloadEpisode(
                  currentShow,
                  episode,
                  onDone: (message, {required bool isError}) {
                    if (context.mounted) {
                      showSnack(context, message, isError: isError);
                    }
                  },
                ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Add source sheet (search by name or paste link)
// ---------------------------------------------------------------------------

void showAddSourceSheet(BuildContext context) {
  showAppModalBottomSheet<void>(
    context: context,
    builder: (_) => const _AddShowSheet(),
  );
}

class _AddShowSheet extends StatefulWidget {
  const _AddShowSheet();

  @override
  State<_AddShowSheet> createState() => _AddShowSheetState();
}

enum _SourceSearchType {
  all('All sources', 'sources', Icons.travel_explore),
  podcast('Podcasts / RSS', 'podcasts', Icons.podcasts_outlined),
  youtube('YouTube', 'YouTube channels', Icons.smart_display_outlined),
  eco99('Eco99fm', 'Eco99fm program links', Icons.radio_outlined),
  spotify('Spotify', 'Spotify links', Icons.music_note_outlined);

  const _SourceSearchType(this.label, this.emptyName, this.icon);

  final String label;
  final String emptyName;
  final IconData icon;
}

class _AddShowSheetState extends State<_AddShowSheet> {
  final _query = TextEditingController();
  bool _busy = false;
  String? _error;
  List<ShowSearchResult> _results = [];
  _SourceSearchType _sourceType = _SourceSearchType.all;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final services = AppScope.of(context);
    final input = _query.text.trim();
    if (input.isEmpty) {
      setState(() => _error = 'Type a show name or paste a link');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _results = [];
    });
    try {
      final isLink = firstHttpUrl(input) != null;
      if (isLink) {
        final resolved = await _resolveTypedLink(input);
        if (!mounted) return;
        switch (resolved) {
          case ResolvedShow(
            :final feedUrl,
            :final feed,
            :final matchedEpisode,
            :final sourceLabel,
          ):
            final show = await services.podcasts.addShow(
              feedUrl,
              feed,
              sourceLabel: sourceLabel,
            );
            if (!mounted) return;
            final messenger = ScaffoldMessenger.of(context);
            final theme = Theme.of(context);
            Navigator.pop(context);
            if (matchedEpisode != null) {
              showSnackOn(
                messenger,
                theme,
                'Added "${feed.title}" and started downloading "${matchedEpisode.title}"',
              );
              services.podcasts.downloadEpisode(
                show,
                matchedEpisode,
                onDone: (message, {required bool isError}) {
                  showSnackOn(messenger, theme, message, isError: isError);
                },
              );
            } else {
              showSnack(context, 'Added "${feed.title}" to your sources');
            }
          case ResolvedPlaylist():
            final messenger = ScaffoldMessenger.of(context);
            final theme = Theme.of(context);
            Navigator.pop(context);
            void report(String message, {required bool isError}) =>
                showSnackOn(messenger, theme, message, isError: isError);
            report(
              'Downloading ${resolved.items.length} items from '
              '"${resolved.name}" to Media one by one',
              isError: false,
            );
            services.downloadPlaylist(resolved, report: report);
          case ResolvedAudio():
            setState(() {
              _busy = false;
              _error =
                  'That is a direct audio link — use "Add audio" in Media instead.';
            });
        }
      } else {
        final results = await _searchTyped(input);
        if (!mounted) return;
        setState(() {
          _busy = false;
          _results = results;
          _error = results.isEmpty
              ? 'No ${_sourceType.emptyName} found for "$input"'
              : null;
        });
      }
    } on DownloadFailure catch (e) {
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _error = 'Search failed: $e';
      });
    }
  }

  Future<ResolvedInput> _resolveTypedLink(String input) async {
    final services = AppScope.of(context);
    final raw = firstHttpUrl(input.trim()) ?? input.trim();
    final uri = Uri.tryParse(raw);
    switch (_sourceType) {
      case _SourceSearchType.all:
        return services.podcasts.resolver.resolve(input);
      case _SourceSearchType.podcast:
        if (uri == null ||
            isYouTubeUrl(uri) ||
            uri.host.contains('spotify.com') ||
            looksLikeAudioUrl(uri)) {
          throw DownloadFailure('Paste an RSS podcast feed link');
        }
        final feed = await services.podcasts.resolver.fetchFeed(raw);
        return ResolvedShow(feedUrl: raw, feed: feed, sourceLabel: 'Podcast');
      case _SourceSearchType.youtube:
        if (uri == null || !isYouTubeUrl(uri)) {
          throw DownloadFailure('Paste a YouTube channel or video link');
        }
        return services.podcasts.resolver.resolve(input);
      case _SourceSearchType.eco99:
        if (uri == null || !isEco99Url(uri)) {
          throw DownloadFailure('Paste an Eco99fm program or playlist link');
        }
        return services.podcasts.resolver.resolve(input);
      case _SourceSearchType.spotify:
        if (uri == null || !uri.host.contains('spotify.com')) {
          throw DownloadFailure(
            'Paste a Spotify show, episode, playlist, or song link',
          );
        }
        return services.podcasts.resolver.resolve(input);
    }
  }

  Future<List<ShowSearchResult>> _searchTyped(String input) async {
    final resolver = AppScope.of(context).podcasts.resolver;
    switch (_sourceType) {
      case _SourceSearchType.all:
        final podcasts = await resolver.searchShows(input);
        final youtube = await resolver.searchYouTubeChannels(input);
        return [...podcasts, ...youtube];
      case _SourceSearchType.podcast:
        return resolver.searchShows(input);
      case _SourceSearchType.youtube:
        return resolver.searchYouTubeChannels(input);
      case _SourceSearchType.eco99:
        throw DownloadFailure(
          'Eco99fm search needs a program or playlist link',
        );
      case _SourceSearchType.spotify:
        throw DownloadFailure(
          'Spotify search needs a Spotify show or episode link',
        );
    }
  }

  Future<void> _pick(ShowSearchResult result) async {
    final services = AppScope.of(context);
    setState(() => _busy = true);
    try {
      final feed = await services.podcasts.resolver.fetchFeed(result.feedUrl);
      if (!mounted) return;
      await services.podcasts.addShow(
        result.feedUrl,
        feed,
        sourceLabel: result.sourceLabel,
      );
      if (!mounted) return;
      Navigator.pop(context);
      showSnack(context, 'Added "${result.name}" to your sources');
    } catch (e) {
      setState(() {
        _busy = false;
        _error = 'Could not read the feed for "${result.name}"';
      });
    }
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
            'Add source',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: theme.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Choose a source type, then search by name or paste a matching link.',
            style: TextStyle(fontSize: 13.5, color: theme.inkMuted),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<_SourceSearchType>(
            initialValue: _sourceType,
            items: [
              for (final type in _SourceSearchType.values)
                DropdownMenuItem(
                  value: type,
                  child: Row(
                    children: [
                      Icon(type.icon, size: 18),
                      const SizedBox(width: 10),
                      Text(type.label),
                    ],
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value == null) return;
                    setState(() {
                      _sourceType = value;
                      _error = null;
                      _results = [];
                    });
                  },
            decoration: const InputDecoration(
              labelText: 'Source type',
              prefixIcon: Icon(Icons.tune, size: 20),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _query,
            enabled: !_busy,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              hintText: 'Source name or link…',
              prefixIcon: Icon(_sourceType.icon, size: 20),
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Find source'),
            ),
          ),
          if (_results.isNotEmpty) ...[
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _results.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final result = _results[index];
                  return ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: theme.hairline),
                    ),
                    leading: ArtworkTile(
                      name: result.name,
                      imageUrl: result.artworkUrl,
                      size: 40,
                      icon: Icons.podcasts_outlined,
                    ),
                    title: BidiText(
                      result.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: MetaText([result.sourceLabel, result.author]),
                    trailing: const Icon(Icons.add_circle_outline),
                    onTap: _busy ? null : () => _pick(result),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
