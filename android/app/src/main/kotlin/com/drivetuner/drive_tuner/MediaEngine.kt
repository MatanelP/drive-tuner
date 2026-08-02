package com.drivetuner.drive_tuner

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.log10
import kotlin.math.sqrt

internal interface PcmSink {
    /** Return false to stop decoding early. */
    fun onPcm(
        samples: ShortArray,
        count: Int,
        sampleRate: Int,
        channels: Int,
        positionUs: Long,
    ): Boolean

    fun onDone()
}

/**
 * Maps between the absolute editor timeline and ExoPlayer's clip-relative
 * timeline. A missing end keeps the legacy whole-file player semantics:
 * [initialPositionMs] is only the first seek position and the active range
 * still begins at zero.
 */
internal data class PlaybackRange(
    val startMs: Int,
    val endMs: Int?,
    val initialPositionMs: Int,
) {
    val isBounded: Boolean get() = endMs != null

    fun absoluteEndForPlayableDuration(playableDurationMs: Long): Int {
        if (playableDurationMs < 0) return endMs ?: 0
        var absolute = if (isBounded) {
            startMs.toLong() + playableDurationMs
        } else {
            playableDurationMs
        }
        if (endMs != null) absolute = minOf(absolute, endMs.toLong())
        return absolute.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
    }

    fun clampAbsolute(positionMs: Int, knownEndMs: Int): Int {
        val lower = if (isBounded) startMs else 0
        val upper = when {
            endMs != null && knownEndMs > lower -> minOf(endMs, knownEndMs)
            endMs != null -> endMs
            knownEndMs > lower -> knownEndMs
            else -> null
        }
        return if (upper == null) {
            positionMs.coerceAtLeast(lower)
        } else {
            positionMs.coerceIn(lower, upper)
        }
    }

    fun toRelative(absolutePositionMs: Int, knownEndMs: Int): Long =
        (clampAbsolute(absolutePositionMs, knownEndMs) - startMs).toLong()

    fun toAbsolute(relativePositionMs: Long, knownEndMs: Int): Int {
        val raw = (startMs.toLong() + relativePositionMs)
            .coerceIn(0L, Int.MAX_VALUE.toLong())
            .toInt()
        return clampAbsolute(raw, knownEndMs)
    }

    companion object {
        fun resolve(startMs: Int, endMs: Int?): PlaybackRange {
            val normalizedStart = startMs.coerceAtLeast(0)
            val normalizedEnd = endMs?.coerceAtLeast(0)
            return if (normalizedEnd != null && normalizedEnd > normalizedStart) {
                PlaybackRange(
                    startMs = normalizedStart,
                    endMs = normalizedEnd,
                    initialPositionMs = normalizedStart,
                )
            } else {
                PlaybackRange(
                    startMs = 0,
                    endMs = null,
                    initialPositionMs = normalizedStart,
                )
            }
        }
    }
}

internal data class SourceClipRange(
    val sourceStartMs: Int,
    val sourceEndMs: Int,
) {
    init {
        require(sourceStartMs >= 0) { "Clip start must be non-negative" }
        require(sourceEndMs > sourceStartMs) { "Clip end must be after its start" }
    }

    val durationMs: Int get() = sourceEndMs - sourceStartMs
}

internal data class PlaybackClipSegment(
    val sourceStartMs: Int,
    val sourceEndMs: Int,
    val timelineStartMs: Int,
    val timelineEndMs: Int,
) {
    val durationMs: Int get() = timelineEndMs - timelineStartMs
}

internal data class PlaybackSeekTarget(
    val mediaItemIndex: Int,
    val relativePositionMs: Long,
)

/**
 * A selection sliced from a full neutral project. Clip prefix durations define
 * the virtual project timeline; first/last segments are trimmed when the
 * requested playback bounds fall inside a clip.
 */
