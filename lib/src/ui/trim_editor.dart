import 'dart:async';

import 'package:flutter/material.dart';

import '../audio/silence.dart';
import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../theme/theme.dart';
import 'widgets.dart';

const _bucketMs = 100;

/// How long to wait for waveform analysis before falling back to
/// time-based trimming. Overridable so tests can shorten it.
Duration trimAnalysisTimeout = const Duration(seconds: 8);

int _clampMs(int value, {required int min, required int max}) {
  final low = min < 0 ? 0 : min;
  final high = max < low ? low : max;
  return value.clamp(low, high).toInt();
}

/// Full-screen trim & split editor.
///
/// Trimming by time is available immediately; the waveform and
/// silence-detection markers load in the background and degrade gracefully
/// (banner + time-based controls) if analysis fails or times out.
class TrimEditorScreen extends StatefulWidget {
  const TrimEditorScreen({super.key, required this.trackId});

  final String trackId;

  @override
  State<TrimEditorScreen> createState() => _TrimEditorScreenState();
}

class _TrimEditorScreenState extends State<TrimEditorScreen> {
  List<double>? _envelope;
  bool _analysisFailed = false;
  bool _analysisDelayed = false;
  bool _analysisRunning = false;
  double _analysisProgress = 0;
  List<int> _silences = [];
  final Set<int> _chosenSplits = {};
  double _startMs = 0;
  double _endMs = 0;
  int _manualSplitMs = 0;
  bool _working = false;
  Track? _track;
  Timer? _analysisDelayTimer;
  Completer<void>? _analysisCancel;

  bool get _analyzing => _envelope == null && _analysisRunning;

  int _defaultSplitMs(int durationMs) =>
      durationMs < 2000 ? durationMs ~/ 2 : durationMs ~/ 2;

  void _setStartMs(int value, int durationMs) {
    final maxStart = (_endMs.round() - 1000).clamp(0, durationMs);
    _startMs = _clampMs(value, min: 0, max: maxStart).toDouble();
  }

  void _setEndMs(int value, int durationMs) {
    final minEnd = (_startMs.round() + 1000).clamp(0, durationMs);
    _endMs = _clampMs(value, min: minEnd, max: durationMs).toDouble();
  }

