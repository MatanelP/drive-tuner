package com.drivetuner.drive_tuner

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.log10
import kotlin.math.min
import kotlin.math.sqrt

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
                "mime" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE)
            )
        } catch (e: Exception) {
            mapOf("durationMs" to 0L)
        } finally {
            try { retriever.release() } catch (_: Exception) {}
        }
    }

    // ------------------------------------------------------ decode pipeline

    private interface PcmSink {
        /** Return false to stop decoding early. */
        fun onPcm(samples: ShortArray, count: Int, sampleRate: Int, channels: Int, positionUs: Long): Boolean
        fun onDone()
    }

    /** Streams decoded 16-bit PCM from any supported audio file into [sink]. */
    private fun decode(path: String, startMs: Long, endMs: Long, cancelled: AtomicBoolean, sink: PcmSink) {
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
                val buffer = java.nio.ByteBuffer.allocate(64 * 1024)
                while (!cancelled.get()) {
                    buffer.clear()
                    val size = extractor.readSampleData(buffer, 0)
                    if (size < 0) break
                    val timeUs = extractor.sampleTime
                    if (timeUs > endUs) break
                    if (timeUs >= startMs * 1000) {
                        val shorts = ShortArray(size / 2)
                        buffer.order(java.nio.ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(shorts, 0, shorts.size)
                        if (!sink.onPcm(shorts, shorts.size, sampleRate, channels, timeUs)) break
                    }
                    extractor.advance()
                }
                sink.onDone()
                return
            }

            codec = MediaCodec.createDecoderByType(mime)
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
                        if (size < 0 || extractor.sampleTime > endUs) {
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
                    if (info.size > 0 && info.presentationTimeUs >= startMs * 1000) {
                        val outputBuffer = codec.getOutputBuffer(outIndex)!!
                        val shorts = ShortArray(info.size / 2)
                        outputBuffer.position(info.offset)
                        outputBuffer.order(java.nio.ByteOrder.nativeOrder()).asShortBuffer().get(shorts, 0, shorts.size)
                        if (!sink.onPcm(shorts, shorts.size, outSampleRate, outChannels, info.presentationTimeUs)) {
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
                }
                idleIterations = if (madeProgress) 0 else idleIterations + 1
            }
            sink.onDone()
        } finally {
            try { codec?.stop(); codec?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    // -------------------------------------------------------------- envelope

    /** RMS dBFS buckets of [bucketMs] each, for waveform + silence detection. */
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

    /** Decodes any supported source and writes a CBR MP3 via LAME. */
    fun transcodeToMp3(
        srcPath: String,
        destPath: String,
        bitrateKbps: Int,
        startMs: Long,
        endMs: Long,
        cancelled: AtomicBoolean,
        onProgress: (Double) -> Unit
    ) {
        val durationMs = (metadata(srcPath)["durationMs"] as? Long) ?: 0L
        val effectiveEnd = if (endMs > 0) endMs else durationMs
        val totalUs = ((effectiveEnd - startMs).coerceAtLeast(1L)) * 1000
        val tmp = File("$destPath.tmp")
        var initialized = false
        var lastProgress = 0.0
        FileOutputStream(tmp).use { output ->
            val mp3Buffer = ByteArray(256 * 1024)
            decode(srcPath, startMs, effectiveEnd, cancelled, object : PcmSink {
                override fun onPcm(samples: ShortArray, n: Int, sampleRate: Int, channels: Int, positionUs: Long): Boolean {
                    if (!initialized) {
                        check(LameBridge.nativeInit(sampleRate, channels, bitrateKbps) == 0) { "Encoder init failed" }
                        initialized = true
                    }
                    val frames = if (channels == 2) n / 2 else n
                    var offset = 0
                    var remainingFrames = frames
                    val chunkFrames = 8192
                    while (remainingFrames > 0) {
                        val take = min(chunkFrames, remainingFrames)
                        val chunk = ShortArray(take * channels)
                        System.arraycopy(samples, offset, chunk, 0, take * channels)
                        val written = LameBridge.nativeEncodeInterleaved(chunk, take, mp3Buffer)
                        check(written >= 0) { "Encoder error $written" }
                        if (written > 0) output.write(mp3Buffer, 0, written)
                        offset += take * channels
                        remainingFrames -= take
                    }
                    val progress = ((positionUs - startMs * 1000).toDouble() / totalUs).coerceIn(0.0, 1.0)
                    if (progress - lastProgress > 0.01) { lastProgress = progress; onProgress(progress) }
                    return true
                }
                override fun onDone() {
                    if (initialized) {
                        val written = LameBridge.nativeFlush(mp3Buffer)
                        if (written > 0) output.write(mp3Buffer, 0, written)
                        LameBridge.nativeClose()
                    }
                }
            })
        }
        if (cancelled.get()) {
            tmp.delete()
            throw InterruptedException("Cancelled")
        }
        check(initialized && tmp.length() > 0) { "No audio was decoded from the source file" }
        if (!tmp.renameTo(File(destPath))) {
            tmp.copyTo(File(destPath), overwrite = true)
            tmp.delete()
        }
    }

    // ----------------------------------------------------------------- player

    private var player: MediaPlayer? = null
    private var currentPath: String? = null
    private var currentDurationMs: Int = 0
    private val handler = Handler(Looper.getMainLooper())
    var onPlayerState: ((Map<String, Any?>) -> Unit)? = null

    private val ticker = object : Runnable {
        override fun run() {
            publishPlayerState()
            handler.postDelayed(this, 250)
        }
    }

    private fun publishPlayerState() {
        val p = player
        onPlayerState?.invoke(
            mapOf(
                "isPlaying" to (p?.isPlaying == true),
                "positionMs" to (try { p?.currentPosition ?: 0 } catch (_: Exception) { 0 }),
                "durationMs" to currentDurationMs,
                "path" to currentPath
            )
        )
    }

    fun play(path: String) {
        stopPlayer()
        try {
            player = MediaPlayer().apply {
                setDataSource(path)
                prepare()
                currentDurationMs = try { duration } catch (_: Exception) { 0 }
                start()
                setOnCompletionListener {
                    handler.removeCallbacks(ticker)
                    publishPlayerState()
                }
            }
            currentPath = path
            handler.removeCallbacks(ticker)
            handler.post(ticker)
        } catch (e: Exception) {
            currentPath = null
            publishPlayerState()
        }
    }

    fun pause() { try { player?.pause() } catch (_: Exception) {}; publishPlayerState() }
    fun resume() { try { player?.start() } catch (_: Exception) {}; publishPlayerState() }
    fun seek(ms: Int) { try { player?.seekTo(ms) } catch (_: Exception) {}; publishPlayerState() }

    fun stopPlayer() {
        handler.removeCallbacks(ticker)
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
        currentPath = null
        currentDurationMs = 0
        publishPlayerState()
    }
}
