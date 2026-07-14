/// Shared UI building blocks.
library;

import 'dart:io';
import 'package:flutter/material.dart';
import 'dart:math' as math;

import '../core/formats.dart';
import '../domain/models.dart';
import '../theme/theme.dart';

class BidiText extends StatelessWidget {
  const BidiText(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
    this.overflow,
    this.textAlign,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: style,
    maxLines: maxLines,
    overflow: overflow,
    textAlign: textAlign,
    textDirection: startsWithRtlText(text)
        ? TextDirection.rtl
        : TextDirection.ltr,
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actions = const [],
  });

  final IconData icon;
  final String title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: theme.accent.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 34, color: theme.accent),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: theme.ink,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: TextStyle(
                fontSize: 14,
                color: theme.inkMuted,
                height: 1.45,
              ),
              textAlign: TextAlign.center,
            ),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 24),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class StatusChip extends StatelessWidget {
  const StatusChip(this.status, {super.key});

  final TrackStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, color) = switch (status) {
      TrackStatus.fresh => ('New', theme.inkMuted),
      TrackStatus.edited => ('Edited', theme.accent),
      TrackStatus.onDrive => ('On drive', theme.success),
      TrackStatus.fileMissing => ('File missing', theme.danger),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class ArtworkTile extends StatelessWidget {
  const ArtworkTile({
    super.key,
    required this.name,
    this.imageUrl = '',
    this.imagePath = '',
    this.size = 48,
    this.icon = Icons.music_note_outlined,
  });

  final String name;
  final String imageUrl;
  final String imagePath;
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final initials = name.trim().isEmpty
        ? ''
        : name.trim().split(RegExp(r'\s+')).take(2).map((w) => w[0]).join();
    final fallback = Container(
      color: theme.accent.withValues(alpha: 0.12),
      alignment: Alignment.center,
      child: initials.isEmpty
          ? Icon(icon, size: size * 0.46, color: theme.accent)
          : BidiText(
              initials,
              style: TextStyle(
                fontSize: size * 0.32,
                fontWeight: FontWeight.w700,
                color: theme.accent,
              ),
            ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: size,
        height: size,
        child: imagePath.trim().isNotEmpty
            ? Image.file(
                File(imagePath),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
              )
            : imageUrl.trim().isEmpty
            ? fallback
            : Image.network(
                imageUrl,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  bool destructive = false,
}) async {
  final theme = Theme.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: BidiText(
        title,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      content: BidiText(
        message,
        style: TextStyle(color: theme.inkMuted, height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text('Cancel', style: TextStyle(color: theme.inkMuted)),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: theme.danger)
              : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}

void showSnack(
  BuildContext context,
  String message, {
  bool isError = false,
  SnackBarAction? action,
}) {
  showSnackOn(
    ScaffoldMessenger.of(context),
    Theme.of(context),
    message,
    isError: isError,
    action: action,
  );
}

/// Variant for after-navigation contexts: capture the messenger and theme
/// before awaiting, then report safely once the sheet/dialog is gone.
void showSnackOn(
  ScaffoldMessengerState messenger,
  ThemeData theme,
  String message, {
  bool isError = false,
  SnackBarAction? action,
}) {
  messenger
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              size: 18,
              color: isError ? theme.danger : theme.success,
            ),
            const SizedBox(width: 10),
            Expanded(child: BidiText(message)),
          ],
        ),
        action: action,
        duration: Duration(seconds: action == null ? 3 : 5),
      ),
    );
}

Future<T?> showAppModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: builder,
  );
}

EdgeInsets sheetInsets(
  BuildContext context, {
  double horizontal = 20,
  double bottom = 24,
}) {
  final media = MediaQuery.of(context);
  final keyboardBottom = media.viewInsets.bottom;
  final systemBottom = media.viewPadding.bottom;
  return EdgeInsets.only(
    left: horizontal + math.max(media.viewPadding.left, media.padding.left),
    right: horizontal + math.max(media.viewPadding.right, media.padding.right),
    bottom: bottom + (keyboardBottom > 0 ? keyboardBottom : systemBottom),
  );
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8, top: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: theme.inkMuted,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// A capacity bar with an animated fill.
class CapacityBar extends StatelessWidget {
  const CapacityBar({super.key, required this.fraction, this.height = 8});

  final double fraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final warn = fraction > 0.9;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: Stack(
        children: [
          Container(height: height, color: theme.hairline),
          AnimatedFractionallySizedBox(
            duration: Tokens.motion,
            curve: Tokens.curve,
            widthFactor: fraction.clamp(0.0, 1.0),
            child: Container(
              height: height,
              color: warn ? theme.danger : theme.accent,
            ),
          ),
        ],
      ),
    );
  }
}

class MetaText extends StatelessWidget {
  const MetaText(this.parts, {super.key});
  final List<String> parts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visibleParts = parts.where((part) => part.trim().isNotEmpty).toList();
    return Text(
      joinBidiParts(visibleParts),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textDirection:
          visibleParts.isNotEmpty && startsWithRtlText(visibleParts.first)
          ? TextDirection.rtl
          : TextDirection.ltr,
      style: TextStyle(fontSize: 12.5, color: theme.inkMuted),
    );
  }
}

class MediaLength extends StatelessWidget {
  const MediaLength(this.durationMs, {super.key});

  final int? durationMs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final known = durationMs != null && durationMs! > 0;
    final text = known
        ? formatDuration(Duration(milliseconds: durationMs!))
        : '--:--';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Tooltip(
        message: known ? 'Length $text' : 'Length unavailable',
        child: Semantics(
          label: known ? 'Length $text' : 'Length unavailable',
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.schedule, size: 14, color: theme.inkMuted),
              const SizedBox(width: 4),
              Text(
                text,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 12.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: theme.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String trackMeta(Track t, {bool includeDuration = true}) => [
  if (includeDuration && t.durationMs > 0)
    formatDuration(Duration(milliseconds: t.durationMs)),
  if (t.sizeBytes > 0) formatBytes(t.sizeBytes),
  if (!t.isMp3) t.filePath.split('.').last.toUpperCase(),
].join('  ·  ');
