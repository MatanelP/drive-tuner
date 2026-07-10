# Interface Contracts: DriveTuner Core App

This document details the interface contracts between major modules, including the Downloader API, the Audio Transcoding WorkManager inputs, and the UI State representations.

## 1. Downloader API (Spotify & YouTube Wrapper Endpoint)

The app interacts with an external parser service. The request/response format for resolving streams is:

### Resolve Endpoint
* **Method**: `GET`
* **Path**: `/api/resolve`
* **Query Parameters**:
  * `url` (String): The URL to extract audio from (Spotify show/track link or YouTube link).
* **Success Response (200 OK)**:
  ```json
  {
    "status": "success",
    "provider": "youtube|spotify",
    "title": "Podcast Episode 123",
    "duration_seconds": 3600,
    "direct_audio_url": "https://stream-provider.xyz/files/track_abc123.mp3?token=xyz",
    "thumbnail_url": "https://img.provider.xyz/thumb.jpg",
    "metadata": {
      "artist": "Creator Name",
      "album": "Show Title",
      "release_date": "2026-06-09"
    }
  }
  ```
* **Error Response (400 / 500)**:
  ```json
  {
    "status": "error",
    "message": "Invalid URL format or extraction timed out."
  }
  ```

---

## 2. Background Sync Worker (WorkManager Contract)

Background copying and transcoding tasks are handled by a `SyncWorker`. The input and progress-update data maps are structured as follows:

### Worker Input Data
* `KEY_TRACK_IDS` (Array of Strings): UUIDs of tracks to be processed.
* `KEY_TARGET_DIRECTORY_URI` (String): SAF Uri representing the target directory on the physical USB drive.
* `KEY_AUTO_CONVERT_ENABLED` (Boolean): If true, transcode non-MP3 files.

### Worker Progress Output Data
* `KEY_SYNC_ID` (String): UUID of the SyncJob.
* `KEY_PROGRESS_PERCENT` (Int): Current overall job progress (0 to 100).
* `KEY_CURRENTLY_SYNCING_FILE` (String): Filename of the track currently being copied/transcoded.
* `KEY_ERROR_MESSAGE` (String, Optional): Populated if the worker fails.

---

## 3. UI State Models (Kotlin Compose Contracts)

Declarative UI screens observe state flows. The core view states are represented as follows:

### StorageDashboardState
```kotlin
data class StorageDashboardState(
    val isUsbConnected: Boolean = false,
    val volumeLabel: String = "",
    val totalSpaceBytes: Long = 0L,
    val freeSpaceBytes: Long = 0L,
    val isEjecting: Boolean = false
)
```

### ForgeWorkspaceState
```kotlin
data class ForgeWorkspaceState(
    val tracks: List<WorkspaceTrack> = emptyList(),
    val selectedTrackIds: Set<String> = emptySet(),
    val activeTrimmingTrackId: String? = null,
    val isTranscodingActive: Boolean = false
)
```
