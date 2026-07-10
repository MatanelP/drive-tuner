# Data Model: DriveTuner Core App

This document defines the key entities, fields, relationships, and state transitions used within DriveTuner.

## Entities

```mermaid
classDiagram
    class AudioSource {
        +String id
        +String originUrl
        +String localPath
        +SourceType type
        +Long durationMs
        +Long sizeBytes
    }

    class WorkspaceTrack {
        +String id
        +String sourceId
        +String filePath
        +String title
        +String artist
        +String album
        +Int trackNumber
        +Long startTrimMs
        +Long endTrimMs
        +TrackState state
    }

    class UsbDrive {
        +String rootUri
        +String volumeName
        +Long totalSpace
        +Long freeSpace
        +Boolean isMounted
    }

    class SyncJob {
        +String id
        +List~String~ trackIds
        +String targetUri
        +Float progress
        +JobState state
        +String errorMessage
    }

    AudioSource "1" -- "*" WorkspaceTrack : generates
    WorkspaceTrack "*" -- "1" SyncJob : transferred_by
    UsbDrive "1" -- "*" SyncJob : destination
```

### 1. AudioSource
Represents raw input audio files fetched from the web or imported locally.
- `id` (UUID String): Unique identifier.
- `originUrl` (String, Optional): The URL the file was downloaded from.
- `localPath` (String): Absolute file path to the cached original file in the app's internal cache.
- `type` (Enum): `WEB_DOWNLOAD` | `LOCAL_IMPORT`
- `durationMs` (Long): Total duration of the audio in milliseconds.
- `sizeBytes` (Long): File size in bytes.

### 2. WorkspaceTrack
Represents files in the "Forge" workspace. These tracks can be trimmed, split, and tagged.
- `id` (UUID String): Unique identifier.
- `sourceId` (UUID String): Reference to the parent `AudioSource`.
- `filePath` (String): Path to the temporary edited audio file.
- `title` (String): ID3 Title tag.
- `artist` (String): ID3 Artist tag.
- `album` (String): ID3 Album tag.
- `trackNumber` (Int): ID3 Track Number tag.
- `startTrimMs` (Long): Cut point offset from start (default: 0).
- `endTrimMs` (Long): Cut point offset from end (default: duration).
- `state` (Enum): `NEW` | `EDITED` | `TRANSCODING` | `READY` | `SYNCED`

### 3. UsbDrive
Represents physical USB drives accessed via Storage Access Framework.
- `rootUri` (String): SAF Document Tree URI representing the root folder of the drive.
- `volumeName` (String): Label of the USB drive (e.g. "SANDISK32").
- `totalSpace` (Long): Total storage space in bytes.
- `freeSpace` (Long): Remaining free storage space in bytes.
- `isMounted` (Boolean): Current attachment state.

### 4. SyncJob
Represents active background file transfer tasks.
- `id` (UUID String): Unique identifier.
- `trackIds` (List of UUID Strings): Tracks queued for this sync operation.
- `targetUri` (String): Destination folder URI on the USB drive.
- `progress` (Float): Current progress fraction (0.0 to 1.0).
- `state` (Enum): `PENDING` | `RUNNING` | `COMPLETED` | `FAILED`
- `errorMessage` (String, Optional): Populated if `state` is `FAILED`.

## State Transitions

### WorkspaceTrack Lifecycle
```mermaid
stateDiagram-v2
    [*] --> NEW : Import / Download complete
    NEW --> EDITED : Trim / Split / Edit Metadata
    EDITED --> TRANSCODING : Sync initiated
    TRANSCODING --> READY : Transcode successful
    READY --> SYNCED : Copied to USB
    TRANSCODING --> [*] : Error / Cancelled
```

### SyncJob Lifecycle
```mermaid
stateDiagram-v2
    [*] --> PENDING : User initiates sync
    PENDING --> RUNNING : WorkManager picks up job
    RUNNING --> COMPLETED : All files copied & SAF flushed
    RUNNING --> FAILED : Disk full / USB disconnected
    FAILED --> [*]
    COMPLETED --> [*]
```
