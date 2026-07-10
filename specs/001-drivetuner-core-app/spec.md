# Feature Specification: DriveTuner Core App

**Feature Branch**: `[001-drivetuner-core-app]`

**Created**: 2026-06-09

**Status**: Draft

**Input**: User description: "DriveTuner: App Concept & Blueprint..."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Smart OTG Detection & Eject (Priority: P1)
As a user, I want the app to automatically detect my physical USB drive when connected via OTG, display its remaining storage, and allow me to safely eject it, so that I can prevent data corruption.
**Why this priority**: Absolute prerequisite for transferring files safely and managing hardware interaction.
**Independent Test**: Can be tested by plugging in an OTG drive, verifying the app launches/prompts, displays space, and safely ejects.
**Acceptance Scenarios**:
1. **Given** the phone is on the home screen, **When** a USB OTG drive is connected, **Then** DriveTuner displays a prompt/notification to launch the app.
2. **Given** the app is open with a USB drive connected, **When** the storage dashboard is viewed, **Then** it shows the free vs. used storage capacity.
3. **Given** a USB drive is mounted, **When** I tap "Safe Eject", **Then** the OS unmounts the drive and a "Safe to Remove" notification is shown.

---

### User Story 2 - Multi-Source Downloader & Local Import (Priority: P1)
As a user, I want to fetch audio files from direct URLs or import them from my local phone storage, so that I can queue them for preparation.
**Why this priority**: Allows getting media onto the phone before editing or transferring.
**Independent Test**: Fetch a file via an HTTP URL and import a local MP3 file; verify both are added to the workspace.
**Acceptance Scenarios**:
1. **Given** a valid direct MP3 URL, **When** I enter the URL and download, **Then** a progress bar shows the download status and the file appears in the workspace.
2. **Given** local storage permission is granted, **When** I select local audio files via the file picker, **Then** they are imported into the workspace.
31: 3. **Given** a Spotify or YouTube link, **When** I paste it, **Then** the app parses the link using a metadata parser / open-source backend API wrapper to download the audio stream.
32: 
33: ---
34: 
35: ### User Story 3 - Audio Workspace: Trim, Split & Tag (Priority: P2)
36: As a user, I want to trim dead air, split long audio files into smaller chunks, and edit ID3 tags, so that the audio is perfectly formatted for my MP3 player's display and navigation limits.
37: **Why this priority**: Core value proposition for optimizing long podcasts or music mixes for small MP3 players.
38: **Independent Test**: Open a 30-minute file, split it at a silence point, edit the artist tag of the parts, and verify the resulting files.
39: **Acceptance Scenarios**:
40: 1. **Given** a loaded audio track, **When** I set start and end points and hit "Trim", **Then** a new trimmed track is saved.
41: 2. **Given** a long podcast file, **When** I run the auto-splitter (using silence detection), **Then** it splits the file into multiple parts based on the target length.
42: 3. **Given** an audio part, **When** I edit the Title, Artist, Album, and Track number tags, **Then** the new ID3 metadata is written into the file.
43: 
44: ---
45: 
46: ### User Story 4 - Pre-Flight Player & Sync Engine (Priority: P2)
47: As a user, I want to preview my original and edited tracks and sync them to the USB drive with automatic format conversion, so that they are guaranteed to play on my MP3 player.
48: **Why this priority**: Ensures quality before writing, and automates transfer and compatibility conversion.
49: **Independent Test**: Preview an edited track, queue it for sync, and verify the file is written to the USB drive as 320kbps MP3.
50: **Acceptance Scenarios**:
51: 1. **Given** a split track, **When** I play it in the preview player, **Then** I can hear the audio cleanly to verify the cut.
52: 2. **Given** tracks in the workspace, **When** I check them and click "Sync to Drive", **Then** they are copied to the USB drive's filesystem.
53: 3. **Given** a FLAC, WAV, AAC, or M4A file is selected for transfer, **When** I sync it to the drive, **Then** the app automatically transcodes it to 320kbps MP3 during transfer.
54: 
55: ### Edge Cases
56: - **OTG Unplugged Mid-Transfer**: The transfer engine must fail gracefully, clean up partial files on the USB drive, and notify the user without crashing the app.
57: - **Corrupted Input Audio**: If a downloaded or local file is corrupt, the trimmer/splitter must reject the file with a clear error message instead of failing silently or crashing.
58: - **Storage Out of Space**: If the USB drive runs out of space during transfer, the sync engine must stop, notify the user, and revert partial writes.
59: - **USB permission revocation**: Handling Android Scoped Storage/USB permission revocation using the standard Android Storage Access Framework (SAF) DocumentsProvider interface.
60: 
61: ## Requirements *(mandatory)*
62: 
63: ### Functional Requirements
64: - **FR-001**: The app MUST automatically detect USB storage devices connected via OTG and prompt to launch.
65: - **FR-002**: The app MUST display USB storage space information (total, free, used).
66: - **FR-003**: The app MUST provide a "Safe Eject" action that cleanly unmounts the USB drive.
67: - **FR-004**: The app MUST support downloading audio files from direct HTTP/HTTPS URLs with a visible progress indicator.
68: - **FR-005**: The app MUST allow selecting and importing local audio files from the phone's internal storage.
69: - **FR-006**: The app MUST support audio trimming (cutting start/end) and splitting (manual or silence-based auto-split).
70: - **FR-007**: The app MUST support editing ID3 tags (Title, Artist, Album, Track Number).
71: - **FR-008**: The app MUST include a preview player supporting play, pause, seek, and volume control.
72: - **FR-009**: The app MUST support copying selected audio tracks to the USB drive's filesystem using SAF.
73: - **FR-010**: The app MUST transcode FLAC, WAV, AAC, or M4A to 320kbps MP3 on-the-fly during transfer.
74: - **FR-011**: All storage operations, downloading, and transcoding MUST run on background threads (WorkManager/Coroutines) keeping the UI responsive (60+ FPS).
75: - **FR-012**: The app MUST operate completely offline (excluding the downloader feature) and collect no telemetry or user analytics.
76: 
77: ### Key Entities *(include if feature involves data)*
78: - **AudioSource**: Represents a source file (web URL, local file path) loaded into the app.
79: - **WorkspaceTrack**: Represents an audio file currently in the forge workspace (metadata, cuts/splits, transcoded path).
80: - **UsbDrive**: Represents the connected physical USB storage device (mount path, size, free space).
81: - **SyncJob**: Represents an active or queued transfer task from the workspace to the USB drive.
82: 
83: ## Success Criteria *(mandatory)*
84: 
85: ### Measurable Outcomes
86: - **SC-001**: USB drive detection and space display must occur within 2 seconds of connection.
87: - **SC-002**: Trimming and tag editing must save changes within 3 seconds of user confirmation.
88: - **SC-003**: The preview player must initialize playback of any workspace track within 500ms.
89: - **SC-004**: During intensive operations (transcoding or USB transfers), the UI thread must maintain a frame rate of at least 60 FPS.
90: - **SC-005**: Audio splitter must successfully identify silence gaps (below -35dBFS) and split a 1-hour podcast in under 15 seconds.
91: 
92: ## Assumptions
93: - **Language**: The entire Android application MUST be built using Kotlin.
94: - **OTG Hardware**: The user's phone supports USB OTG and the user has a compatible OTG cable/adapter.
95: - **File System**: The physical USB drive is formatted with a filesystem supported by Android (FAT32, exFAT, etc.) and accessed via SAF.
96: - **Code Execution**: The user's device has ffmpeg or equivalent native libraries (e.g. MediaCodec) available for decoding/transcoding.
