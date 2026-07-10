/// Formatting helpers shared across the app.
library;

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value >= 100 || unit == 0
      ? value.round().toString()
      : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

String formatDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
}

String formatDate(DateTime d) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec', //
  ];
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

bool startsWithRtlText(String text) {
  for (final rune in text.runes) {
    if ((rune >= 0x0590 && rune <= 0x08ff) ||
        (rune >= 0xfb1d && rune <= 0xfdff) ||
        (rune >= 0xfe70 && rune <= 0xfeff)) {
      return true;
    }
    if ((rune >= 0x0041 && rune <= 0x005a) ||
        (rune >= 0x0061 && rune <= 0x007a)) {
      return false;
    }
  }
  return false;
}

String isolateBidi(String text) => '\u2068$text\u2069';

String joinBidiParts(Iterable<String> parts, {String separator = '  ·  '}) =>
    parts
        .where((part) => part.trim().isNotEmpty)
        .map(isolateBidi)
        .join(separator);

/// Sanitizes a string for use as a file name on FAT32/exFAT drives.
String sanitizeFileName(String name) {
  var out = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_').trim();
  out = out.replaceAll(RegExp(r'\.+$'), '').trim();
  if (out.isEmpty) out = 'track';
  if (out.length > 120) out = out.substring(0, 120).trim();
  return out;
}
