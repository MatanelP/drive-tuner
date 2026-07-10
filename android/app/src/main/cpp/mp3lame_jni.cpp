// JNI bridge to the real LAME encoder (com.drivetuner.drive_tuner.LameBridge).
#include <jni.h>
#include <android/log.h>
#include "lame.h"

static lame_global_flags* g_lame = nullptr;

extern "C" {

JNIEXPORT jint JNICALL
Java_com_drivetuner_drive_1tuner_LameBridge_nativeInit(
    JNIEnv*, jobject, jint sampleRate, jint channels, jint bitrateKbps) {
  if (g_lame != nullptr) {
    lame_close(g_lame);
    g_lame = nullptr;
  }
  g_lame = lame_init();
  if (g_lame == nullptr) return -1;
  lame_set_in_samplerate(g_lame, sampleRate);
  lame_set_num_channels(g_lame, channels);
  lame_set_mode(g_lame, channels == 1 ? MONO : JOINT_STEREO);
  lame_set_brate(g_lame, bitrateKbps);
  lame_set_VBR(g_lame, vbr_off);
  lame_set_quality(g_lame, 5);
  return lame_init_params(g_lame);
}

JNIEXPORT jint JNICALL
Java_com_drivetuner_drive_1tuner_LameBridge_nativeEncodeInterleaved(
    JNIEnv* env, jobject, jshortArray pcm, jint frames, jbyteArray out) {
  if (g_lame == nullptr) return -1;
  jshort* pcmBuf = env->GetShortArrayElements(pcm, nullptr);
  jbyte* outBuf = env->GetByteArrayElements(out, nullptr);
  const jsize outLen = env->GetArrayLength(out);
  int written;
  if (lame_get_num_channels(g_lame) == 1) {
    written = lame_encode_buffer(g_lame, pcmBuf, pcmBuf, frames,
                                 reinterpret_cast<unsigned char*>(outBuf), outLen);
  } else {
    written = lame_encode_buffer_interleaved(
        g_lame, pcmBuf, frames, reinterpret_cast<unsigned char*>(outBuf), outLen);
  }
  env->ReleaseShortArrayElements(pcm, pcmBuf, JNI_ABORT);
  env->ReleaseByteArrayElements(out, outBuf, 0);
  return written;
}

JNIEXPORT jint JNICALL
Java_com_drivetuner_drive_1tuner_LameBridge_nativeFlush(
    JNIEnv* env, jobject, jbyteArray out) {
  if (g_lame == nullptr) return -1;
  jbyte* outBuf = env->GetByteArrayElements(out, nullptr);
  const jsize outLen = env->GetArrayLength(out);
  int written = lame_encode_flush(
      g_lame, reinterpret_cast<unsigned char*>(outBuf), outLen);
  env->ReleaseByteArrayElements(out, outBuf, 0);
  return written;
}

JNIEXPORT void JNICALL
Java_com_drivetuner_drive_1tuner_LameBridge_nativeClose(JNIEnv*, jobject) {
  if (g_lame != nullptr) {
    lame_close(g_lame);
    g_lame = nullptr;
  }
}

}  // extern "C"