  void _setManualSplitMs(int value, int durationMs) {
    _manualSplitMs = _clampMs(value, min: 1000, max: durationMs - 1000);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_track == null) {
      final services = AppScope.of(context);
      _track = services.library.tracks
          .where((t) => t.id == widget.trackId)
          .firstOrNull;
      if (_track != null) {
        _endMs = _track!.durationMs.toDouble();
        _manualSplitMs = _defaultSplitMs(_track!.durationMs);
        _startEnvelopeAnalysis();
      }
    }
  }

  void _startAnalysisDelayTimer() {
    _analysisDelayTimer?.cancel();
    _analysisDelayTimer = Timer(trimAnalysisTimeout, () {
      if (!mounted || !_analysisRunning || _envelope != null) return;
      setState(() => _analysisDelayed = true);
    });
  }

  void _retryEnvelopeAnalysis() {
    if (_analysisRunning) {
      setState(() => _analysisDelayed = false);
      _startAnalysisDelayTimer();
      return;
    }
    _startEnvelopeAnalysis();
  }

  Future<void> _startEnvelopeAnalysis() async {
    final services = AppScope.of(context);
    final track = _track!;
    _analysisDelayTimer?.cancel();
    _analysisCancel = Completer<void>();
    setState(() {
      _analysisFailed = false;
      _analysisDelayed = false;
      _analysisRunning = true;
      _analysisProgress = _analysisProgress.clamp(0, 0.98).toDouble();
    });
    _startAnalysisDelayTimer();
    try {
      final env = await services.media.envelope(
        track.filePath,
        _bucketMs,
        cancelSignal: _analysisCancel!.future,
        onProgress: (fraction) {
          if (!mounted) return;
          final next = fraction.clamp(0, 0.98).toDouble();
          if (next <= _analysisProgress && next < 0.98) return;
          setState(() => _analysisProgress = next);
        },
      );
      if (!mounted) return;
      if (env.isEmpty) {
        setState(() {
          _analysisFailed = true;
          _analysisDelayed = false;
          _analysisRunning = false;
        });
        return;
      }
      setState(() {
        _envelope = env;
        _analysisProgress = 1;
        _analysisDelayed = false;
        _analysisRunning = false;
        if (track.durationMs <= 0) {
          _endMs = (env.length * _bucketMs).toDouble();
        }
        _silences = detectSilenceSplits(env, _bucketMs);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _analysisFailed = true;
        _analysisDelayed = false;
        _analysisRunning = false;
      });
    } finally {
      _analysisDelayTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _analysisDelayTimer?.cancel();
    final cancel = _analysisCancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    super.dispose();
  }

  int get _durationMs => _track!.durationMs > 0
      ? _track!.durationMs
      : ((_envelope?.length ?? 0) * _bucketMs);

  Future<void> _applyTrim() async {
    final services = AppScope.of(context);
    setState(() => _working = true);
    final error = await services.library.applyTrim(
      _track!,
      _startMs.round(),
      _endMs.round(),
    );
    if (!mounted) return;
    setState(() => _working = false);
    if (error != null) {
      showSnack(context, error, isError: true);
    } else {
      Navigator.pop(context);
      showSnack(context, 'Trimmed to the selected range');
    }
  }

  Future<void> _applySplit() async {
    final services = AppScope.of(context);
    setState(() => _working = true);
    final error = await services.library.splitTrack(
      _track!,
      _chosenSplits.toList(),
    );
    if (!mounted) return;
    setState(() => _working = false);
    if (error != null) {
      showSnack(context, error, isError: true);
    } else {
      Navigator.pop(context);
      showSnack(
        context,
        'Split into ${_chosenSplits.length + 1} parts — find them in the library',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = _track;
    if (track == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Trim & split')),
        body: const EmptyState(
          icon: Icons.error_outline,
          title: 'Track not found',
          message: 'It may have been deleted.',
        ),
      );
    }
    final duration = _durationMs;
    // Without a known duration and without analysis there is nothing to
    // trim against.
    if (duration <= 0) {
      return Scaffold(
        appBar: AppBar(title: const Text('Trim & split')),
        body: _analysisFailed
            ? EmptyState(
                icon: Icons.broken_image_outlined,
                title: 'Cannot edit this file',
                message:
                    'The audio could not be analyzed and its length is unknown. It may be corrupt or unsupported.',
                actions: [
                  FilledButton.icon(
                    onPressed: _retryEnvelopeAnalysis,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry analysis'),
                  ),
                ],
              )
            : _AnalyzingPlaceholder(progress: _analysisProgress),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trim & split'),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _startMs = 0;
              _endMs = duration.toDouble();
              _manualSplitMs = _defaultSplitMs(duration);
              _chosenSplits.clear();
            }),
            child: const Text('Reset'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          BidiText(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: theme.ink,
            ),
          ),
          const SizedBox(height: 2),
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
          const SizedBox(height: 20),
          if (_envelope != null)
            _WaveformCard(
              envelope: _envelope!,
              durationMs: duration,
              startMs: _startMs,
              endMs: _endMs,
              chosenSplits: _chosenSplits,
              onRange: (start, end) => setState(() {
                _startMs = start;
                _endMs = end;
              }),
            )
          else
            _NoWaveformCard(
              analyzing: _analyzing,
              delayed: _analysisDelayed,
              failed: _analysisFailed,
              progress: _analysisProgress,
              durationMs: duration,
              startMs: _startMs,
              endMs: _endMs,
              onRetry: _retryEnvelopeAnalysis,
              onRange: (start, end) => setState(() {
                _startMs = start;
                _endMs = end;
              }),
            ),
          const SizedBox(height: 20),
          const SectionLabel('Trim'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _TimeField(
                          label: 'Start',
                          ms: _startMs.round(),
                          min: 0,
                          max: _endMs.round() - 1000,
                          onChanged: (v) =>
                              setState(() => _setStartMs(v, duration)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _TimeField(
                          label: 'End',
                          ms: _endMs.round(),
                          min: _startMs.round() + 1000,
                          max: duration,
                          onChanged: (v) =>
                              setState(() => _setEndMs(v, duration)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed:
                          _working ||
                              (_startMs <= 0 && _endMs >= duration - _bucketMs)
                          ? null
                          : _applyTrim,
                      icon: const Icon(Icons.content_cut, size: 18),
                      label: Text(
                        'Trim to ${formatDuration(Duration(milliseconds: (_endMs - _startMs).round()))}',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          const SectionLabel('Manual split'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: _ManualSplitSection(
                durationMs: duration,
                splitMs: _manualSplitMs,
                chosenSplits: _chosenSplits,
                working: _working,
                onChanged: (v) =>
                    setState(() => _setManualSplitMs(v, duration)),
                onAdd: () => setState(() {
                  if (_manualSplitMs >= 1000 &&
                      _manualSplitMs <= duration - 1000) {
                    _chosenSplits.add(_manualSplitMs);
                  }
                }),
                onRemove: (ms) => setState(() => _chosenSplits.remove(ms)),
                onSplit: _chosenSplits.isEmpty || _working ? null : _applySplit,
              ),
            ),
          ),
          const SizedBox(height: 20),
          const SectionLabel('Auto-split at silences'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: _buildSplitSection(theme),
            ),
          ),
          if (_working) ...[
            const SizedBox(height: 20),
            const Center(child: CircularProgressIndicator()),
            const SizedBox(height: 8),
            Center(
              child: Text(
                'Processing audio…',
                style: TextStyle(color: theme.inkMuted),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSplitSection(ThemeData theme) {
    if (_analyzing) {
      final pct = (_analysisProgress * 100).clamp(0, 99).round();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: _analysisProgress > 0
                      ? _analysisProgress.clamp(0.02, 0.98)
                      : null,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _analysisDelayed
                      ? 'Still analyzing silence gaps… retry keeps the current scan running.'
                      : _analysisProgress > 0
                      ? 'Analyzing audio for silence gaps… $pct%'
                      : 'Analyzing audio for silence gaps…',
                  style: TextStyle(color: theme.inkMuted, fontSize: 13.5),
                ),
              ),
              if (_analysisDelayed) ...[
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: _retryEnvelopeAnalysis,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: _analysisProgress > 0
                ? _analysisProgress.clamp(0.02, 0.98)
                : null,
            minHeight: 4,
            borderRadius: BorderRadius.circular(999),
          ),
        ],
      );
    }
    if (_analysisFailed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Silence detection is unavailable because the audio could not be analyzed.',
            style: TextStyle(color: theme.inkMuted, fontSize: 13.5),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _retryEnvelopeAnalysis,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Retry analysis'),
          ),
        ],
      );
    }
    if (_silences.isEmpty) {
      return Text(
        'No silence gaps found (quieter than −35 dB for 0.6 s). This file plays continuously.',
        style: TextStyle(color: theme.inkMuted, fontSize: 13.5),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_silences.length} silence point${_silences.length == 1 ? '' : 's'} detected. Choose where to cut:',
          style: TextStyle(color: theme.inkMuted, fontSize: 13.5),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final ms in _silences)
              FilterChip(
                label: Text(formatDuration(Duration(milliseconds: ms))),
                selected: _chosenSplits.contains(ms),
                onSelected: _working
                    ? null
                    : (on) => setState(
                        () => on
                            ? _chosenSplits.add(ms)
                            : _chosenSplits.remove(ms),
                      ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _chosenSplits.isEmpty || _working ? null : _applySplit,
            icon: const Icon(Icons.splitscreen_outlined, size: 18),
            label: Text(
              _chosenSplits.isEmpty
                  ? 'Select split points above'
                  : 'Split into ${_chosenSplits.length + 1} parts',
            ),
          ),
        ),
      ],
    );
  }
}

