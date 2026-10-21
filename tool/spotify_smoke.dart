import 'dart:io';

import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/podcast_resolver.dart';

/// Live check: reads a public playlist and a song link from Spotify, then
/// finds a YouTube match for the first songs. Downloads nothing.
Future<void> main(List<String> args) async {
  final downloader = Downloader();
  try {
    final links = args.isNotEmpty
        ? args
        : const [
            'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
            'https://open.spotify.com/track/3XmwAZpIMNpTJy8faw3ajD?si=abc',
          ];
    final resolver = PodcastResolver(downloader);
    for (final link in links) {
      final resolved = await resolver.resolve(link);
      if (resolved is! ResolvedPlaylist) {
        throw StateError('Link did not resolve to a Spotify playlist: $link');
      }
      stdout.writeln('${resolved.name}: ${resolved.items.length} item(s)');
      var matched = 0;
      final sample = resolved.items.take(8).toList();
      for (final item in sample) {
        try {
          final source = await resolver.resolveSpotifyItem(item);
          matched++;
          stdout.writeln(
            '  ${item.artists} — ${item.title} '
            '(${(item.durationMs ?? 0) ~/ 1000}s) → ${source.url}',
          );
        } on DownloadFailure catch (e) {
          stdout.writeln('  ${item.artists} — ${item.title}: ${e.message}');
        }
      }
      if (matched == 0) throw StateError('No items matched for $link');
    }
    stdout.writeln('Spotify smoke passed');
  } finally {
    downloader.close();
  }
}
