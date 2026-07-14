package com.drivetuner.drive_tuner

import androidx.media3.common.util.UnstableApi
import de.sciss.jump3r.mp3.VBRTag
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

@UnstableApi
class AudioProjectRendererTest {
    @Test
    fun rendersBoundedSilenceToPcmWave() = withWorkspace("drivetuner-wave-test") { workspace ->
        val output = File(workspace, "silence.wav")
        val progress = mutableListOf<Pair<Double, String>>()
        silenceRenderer(workspace).render(
            clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
            destPath = output.absolutePath,
            bitrateKbps = 320,
            outputFormat = "wav",
            requestedSampleRate = 44_100,
            requestedChannels = 2,
            cancelled = AtomicBoolean(false),
        ) { fraction, stage -> progress += fraction to stage }

        val wave = readWave(output)
        assertEquals(44_100, wave.frames)
        assertEquals(44_100, wave.sampleRate)
        assertEquals(2, wave.channels)
        assertTrue(wave.samples.all { it == 0.toShort() })
        assertEquals(1.0, progress.last().first, 0.0)
        assertEquals("done", progress.last().second)
        assertNoRenderWorkspace(workspace)
    }

    @Test
    fun trimsTheExactHalfOpenSourceRange() = withWorkspace("drivetuner-trim-test") { workspace ->
        val harness = SyntheticHarness(workspace)
        val source = SyntheticSource.mono(sampleRate = 8_000, frames = 800) { frame ->
            (frame - 400).toShort()
        }
        val path = harness.add("ramp", source)

        val wave = renderWave(
            harness = harness,
            name = "trimmed",
            clips = listOf(
                clip(
                    path,
                    "sourceStartMs" to 10L,
                    "sourceEndMs" to 20L,
                ),
            ),
            sampleRate = 8_000,
            channels = 1,
        )

        assertEquals(80, wave.frames)
        assertArrayEquals(source.samples.copyOfRange(80, 160), wave.samples)
        assertEquals(listOf(DecodeRequest(path, 10L, 20L)), harness.decodeRequests)
    }

    @Test
    fun evaluatesFadesOverTheFullEffectDomainBeforeCroppingFragments() =
        withWorkspace("drivetuner-effect-domain-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val path = harness.add(
                "constant",
                SyntheticSource.mono(sampleRate = 8_000, frames = 800) { 10_000 },
            )
            val common = mapOf<String, Any?>(
                "effectSourceStartMs" to 0L,
                "effectSourceEndMs" to 100L,
                "fadeOutMs" to 20L,
            )

            val wave = renderWave(
                harness = harness,
                name = "fragments",
                clips = listOf(
                    clip(
                        path,
                        common + mapOf("sourceStartMs" to 0L, "sourceEndMs" to 50L),
                    ),
                    clip(
                        path,
                        common + mapOf("sourceStartMs" to 50L, "sourceEndMs" to 100L),
                    ),
                ),
                sampleRate = 8_000,
                channels = 1,
            )

