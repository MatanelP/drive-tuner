import 'dart:io';

import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/podcast_resolver.dart';

Future<void> main() async {
  final downloader = Downloader();
  final audioClient = HttpClient();
  try {
    const links = [
      'https://eco99fm.maariv.co.il/program/%D7%91%D7%95%D7%A7%D7%A8_%D7%97%D7%93%D7%A9/41389',
      'https://eco99fm.maariv.co.il/playlist/15634',
      'https://eco99fm.page.link/p4JdXEzGtTGiroYS9',
      'https://eco99fm.page.link/jgEcSkgwoBJsY8yA9',
    ];
    final resolver = PodcastResolver(downloader);
    for (final link in links) {
      final resolved = await resolver.resolve(link);
      if (resolved case ResolvedShow(:final feed, :final matchedEpisode)) {
        final episode = matchedEpisode ?? feed.episodes.first;
        final request = await audioClient.getUrl(Uri.parse(episode.audioUrl));
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-65535');
        final response = await request.close();
        final bytes = await response.fold<int>(
          0,
          (count, chunk) => count + chunk.length,
        );
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw StateError('Audio endpoint returned ${response.statusCode}');
        }
        if (bytes == 0) throw StateError('Audio endpoint returned no bytes');
        stdout.writeln(
          '${feed.title}: ${feed.episodes.length} episode(s), '
          '${episode.audioUrl} ($bytes-byte smoke)',
        );
      } else {
        throw StateError('Link did not resolve to an Eco99fm episode: $link');
      }
    }
    stdout.writeln('Eco99fm smoke passed');
  } finally {
    audioClient.close(force: true);
    downloader.close();
  }
}