class _AnalyzingPlaceholder extends StatelessWidget {
  const _AnalyzingPlaceholder({required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pct = (progress * 100).clamp(0, 99).round();
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
              value: progress > 0 ? progress.clamp(0.02, 0.98) : null,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            progress > 0 ? 'Reading audio… $pct%' : 'Reading audio…',
            style: TextStyle(color: theme.inkMuted),
          ),
        ],
      ),
    );
  }
}

/// Shown in place of the waveform while analyzing or after analysis failed;
/// keeps the range slider so trimming stays fully usable.
class _NoWaveformCard extends StatelessWidget {
  const _NoWaveformCard({
    required this.analyzing,
    required this.delayed,
    required this.failed,
    required this.progress,
    required this.durationMs,
    required this.startMs,
    required this.endMs,
    required this.onRetry,
    required this.onRange,
  });

  final bool analyzing;
  final bool delayed;
  final bool failed;
  final double progress;
  final int durationMs;
  final double startMs;
  final double endMs;
  final VoidCallback onRetry;
  final void Function(double startMs, double endMs) onRange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pct = (progress * 100).clamp(0, 99).round();
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        child: Column(
          children: [
            Row(
              children: [
                if (analyzing)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(Icons.info_outline, size: 16, color: theme.inkMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    failed
                        ? 'Waveform analysis failed. Trim by time or retry.'
                        : delayed
                        ? 'Still analyzing audio… trim by time now, or retry to keep waiting.'
                        : analyzing
                        ? progress > 0
                              ? 'Loading waveform… $pct%. You can already trim by time.'
                              : 'Loading waveform… you can already trim by time.'
                        : 'Waveform unavailable for this file — trim by time below.',
                    style: TextStyle(color: theme.inkMuted, fontSize: 12.5),
                  ),
                ),
                if (failed || delayed) ...[
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Retry'),
                  ),
                ],
              ],
            ),
            if (analyzing || delayed) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: progress > 0 ? progress.clamp(0.02, 0.98) : null,
                minHeight: 4,
                borderRadius: BorderRadius.circular(999),
              ),
              const SizedBox(height: 8),
            ],
            RangeSlider(
              values: RangeValues(
                startMs.clamp(0, durationMs.toDouble()),
                endMs.clamp(0, durationMs.toDouble()),
              ),
              max: durationMs.toDouble().clamp(1, double.infinity),
              onChanged: (values) {
                if (values.end - values.start >= 1000) {
                  onRange(values.start, values.end);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _TimeField extends StatelessWidget {
  const _TimeField({
    required this.label,
    required this.ms,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final int ms;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final boundedMin = min.clamp(0, 1 << 31).toInt();
    final boundedMax = max < boundedMin
        ? boundedMin
        : max.clamp(boundedMin, 1 << 31).toInt();
    final boundedMs = _clampMs(ms, min: boundedMin, max: boundedMax);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: theme.inkMuted)),
        const SizedBox(height: 4),
        Row(
          children: [
            _StepButton(
              icon: Icons.remove,
              tooltip: 'Back 10 seconds',
              onTap: () => onChanged(
                _clampMs(ms - 10000, min: boundedMin, max: boundedMax),
              ),
              onLongPress: () => onChanged(
                _clampMs(ms - 60000, min: boundedMin, max: boundedMax),
              ),
            ),
            Expanded(
              child: Tooltip(
                message: 'Tap to enter time',
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () =>
                      _editTime(context, min: boundedMin, max: boundedMax),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Center(
                      child: Text(
                        formatDuration(Duration(milliseconds: boundedMs)),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: theme.ink,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _StepButton(
              icon: Icons.add,
              tooltip: 'Forward 10 seconds',
              onTap: () => onChanged(
                _clampMs(ms + 10000, min: boundedMin, max: boundedMax),
              ),
              onLongPress: () => onChanged(
                _clampMs(ms + 60000, min: boundedMin, max: boundedMax),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _editTime(
    BuildContext context, {
    required int min,
    required int max,
  }) async {
    final result = await showDialog<int>(
      context: context,
      builder: (context) => _TimeEditDialog(
        label: label,
        initialMs: _clampMs(ms, min: min, max: max),
        min: min,
        max: max,
      ),
    );
    if (result != null) onChanged(result);
  }
}

class _TimeEditDialog extends StatefulWidget {
  const _TimeEditDialog({
    required this.label,
    required this.initialMs,
    required this.min,
    required this.max,
  });

  final String label;
  final int initialMs;
  final int min;
  final int max;

  @override
  State<_TimeEditDialog> createState() => _TimeEditDialogState();
}

class _TimeEditDialogState extends State<_TimeEditDialog> {
  late final TextEditingController _hours;
  late final TextEditingController _minutes;
  late final TextEditingController _seconds;

  @override
  void initState() {
    super.initState();
    final initial = Duration(milliseconds: widget.initialMs);
    _hours = TextEditingController(text: initial.inHours.toString());
    _minutes = TextEditingController(text: (initial.inMinutes % 60).toString());
    _seconds = TextEditingController(text: (initial.inSeconds % 60).toString());
  }

  @override
  void dispose() {
    _hours.dispose();
    _minutes.dispose();
    _seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Set ${widget.label.toLowerCase()} time'),
      content: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _hours,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Hours'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _minutes,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Min'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _seconds,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Sec'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final h = int.tryParse(_hours.text.trim()) ?? 0;
            final m = int.tryParse(_minutes.text.trim()) ?? 0;
            final s = int.tryParse(_seconds.text.trim()) ?? 0;
            final value = Duration(
              hours: h,
              minutes: m,
              seconds: s,
            ).inMilliseconds;
            Navigator.pop(
              context,
              _clampMs(value, min: widget.min, max: widget.max),
            );
          },
          child: const Text('Set'),
        ),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    required this.onLongPress,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            border: Border.all(color: theme.hairline),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 18, color: theme.ink),
        ),
      ),
    );
  }
}

class _ManualSplitSection extends StatelessWidget {
  const _ManualSplitSection({
    required this.durationMs,
    required this.splitMs,
    required this.chosenSplits,
    required this.working,
    required this.onChanged,
    required this.onAdd,
    required this.onRemove,
    required this.onSplit,
  });

  final int durationMs;
  final int splitMs;
  final Set<int> chosenSplits;
  final bool working;
  final ValueChanged<int> onChanged;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;
  final VoidCallback? onSplit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = chosenSplits.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Add exact cut points. This works even when waveform analysis is still loading.',
          style: TextStyle(color: theme.inkMuted, fontSize: 13.5),
        ),
        const SizedBox(height: 12),
        _TimeField(
          label: 'Split at',
          ms: splitMs,
          min: 1000,
          max: durationMs - 1000,
          onChanged: onChanged,
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const Key('manualSplitAddButton'),
            onPressed:
                working ||
                    durationMs < 2000 ||
                    splitMs < 1000 ||
                    splitMs > durationMs - 1000
                ? null
                : onAdd,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add split point'),
          ),
        ),
        if (selected.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final ms in selected)
                InputChip(
                  label: Text(formatDuration(Duration(milliseconds: ms))),
                  onDeleted: working ? null : () => onRemove(ms),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('manualSplitApplyButton'),
              onPressed: onSplit,
              icon: const Icon(Icons.splitscreen_outlined, size: 18),
              label: Text('Split into ${selected.length + 1} parts'),
            ),
          ),
        ],
      ],
    );
  }
}