            assertEquals(800, wave.frames)
            assertSample(10_000, wave.samples[399])
            assertSample(10_000, wave.samples[400])
            assertSample(10_000, wave.samples[639])
            assertSample(0, wave.samples.last())
            assertEquals(
                listOf(
                    DecodeRequest(path, 0L, 100L),
                    DecodeRequest(path, 0L, 100L),
                ),
                harness.decodeRequests,
            )
        }

    @Test
    fun appliesGainAndLinearFades() = withWorkspace("drivetuner-effects-test") { workspace ->
        val harness = SyntheticHarness(workspace)
        val path = harness.add(
            "constant",
            SyntheticSource.mono(sampleRate = 8_000, frames = 800) { 10_000 },
        )

        val wave = renderWave(
            harness = harness,
            name = "gain-fades",
            clips = listOf(
                clip(
                    path,
                    "gainDb" to -6.020599913279624,
                    "fadeInMs" to 20L,
                    "fadeOutMs" to 20L,
                ),
            ),
            sampleRate = 8_000,
            channels = 1,
        )

        assertSample(0, wave.samples[0])
        assertSample(2_500, wave.samples[80], tolerance = 1)
        assertSample(5_000, wave.samples[160], tolerance = 1)
        assertSample(5_000, wave.samples[400], tolerance = 1)
        assertSample(0, wave.samples.last())
    }

    @Test
    fun peakNormalizationReachesTheRequestedDbfsTarget() =
        withWorkspace("drivetuner-normalize-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val path = harness.add(
                "peaks",
                SyntheticSource.mono(sampleRate = 8_000, frames = 800) { frame ->
                    if (frame % 2 == 0) 10_000 else -7_000
                },
            )

            val wave = renderWave(
                harness = harness,
                name = "normalized",
                clips = listOf(clip(path, "normalizeTargetDb" to -6.0)),
                sampleRate = 8_000,
                channels = 1,
            )

            val expectedPeak = (Short.MAX_VALUE * 10.0.pow(-6.0 / 20.0)).roundToInt()
            val actualPeak = wave.samples.maxOf { abs(it.toInt()) }
            assertEquals(expectedPeak.toDouble(), actualPeak.toDouble(), 1.0)
        }

    @Test
    fun reversesThenCropsUsingReverseAwareEffectDomainCoordinates() =
        withWorkspace("drivetuner-reverse-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val path = harness.add(
                "ramp",
                SyntheticSource.mono(sampleRate = 8_000, frames = 800) { it.toShort() },
            )

            val wave = renderWave(
                harness = harness,
                name = "reverse",
                clips = listOf(
                    clip(
                        path,
                        "sourceStartMs" to 25L,
                        "sourceEndMs" to 75L,
                        "effectSourceStartMs" to 0L,
                        "effectSourceEndMs" to 100L,
                        "reverse" to true,
                    ),
                ),
                sampleRate = 8_000,
                channels = 1,
            )

            assertEquals(400, wave.frames)
            assertSample(599, wave.samples.first())
            assertSample(200, wave.samples.last())
            assertEquals(listOf(DecodeRequest(path, 0L, 100L)), harness.decodeRequests)
        }

    @Test
    fun mapsSourceMonoLeftAndRightChannelsDeterministically() =
        withWorkspace("drivetuner-channel-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val stereo = harness.add(
                "stereo",
                SyntheticSource.stereo(sampleRate = 8_000, frames = 80) { _, channel ->
                    if (channel == 0) 1_000 else 3_000
                },
            )
            val mono = harness.add(
                "mono",
                SyntheticSource.mono(sampleRate = 8_000, frames = 80) { 2_500 },
            )

            fun mapped(name: String, path: String, mode: String, channels: Int): Wave =
                renderWave(
                    harness = harness,
                    name = name,
                    clips = listOf(clip(path, "channelMode" to mode)),
                    sampleRate = 8_000,
                    channels = channels,
                )

            assertArrayEquals(
                shortArrayOf(1_000, 3_000),
                mapped("source", stereo, "source", 2).samples.copyOfRange(0, 2),
            )
            assertSample(2_000, mapped("downmix", stereo, "source", 1).samples.first())
            assertArrayEquals(
                shortArrayOf(1_000, 1_000),
                mapped("left", stereo, "left", 2).samples.copyOfRange(0, 2),
            )
            assertArrayEquals(
                shortArrayOf(3_000, 3_000),
                mapped("right", stereo, "right", 2).samples.copyOfRange(0, 2),
            )
            assertArrayEquals(
                shortArrayOf(2_000, 2_000),
                mapped("mono-mode", stereo, "mono", 2).samples.copyOfRange(0, 2),
            )
            assertArrayEquals(
                shortArrayOf(2_500, 2_500),
                mapped("upmix", mono, "source", 2).samples.copyOfRange(0, 2),
            )
        }

    @Test
    fun windowedSincSampleRateConversionRetainsPassbandAndRejectsAliases() =
        withWorkspace("drivetuner-src-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val passbandPath = harness.add(
                "two-khz",
                SyntheticSource.sine(
                    sampleRate = 48_000,
                    durationMs = 500,
                    frequencyHz = 2_000.0,
                ),
            )
            val stopbandPath = harness.add(
                "twelve-khz",
                SyntheticSource.sine(
                    sampleRate = 48_000,
                    durationMs = 500,
                    frequencyHz = 12_000.0,
                ),
            )

            val passband = renderWave(
                harness,
                "passband",
                listOf(clip(passbandPath, "preservePitch" to false)),
                sampleRate = 16_000,
                channels = 1,
            )
            val stopband = renderWave(
                harness,
                "stopband",
                listOf(clip(stopbandPath, "preservePitch" to false)),
                sampleRate = 16_000,
                channels = 1,
            )

            assertEquals(8_000, passband.frames)
            assertEquals(8_000, stopband.frames)
            val passbandRms = rms(passband.samples, 500, passband.samples.size - 500)
            val stopbandRms = rms(stopband.samples, 500, stopband.samples.size - 500)
            assertTrue("passband RMS was $passbandRms", passbandRms in 7_500.0..9_200.0)
            assertEquals(2_000.0, estimateFrequency(passband, trimFrames = 500), 5.0)
            assertTrue(
                "stopband RMS $stopbandRms was not rejected relative to $passbandRms",
                stopbandRms < passbandRms * 0.03,
            )
        }

    @Test
    fun linkedSpeedChangeHalvesDurationAndRaisesPitch() =
        withWorkspace("drivetuner-linked-speed-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val path = harness.add(
                "tone",
                SyntheticSource.sine(
                    sampleRate = 48_000,
                    durationMs = 500,
                    frequencyHz = 1_000.0,
                ),
            )

            val wave = renderWave(
                harness,
                "linked-speed",
                listOf(
                    clip(
                        path,
                        "speed" to 2.0,
                        "preservePitch" to false,
                    ),
                ),
                sampleRate = 48_000,
                channels = 1,
            )

            assertEquals(12_000, wave.frames)
            assertEquals(2_000.0, estimateFrequency(wave, trimFrames = 1_000), 8.0)
        }

    @Test
    fun pitchPreservingSpeedChangeHalvesDurationWithoutRaisingPitch() =
        withWorkspace("drivetuner-preserve-pitch-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val path = harness.add(
                "tone",
                SyntheticSource.sine(
                    sampleRate = 48_000,
                    durationMs = 1_000,
                    frequencyHz = 1_000.0,
                ),
            )

            val wave = renderWave(
                harness,
                "preserve-pitch",
                listOf(
                    clip(
                        path,
                        "speed" to 2.0,
                        "preservePitch" to true,
                    ),
                ),
                sampleRate = 48_000,
                channels = 1,
            )

            assertTrue("unexpected stretched frame count ${wave.frames}", wave.frames in 22_000..26_000)
            assertEquals(1_000.0, estimateFrequency(wave, trimFrames = 3_000), 35.0)
        }

    @Test
    fun composesAnEqualPowerCrossfade() = withWorkspace("drivetuner-crossfade-test") { workspace ->
        val harness = SyntheticHarness(workspace)
        val first = harness.add(
            "first",
            SyntheticSource.mono(sampleRate = 8_000, frames = 800) { 1_000 },
        )
        val second = harness.add(
            "second",
            SyntheticSource.mono(sampleRate = 8_000, frames = 800) { 1_000 },
        )

        val wave = renderWave(
            harness,
            "crossfade",
            listOf(
                clip(first),
                clip(second, "crossfadeMs" to 50L),
            ),
            sampleRate = 8_000,
            channels = 1,
        )

        assertEquals(1_200, wave.frames)
        assertSample(1_000, wave.samples[400])
        assertSample(1_414, wave.samples[600], tolerance = 2)
        assertSample(1_000, wave.samples[799], tolerance = 1)
        assertSample(1_000, wave.samples.last())
    }

    @Test
    fun cancellationAfterDecodedPcmWorkRemovesPartialAndWorkspace() =
        withWorkspace("drivetuner-active-cancel-test") { workspace ->
            val harness = SyntheticHarness(workspace)
            val path = harness.add(
                "long-source",
                SyntheticSource.sine(
                    sampleRate = 8_000,
                    durationMs = 1_000,
                    frequencyHz = 440.0,
                ),
            )
            val cancelled = AtomicBoolean(false)
            harness.afterAcceptedChunk = { acceptedChunks, signal ->
                if (acceptedChunks == 1) signal.set(true)
            }
            val output = File(workspace, "cancelled.wav")

            assertThrows(InterruptedException::class.java) {
                harness.renderer().render(
                    clipMaps = listOf(clip(path)),
                    destPath = output.absolutePath,
                    bitrateKbps = 192,
                    outputFormat = "wav",
                    requestedSampleRate = 8_000,
                    requestedChannels = 1,
                    cancelled = cancelled,
                ) { _, _ -> }
            }

            assertEquals(1, harness.acceptedChunks)
            assertTrue(harness.acceptedSamples > 0)
            assertFalse(output.exists())
            assertTrue(workspace.listFiles()?.none { it.name.endsWith(".partial") } == true)
            assertNoRenderWorkspace(workspace)
        }

    @Test
    fun oversizedRiffWaveIsRejectedBeforeDecodeBegins() =
        withWorkspace("drivetuner-riff-limit-test") { workspace ->
            val source = File(workspace, "huge.audio").apply { writeBytes(byteArrayOf(1)) }
            val output = File(workspace, "huge.wav")
            var decoderInvoked = false
            val renderer = AudioProjectRenderer(
                cacheDirectory = workspace,
                decodeRange = { _, _, _, _, _ -> decoderInvoked = true },
                sourceInspector = {
                    AudioProjectRenderer.SourceFormat(
                        sampleRate = 48_000,
                        channels = 2,
                        durationMs = 25_000_000L,
                    )
                },
            )

            val error = assertThrows(IllegalArgumentException::class.java) {
                renderer.render(
                    clipMaps = listOf(clip(source.absolutePath)),
                    destPath = output.absolutePath,
                    bitrateKbps = 320,
                    outputFormat = "wav",
                    requestedSampleRate = 48_000,
                    requestedChannels = 2,
                    cancelled = AtomicBoolean(false),
                ) { _, _ -> }
            }

            assertTrue(error.message.orEmpty().contains("RIFF/WAV"))
            assertFalse(decoderInvoked)
            assertFalse(output.exists())
            assertNoRenderWorkspace(workspace)
        }

    @Test
    fun storagePreflightUsesAndroidDeviceIdentityWithoutFileStore() =
        withWorkspace("drivetuner-storage-device-test") { workspace ->
            val destinationDirectory = File(workspace, "destination").apply { mkdirs() }
            val fakeAvailableBytes = 128L * 1024L * 1024L + 250_000L

            val sameDeviceRenderer = AudioProjectRenderer(
                cacheDirectory = workspace,
                decodeRange = { _, _, _, _, _ -> error("Silence must not decode") },
                storageDeviceId = { 7L },
                usableSpaceBytes = { fakeAvailableBytes },
            )
            assertThrows(IllegalStateException::class.java) {
                sameDeviceRenderer.render(
                    clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
                    destPath = File(destinationDirectory, "same-device.wav").absolutePath,
                    bitrateKbps = 320,
                    outputFormat = "wav",
                    requestedSampleRate = 44_100,
                    requestedChannels = 2,
                    cancelled = AtomicBoolean(false),
                ) { _, _ -> }
            }

            val unavailableProbes = listOf<(File) -> Long?>(
                { null },
                { throw UnsupportedOperationException("getFileStore") },
            )
            unavailableProbes.forEachIndexed { index, probe ->
                val fallbackRenderer = AudioProjectRenderer(
                    cacheDirectory = workspace,
                    decodeRange = { _, _, _, _, _ -> error("Silence must not decode") },
                    storageDeviceId = probe,
                    usableSpaceBytes = { fakeAvailableBytes },
                )
                val error = assertThrows(IllegalStateException::class.java) {
                    fallbackRenderer.render(
                        clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
                        destPath = File(
                            destinationDirectory,
                            "unavailable-probe-$index.wav",
                        ).absolutePath,
                        bitrateKbps = 320,
                        outputFormat = "wav",
                        requestedSampleRate = 44_100,
                        requestedChannels = 2,
                        cancelled = AtomicBoolean(false),
                    ) { _, _ -> }
                }
                assertTrue(error.message.orEmpty().contains("Not enough local storage"))
                assertFalse(error.message.orEmpty().contains("getFileStore"))
            }

            val separateDeviceRenderer = AudioProjectRenderer(
                cacheDirectory = workspace,
                decodeRange = { _, _, _, _, _ -> error("Silence must not decode") },
                storageDeviceId = { directory ->
                    if (directory.canonicalFile == workspace.canonicalFile) 7L else 8L
                },
                usableSpaceBytes = { fakeAvailableBytes },
            )
            val output = File(destinationDirectory, "separate-device.wav")
            separateDeviceRenderer.render(
                clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
                destPath = output.absolutePath,
                bitrateKbps = 320,
                outputFormat = "wav",
                requestedSampleRate = 44_100,
                requestedChannels = 2,
                cancelled = AtomicBoolean(false),
            ) { _, _ -> }

            assertTrue(output.isFile && output.length() == 44L + 44_100L * 2L * 2L)
            assertNoRenderWorkspace(workspace)
        }

    @Test
    fun unavailableStorageDeviceProbeFallsBackAndCompletesRender() =
        withWorkspace("drivetuner-storage-fallback-test") { workspace ->
            val destinationDirectory = File(workspace, "destination").apply { mkdirs() }
            val unavailableProbes = listOf<(File) -> Long?>(
                { null },
                { throw UnsupportedOperationException("getFileStore") },
            )

            unavailableProbes.forEachIndexed { index, probe ->
                val output = File(destinationDirectory, "fallback-$index.wav")
                AudioProjectRenderer(
                    cacheDirectory = workspace,
                    decodeRange = { _, _, _, _, _ -> error("Silence must not decode") },
                    storageDeviceId = probe,
                    usableSpaceBytes = { Long.MAX_VALUE },
                ).render(
                    clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
                    destPath = output.absolutePath,
                    bitrateKbps = 320,
                    outputFormat = "wav",
                    requestedSampleRate = 44_100,
                    requestedChannels = 2,
                    cancelled = AtomicBoolean(false),
                ) { _, _ -> }

                assertTrue(output.isFile && output.length() == 44L + 44_100L * 2L * 2L)
                assertTrue(
                    workspace.walkTopDown().none { file -> file.name.endsWith(".partial") },
                )
                assertNoRenderWorkspace(workspace)
            }
        }

    @Test
    fun cancellationLeavesNoDestinationOrWorkspace() =
        withWorkspace("drivetuner-cancel-test") { workspace ->
            val output = File(workspace, "cancelled.mp3")
            assertThrows(InterruptedException::class.java) {
                silenceRenderer(workspace).render(
                    clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
                    destPath = output.absolutePath,
                    bitrateKbps = 192,
                    outputFormat = "mp3",
                    requestedSampleRate = 44_100,
                    requestedChannels = 2,
                    cancelled = AtomicBoolean(true),
                ) { _, _ -> }
            }
            assertFalse(output.exists())
            assertNoRenderWorkspace(workspace)
        }

    @Test
    fun mp3RenderFinalizesGaplessHeader() = withWorkspace("drivetuner-mp3-test") { workspace ->
        val output = File(workspace, "silence.mp3")
        silenceRenderer(workspace).render(
            clipMaps = listOf(mapOf("silenceMs" to 1_000L)),
            destPath = output.absolutePath,
            bitrateKbps = 128,
            outputFormat = "mp3",
            requestedSampleRate = null,
            requestedChannels = 1,
            cancelled = AtomicBoolean(false),
        ) { _, _ -> }

        val tag = VBRTag().getVbrTag(output.readBytes())
        assertTrue(tag != null && tag.frames > 0)
        assertTrue(tag.encDelay > 0 && tag.encPadding > 0)
    }

    private data class DecodeRequest(
        val path: String,
        val startMs: Long,
        val endMs: Long,
    )

    private data class SyntheticSource(
        val sampleRate: Int,
        val channels: Int,
        val samples: ShortArray,
    ) {
        val frames: Int = samples.size / channels
        val durationMs: Long = frames * 1_000L / sampleRate

        init {
            require(sampleRate > 0)
            require(channels > 0 && samples.isNotEmpty() && samples.size % channels == 0)
            require(frames * 1_000L % sampleRate == 0L) {
                "Synthetic tests require a whole-millisecond duration"
            }
        }

        companion object {
            fun mono(
                sampleRate: Int,
                frames: Int,
                sample: (frame: Int) -> Number,
            ): SyntheticSource = SyntheticSource(
                sampleRate = sampleRate,
                channels = 1,
                samples = ShortArray(frames) { frame -> sample(frame).toShort() },
            )

            fun stereo(
                sampleRate: Int,
                frames: Int,
                sample: (frame: Int, channel: Int) -> Number,
            ): SyntheticSource = SyntheticSource(
                sampleRate = sampleRate,
                channels = 2,
                samples = ShortArray(frames * 2) { index ->
                    sample(index / 2, index % 2).toShort()
                },
            )

            fun sine(
                sampleRate: Int,
                durationMs: Int,
                frequencyHz: Double,
                amplitude: Int = 12_000,
            ): SyntheticSource {
                val frames = durationMs * sampleRate / 1_000
                return mono(sampleRate, frames) { frame ->
                    (sin(2 * PI * frequencyHz * frame / sampleRate) * amplitude).roundToInt()
                }
            }
        }
    }

    private class SyntheticHarness(val workspace: File) {
        private val sources = mutableMapOf<String, SyntheticSource>()
        val decodeRequests = mutableListOf<DecodeRequest>()
        var acceptedChunks: Int = 0
            private set
        var acceptedSamples: Int = 0
            private set
        var afterAcceptedChunk: ((acceptedChunks: Int, cancelled: AtomicBoolean) -> Unit)? = null

        fun add(name: String, source: SyntheticSource): String {
            val file = File(workspace, "$name.audio").apply { writeBytes(byteArrayOf(1)) }
            sources[file.absolutePath] = source
            return file.absolutePath
        }

        fun renderer(): AudioProjectRenderer = AudioProjectRenderer(
            cacheDirectory = workspace,
            decodeRange = { path, startMs, endMs, cancelled, sink ->
                val source = sources.getValue(path)
                decodeRequests += DecodeRequest(path, startMs, endMs)
                val startFrame = (startMs * source.sampleRate / 1_000)
                    .coerceIn(0L, source.frames.toLong())
                val endFrame = if (endMs > 0) {
                    (endMs * source.sampleRate / 1_000)
                        .coerceIn(startFrame, source.frames.toLong())
                } else {
                    source.frames.toLong()
                }
                var frame = startFrame
                while (frame < endFrame && !cancelled.get()) {
                    val frameCount = minOf(DECODE_CHUNK_FRAMES.toLong(), endFrame - frame).toInt()
                    val sampleCount = frameCount * source.channels
                    val chunk = ShortArray(sampleCount)
                    source.samples.copyInto(
                        destination = chunk,
                        startIndex = (frame * source.channels).toInt(),
                        endIndex = (frame * source.channels).toInt() + sampleCount,
                    )
                    val accepted = sink.onPcm(
                        samples = chunk,
                        count = chunk.size,
                        sampleRate = source.sampleRate,
                        channels = source.channels,
                        positionUs = frame * 1_000_000L / source.sampleRate,
                    )
                    if (!accepted) break
                    frame += frameCount
                    acceptedChunks += 1
                    acceptedSamples += sampleCount
                    afterAcceptedChunk?.invoke(acceptedChunks, cancelled)
                }
                sink.onDone()
            },
            sourceInspector = { path ->
                val source = sources.getValue(path)
                AudioProjectRenderer.SourceFormat(
                    sampleRate = source.sampleRate,
                    channels = source.channels,
                    durationMs = source.durationMs,
                )
            },
        )

        private companion object {
            const val DECODE_CHUNK_FRAMES = 257
        }
    }

    private data class Wave(
        val sampleRate: Int,
        val channels: Int,
        val samples: ShortArray,
    ) {
        val frames: Int get() = samples.size / channels
    }

    private fun renderWave(
        harness: SyntheticHarness,
        name: String,
        clips: List<Map<String, Any?>>,
        sampleRate: Int,
        channels: Int,
    ): Wave {
        val output = File(harness.workspace, "$name.wav")
        harness.renderer().render(
            clipMaps = clips,
            destPath = output.absolutePath,
            bitrateKbps = 320,
            outputFormat = "wav",
            requestedSampleRate = sampleRate,
            requestedChannels = channels,
            cancelled = AtomicBoolean(false),
        ) { _, _ -> }
        return readWave(output)
    }

    private fun clip(
        path: String,
        vararg fields: Pair<String, Any?>,
    ): Map<String, Any?> = clip(path, fields.toMap())

    private fun clip(path: String, fields: Map<String, Any?>): Map<String, Any?> =
        mutableMapOf<String, Any?>("path" to path).apply { putAll(fields) }

    private fun readWave(file: File): Wave {
        val bytes = file.readBytes()
        require(bytes.size >= 44)
        require(bytes.copyOfRange(0, 4).toString(Charsets.US_ASCII) == "RIFF")
        require(bytes.copyOfRange(8, 12).toString(Charsets.US_ASCII) == "WAVE")
        val channels = littleEndianInt16(bytes, 22)
        val sampleRate = littleEndianInt32(bytes, 24)
        val dataBytes = littleEndianInt32(bytes, 40)
        require(dataBytes == bytes.size - 44)
        val samples = ShortArray(dataBytes / 2)
        ByteBuffer.wrap(bytes, 44, dataBytes)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asShortBuffer()
            .get(samples)
        return Wave(sampleRate, channels, samples)
    }

    private fun littleEndianInt16(bytes: ByteArray, offset: Int): Int =
        ByteBuffer.wrap(bytes, offset, 2).order(ByteOrder.LITTLE_ENDIAN).short.toInt()

    private fun littleEndianInt32(bytes: ByteArray, offset: Int): Int =
        ByteBuffer.wrap(bytes, offset, 4).order(ByteOrder.LITTLE_ENDIAN).int

    private fun rms(samples: ShortArray, start: Int, end: Int): Double {
        var sumSquares = 0.0
        for (index in start until end) {
            val value = samples[index].toDouble()
            sumSquares += value * value
        }
        return sqrt(sumSquares / (end - start))
    }

    private fun estimateFrequency(wave: Wave, trimFrames: Int): Double {
        require(wave.channels == 1)
        val start = trimFrames.coerceAtLeast(1)
        val end = (wave.frames - trimFrames).coerceAtMost(wave.frames)
        val crossings = mutableListOf<Double>()
        for (frame in start + 1 until end) {
            val previous = wave.samples[frame - 1].toDouble()
            val current = wave.samples[frame].toDouble()
            if (previous <= 0.0 && current > 0.0) {
                val fraction = if (current == previous) 0.0 else -previous / (current - previous)
                crossings += frame - 1 + fraction
            }
        }
        require(crossings.size >= 2) { "Not enough positive zero crossings" }
        return (crossings.size - 1) * wave.sampleRate / (crossings.last() - crossings.first())
    }

    private fun assertSample(expected: Int, actual: Short, tolerance: Int = 0) {
        assertTrue(
            "expected $expected ±$tolerance, got ${actual.toInt()}",
            abs(actual.toInt() - expected) <= tolerance,
        )
    }

    private fun assertNoRenderWorkspace(workspace: File) {
        assertTrue(workspace.listFiles()?.none { it.name.startsWith("audio-render-") } == true)
    }

    private fun silenceRenderer(cache: File) = AudioProjectRenderer(
        cacheDirectory = cache,
        decodeRange = { _, _, _, _, _ -> error("Silence must not invoke the decoder") },
    )

    private inline fun withWorkspace(prefix: String, block: (File) -> Unit) {
        val workspace = Files.createTempDirectory(prefix).toFile()
        try {
            block(workspace)
        } finally {
            workspace.deleteRecursively()
        }
    }
}
