package com.drivetuner.drive_tuner

import android.media.MediaExtractor
import android.media.MediaFormat
import android.system.Os
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin

/**
 * File-backed renderer for DriveTuner's ordered single-track edit recipe.
 *
 * PCM is deliberately kept in bounded blocks. Source and composed PCM may use
 * temporary files, allowing reverse, speed changes, and crossfades without
 * holding an entire track in memory.
 */
@UnstableApi
internal class AudioProjectRenderer(
    private val cacheDirectory: File,
    private val decodeRange: (
        path: String,
        startMs: Long,
        endMs: Long,
        cancelled: AtomicBoolean,
        sink: PcmSink,
    ) -> Unit,
    private val sourceInspector: ((path: String) -> SourceFormat)? = null,
    private val storageDeviceId: (directory: File) -> Long? = { directory ->
        Os.stat(directory.canonicalPath).st_dev
    },
    private val usableSpaceBytes: (directory: File) -> Long = File::getUsableSpace,
) {
    /**
     * Wire fields accepted for each ordered clip map:
     *
     * - `path`: local source path; omit it for generated silence.
     * - `sourceStartMs`, `sourceEndMs`: half-open source range (`0` end = EOF).
     * - `effectSourceStartMs`, `effectSourceEndMs`: optional full source domain
     *   over which normalization and fades are calculated. The requested
     *   source range is cropped from that processed domain afterwards.
     * - `gainDb`: linear gain expressed in dB, from -24 through +24.
     * - `normalizeTargetDb`: optional peak-normalization target, from -24 dBFS
     *   through 0 dBFS; explicit gain is applied after normalization.
     * - `fadeInMs`, `fadeOutMs`: linear fades.
     * - `reverse`: render the selected source range backwards.
     * - `speed`: playback speed ratio, from 0.5 through 2.0.
     * - `preservePitch`: use Sonic time-stretching (default `true`); when
     *   `false`, speed and pitch remain linked through resampling.
     * - `channelMode`: `source`, `stereo`, `mono`, `left`, or `right`.
     * - `silenceMs`: generated silence duration when `path` is absent.
     * - `crossfadeMs`: equal-power overlap from the previous clip into this one.
     */
    internal data class RenderClip(
        val path: String?,
        val sourceStartMs: Long,
        val sourceEndMs: Long,
        val effectSourceStartMs: Long,
        val effectSourceEndMs: Long,
        val gainDb: Double,
        val normalizeTargetDb: Double?,
        val fadeInMs: Long,
        val fadeOutMs: Long,
        val reverse: Boolean,
        val speed: Double,
        val preservePitch: Boolean,
        val channelMode: ChannelMode,
        val silenceMs: Long,
        val crossfadeMs: Long,
    ) {
        val isSilence: Boolean get() = path == null

        companion object {
            fun fromMap(map: Map<*, *>): RenderClip {
                val rawPath = (map["path"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                val sourceStartMs = map.long("sourceStartMs", "sourceStart", default = 0L)
                val sourceEndMs = map.long("sourceEndMs", "sourceEnd", default = 0L)
                val effectSourceStartMs = map.long(
                    "effectSourceStartMs",
                    default = sourceStartMs,
                )
                val effectSourceEndMs = map.long(
                    "effectSourceEndMs",
                    default = sourceEndMs,
                )
                val silenceMs = map.long("silenceMs", "durationMs", default = 0L)
                val gainDb = map.double("gainDb", default = 0.0)
                val normalizeTargetDb = (map["normalizeTargetDb"] as? Number)?.toDouble()
                val fadeInMs = map.long("fadeInMs", default = 0L)
                val fadeOutMs = map.long("fadeOutMs", default = 0L)
                val speed = map.double("speed", default = 1.0)
                val crossfadeMs = map.long("crossfadeMs", default = 0L)
                val reverse = map["reverse"] as? Boolean ?: false
                val preservePitch = map["preservePitch"] as? Boolean ?: true
                val channelMode = ChannelMode.fromWire(map["channelMode"] as? String)

                require(sourceStartMs >= 0) { "sourceStartMs must not be negative" }
                require(sourceEndMs >= 0) { "sourceEndMs must not be negative" }
                require(sourceEndMs == 0L || sourceEndMs > sourceStartMs) {
                    "sourceEndMs must be greater than sourceStartMs"
                }
                require(effectSourceStartMs >= 0 && effectSourceStartMs <= sourceStartMs) {
                    "effectSourceStartMs must not follow sourceStartMs"
                }
                require(effectSourceEndMs == 0L || effectSourceEndMs >= sourceEndMs) {
                    "effectSourceEndMs must not precede sourceEndMs"
                }
                require(
                    effectSourceEndMs == 0L || effectSourceEndMs > effectSourceStartMs,
                ) { "The effect source domain must not be empty" }
                require(gainDb.isFinite() && gainDb in -24.0..24.0) {
                    "gainDb must be between -24 and +24"
                }
                require(
                    normalizeTargetDb == null ||
                        normalizeTargetDb.isFinite() && normalizeTargetDb in -24.0..0.0,
                ) { "normalizeTargetDb must be between -24 and 0 dBFS" }
                require(fadeInMs >= 0 && fadeOutMs >= 0) { "Fade durations must not be negative" }
                require(speed.isFinite() && speed in 0.5..2.0) {
                    "speed must be between 0.5 and 2.0"
                }
                require(crossfadeMs >= 0) { "crossfadeMs must not be negative" }
                if (rawPath == null) {
                    require(silenceMs > 0) { "A silence clip requires a positive silenceMs" }
                } else {
                    require(File(rawPath).isFile) { "Audio source does not exist: $rawPath" }
                }

                return RenderClip(
                    path = rawPath,
                    sourceStartMs = sourceStartMs,
                    sourceEndMs = sourceEndMs,
                    effectSourceStartMs = effectSourceStartMs,
                    effectSourceEndMs = effectSourceEndMs,
                    gainDb = gainDb,
                    normalizeTargetDb = normalizeTargetDb,
                    fadeInMs = fadeInMs,
                    fadeOutMs = fadeOutMs,
                    reverse = reverse,
                    speed = speed,
                    preservePitch = preservePitch,
                    channelMode = channelMode,
                    silenceMs = silenceMs,
                    crossfadeMs = crossfadeMs,
                )
            }

            private fun Map<*, *>.number(vararg keys: String): Number? =
                keys.firstNotNullOfOrNull { this[it] as? Number }

            private fun Map<*, *>.long(
                vararg keys: String,
                default: Long,
            ): Long = number(*keys)?.toLong() ?: default

            private fun Map<*, *>.double(
                vararg keys: String,
                default: Double,
            ): Double = number(*keys)?.toDouble() ?: default
        }
    }

    internal enum class ChannelMode {
        SOURCE,
        STEREO,
        MONO,
        LEFT,
        RIGHT;

        companion object {
            fun fromWire(value: String?): ChannelMode = when (value?.lowercase()) {
                null, "source", "auto" -> SOURCE
                "stereo" -> STEREO
                "mono" -> MONO
                "left" -> LEFT
                "right" -> RIGHT
                else -> throw IllegalArgumentException("Unsupported channelMode: $value")
            }
        }
    }

    internal data class SourceFormat(
        val sampleRate: Int,
        val channels: Int,
        val durationMs: Long,
    )

    private data class RawPcm(
        val file: File,
        val sampleRate: Int,
        val channels: Int,
        val frames: Long,
    )

    private data class ProcessedPcm(
        val file: File,
        val frames: Long,
        val crossfadeMs: Long,
    )

    private data class StorageEstimate(
        val compositionBytes: Long,
        val workspaceBytes: Long,
        val outputBytes: Long,
    )

    fun render(
        clipMaps: List<Map<*, *>>,
        destPath: String,
        bitrateKbps: Int,
        outputFormat: String,
        requestedSampleRate: Int?,
        requestedChannels: Int?,
        cancelled: AtomicBoolean,
        onProgress: (fraction: Double, stage: String) -> Unit,
    ) {
        require(clipMaps.isNotEmpty()) { "The editor project has no clips" }
        val format = outputFormat.lowercase()
        require(format == "mp3" || format == "wav") {
            "outputFormat must be mp3 or wav"
        }
        if (format == "mp3") {
            require(bitrateKbps in SUPPORTED_BITRATES) {
                "bitrateKbps must be one of ${SUPPORTED_BITRATES.joinToString()}"
            }
        }
        val clips = clipMaps.map(RenderClip::fromMap)
        val sourceFormats = clips
            .mapNotNull { clip ->
                clip.path?.let { path ->
                    path to (sourceInspector?.invoke(path) ?: inspectSource(path))
                }
            }
            .toMap()
        val sampleRate = chooseSampleRate(
            formats = sourceFormats.values,
            requested = requestedSampleRate,
            mp3BitrateKbps = bitrateKbps.takeIf { format == "mp3" },
        )
        val channels = chooseChannels(sourceFormats.values, requestedChannels)
        val reporter = ProgressReporter(onProgress)
        val destination = File(destPath)
        val destinationDirectory = destination.parentFile ?: cacheDirectory
        check(destinationDirectory.isDirectory || destinationDirectory.mkdirs()) {
            "Could not create the export destination"
        }
        ensureStorageAvailable(
            clips = clips,
            sourceFormats = sourceFormats,
            sampleRate = sampleRate,
            channels = channels,
            outputFormat = format,
            bitrateKbps = bitrateKbps,
            destinationDirectory = destinationDirectory,
        )
        val workspace = File(cacheDirectory, "audio-render-${UUID.randomUUID()}")
        check(workspace.mkdirs()) { "Could not create the audio render workspace" }
        val compositionFile = File(workspace, "composition.pcm")
        val partial = File(
            destinationDirectory,
            ".${destination.name}.${UUID.randomUUID()}.partial",
        )

        try {
            var compositionFrames = 0L
            RandomAccessFile(compositionFile, "rw").use { composition ->
                clips.forEachIndexed { index, clip ->
                    throwIfCancelled(cancelled)
                    val base = index.toDouble() / clips.size * COMPOSITION_PROGRESS
                    val weight = COMPOSITION_PROGRESS / clips.size
                    reporter.report(base, if (clip.isSilence) "processing" else "decoding")

                    val processed = if (clip.isSilence) {
                        createSilence(
                            clip = clip,
                            sampleRate = sampleRate,
                            channels = channels,
                            output = File(workspace, "clip-$index.pcm"),
                        ).also {
                            reporter.report(base + weight * 0.9, "processing")
                        }
                    } else {
                        val sourceFormat = sourceFormats.getValue(clip.path!!)
                        val raw = decodeClip(
                            clip = clip,
                            sourceFormat = sourceFormat,
                            output = File(workspace, "source-$index.pcm"),
                            cancelled = cancelled,
                        ) { fraction ->
                            reporter.report(base + weight * 0.45 * fraction, "decoding")
                        }
                        try {
                            processClip(
                                clip = clip,
                                raw = raw,
                                targetSampleRate = sampleRate,
                                targetChannels = channels,
                                output = File(workspace, "clip-$index.pcm"),
                                cancelled = cancelled,
                            ) { fraction ->
                                reporter.report(
                                    base + weight * (0.45 + 0.45 * fraction),
                                    "processing",
                                )
                            }
                        } finally {
                            raw.file.delete()
                        }
                    }

                    try {
                        compositionFrames = appendToComposition(
                            composition = composition,
                            compositionFrames = compositionFrames,
                            clip = processed,
                            sampleRate = sampleRate,
                            channels = channels,
                            cancelled = cancelled,
                        ) { fraction ->
                            reporter.report(base + weight * (0.9 + 0.1 * fraction), "composing")
                        }
                    } finally {
                        processed.file.delete()
                    }
                }
            }
            throwIfCancelled(cancelled)
            check(compositionFrames > 0 && compositionFile.length() > 0) {
                "The editor project produced no audio"
            }

            if (format == "mp3") {
                encodeComposition(
                    input = compositionFile,
                    output = partial,
                    sampleRate = sampleRate,
                    channels = channels,
                    frames = compositionFrames,
                    bitrateKbps = bitrateKbps,
                    cancelled = cancelled,
                ) { fraction ->
                    reporter.report(
                        COMPOSITION_PROGRESS + fraction * ENCODE_PROGRESS,
                        "encoding",
                    )
                }
            } else {
                writeWaveComposition(
                    input = compositionFile,
                    output = partial,
                    sampleRate = sampleRate,
                    channels = channels,
                    frames = compositionFrames,
                    cancelled = cancelled,
                ) { fraction ->
                    reporter.report(
                        COMPOSITION_PROGRESS + fraction * ENCODE_PROGRESS,
                        "encoding",
                    )
                }
            }
            throwIfCancelled(cancelled)
            check(partial.length() > 0) { "The MP3 encoder produced an empty file" }
            reporter.report(0.99, "finalizing")
            replaceDestination(partial, destination)
            reporter.report(1.0, "done")
        } catch (error: Throwable) {
            partial.delete()
            throw error
        } finally {
            workspace.deleteRecursively()
        }
    }

    private fun inspectSource(path: String): SourceFormat {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(path)
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                if (format.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") != true) continue
                return SourceFormat(
                    sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE),
                    channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT),
                    durationMs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        format.getLong(MediaFormat.KEY_DURATION) / 1000
                    } else {
                        0L
                    },
                )
            }
            throw IllegalArgumentException("No audio track found: $path")
        } finally {
            extractor.release()
        }
    }

    private fun chooseSampleRate(
        formats: Collection<SourceFormat>,
        requested: Int?,
        mp3BitrateKbps: Int?,
    ): Int {
        if (requested != null) {
            require(requested in SUPPORTED_SAMPLE_RATES) {
                "outputSampleRate must be one of ${SUPPORTED_SAMPLE_RATES.joinToString()}"
            }
            require(mp3BitrateKbps == null || requested >= 32_000) {
                "MP3 export requires a 32 kHz or higher output sample rate"
            }
            return requested
        }
        val sourceRate = formats.firstOrNull()?.sampleRate ?: 44_100
        val compatibleRates = if (mp3BitrateKbps != null) {
            SUPPORTED_SAMPLE_RATES.filter { it >= 32_000 }
        } else {
            SUPPORTED_SAMPLE_RATES
        }
        return compatibleRates.minBy { kotlin.math.abs(it - sourceRate) }
    }

    private fun chooseChannels(
        formats: Collection<SourceFormat>,
        requested: Int?,
    ): Int {
        if (requested != null) {
            require(requested == 1 || requested == 2) { "outputChannels must be 1 or 2" }
            return requested
        }
        return if (formats.any { it.channels > 1 }) 2 else 1
    }

    /**
     * Rendering is intentionally file-backed, so reject a project before any
     * decoding when its worst-case temporary PCM cannot fit. This avoids a
     * multi-hour export failing late with an opaque ENOSPC error.
     */
    private fun ensureStorageAvailable(
        clips: List<RenderClip>,
        sourceFormats: Map<String, SourceFormat>,
        sampleRate: Int,
        channels: Int,
        outputFormat: String,
        bitrateKbps: Int,
        destinationDirectory: File,
    ) {
        val estimate = estimateStorage(
            clips = clips,
            sourceFormats = sourceFormats,
            sampleRate = sampleRate,
            channels = channels,
            outputFormat = outputFormat,
            bitrateKbps = bitrateKbps,
        )
        require(outputFormat != "wav" || estimate.compositionBytes <= MAX_WAVE_DATA_BYTES) {
            "The project is too large for a standard RIFF/WAV file"
        }
        val cacheDevice = probeStorageDeviceId(cacheDirectory)
        val destinationDevice = probeStorageDeviceId(destinationDirectory)
        val sameStorageDevice: Boolean? = when {
            cacheDevice != null && destinationDevice != null ->
                cacheDevice == destinationDevice
            sameCanonicalDirectory(cacheDirectory, destinationDirectory) -> true
            else -> null
        }
        val simultaneousBytes = max(
            estimate.workspaceBytes,
            saturatedAdd(
                estimate.compositionBytes,
                estimate.outputBytes,
            ),
        )
        when (sameStorageDevice) {
            true -> requireUsableSpace(
                directory = cacheDirectory,
                estimatedBytes = simultaneousBytes,
                purpose = "render and export",
            )
            false -> {
                requireUsableSpace(
                    directory = cacheDirectory,
                    estimatedBytes = estimate.workspaceBytes,
                    purpose = "render",
                )
                requireUsableSpace(
                    directory = destinationDirectory,
                    estimatedBytes = estimate.outputBytes,
                    purpose = "export",
                )
            }
            null -> {
                // If device identity is unavailable, allow for the stricter
                // same-volume case. Also check the destination independently
                // in case it is a separate constrained volume.
                requireUsableSpace(
                    directory = cacheDirectory,
                    estimatedBytes = simultaneousBytes,
                    purpose = "render and export",
                )
                requireUsableSpace(
                    directory = destinationDirectory,
                    estimatedBytes = estimate.outputBytes,
                    purpose = "export",
                )
            }
        }
    }

    private fun probeStorageDeviceId(directory: File): Long? = try {
        storageDeviceId(directory)
    } catch (_: Exception) {
        // Android supplies st_dev through Os.stat. A conservative capacity
        // fallback keeps rendering functional on unusual providers and JVMs.
        null
    }

    private fun sameCanonicalDirectory(first: File, second: File): Boolean = try {
        first.canonicalFile == second.canonicalFile
    } catch (_: Exception) {
        false
    }

    private fun estimateStorage(
        clips: List<RenderClip>,
        sourceFormats: Map<String, SourceFormat>,
        sampleRate: Int,
        channels: Int,
        outputFormat: String,
        bitrateKbps: Int,
    ): StorageEstimate {
        val compositionBytes = estimateCompositionBytes(
            clips,
            sourceFormats,
            sampleRate,
            channels,
        )
        var largestClipWorkingSet = 0L
        clips.forEach { clip ->
            if (clip.isSilence) return@forEach
            val source = sourceFormats.getValue(clip.path!!)
            // A fragment may need its entire original effect domain decoded
            // and processed before cropping, so preflight the larger domain.
            val durationMs = effectDurationMs(clip, source)
            val rawFrames = framesForDuration(durationMs, source.sampleRate)
            val renderedFrames = framesForDuration(
                ceil(durationMs.toDouble() / clip.speed).toLong(),
                sampleRate,
            )
            val rawBytes = pcmBytes(rawFrames, source.channels)
            val processedBytes = pcmBytes(renderedFrames, channels)
            val sonicInputBytes = if (clip.preservePitch && abs(clip.speed - 1.0) >= 0.001) {
                pcmBytes(framesForDuration(durationMs, sampleRate), channels)
            } else {
                0L
            }
            largestClipWorkingSet = max(
                largestClipWorkingSet,
                saturatedAdd(saturatedAdd(rawBytes, processedBytes), sonicInputBytes),
            )
        }
        val workspaceBytes = max(
            compositionBytes,
            saturatedAdd(compositionBytes, largestClipWorkingSet),
        )
        val durationMs = clips.fold(0L) { total, clip ->
            val clipDurationMs = if (clip.isSilence) {
                clip.silenceMs
            } else {
                val source = sourceFormats.getValue(clip.path!!)
                ceil(selectedDurationMs(clip, source).toDouble() / clip.speed).toLong()
            }
            saturatedAdd(total, clipDurationMs)
        }
        val outputBytes = if (outputFormat == "wav") {
            saturatedAdd(compositionBytes, WAVE_HEADER_BYTES.toLong())
        } else {
            // Constant bitrate payload plus a small allowance for headers and
            // encoder padding. The safety headroom below covers container drift.
            saturatedAdd(
                saturatedMultiply(durationMs, bitrateKbps.toLong()) / 8,
                MP3_CONTAINER_ALLOWANCE_BYTES,
            )
        }
        return StorageEstimate(
            compositionBytes = compositionBytes,
            workspaceBytes = workspaceBytes,
            outputBytes = outputBytes,
        )
    }

    private fun estimateCompositionBytes(
        clips: List<RenderClip>,
        sourceFormats: Map<String, SourceFormat>,
        sampleRate: Int,
        channels: Int,
    ): Long {
        val frames = clips.fold(0L) { total, clip ->
            val renderedMs = if (clip.isSilence) {
                // silenceMs is already a timeline duration; speed processing is
                // meaningful only for decoded source audio.
                clip.silenceMs
            } else {
                ceil(
                    selectedDurationMs(
                        clip,
                        sourceFormats.getValue(clip.path!!),
                    ).toDouble() / clip.speed,
                ).toLong()
            }
            saturatedAdd(total, framesForDuration(renderedMs, sampleRate))
        }
        return pcmBytes(frames, channels)
    }

    private fun selectedDurationMs(clip: RenderClip, source: SourceFormat): Long {
        val endMs = if (clip.sourceEndMs > 0) clip.sourceEndMs else source.durationMs
        require(endMs > clip.sourceStartMs) {
            "Could not determine the selected source duration for storage planning"
        }
        return endMs - clip.sourceStartMs
    }

    private fun effectDurationMs(clip: RenderClip, source: SourceFormat): Long {
        val endMs = if (clip.effectSourceEndMs > 0) {
            clip.effectSourceEndMs
        } else {
            source.durationMs
        }
        require(endMs > clip.effectSourceStartMs) {
            "Could not determine the effect source duration for storage planning"
        }
        return endMs - clip.effectSourceStartMs
    }

    private fun framesForDuration(durationMs: Long, sampleRate: Int): Long =
        saturatedAdd(saturatedMultiply(durationMs, sampleRate.toLong()), 999) / 1_000

    private fun pcmBytes(frames: Long, channels: Int): Long =
        saturatedMultiply(saturatedMultiply(frames, channels.toLong()), 2)

    private fun requireUsableSpace(
        directory: File,
        estimatedBytes: Long,
        purpose: String,
    ) {
        val headroom = max(STORAGE_HEADROOM_BYTES, estimatedBytes / 10)
        val required = saturatedAdd(estimatedBytes, headroom)
        val free = usableSpaceBytes(directory)
        check(free >= required) {
            "Not enough local storage to $purpose this project: " +
                "about ${formatStorage(required)} required, ${formatStorage(free)} available"
        }
    }

    private fun formatStorage(bytes: Long): String {
        val gib = bytes.toDouble() / (1024.0 * 1024.0 * 1024.0)
        return if (gib >= 1.0) "%.1f GB".format(gib) else {
            "%.0f MB".format(bytes.toDouble() / (1024.0 * 1024.0))
        }
    }

    private fun decodeClip(
        clip: RenderClip,
        sourceFormat: SourceFormat,
        output: File,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ): RawPcm {
        var actualRate = 0
        var actualChannels = 0
        var frames = 0L
        val effectiveEndMs = when {
            clip.effectSourceEndMs > 0 -> clip.effectSourceEndMs
            sourceFormat.durationMs > 0 -> sourceFormat.durationMs
            else -> 0L
        }
        if (effectiveEndMs > 0) {
            require(effectiveEndMs > clip.effectSourceStartMs) {
                "The effect source range is empty"
            }
            val selectedEndMs = if (clip.sourceEndMs > 0) {
                clip.sourceEndMs
            } else {
                effectiveEndMs
            }
            require(
                clip.sourceStartMs >= clip.effectSourceStartMs &&
                    selectedEndMs <= effectiveEndMs,
            ) { "The selected source range is outside its effect domain" }
        }
        val effectDurationMs =
            (effectiveEndMs - clip.effectSourceStartMs).coerceAtLeast(1L)
        FileOutputStream(output).use { stream ->
            decodeRange(
                clip.path!!,
                clip.effectSourceStartMs,
                effectiveEndMs,
                cancelled,
                object : PcmSink {
                    override fun onPcm(
                        samples: ShortArray,
                        count: Int,
                        sampleRate: Int,
                        channels: Int,
                        positionUs: Long,
                    ): Boolean {
                        throwIfCancelled(cancelled)
                        if (actualRate == 0) {
                            actualRate = sampleRate
                            actualChannels = channels
                        } else {
                            check(actualRate == sampleRate && actualChannels == channels) {
                                "The decoder changed PCM format within one clip"
                            }
                        }
                        val completeSamples = count - count % channels
                        writeShorts(stream, samples, completeSamples)
                        frames += completeSamples / channels
                        val positionMs = positionUs / 1000
                        progress(
                            ((positionMs - clip.effectSourceStartMs).toDouble() /
                                effectDurationMs)
                                .coerceIn(0.0, 1.0),
                        )
                        return !cancelled.get()
                    }

                    override fun onDone() = Unit
                },
            )
            stream.fd.sync()
        }
        throwIfCancelled(cancelled)
        check(actualRate > 0 && actualChannels > 0 && frames > 0) {
            "No PCM audio was decoded for the selected clip"
        }
        progress(1.0)
        return RawPcm(output, actualRate, actualChannels, frames)
    }

    private fun processClip(
        clip: RenderClip,
        raw: RawPcm,
        targetSampleRate: Int,
        targetChannels: Int,
        output: File,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ): ProcessedPcm {
        if (clip.preservePitch && abs(clip.speed - 1.0) >= 0.001) {
            val sonicInput = File(output.parentFile, "${output.name}.sonic-input")
            try {
                val normalizedFrames = renderMappedRaw(
                    clip = clip,
                    raw = raw,
                    targetSampleRate = targetSampleRate,
                    targetChannels = targetChannels,
                    speed = 1.0,
                    applyEffects = false,
                    output = sonicInput,
                    cancelled = cancelled,
                ) { fraction -> progress(fraction * 0.35) }
                val stretchedFrames = timeStretchPreservingPitch(
                    input = sonicInput,
                    inputFrames = normalizedFrames,
                    output = output,
                    sampleRate = targetSampleRate,
                    channels = targetChannels,
                    speed = clip.speed,
                    cancelled = cancelled,
                ) { fraction -> progress(0.35 + fraction * 0.4) }
                applyEffectsInPlace(
                    file = output,
                    frames = stretchedFrames,
                    channels = targetChannels,
                    sampleRate = targetSampleRate,
                    gainDb = clip.gainDb,
                    normalizeTargetDb = clip.normalizeTargetDb,
                    fadeInMs = clip.fadeInMs,
                    fadeOutMs = clip.fadeOutMs,
                    cancelled = cancelled,
                ) { fraction -> progress(0.75 + fraction * 0.25) }
                val croppedFrames = cropToSelectedDomain(
                    clip = clip,
                    file = output,
                    frames = stretchedFrames,
                    channels = targetChannels,
                    cancelled = cancelled,
                )
                return ProcessedPcm(output, croppedFrames, clip.crossfadeMs)
            } finally {
                sonicInput.delete()
            }
        }

        val needsNormalization = clip.normalizeTargetDb != null
        val frames = renderMappedRaw(
            clip = clip,
            raw = raw,
            targetSampleRate = targetSampleRate,
            targetChannels = targetChannels,
            speed = clip.speed,
            applyEffects = !needsNormalization,
            output = output,
            cancelled = cancelled,
        ) { fraction ->
            progress(if (needsNormalization) fraction * 0.65 else fraction)
        }
        if (needsNormalization) {
            applyEffectsInPlace(
                file = output,
                frames = frames,
                channels = targetChannels,
                sampleRate = targetSampleRate,
                gainDb = clip.gainDb,
                normalizeTargetDb = clip.normalizeTargetDb,
                fadeInMs = clip.fadeInMs,
                fadeOutMs = clip.fadeOutMs,
                cancelled = cancelled,
            ) { fraction -> progress(0.65 + fraction * 0.35) }
        }
        val croppedFrames = cropToSelectedDomain(
            clip = clip,
            file = output,
            frames = frames,
            channels = targetChannels,
            cancelled = cancelled,
        )
        return ProcessedPcm(output, croppedFrames, clip.crossfadeMs)
    }

    /**
     * Keeps only this timeline fragment after effects were evaluated over its
     * complete source domain. Adjacent fragments use identical rounded domain
     * boundaries, avoiding gaps or duplicated PCM at a non-destructive split.
     */
    private fun cropToSelectedDomain(
        clip: RenderClip,
        file: File,
        frames: Long,
        channels: Int,
        cancelled: AtomicBoolean,
    ): Long {
        val domainStartMs = clip.effectSourceStartMs
        val domainEndMs = when {
            clip.effectSourceEndMs > 0 -> clip.effectSourceEndMs
            clip.sourceEndMs > 0 -> clip.sourceEndMs
            else -> return frames
        }
        val selectedEndMs = if (clip.sourceEndMs > 0) {
            clip.sourceEndMs
        } else {
            domainEndMs
        }
        if (clip.sourceStartMs == domainStartMs && selectedEndMs == domainEndMs) {
            return frames
        }
        val domainDurationMs = domainEndMs - domainStartMs
        check(domainDurationMs > 0) { "The effect source domain is empty" }
        val startFraction: Double
        val endFraction: Double
        if (clip.reverse) {
            startFraction =
                (domainEndMs - selectedEndMs).toDouble() / domainDurationMs
            endFraction =
                (domainEndMs - clip.sourceStartMs).toDouble() / domainDurationMs
        } else {
            startFraction =
                (clip.sourceStartMs - domainStartMs).toDouble() / domainDurationMs
            endFraction =
                (selectedEndMs - domainStartMs).toDouble() / domainDurationMs
        }
        val startFrame = (frames * startFraction)
            .roundToLong()
            .coerceIn(0L, frames - 1)
        val endFrame = (frames * endFraction)
            .roundToLong()
            .coerceIn(startFrame + 1, frames)
        val keptFrames = endFrame - startFrame
        val bytesPerFrame = channels * 2L
        val sourceOffset = startFrame * bytesPerFrame
        val keptBytes = keptFrames * bytesPerFrame
        RandomAccessFile(file, "rw").use { pcm ->
            val buffer = ByteArray(PROCESS_BLOCK_FRAMES * channels * 2)
            var copied = 0L
            while (copied < keptBytes) {
                throwIfCancelled(cancelled)
                val count = min(buffer.size.toLong(), keptBytes - copied).toInt()
                pcm.seek(sourceOffset + copied)
                pcm.readFully(buffer, 0, count)
                pcm.seek(copied)
                pcm.write(buffer, 0, count)
                copied += count
            }
            pcm.setLength(keptBytes)
            pcm.fd.sync()
        }
        return keptFrames
    }

    private fun renderMappedRaw(
        clip: RenderClip,
        raw: RawPcm,
        targetSampleRate: Int,
        targetChannels: Int,
        speed: Double,
        applyEffects: Boolean,
        output: File,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ): Long {
        val outputFrames = max(
            1L,
            (raw.frames.toDouble() * targetSampleRate / raw.sampleRate / speed).roundToLong(),
        )
        val sourceFramesPerOutput = raw.sampleRate * speed / targetSampleRate
        val gain = if (applyEffects) 10.0.pow(clip.gainDb / 20.0) else 1.0
        val fadeInFrames = if (applyEffects) clip.fadeInMs * targetSampleRate / 1000 else 0L
        val fadeOutFrames = if (applyEffects) clip.fadeOutMs * targetSampleRate / 1000 else 0L

        PcmFrameReader(raw).use { reader ->
            val resampler = WindowedSincResampler(
                reader = reader,
                sourceFramesPerOutput = sourceFramesPerOutput,
            )
            val mappedSamples = DoubleArray(targetChannels)
            FileOutputStream(output).use { stream ->
                var outputFrame = 0L
                while (outputFrame < outputFrames) {
                    throwIfCancelled(cancelled)
                    val blockFrames = min(PROCESS_BLOCK_FRAMES.toLong(), outputFrames - outputFrame).toInt()
                    val block = ShortArray(blockFrames * targetChannels)
                    var outputSample = 0
                    repeat(blockFrames) { localFrame ->
                        val frame = outputFrame + localFrame
                        val logicalSourcePosition =
                            (frame * sourceFramesPerOutput).coerceAtMost((raw.frames - 1).toDouble())
                        val sourcePosition = if (clip.reverse) {
                            raw.frames - 1 - logicalSourcePosition
                        } else {
                            logicalSourcePosition
                        }
                        mapChannels(
                            resampler = resampler,
                            sourcePosition = sourcePosition,
                            sourceChannels = raw.channels,
                            targetChannels = targetChannels,
                            mode = clip.channelMode,
                            output = mappedSamples,
                        )
                        val fadeIn = if (fadeInFrames > 0) {
                            (frame.toDouble() / fadeInFrames).coerceIn(0.0, 1.0)
                        } else {
                            1.0
                        }
                        val fadeOut = if (fadeOutFrames > 0) {
                            ((outputFrames - 1 - frame).toDouble() / fadeOutFrames)
                                .coerceIn(0.0, 1.0)
                        } else {
                            1.0
                        }
                        val multiplier = gain * fadeIn * fadeOut
                        for (channel in 0 until targetChannels) {
                            block[outputSample++] = clipToShort(mappedSamples[channel] * multiplier)
                        }
                    }
                    writeShorts(stream, block, block.size)
                    outputFrame += blockFrames
                    progress(outputFrame.toDouble() / outputFrames)
                }
                stream.fd.sync()
            }
        }
        return outputFrames
    }

    private fun timeStretchPreservingPitch(
        input: File,
        inputFrames: Long,
        output: File,
        sampleRate: Int,
        channels: Int,
        speed: Double,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ): Long {
        val processor = SonicAudioProcessor().apply {
            setSpeed(speed.toFloat())
            setPitch(1.0f)
            setOutputSampleRateHz(sampleRate)
            configure(
                AudioProcessor.AudioFormat(
                    sampleRate,
                    channels,
                    C.ENCODING_PCM_16BIT,
                ),
            )
            flush(AudioProcessor.StreamMetadata.DEFAULT)
        }
        val bytesPerFrame = channels * 2
        val inputBytes = ByteArray(PROCESS_BLOCK_FRAMES * bytesPerFrame)
        val inputBuffer = ByteBuffer.allocateDirect(inputBytes.size).order(ByteOrder.nativeOrder())
        var consumedFrames = 0L
        var outputByteCount = 0L

        try {
            FileInputStream(input).use { source ->
                FileOutputStream(output).use { destination ->
                    fun drainOutput(): Boolean {
                        var produced = false
                        while (true) {
                            val buffer = processor.output
                            if (!buffer.hasRemaining()) break
                            val bytes = ByteArray(buffer.remaining())
                            buffer.get(bytes)
                            destination.write(bytes)
                            outputByteCount += bytes.size
                            produced = true
                        }
                        return produced
                    }

                    while (consumedFrames < inputFrames) {
                        throwIfCancelled(cancelled)
                        val frames = min(
                            PROCESS_BLOCK_FRAMES.toLong(),
                            inputFrames - consumedFrames,
                        ).toInt()
                        val byteCount = frames * bytesPerFrame
                        readFully(source, inputBytes, byteCount)
                        inputBuffer.clear()
                        inputBuffer.put(inputBytes, 0, byteCount)
                        inputBuffer.flip()
                        processor.queueInput(inputBuffer)
                        check(!inputBuffer.hasRemaining()) { "Sonic did not consume its PCM input" }
                        drainOutput()
                        consumedFrames += frames
                        progress(consumedFrames.toDouble() / inputFrames)
                    }

                    processor.queueEndOfStream()
                    var idleDrains = 0
                    while (!processor.isEnded) {
                        throwIfCancelled(cancelled)
                        if (drainOutput()) {
                            idleDrains = 0
                        } else if (++idleDrains > 100) {
                            throw IllegalStateException("Sonic time-stretching stalled")
                        }
                    }
                    drainOutput()
                    destination.fd.sync()
                }
            }
        } finally {
            processor.reset()
        }
        check(outputByteCount > 0 && outputByteCount % bytesPerFrame == 0L) {
            "Sonic produced invalid PCM output"
        }
        progress(1.0)
        return outputByteCount / bytesPerFrame
    }

    private fun applyEffectsInPlace(
        file: File,
        frames: Long,
        channels: Int,
        sampleRate: Int,
        gainDb: Double,
        normalizeTargetDb: Double?,
        fadeInMs: Long,
        fadeOutMs: Long,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ) {
        val normalizationGain = if (normalizeTargetDb == null) {
            1.0
        } else {
            var peak = 0
            val bytesPerFrame = channels * 2L
            RandomAccessFile(file, "r").use { pcm ->
                var frame = 0L
                while (frame < frames) {
                    throwIfCancelled(cancelled)
                    val count = min(PROCESS_BLOCK_FRAMES.toLong(), frames - frame).toInt()
                    val samples = readShortsAt(pcm, frame * bytesPerFrame, count * channels)
                    samples.forEach { peak = max(peak, kotlin.math.abs(it.toInt())) }
                    frame += count
                    progress(frame.toDouble() / frames * 0.35)
                }
            }
            if (peak == 0) {
                1.0
            } else {
                Short.MAX_VALUE * 10.0.pow(normalizeTargetDb / 20.0) / peak
            }
        }
        val gain = normalizationGain * 10.0.pow(gainDb / 20.0)
        val fadeInFrames = fadeInMs * sampleRate / 1000
        val fadeOutFrames = fadeOutMs * sampleRate / 1000
        val bytesPerFrame = channels * 2L
        RandomAccessFile(file, "rw").use { pcm ->
            var frame = 0L
            while (frame < frames) {
                throwIfCancelled(cancelled)
                val count = min(PROCESS_BLOCK_FRAMES.toLong(), frames - frame).toInt()
                val samples = readShortsAt(pcm, frame * bytesPerFrame, count * channels)
                repeat(count) { localFrame ->
                    val absoluteFrame = frame + localFrame
                    val fadeIn = if (fadeInFrames > 0) {
                        (absoluteFrame.toDouble() / fadeInFrames).coerceIn(0.0, 1.0)
                    } else {
                        1.0
                    }
                    val fadeOut = if (fadeOutFrames > 0) {
                        ((frames - 1 - absoluteFrame).toDouble() / fadeOutFrames)
                            .coerceIn(0.0, 1.0)
                    } else {
                        1.0
                    }
                    val multiplier = gain * fadeIn * fadeOut
                    for (channel in 0 until channels) {
                        val index = localFrame * channels + channel
                        samples[index] = clipToShort(samples[index] * multiplier)
                    }
                }
                writeShortsAt(pcm, frame * bytesPerFrame, samples)
                frame += count
                val fraction = frame.toDouble() / frames
                progress(
                    if (normalizeTargetDb == null) fraction else 0.35 + fraction * 0.65,
                )
            }
            pcm.fd.sync()
        }
        progress(1.0)
    }

    private fun createSilence(
        clip: RenderClip,
        sampleRate: Int,
        channels: Int,
        output: File,
    ): ProcessedPcm {
        val frames = max(1L, clip.silenceMs * sampleRate / 1000)
        RandomAccessFile(output, "rw").use { file ->
            file.setLength(Math.multiplyExact(Math.multiplyExact(frames, channels.toLong()), 2L))
            file.fd.sync()
        }
        return ProcessedPcm(output, frames, clip.crossfadeMs)
    }

    private fun mapChannels(
        resampler: WindowedSincResampler,
        sourcePosition: Double,
        sourceChannels: Int,
        targetChannels: Int,
        mode: ChannelMode,
        output: DoubleArray,
    ) {
        check(output.size == targetChannels)
        if (targetChannels == 1) {
            output[0] = when (mode) {
                ChannelMode.LEFT -> resampler.sample(sourcePosition, 0)
                ChannelMode.RIGHT -> resampler.sample(
                    sourcePosition,
                    min(1, sourceChannels - 1),
                )
                else -> mixToMono(resampler, sourcePosition, sourceChannels)
            }
        } else {
            when (mode) {
                ChannelMode.LEFT -> {
                    val value = resampler.sample(sourcePosition, 0)
                    output[0] = value
                    output[1] = value
                }
                ChannelMode.RIGHT -> {
                    val value = resampler.sample(sourcePosition, min(1, sourceChannels - 1))
                    output[0] = value
                    output[1] = value
                }
                ChannelMode.MONO -> {
                    val value = mixToMono(resampler, sourcePosition, sourceChannels)
                    output[0] = value
                    output[1] = value
                }
                ChannelMode.SOURCE,
                ChannelMode.STEREO,
                -> {
                    val left = resampler.sample(sourcePosition, 0)
                    val right = if (sourceChannels == 1) {
                        left
                    } else {
                        resampler.sample(sourcePosition, 1)
                    }
                    output[0] = left
                    output[1] = right
                }
            }
        }
    }

    private fun mixToMono(
        resampler: WindowedSincResampler,
        sourcePosition: Double,
        sourceChannels: Int,
    ): Double {
        if (sourceChannels == 1) return resampler.sample(sourcePosition, 0)
        var sum = 0.0
        for (channel in 0 until sourceChannels) {
            sum += resampler.sample(sourcePosition, channel)
        }
        return sum / sourceChannels
    }

    private fun appendToComposition(
        composition: RandomAccessFile,
        compositionFrames: Long,
        clip: ProcessedPcm,
        sampleRate: Int,
        channels: Int,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ): Long {
        val requestedCrossfadeFrames = clip.crossfadeMs * sampleRate / 1000
        val crossfadeFrames = min(requestedCrossfadeFrames, min(compositionFrames, clip.frames))
        val bytesPerFrame = channels * 2L
        RandomAccessFile(clip.file, "r").use { current ->
            var mixedFrames = 0L
            while (mixedFrames < crossfadeFrames) {
                throwIfCancelled(cancelled)
                val count = min(
                    COMPOSE_BLOCK_FRAMES.toLong(),
                    crossfadeFrames - mixedFrames,
                ).toInt()
                val previous = readShortsAt(
                    composition,
                    (compositionFrames - crossfadeFrames + mixedFrames) * bytesPerFrame,
                    count * channels,
                )
                val incoming = readShortsAt(
                    current,
                    mixedFrames * bytesPerFrame,
                    count * channels,
                )
                for (frameOffset in 0 until count) {
                    val crossfadeFrame = mixedFrames + frameOffset
                    val phase = if (crossfadeFrames <= 1) {
                        1.0
                    } else {
                        crossfadeFrame.toDouble() / (crossfadeFrames - 1)
                    }
                    val previousGain = cos(phase * PI / 2)
                    val incomingGain = sin(phase * PI / 2)
                    for (channel in 0 until channels) {
                        val index = frameOffset * channels + channel
                        previous[index] = clipToShort(
                            previous[index] * previousGain + incoming[index] * incomingGain,
                        )
                    }
                }
                writeShortsAt(
                    composition,
                    (compositionFrames - crossfadeFrames + mixedFrames) * bytesPerFrame,
                    previous,
                )
                mixedFrames += count
                progress(
                    if (clip.frames == 0L) 1.0 else mixedFrames.toDouble() / clip.frames,
                )
            }

            val remainingFrames = clip.frames - crossfadeFrames
            current.seek(crossfadeFrames * bytesPerFrame)
            composition.seek(composition.length())
            val copyBuffer = ByteArray(FILE_COPY_BUFFER_BYTES)
            var copiedFrames = 0L
            while (copiedFrames < remainingFrames) {
                throwIfCancelled(cancelled)
                val maximumBytes = min(
                    copyBuffer.size.toLong(),
                    (remainingFrames - copiedFrames) * bytesPerFrame,
                ).toInt()
                current.readFully(copyBuffer, 0, maximumBytes)
                composition.write(copyBuffer, 0, maximumBytes)
                copiedFrames += maximumBytes / bytesPerFrame
                progress(
                    if (clip.frames == 0L) 1.0 else {
                        (crossfadeFrames + copiedFrames).toDouble() / clip.frames
                    },
                )
            }
            composition.fd.sync()
        }
        progress(1.0)
        return compositionFrames + clip.frames - crossfadeFrames
    }

    private fun encodeComposition(
        input: File,
        output: File,
        sampleRate: Int,
        channels: Int,
        frames: Long,
        bitrateKbps: Int,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ) {
        val pcmBytes = ByteArray(ENCODE_BLOCK_FRAMES * channels * 2)
        val pcm = ShortArray(ENCODE_BLOCK_FRAMES * channels)
        val mp3 = ByteArray(LameBridge.minimumOutputBufferSize(ENCODE_BLOCK_FRAMES))
        var encodedFrames = 0L
        LameBridge(sampleRate, channels, bitrateKbps).use { encoder ->
            FileInputStream(input).use { source ->
                FileOutputStream(output).use { destination ->
                    while (encodedFrames < frames) {
                        throwIfCancelled(cancelled)
                        val wantedFrames = min(
                            ENCODE_BLOCK_FRAMES.toLong(),
                            frames - encodedFrames,
                        ).toInt()
                        val wantedBytes = wantedFrames * channels * 2
                        readFully(source, pcmBytes, wantedBytes)
                        ByteBuffer.wrap(pcmBytes, 0, wantedBytes)
                            .order(ByteOrder.LITTLE_ENDIAN)
                            .asShortBuffer()
                            .get(pcm, 0, wantedFrames * channels)
                        val written = encoder.encodeInterleaved(
                            pcm,
                            offsetFrames = 0,
                            frames = wantedFrames,
                            output = mp3,
                        )
                        if (written > 0) destination.write(mp3, 0, written)
                        encodedFrames += wantedFrames
                        progress(encodedFrames.toDouble() / frames)
                    }
                    throwIfCancelled(cancelled)
                    val flushed = encoder.flush(mp3)
                    if (flushed > 0) destination.write(mp3, 0, flushed)
                    destination.fd.sync()
                }
            }
            throwIfCancelled(cancelled)
            encoder.finalizeVbrTag(output)
        }
        progress(1.0)
    }

    private fun writeWaveComposition(
        input: File,
        output: File,
        sampleRate: Int,
        channels: Int,
        frames: Long,
        cancelled: AtomicBoolean,
        progress: (Double) -> Unit,
    ) {
        val bytesPerFrame = channels * 2L
        val dataBytes = Math.multiplyExact(frames, bytesPerFrame)
        require(dataBytes <= MAX_WAVE_DATA_BYTES) {
            "The project is too large for a standard RIFF/WAV file"
        }
        val header = ByteBuffer.allocate(WAVE_HEADER_BYTES)
            .order(ByteOrder.LITTLE_ENDIAN)
            .apply {
                put("RIFF".toByteArray(Charsets.US_ASCII))
                putInt((dataBytes + 36).toInt())
                put("WAVE".toByteArray(Charsets.US_ASCII))
                put("fmt ".toByteArray(Charsets.US_ASCII))
                putInt(16)
                putShort(1.toShort()) // PCM
                putShort(channels.toShort())
                putInt(sampleRate)
                putInt(Math.multiplyExact(sampleRate, bytesPerFrame.toInt()))
                putShort(bytesPerFrame.toShort())
                putShort(16)
                put("data".toByteArray(Charsets.US_ASCII))
                putInt(dataBytes.toInt())
            }
            .array()

        FileInputStream(input).use { source ->
            FileOutputStream(output).use { destination ->
                destination.write(header)
                val buffer = ByteArray(FILE_COPY_BUFFER_BYTES)
                var copied = 0L
                while (copied < dataBytes) {
                    throwIfCancelled(cancelled)
                    val count = min(buffer.size.toLong(), dataBytes - copied).toInt()
                    readFully(source, buffer, count)
                    destination.write(buffer, 0, count)
                    copied += count
                    progress(copied.toDouble() / dataBytes)
                }
                destination.fd.sync()
            }
        }
        check(output.length() == dataBytes + WAVE_HEADER_BYTES) {
            "The WAV writer produced an incomplete file"
        }
        progress(1.0)
    }

    private fun replaceDestination(partial: File, destination: File) {
        try {
            Files.move(
                partial.toPath(),
                destination.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } catch (_: AtomicMoveNotSupportedException) {
            partial.copyTo(destination, overwrite = true)
            partial.delete()
        }
    }

    /**
     * Fixed-memory polyphase low-pass resampler. The cutoff follows the output
     * Nyquist limit while downsampling (including linked speed changes), so
     * frequencies that cannot be represented in the output are rejected rather
     * than folded back as aliases. Upsampling and 1:1 rendering retain the full
     * source bandwidth.
     */
    private class WindowedSincResampler(
        private val reader: PcmFrameReader,
        sourceFramesPerOutput: Double,
    ) {
        private val directOneToOne = sourceFramesPerOutput == 1.0
        private val coefficients: Array<DoubleArray>?

        init {
            require(sourceFramesPerOutput > 0.0 && sourceFramesPerOutput.isFinite()) {
                "The resampling ratio must be positive and finite"
            }
            coefficients = if (directOneToOne) {
                null
            } else {
                val cutoff = if (sourceFramesPerOutput > 1.0) {
                    RESAMPLER_ROLLOFF / sourceFramesPerOutput
                } else {
                    1.0
                }
                Array(RESAMPLER_PHASES) { phase ->
                    val fraction = phase.toDouble() / RESAMPLER_PHASES
                    DoubleArray(RESAMPLER_TAPS) { tap ->
                        val sampleOffset = tap - (RESAMPLER_HALF_TAPS - 1)
                        val distance = fraction - sampleOffset
                        cutoff * sinc(cutoff * distance) * blackman(distance)
                    }.also { phaseCoefficients ->
                        val sum = phaseCoefficients.sum()
                        check(abs(sum) > 1e-12) { "The resampling kernel is degenerate" }
                        for (index in phaseCoefficients.indices) {
                            phaseCoefficients[index] /= sum
                        }
                    }
                }
            }
        }

        fun sample(position: Double, channel: Int): Double {
            if (directOneToOne) {
                val frame = position.roundToLong()
                check(abs(position - frame) < 1e-9) {
                    "A 1:1 render produced a fractional source position"
                }
                return reader.sample(frame.coerceIn(0L, reader.frames - 1), channel).toDouble()
            }
            var centerFrame = floor(position).toLong()
            val fraction = (position - centerFrame).coerceIn(0.0, 1.0)
            var phase = (fraction * RESAMPLER_PHASES).roundToInt()
            if (phase == RESAMPLER_PHASES) {
                centerFrame += 1
                phase = 0
            }
            val firstFrame = centerFrame - (RESAMPLER_HALF_TAPS - 1)
            val phaseCoefficients = checkNotNull(coefficients)[phase]
            var result = 0.0
            for (tap in phaseCoefficients.indices) {
                val frame = (firstFrame + tap).coerceIn(0L, reader.frames - 1)
                result += reader.sample(frame, channel) * phaseCoefficients[tap]
            }
            return result
        }

        private fun sinc(value: Double): Double =
            if (abs(value) < 1e-12) 1.0 else sin(PI * value) / (PI * value)

        private fun blackman(distance: Double): Double {
            if (abs(distance) >= RESAMPLER_HALF_TAPS) return 0.0
            return 0.42 +
                0.5 * cos(PI * distance / RESAMPLER_HALF_TAPS) +
                0.08 * cos(2 * PI * distance / RESAMPLER_HALF_TAPS)
        }

        private companion object {
            const val RESAMPLER_TAPS = 32
            const val RESAMPLER_HALF_TAPS = RESAMPLER_TAPS / 2
            const val RESAMPLER_PHASES = 1_024
            const val RESAMPLER_ROLLOFF = 0.94
        }
    }

    private class PcmFrameReader(private val raw: RawPcm) : AutoCloseable {
        data class Block(
            val firstFrame: Long,
            val frameCount: Int,
            val samples: ShortArray,
        ) {
            fun contains(frame: Long): Boolean = frame in firstFrame until firstFrame + frameCount
        }

        val frames: Long get() = raw.frames
        private val file = RandomAccessFile(raw.file, "r")
        private var newest: Block? = null
        private var older: Block? = null

        fun sample(frame: Long, channel: Int): Short {
            require(frame in 0 until frames) { "PCM frame is outside the decoded clip" }
            require(channel in 0 until raw.channels) { "PCM channel is outside the decoded clip" }
            var block = newest?.takeIf { it.contains(frame) }
            if (block == null) {
                block = older?.takeIf { it.contains(frame) }
                if (block != null) {
                    val priorNewest = newest
                    newest = block
                    older = priorNewest
                } else {
                    block = loadBlock(frame)
                    older = newest
                    newest = block
                }
            }
            val localFrame = (frame - block.firstFrame).toInt()
            return block.samples[localFrame * raw.channels + channel]
        }

        private fun loadBlock(frame: Long): Block {
            val firstFrame = frame / READ_BLOCK_FRAMES * READ_BLOCK_FRAMES
            val frameCount = min(READ_BLOCK_FRAMES.toLong(), frames - firstFrame).toInt()
            val byteCount = frameCount * raw.channels * 2
            val bytes = ByteArray(byteCount)
            file.seek(firstFrame * raw.channels * 2L)
            file.readFully(bytes)
            val samples = ShortArray(frameCount * raw.channels)
            ByteBuffer.wrap(bytes)
                .order(ByteOrder.LITTLE_ENDIAN)
                .asShortBuffer()
                .get(samples)
            return Block(firstFrame, frameCount, samples)
        }

        override fun close() = file.close()
    }

    private class ProgressReporter(
        private val callback: (fraction: Double, stage: String) -> Unit,
    ) {
        private var lastFraction = -1.0
        private var lastStage: String? = null

        fun report(fraction: Double, stage: String) {
            val safe = fraction.coerceIn(0.0, 1.0)
            if (stage != lastStage || safe - lastFraction >= 0.005 || safe == 1.0) {
                lastStage = stage
                lastFraction = max(lastFraction, safe)
                callback(lastFraction, stage)
            }
        }
    }

    private companion object {
        val SUPPORTED_BITRATES = setOf(
            8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128,
            144, 160, 192, 224, 256, 320,
        )
        val SUPPORTED_SAMPLE_RATES = listOf(
            8_000,
            11_025,
            12_000,
            16_000,
            22_050,
            24_000,
            32_000,
            44_100,
            48_000,
        )
        const val READ_BLOCK_FRAMES = 8_192
        const val PROCESS_BLOCK_FRAMES = 4_096
        const val COMPOSE_BLOCK_FRAMES = 4_096
        const val ENCODE_BLOCK_FRAMES = 8_192
        const val FILE_COPY_BUFFER_BYTES = 64 * 1024
        const val WAVE_HEADER_BYTES = 44
        const val MAX_WAVE_DATA_BYTES = 0xffff_ffffL - 36L
        const val STORAGE_HEADROOM_BYTES = 128L * 1024L * 1024L
        const val MP3_CONTAINER_ALLOWANCE_BYTES = 1024L * 1024L
        const val COMPOSITION_PROGRESS = 0.75
        const val ENCODE_PROGRESS = 0.24

        fun saturatedAdd(left: Long, right: Long): Long =
            if (right > Long.MAX_VALUE - left) Long.MAX_VALUE else left + right

        fun saturatedMultiply(left: Long, right: Long): Long = when {
            left == 0L || right == 0L -> 0L
            left > Long.MAX_VALUE / right -> Long.MAX_VALUE
            else -> left * right
        }

        fun clipToShort(value: Double): Short =
            value.roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()

        fun writeShorts(output: FileOutputStream, samples: ShortArray, count: Int) {
            val bytes = ByteArray(count * 2)
            ByteBuffer.wrap(bytes)
                .order(ByteOrder.LITTLE_ENDIAN)
                .asShortBuffer()
                .put(samples, 0, count)
            output.write(bytes)
        }

        fun readShortsAt(
            file: RandomAccessFile,
            byteOffset: Long,
            count: Int,
        ): ShortArray {
            val bytes = ByteArray(count * 2)
            file.seek(byteOffset)
            file.readFully(bytes)
            val output = ShortArray(count)
            ByteBuffer.wrap(bytes)
                .order(ByteOrder.LITTLE_ENDIAN)
                .asShortBuffer()
                .get(output)
            return output
        }

        fun writeShortsAt(
            file: RandomAccessFile,
            byteOffset: Long,
            samples: ShortArray,
        ) {
            val bytes = ByteArray(samples.size * 2)
            ByteBuffer.wrap(bytes)
                .order(ByteOrder.LITTLE_ENDIAN)
                .asShortBuffer()
                .put(samples)
            file.seek(byteOffset)
            file.write(bytes)
        }

        fun readFully(input: FileInputStream, buffer: ByteArray, count: Int) {
            var offset = 0
            while (offset < count) {
                val read = input.read(buffer, offset, count - offset)
                check(read > 0) { "Temporary composition PCM ended unexpectedly" }
                offset += read
            }
        }

        fun throwIfCancelled(cancelled: AtomicBoolean) {
            if (cancelled.get()) throw InterruptedException("Cancelled")
        }
    }
}
