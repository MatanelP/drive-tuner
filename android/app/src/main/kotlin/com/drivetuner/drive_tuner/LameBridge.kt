package com.drivetuner.drive_tuner

import java.io.File
import java.io.RandomAccessFile

/**
 * Kotlin lifecycle wrapper for the Android-safe pure-Java LAME adapter.
 *
 * Each export owns one bridge, so cancellation and parallel jobs cannot share
 * or corrupt global encoder state.
 */
class LameBridge(
    sampleRate: Int,
    val channels: Int,
    bitrateKbps: Int,
) : AutoCloseable {
    private val encoder = PureJavaMp3Encoder(sampleRate, channels, bitrateKbps)

    fun encodeInterleaved(
        pcm: ShortArray,
        offsetFrames: Int,
        frames: Int,
        output: ByteArray,
    ): Int = encoder.encodeInterleaved(pcm, offsetFrames, frames, output)

    fun flush(output: ByteArray): Int = encoder.flush(output)

    fun finalizeVbrTag(output: File) {
        RandomAccessFile(output, "rw").use(encoder::finalizeVbrTag)
    }

    override fun close() = encoder.close()

    companion object {
        fun minimumOutputBufferSize(frames: Int): Int =
            PureJavaMp3Encoder.minimumOutputBufferSize(frames)
    }
}
