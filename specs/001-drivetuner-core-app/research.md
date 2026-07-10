# Research: DriveTuner Core App Technical Approach

This document outlines the technical decisions, rationales, and alternatives considered for implementing the core modules of DriveTuner on Android in Kotlin.

## 1. Spotify & YouTube Downloader Integration

### Decision
Use a lightweight HTTP client in Kotlin (e.g., Ktor or OkHttp) to communicate with an external open-source API / metadata parsing wrapper. The external API extracts the audio stream URL, which is then downloaded directly by the Android client using WorkManager.

### Rationale
- **Size Constraints**: Embedding Python or Node runtimes for `yt-dlp` on Android is extremely heavy (30MB+).
- **Fragility**: Scraping libraries break frequently when Spotify/YouTube updates their endpoints. An external API wrapper can be updated independently without requiring an app update.
- **Offline Sovereignty**: The downloading mechanism is the only feature using network calls. The actual storage, editing, and transfer remain 100% local and offline.

### Alternatives Considered
- **Local scraping (e.g. extracting via RegExp)**: Rejected due to high failure rates and maintenance overhead.
- **System audio recording**: Rejected as it provides poor user experience (requires playing the audio in real time).

---

## 2. Audio Transcoding Engine

### Decision
Utilize Android's native `MediaExtractor`, `MediaCodec`, and a lightweight native LAME MP3 encoder wrapper (via JNI) to transcode FLAC, WAV, AAC, and M4A to 320kbps MP3.

### Rationale
- **Performance**: Android's `MediaCodec` provides hardware-accelerated decoding.
- **APK Size**: Using native OS decoders instead of compiling a full FFmpeg binary keeps the APK size under 5MB.
- **Reliability**: JNI-based LAME encoder is standard, lightweight, and highly optimized for converting raw PCM buffers to MP3.

### Alternatives Considered
- **Native FFmpeg Binary (ffmpeg-android)**: Rejected because it adds 30-50MB to the APK size.
- **Pure Kotlin Encoder**: Rejected because pure Kotlin/Java is not fast enough for real-time MP3 encoding on low-end devices.

---

## 3. USB OTG Storage Access

### Decision
Access the physical USB/MP3 player using Android's **Storage Access Framework (SAF)** via `DocumentFile` and the `ACTION_OPEN_DOCUMENT_TREE` intent. The app requests persistent directory access permission for the root of the USB drive.

### Rationale
- **OS Compliance**: SAF is the mandated standard for Scoped Storage on Android 8.0 (API 26) through Android 13+.
- **Filesystem Support**: Android's OS handles formatting layers (FAT32, exFAT, NTFS) transparently, ensuring compatibility without custom filesystem drivers.
- **Safety**: Safe Eject can be initiated safely by releasing the persistent URI permissions and prompting the OS to flush caches.

### Alternatives Considered
- **Direct USB Host API**: Rejected due to high complexity. Writing custom FAT32/exFAT drivers in user-space Kotlin is highly error-prone and conflicts with OS mount controls.

---

## 4. Architecture & Async Processing

### Decision
- **Language**: Kotlin 1.9+
- **UI Framework**: Jetpack Compose (Modern, responsive declarative UI).
- **Architecture**: MVVM (Model-View-ViewModel).
- **Async Operations**: Kotlin Coroutines and Flow for UI-bound operations (trim/preview).
- **Background Tasks**: Android **WorkManager** for long-running sync and download jobs (ensures tasks complete even if the app is closed or backgrounded).