internal data class PlaybackClipTimeline(
    val segments: List<PlaybackClipSegment>,
    val projectDurationMs: Int,
    val rangeStartMs: Int,
    val rangeEndMs: Int,
) {
    init {
        require(segments.isNotEmpty()) { "Playback selection contains no audio" }
        require(rangeEndMs > rangeStartMs) { "Playback range must be non-empty" }
    }

    fun clampAbsolute(positionMs: Int): Int =
        positionMs.coerceIn(rangeStartMs, rangeEndMs)

    fun toAbsolute(mediaItemIndex: Int, relativePositionMs: Long): Int {
        val segment = segments[mediaItemIndex.coerceIn(0, segments.lastIndex)]
        val relative = relativePositionMs.coerceIn(0L, segment.durationMs.toLong())
        return (segment.timelineStartMs.toLong() + relative)
            .coerceIn(rangeStartMs.toLong(), rangeEndMs.toLong())
            .toInt()
    }

    fun seekTarget(absolutePositionMs: Int): PlaybackSeekTarget {
        val absolute = clampAbsolute(absolutePositionMs)
        val index = if (absolute >= rangeEndMs) {
            segments.lastIndex
        } else {
            segments.indexOfFirst { absolute < it.timelineEndMs }
                .coerceAtLeast(0)
        }
        val segment = segments[index]
        return PlaybackSeekTarget(
            mediaItemIndex = index,
            relativePositionMs = (absolute - segment.timelineStartMs)
                .coerceIn(0, segment.durationMs)
                .toLong(),
        )
    }

    companion object {
        fun resolve(
            clips: List<SourceClipRange>,
            startMs: Int = 0,
            endMs: Int? = null,
        ): PlaybackClipTimeline {
            require(clips.isNotEmpty()) { "Clip sequence is empty" }
            var total = 0L
            for (clip in clips) {
                total += clip.durationMs.toLong()
                require(total <= Int.MAX_VALUE) { "Clip sequence is too long" }
            }
            val projectDuration = total.toInt()
            val rangeStart = startMs.coerceIn(0, projectDuration)
            val requestedEnd = if (endMs != null && endMs > startMs) {
                endMs
            } else {
                projectDuration
            }
            val rangeEnd = requestedEnd.coerceIn(rangeStart, projectDuration)
            require(rangeEnd > rangeStart) { "Playback range contains no audio" }

            val segments = mutableListOf<PlaybackClipSegment>()
            var projectCursor = 0
            for (clip in clips) {
                val clipTimelineStart = projectCursor
                val clipTimelineEnd = projectCursor + clip.durationMs
                val overlapStart = maxOf(rangeStart, clipTimelineStart)
                val overlapEnd = minOf(rangeEnd, clipTimelineEnd)
                if (overlapEnd > overlapStart) {
                    val sourceStart = clip.sourceStartMs + overlapStart - clipTimelineStart
                    segments += PlaybackClipSegment(
                        sourceStartMs = sourceStart,
                        sourceEndMs = sourceStart + overlapEnd - overlapStart,
                        timelineStartMs = overlapStart,
                        timelineEndMs = overlapEnd,
                    )
                }
                projectCursor = clipTimelineEnd
            }
            return PlaybackClipTimeline(
                segments = segments,
                projectDurationMs = projectDuration,
                rangeStartMs = rangeStart,
                rangeEndMs = rangeEnd,
            )
        }
    }
}

internal fun playbackRepeatMode(loop: Boolean, clipSequence: Boolean): Int = when {
    !loop -> Player.REPEAT_MODE_OFF
    clipSequence -> Player.REPEAT_MODE_ALL
    else -> Player.REPEAT_MODE_ONE
}

internal data class PlayerSeekRequest(
    val absolutePositionMs: Int,
    val requestId: Int,
)

/** Coalesces scrubbing while preserving the last requested seek. */
internal class LatestSeekQueue {
    var active: PlayerSeekRequest? = null
        private set
    private var queued: PlayerSeekRequest? = null

    /** Returns true when the request became active and should be issued now. */
    fun enqueue(request: PlayerSeekRequest): Boolean {
        if (active == null) {
            active = request
            return true
        }
        queued = request
        return false
    }

    /** Completes the active request and promotes only the latest queued seek. */
    fun finishActive(): PlayerSeekRequest? {
        val finished = active
        active = queued
        queued = null
        return finished
    }

    fun clear() {
        active = null
        queued = null
    }
}

/** Metadata, PCM envelope extraction, LAME transcoding, and preview playback. */
class MediaEngine(private val context: Context) {

    // ------------------------------------------------------------- metadata