class _WaveformCard extends StatelessWidget {
  const _WaveformCard({
    required this.envelope,
    required this.durationMs,
    required this.startMs,
    required this.endMs,
    required this.chosenSplits,
    required this.onRange,
  });

  final List<double> envelope;
  final int durationMs;
  final double startMs;
  final double endMs;
  final Set<int> chosenSplits;
  final void Function(double startMs, double endMs) onRange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        child: Column(
          children: [
            SizedBox(
              height: 110,
              width: double.infinity,
              child: CustomPaint(
                painter: _WaveformPainter(
                  envelope: envelope,
                  startFraction: durationMs > 0 ? startMs / durationMs : 0,
                  endFraction: durationMs > 0 ? endMs / durationMs : 1,
                  splitFractions: [
                    for (final ms in chosenSplits)
                      if (durationMs > 0) ms / durationMs,
                  ],
                  barColor: theme.inkMuted.withValues(alpha: 0.45),
                  selectedColor: theme.accent,
                  splitColor: theme.danger,
                ),
              ),
            ),
            RangeSlider(
              values: RangeValues(
                startMs.clamp(0, durationMs.toDouble()),
                endMs.clamp(0, durationMs.toDouble()),
              ),
              max: durationMs.toDouble().clamp(1, double.infinity),
              onChanged: (values) {
                if (values.end - values.start >= 1000) {
                  onRange(values.start, values.end);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({
    required this.envelope,
    required this.startFraction,
    required this.endFraction,
    required this.splitFractions,
    required this.barColor,
    required this.selectedColor,
    required this.splitColor,
  });

  final List<double> envelope;
  final double startFraction;
  final double endFraction;
  final List<double> splitFractions;
  final Color barColor;
  final Color selectedColor;
  final Color splitColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (envelope.isEmpty) return;
    const minDb = -60.0;
    final barCount = (size.width / 3).floor().clamp(1, 4000);
    final perBar = envelope.length / barCount;
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;
    for (var i = 0; i < barCount; i++) {
      // Peak level within this bar's bucket range.
      var db = minDb;
      final from = (i * perBar).floor();
      final to = ((i + 1) * perBar).ceil().clamp(from + 1, envelope.length);
      for (var j = from; j < to; j++) {
        if (envelope[j] > db) db = envelope[j];
      }
      final level = ((db - minDb) / -minDb).clamp(0.04, 1.0);
      final x = i * size.width / barCount + 1;
      final barHeight = level * (size.height - 8);
      final fraction = i / barCount;
      paint.color = fraction >= startFraction && fraction <= endFraction
          ? selectedColor
          : barColor;
      canvas.drawLine(
        Offset(x, size.height / 2 - barHeight / 2),
        Offset(x, size.height / 2 + barHeight / 2),
        paint,
      );
    }
    final splitPaint = Paint()
      ..color = splitColor
      ..strokeWidth = 2;
    for (final f in splitFractions) {
      final x = f * size.width;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), splitPaint);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) =>
      old.envelope != envelope ||
      old.startFraction != startFraction ||
      old.endFraction != endFraction ||
      old.splitFractions.length != splitFractions.length;
}
