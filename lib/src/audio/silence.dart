/// Silence detection over an amplitude envelope.
///
/// The envelope is a list of RMS levels in dBFS, one bucket per
/// [bucketMs] milliseconds (extracted natively via MediaCodec, or computed
/// in tests). Returns suggested split points at silence midpoints.
library;

class SilenceOptions {
  const SilenceOptions({
    this.thresholdDb = -35.0,
    this.minSilenceMs = 600,
    this.minSegmentMs = 5000,
  });

  final double thresholdDb;
  final int minSilenceMs;

  /// Minimum distance between consecutive split points.
  final int minSegmentMs;
}

List<int> detectSilenceSplits(
  List<double> envelopeDb,
  int bucketMs, {
  SilenceOptions options = const SilenceOptions(),
}) {
  final splits = <int>[];
  var silenceStart = -1;
  var lastSplit = 0;

  void closeRun(int endMs) {
    if (silenceStart < 0) return;
    final duration = endMs - silenceStart;
    if (duration >= options.minSilenceMs) {
      final mid = (silenceStart + endMs) ~/ 2;
      if (mid - lastSplit >= options.minSegmentMs) {
        splits.add(mid);
        lastSplit = mid;
      }
    }
    silenceStart = -1;
  }

  for (var i = 0; i < envelopeDb.length; i++) {
    final t = i * bucketMs;
    if (envelopeDb[i] < options.thresholdDb) {
      if (silenceStart < 0) silenceStart = t;
    } else {
      closeRun(t);
    }
  }
  // A trailing silence run is not a useful split point; drop it.
  return splits;
}
