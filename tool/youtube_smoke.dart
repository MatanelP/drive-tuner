import 'dart:io';

import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/youtube.dart';

Future<void> main(List<String> args) async {
  final full = args.contains('--full');
  final ids = args.where((a) => a != '--full').toList();
  final videoId = ids.isEmpty ? 'dQw4w9WgXcQ' : ids.first;
  final downloader = Downloader();
  final resolver = YouTubeResolver(downloader);
  final streams = await resolver.audioStreams(videoId);
  final stream = streams.first;
  final rawPath = '/tmp/drivetuner-youtube-$videoId${stream.extension}';
  final mp3Path = '/tmp/drivetuner-youtube-$videoId.mp3';

  stdout.writeln('Resolved: ${stream.title} / ${stream.author}');
  stdout.writeln('Duration: ${stream.durationMs} ms');
  stdout.writeln('Candidates: ${streams.length}');
  stdout.writeln(
    'Stream: ${stream.extension} ${stream.url.substring(0, 60)}...',
  );

  var downloadedPath = rawPath;
  for (var i = 0; i < streams.length; i++) {
    final candidate = streams[i];
    downloadedPath =
        '/tmp/drivetuner-youtube-$videoId-${i + 1}${candidate.extension}';
    stdout.writeln(
      'Trying ${i + 1}/${streams.length}: ${candidate.clientName}',
    );
    try {
      final headers = {
        if (candidate.userAgent != null) 'user-agent': candidate.userAgent!,
        if (candidate.referer != null) 'referer': candidate.referer!,
        'accept': '*/*',
        'accept-encoding': 'identity',
      };
      void progress(double fraction, int received, int? total) {
        if (total != null && fraction >= 0) {
          stdout.write('\rDownloading ${(fraction * 100).toStringAsFixed(0)}%');
        } else {
          stdout.write('\rDownloading $received bytes');
        }
      }

      if (candidate.isHls) {
        await downloader.downloadHls(
          Uri.parse(candidate.url),
          downloadedPath,
          headers: headers,
          onProgress: progress,
        );
      } else if (candidate.mayRequirePoToken) {
        await downloader.download(
          Uri.parse(candidate.url),
          downloadedPath,
          headers: headers,
          onProgress: progress,
        );
      } else {
        await downloader.downloadInChunks(
          Uri.parse(candidate.url),
          downloadedPath,
          headers: headers,
          chunkBytes: full ? 4 * 1024 * 1024 : 1024 * 1024,
          onProgress: progress,
        );
      }
      break;
    } on DownloadFailure catch (e) {
      stdout.writeln('\nFailed: $e');
      if (i == streams.length - 1) rethrow;
    }
  }
  stdout.writeln(
    '\nDownloaded: $downloadedPath (${File(downloadedPath).lengthSync()} bytes)',
  );

  if (!full) {
    stdout.writeln(
      'Range smoke passed. Run with --full to verify MP3 conversion.',
    );
    downloader.close();
    return;
  }

  final result = await Process.run('ffmpeg', [
    '-y',
    '-hide_banner',
    '-loglevel',
    'error',
    '-i',
    downloadedPath,
    '-vn',
    '-codec:a',
    'libmp3lame',
    '-b:a',
    '192k',
    mp3Path,
  ]);
  if (result.exitCode != 0) {
    stderr.writeln(result.stderr);
    exitCode = result.exitCode;
    return;
  }
  stdout.writeln('MP3: $mp3Path (${File(mp3Path).lengthSync()} bytes)');
  downloader.close();
}