    fun metadata(path: String): Map<String, Any?> {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            mapOf(
                "title" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE),
                "artist" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST),
                "album" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM),
                "durationMs" to (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L),
                "mime" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE),
                "bitrate" to (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull() ?: 0L),
            )
        } catch (e: Exception) {
            mapOf("durationMs" to 0L)
        } finally {
            try { retriever.release() } catch (_: Exception) {}
        }
    }

    // ------------------------------------------------------ decode pipeline

    /** Streams decoded 16-bit PCM from any supported audio file into [sink]. */
    internal fun decode(path: String, startMs: Long, endMs: Long, cancelled: AtomicBoolean, sink: PcmSink) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(path)
            var trackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    trackIndex = i; format = f; break
                }
            }
            require(trackIndex >= 0 && format != null) { "No audio track found" }
            extractor.selectTrack(trackIndex)
            if (startMs > 0) extractor.seekTo(startMs * 1000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val endUs = if (endMs > 0) endMs * 1000 else Long.MAX_VALUE
            val mime = format.getString(MediaFormat.KEY_MIME)!!

            if (mime == "audio/raw") {
                // WAV/PCM: no codec needed.
                val sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                val pcmEncoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                    format.getInteger(MediaFormat.KEY_PCM_ENCODING)
                } else {
                    AudioFormat.ENCODING_PCM_16BIT
                }
                val buffer = java.nio.ByteBuffer.allocate(64 * 1024)
                while (!cancelled.get()) {
                    buffer.clear()
                    val size = extractor.readSampleData(buffer, 0)
                    if (size < 0) break
                    val timeUs = extractor.sampleTime
                    if (timeUs >= endUs) break
                    val shorts = pcmAs16Bit(buffer, 0, size, pcmEncoding)
                    if (!deliverTrimmedPcm(
                            shorts,
                            shorts.size,
                            sampleRate,
                            channels,
                            timeUs,
                            startMs * 1000,
                            endUs,
                            sink,
                        )
                    ) break
                    extractor.advance()
                }
                sink.onDone()
                return
            }

            codec = MediaCodec.createDecoderByType(mime)
            // Request a predictable PCM format. The conversion below remains
            // as a fallback for codecs that choose another linear encoding.
            format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            codec.configure(format, null, null, 0)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            // Track the output format from the codec instead of querying
            // codec.outputFormat per buffer (illegal before the first
            // FORMAT_CHANGED on some devices).
            var outSampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var outChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var outPcmEncoding = AudioFormat.ENCODING_PCM_16BIT
            var idleIterations = 0
            while (!outputDone && !cancelled.get()) {
                // Guard against decoder stalls: each idle iteration waits
                // ~20ms, so 1500 idle iterations ≈ 30s without progress.
                if (idleIterations > 1500) {
                    throw IllegalStateException("Audio decoder stalled")
                }
                var madeProgress = false
                if (!inputDone) {
                    val inIndex = codec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        madeProgress = true
                        val inputBuffer = codec.getInputBuffer(inIndex)!!
                        val size = extractor.readSampleData(inputBuffer, 0)
                        if (size < 0 || extractor.sampleTime >= endUs) {
                            codec.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIndex, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIndex = codec.dequeueOutputBuffer(info, 10_000)
                if (outIndex >= 0) {
                    madeProgress = true
                    if (info.size > 0) {
                        val outputBuffer = codec.getOutputBuffer(outIndex)!!
                        val shorts = pcmAs16Bit(
                            outputBuffer,
                            info.offset,
                            info.size,
                            outPcmEncoding,
                        )
                        if (!deliverTrimmedPcm(
                                shorts,
                                shorts.size,
                                outSampleRate,
                                outChannels,
                                info.presentationTimeUs,
                                startMs * 1000,
                                endUs,
                                sink,
                            )
                        ) {
                            outputDone = true
                        }
                    }
                    codec.releaseOutputBuffer(outIndex, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                } else if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    madeProgress = true
                    val outFormat = codec.outputFormat
                    outSampleRate = outFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    outChannels = outFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    outPcmEncoding = if (outFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                        outFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                    } else {
                        AudioFormat.ENCODING_PCM_16BIT
                    }
                }
                idleIterations = if (madeProgress) 0 else idleIterations + 1
            }
            sink.onDone()
        } finally {
            try { codec?.stop(); codec?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    /** Converts Android linear PCM output to interleaved signed 16-bit PCM. */
    private fun pcmAs16Bit(
        source: java.nio.ByteBuffer,
        offset: Int,
        size: Int,
        encoding: Int,
    ): ShortArray {
        val buffer = source.duplicate().order(java.nio.ByteOrder.nativeOrder())
        buffer.position(offset)
        buffer.limit(offset + size)
        return when (encoding) {
            AudioFormat.ENCODING_PCM_16BIT -> {
                ShortArray(size / 2).also { buffer.asShortBuffer().get(it) }
            }
            AudioFormat.ENCODING_PCM_8BIT -> {
                ShortArray(size) { ((buffer.get().toInt() and 0xff) - 128 shl 8).toShort() }
            }
            AudioFormat.ENCODING_PCM_FLOAT -> {
                ShortArray(size / 4) {
                    val value = buffer.float
                    if (value.isFinite()) {
                        (value.coerceIn(-1.0f, 1.0f) * Short.MAX_VALUE)
                            .toInt()
                            .toShort()
                    } else {
                        0
                    }
                }
            }
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> {
                ShortArray(size / 3) {
                    val packed =
                        (buffer.get().toInt() and 0xff) or
                            ((buffer.get().toInt() and 0xff) shl 8) or
                            ((buffer.get().toInt() and 0xff) shl 16)
                    val signed = if (packed and 0x80_0000 != 0) {
                        packed or -0x100_0000
                    } else {
                        packed
                    }
                    (signed shr 8).toShort()
                }
            }
            AudioFormat.ENCODING_PCM_32BIT -> {
                ShortArray(size / 4) { (buffer.int shr 16).toShort() }
            }
            else -> throw IllegalArgumentException("Unsupported decoder PCM encoding: $encoding")
        }
    }

    /** Trims decoder buffers to the requested half-open time range. */
    private fun deliverTrimmedPcm(
        samples: ShortArray,
        count: Int,
        sampleRate: Int,
        channels: Int,
        positionUs: Long,
        startUs: Long,
        endUs: Long,
        sink: PcmSink,
    ): Boolean {
        if (count <= 0 || sampleRate <= 0 || channels <= 0) return true
        val frames = count / channels
        if (frames == 0) return true
        val startFrame = if (positionUs < startUs) {
            framesForDurationCeil(startUs - positionUs, sampleRate).coerceAtMost(frames)
        } else {
            0
        }
        val endFrame = if (endUs == Long.MAX_VALUE) {
            frames
        } else if (positionUs >= endUs) {
            0
        } else {
            framesForDurationCeil(endUs - positionUs, sampleRate).coerceAtMost(frames)
        }
        if (endFrame <= startFrame) return true

        val firstSample = startFrame * channels
        val lastSample = endFrame * channels
        val trimmed = if (firstSample == 0 && lastSample == count) {
            samples
        } else {
            samples.copyOfRange(firstSample, lastSample)
        }
        val trimmedPositionUs = positionUs + startFrame * 1_000_000L / sampleRate
        return sink.onPcm(
            trimmed,
            trimmed.size,
            sampleRate,
            channels,
            trimmedPositionUs,
        )
    }

    private fun framesForDurationCeil(durationUs: Long, sampleRate: Int): Int =
        kotlin.math.ceil(durationUs.toDouble() * sampleRate / 1_000_000.0)
            .coerceAtMost(Int.MAX_VALUE.toDouble())
            .toInt()

    // -------------------------------------------------------------- envelope

    /** RMS dBFS buckets of [bucketMs] each for the editor waveform. */
    fun envelope(
        path: String,
        bucketMs: Int,
        cancelled: AtomicBoolean,
        onProgress: (Double) -> Unit = {}
    ): DoubleArray {
        val durationUs = ((metadata(path)["durationMs"] as? Long) ?: 0L) * 1000
        val out = ArrayList<Double>(4096)
        var sumSq = 0.0
        var count = 0
        var samplesPerBucket = 0
        var lastProgress = 0.0
        decode(path, 0, 0, cancelled, object : PcmSink {
            override fun onPcm(samples: ShortArray, n: Int, sampleRate: Int, channels: Int, positionUs: Long): Boolean {
                if (samplesPerBucket == 0) samplesPerBucket = sampleRate * channels * bucketMs / 1000
                if (durationUs > 0) {
                    val progress = (positionUs.toDouble() / durationUs).coerceIn(0.0, 1.0)
                    if (progress - lastProgress > 0.02) {
                        lastProgress = progress
                        onProgress(progress)
                    }
                }
                for (i in 0 until n) {
                    val v = samples[i] / 32768.0
                    sumSq += v * v
                    count++
                    if (count >= samplesPerBucket) {
                        val rms = sqrt(sumSq / count)
                        out.add(if (rms > 0) 20 * log10(rms) else -100.0)
                        sumSq = 0.0; count = 0
                    }
                }
                return true
            }
            override fun onDone() {
                if (count > 0) {
                    val rms = sqrt(sumSq / count)
                    out.add(if (rms > 0) 20 * log10(rms) else -100.0)
                }
            }
        })
        return out.toDoubleArray()
    }

    // ------------------------------------------------------------- transcode

    /** Decodes any supported source and writes a CBR MP3 via pure-Java LAME. */
    fun transcodeToMp3(
        srcPath: String,
        destPath: String,
        bitrateKbps: Int,
        startMs: Long,
        endMs: Long,
        cancelled: AtomicBoolean,
        onProgress: (Double) -> Unit
    ) {
        AudioProjectRenderer(
            cacheDirectory = context.cacheDir,
            decodeRange = ::decode,
        ).render(
            clipMaps = listOf(
                mapOf(
                    "path" to srcPath,
                    "sourceStartMs" to startMs,
                    "sourceEndMs" to endMs,
                ),
            ),
            destPath = destPath,
            bitrateKbps = bitrateKbps,
            outputFormat = "mp3",
            requestedSampleRate = null,
            requestedChannels = null,
            cancelled = cancelled,
        ) { fraction, _ -> onProgress(fraction) }
    }

    /**
     * Renders an ordered, non-destructive edit recipe to a new MP3 or WAV.
     * See [AudioProjectRenderer.RenderClip] for the accepted map fields.
     */
    fun renderProject(
        clips: List<Map<*, *>>,
        destPath: String,
        bitrateKbps: Int,
        outputFormat: String,
        outputSampleRate: Int?,
        outputChannels: Int?,
        cancelled: AtomicBoolean,
        onProgress: (fraction: Double, stage: String) -> Unit,
    ) {
        AudioProjectRenderer(
            cacheDirectory = context.cacheDir,
            decodeRange = ::decode,
        ).render(
            clipMaps = clips,
            destPath = destPath,
            bitrateKbps = bitrateKbps,
            outputFormat = outputFormat,
            requestedSampleRate = outputSampleRate,
            requestedChannels = outputChannels,
            cancelled = cancelled,
            onProgress = onProgress,
        )
    }

    // ----------------------------------------------------------------- player

    private var player: ExoPlayer? = null
    private var currentPath: String? = null
    private var currentDurationMs: Int = 0
    private var currentRange = PlaybackRange.resolve(0, null)
    private var currentClipTimeline: PlaybackClipTimeline? = null
    private var completedSeekRequestId: Int = 0
    private val seekQueue = LatestSeekQueue()
    private var seekFallback: Runnable? = null
    private val handler = Handler(Looper.getMainLooper())
    var onPlayerState: ((Map<String, Any?>) -> Unit)? = null

    private val ticker = object : Runnable {
        override fun run() {
            publishPlayerState()
            val activePlayer = player ?: return
            if (activePlayer.playbackState == Player.STATE_ENDED) return
            handler.postDelayed(
                this,
                if (activePlayer.isPlaying) 50L else 250L,
            )
        }
    }

    private fun restartTicker() {
        handler.removeCallbacks(ticker)
        if (player != null) handler.post(ticker)
    }

    private fun refreshDuration(activePlayer: ExoPlayer) {
        if (activePlayer !== player) return
        if (currentClipTimeline != null) return
        val playableDuration = activePlayer.duration
        if (playableDuration == C.TIME_UNSET || playableDuration < 0) return
        currentDurationMs = currentRange.absoluteEndForPlayableDuration(playableDuration)
    }

    private fun publishPlayerState() {
        val p = player
        if (p != null) refreshDuration(p)
        val absolutePosition = if (p == null) {
            0
        } else {
            currentClipTimeline?.toAbsolute(p.currentMediaItemIndex, p.currentPosition)
                ?: currentRange.toAbsolute(p.currentPosition, currentDurationMs)
        }
        val rangeStart = currentClipTimeline?.rangeStartMs ?: currentRange.startMs
        val rangeEnd = currentClipTimeline?.rangeEndMs ?: currentRange.endMs
        onPlayerState?.invoke(
            mapOf(
                "isPlaying" to (p?.isPlaying == true),
                "positionMs" to absolutePosition,
                "durationMs" to currentDurationMs,
                "path" to currentPath,
                "seekRequestId" to completedSeekRequestId,
                "completed" to (p?.playbackState == Player.STATE_ENDED),
                "rangeStartMs" to rangeStart,
                "rangeEndMs" to rangeEnd,
            )
        )
    }

    private fun clampPlaybackPosition(positionMs: Int): Int =
        currentClipTimeline?.clampAbsolute(positionMs)
            ?: currentRange.clampAbsolute(positionMs, currentDurationMs)

    private fun seekTarget(absolutePositionMs: Int): PlaybackSeekTarget =
        currentClipTimeline?.seekTarget(absolutePositionMs)
            ?: PlaybackSeekTarget(
                mediaItemIndex = 0,
                relativePositionMs = currentRange.toRelative(
                    absolutePositionMs,
                    currentDurationMs,
                ),
            )

    private fun repeatMode(loop: Boolean): Int =
        playbackRepeatMode(loop, clipSequence = currentClipTimeline != null)

    private fun attachPlayerListener(nextPlayer: ExoPlayer) {
        nextPlayer.addListener(
            object : Player.Listener {
                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (nextPlayer !== player) return
                    if (playbackState == Player.STATE_READY) {
                        refreshDuration(nextPlayer)
                    } else if (playbackState == Player.STATE_ENDED) {
                        handler.removeCallbacks(ticker)
                    }
                    publishPlayerState()
                }

                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (nextPlayer !== player) return
                    publishPlayerState()
                    if (isPlaying) restartTicker()
                }

                override fun onPositionDiscontinuity(
                    oldPosition: Player.PositionInfo,
                    newPosition: Player.PositionInfo,
                    reason: Int,
                ) {
                    if (nextPlayer !== player) return
                    if (reason != Player.DISCONTINUITY_REASON_SEEK) {
                        publishPlayerState()
                        return
                    }
                    val activeSeek = seekQueue.active ?: return
                    val expected = seekTarget(activeSeek.absolutePositionMs)
                    if (newPosition.mediaItemIndex != expected.mediaItemIndex ||
                        kotlin.math.abs(
                            newPosition.positionMs - expected.relativePositionMs
                        ) > 1L
                    ) {
                        return
                    }
                    finishActiveSeek()
                }

                override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                    if (nextPlayer !== player) return
                    publishPlayerState()
                }

                override fun onPlayerError(error: PlaybackException) {
                    if (nextPlayer !== player) return
                    releasePlayer(publishState = true)
                }
            }
        )
    }

    fun play(
        path: String,
        startMs: Int = 0,
        endMs: Int? = null,
        loop: Boolean = false,
    ) {
        releasePlayer(publishState = false)
        val range = PlaybackRange.resolve(startMs, endMs)
        try {
            val mediaItemBuilder = MediaItem.Builder()
                .setUri(Uri.fromFile(File(path)))
            if (range.isBounded) {
                mediaItemBuilder.setClippingConfiguration(
                    MediaItem.ClippingConfiguration.Builder()
                        .setStartPositionMs(range.startMs.toLong())
                        .setEndPositionMs(range.endMs!!.toLong())
                        .build()
                )
            }
            val nextPlayer = ExoPlayer.Builder(context).build()
            currentRange = range
            currentDurationMs = range.endMs ?: 0
            currentPath = path
            currentClipTimeline = null
            player = nextPlayer
            attachPlayerListener(nextPlayer)
            nextPlayer.repeatMode = repeatMode(loop)
            nextPlayer.setMediaItem(
                mediaItemBuilder.build(),
                if (range.isBounded) 0L else range.initialPositionMs.toLong(),
            )
            nextPlayer.prepare()
            nextPlayer.play()
            restartTicker()
        } catch (_: Exception) {
            releasePlayer(publishState = true)
        }
    }

    internal fun playClipSequence(
        sourcePath: String,
        playbackId: String,
        clips: List<SourceClipRange>,
        startMs: Int = 0,
        endMs: Int? = null,
        loop: Boolean = false,
    ) {
        releasePlayer(publishState = false)
        try {
            require(playbackId.isNotBlank()) { "playbackId is required" }
            val timeline = PlaybackClipTimeline.resolve(clips, startMs, endMs)
            val sourceUri = Uri.fromFile(File(sourcePath))
            val mediaItems = timeline.segments.mapIndexed { index, segment ->
                MediaItem.Builder()
                    .setUri(sourceUri)
                    .setMediaId("$playbackId:$index")
                    .setClippingConfiguration(
                        MediaItem.ClippingConfiguration.Builder()
                            .setStartPositionMs(segment.sourceStartMs.toLong())
                            .setEndPositionMs(segment.sourceEndMs.toLong())
                            .build()
                    )
                    .build()
            }
            val nextPlayer = ExoPlayer.Builder(context).build()
            currentRange = PlaybackRange.resolve(0, null)
            currentClipTimeline = timeline
            currentDurationMs = timeline.rangeEndMs
            currentPath = playbackId
            player = nextPlayer
            attachPlayerListener(nextPlayer)
            nextPlayer.repeatMode = repeatMode(loop)
            nextPlayer.setMediaItems(mediaItems, 0, 0L)
            nextPlayer.prepare()
            nextPlayer.play()
            restartTicker()
        } catch (_: Exception) {
            releasePlayer(publishState = true)
        }
    }

    fun pause() {
        try { player?.pause() } catch (_: Exception) {}
        publishPlayerState()
    }

    fun resume() {
        val activePlayer = player ?: return
        try {
            if (activePlayer.playbackState == Player.STATE_ENDED) {
                activePlayer.seekTo(0, 0L)
            }
            activePlayer.play()
            restartTicker()
        } catch (_: Exception) {
            publishPlayerState()
        }
    }

    fun setLoop(loop: Boolean) {
        val activePlayer = player ?: return
        try {
            activePlayer.repeatMode = repeatMode(loop)
        } catch (_: Exception) {}
        publishPlayerState()
    }

    fun seek(ms: Int, requestId: Int) {
        val activePlayer = player
        if (activePlayer == null) {
            publishPlayerState()
            return
        }
        val request = PlayerSeekRequest(
            absolutePositionMs = clampPlaybackPosition(ms),
            requestId = requestId,
        )
        if (seekQueue.enqueue(request)) issueActiveSeek()
    }

    private fun issueActiveSeek() {
        val activePlayer = player ?: return
        val request = seekQueue.active ?: return
        seekFallback?.let(handler::removeCallbacks)
        try {
            if (activePlayer.playbackState == Player.STATE_ENDED) {
                activePlayer.pause()
            }
            val target = seekTarget(request.absolutePositionMs)
            activePlayer.seekTo(target.mediaItemIndex, target.relativePositionMs)
            restartTicker()
            // ExoPlayer normally reports DISCONTINUITY_REASON_SEEK promptly.
            // Complete same-position seeks too, since they may not emit a
            // discontinuity on every implementation.
            val fallback = Runnable {
                if (seekQueue.active == request) finishActiveSeek()
            }
            seekFallback = fallback
            handler.postDelayed(fallback, 250L)
        } catch (_: Exception) {
            seekQueue.finishActive()
            publishPlayerState()
            issueActiveSeek()
        }
    }

    private fun finishActiveSeek() {
        seekFallback?.let(handler::removeCallbacks)
        seekFallback = null
        val completed = seekQueue.finishActive() ?: return
        completedSeekRequestId = maxOf(completedSeekRequestId, completed.requestId)
        publishPlayerState()
        issueActiveSeek()
    }

    private fun releasePlayer(publishState: Boolean) {
        handler.removeCallbacks(ticker)
        seekFallback?.let(handler::removeCallbacks)
        seekFallback = null
        seekQueue.clear()
        completedSeekRequestId = 0
        val releasedPlayer = player
        player = null
        currentPath = null
        currentDurationMs = 0
        currentRange = PlaybackRange.resolve(0, null)
        currentClipTimeline = null
        // Clear identity before release so synchronous callbacks from the old
        // player cannot republish stale path/range state.
        try { releasedPlayer?.release() } catch (_: Exception) {}
        if (publishState) publishPlayerState()
    }

    fun stopPlayer() = releasePlayer(publishState = true)
}
