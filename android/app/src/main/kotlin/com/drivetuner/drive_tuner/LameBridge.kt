package com.drivetuner.drive_tuner

/** Kotlin face of the vendored LAME 3.100 encoder (see src/main/cpp). */
object LameBridge {
    init {
        System.loadLibrary("mp3lame-jni")
    }

    external fun nativeInit(sampleRate: Int, channels: Int, bitrateKbps: Int): Int
    external fun nativeEncodeInterleaved(pcm: ShortArray, frames: Int, out: ByteArray): Int
    external fun nativeFlush(out: ByteArray): Int
    external fun nativeClose()
}
