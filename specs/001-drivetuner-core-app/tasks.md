# Tasks: DriveTuner Core App

**Input**: Design documents from `specs/001-drivetuner-core-app/`

**Prerequisites**: plan.md (required), spec.md (required), research.md, data-model.md, contracts/contracts.md

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Project initialization, directory structure, and Gradle configuration.

- [X] T001 Create Kotlin Android Gradle project structure under `android/`
- [X] T002 Initialize core dependencies (Compose, Coroutines, WorkManager, Room, OkHttp) in `android/app/build.gradle.kts`
- [X] T003 [P] Configure Detekt static analysis tool in `android/config/detekt/detekt.yml`
- [X] T004 [P] Configure Android Lint settings in `android/app/lint.xml`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Database setup, native C++ JNI layer for transcoding, and Storage Access Framework helpers.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T005 Setup Room database entities and DAO schema in `android/app/src/main/java/com/drivetuner/data/local/AppDatabase.kt`
- [X] T006 Implement SAF persistent URI helper utilities in `android/app/src/main/java/com/drivetuner/data/local/SafUriHelper.kt`
- [X] T007 Setup native JNI compilation scripts for LAME library in `android/app/src/main/cpp/CMakeLists.txt`
- [X] T008 Implement background notification channels for WorkManager tasks in `android/app/src/main/java/com/drivetuner/worker/NotificationHelper.kt`

**Checkpoint**: Foundation ready - user story implementation can now begin.

---

## Phase 3: User Story 1 - Smart OTG Detection & Eject (Priority: P1) 🎯 MVP

**Goal**: Automatically detect physical USB connection, read capacity, and eject safely.

**Independent Test**: Connect a USB drive, check dashboard storage metrics, and safely eject.

### Tests for User Story 1
- [X] T009 [P] [US1] Write unit tests for `UsbReceiver` in `android/app/src/test/java/com/drivetuner/worker/UsbReceiverTest.kt`
- [X] T010 [P] [US1] Write unit tests for storage dashboard VM calculations in `android/app/src/test/java/com/drivetuner/ui/dashboard/DashboardViewModelTest.kt`

### Implementation for User Story 1
- [X] T011 [P] [US1] Implement BroadcastReceiver for USB OTG connection in `android/app/src/main/java/com/drivetuner/worker/UsbReceiver.kt`
- [X] T012 [P] [US1] Implement storage measurement and SAF tree volume queries in `android/app/src/main/java/com/drivetuner/data/UsbStorageRepository.kt`
- [X] T013 [US1] Build Storage Dashboard UI Screen in `android/app/src/main/java/com/drivetuner/ui/dashboard/DashboardScreen.kt`
- [X] T014 [US1] Bind Dashboard ViewModel and Safe Eject handlers in `android/app/src/main/java/com/drivetuner/ui/dashboard/DashboardViewModel.kt`

**Checkpoint**: Storage detection and safe unmounting fully functional and testable.

---

## Phase 4: User Story 2 - Multi-Source Downloader & Local Import (Priority: P1)

**Goal**: Fetch audio streams from external resolver URLs and import files from local storage.

**Independent Test**: Download a file via URL, import a local file, and verify they appear in the workspace database.

### Tests for User Story 2
- [X] T015 [P] [US2] Write unit tests for DownloadWorker in `android/app/src/test/java/com/drivetuner/worker/DownloadWorkerTest.kt`
- [X] T016 [P] [US2] Write integration tests for download URL parser in `android/app/src/test/java/com/drivetuner/data/DownloaderRepositoryTest.kt`

### Implementation for User Story 2
- [X] T017 [P] [US2] Implement download background task in `android/app/src/main/java/com/drivetuner/worker/DownloadWorker.kt`
- [X] T018 [P] [US2] Implement URL resolver and network fetches in `android/app/src/main/java/com/drivetuner/data/DownloaderRepository.kt`
- [X] T019 [US2] Implement Local Import SAF file picker in `android/app/src/main/java/com/drivetuner/ui/import/ImportViewModel.kt`
- [X] T020 [US2] Design Import Screen UI with progress indicators in `android/app/src/main/java/com/drivetuner/ui/import/ImportScreen.kt`

**Checkpoint**: Downloader and local importer functional.

---

## Phase 5: User Story 3 - Audio Workspace: Trim, Split & Tag (Priority: P2)

**Goal**: Trim tracks, auto-split podcasts by silence, and edit ID3 metadata.

**Independent Test**: Split a podcast, edit artist/title tags, and verify edited tracks exist locally.

### Tests for User Story 3
- [X] T021 [P] [US3] Write unit tests for Kotlin SilenceDetector in `android/app/src/test/java/com/drivetuner/audio/SilenceDetectorTest.kt`
- [X] T022 [P] [US3] Write unit tests for ID3 metadata editor in `android/app/src/test/java/com/drivetuner/audio/Id3TagEditorTest.kt`

### Implementation for User Story 3
- [X] T023 [P] [US3] Implement JNI LAME encoder bridge functions in `android/app/src/main/cpp/lame-jni.cpp` and `android/app/src/main/java/com/drivetuner/audio/LameEncoder.kt`
- [X] T024 [P] [US3] Implement silence detection algorithm in `android/app/src/main/java/com/drivetuner/audio/SilenceDetector.kt`
- [X] T025 [US3] Implement ID3 reading/writing methods in `android/app/src/main/java/com/drivetuner/audio/Id3TagEditor.kt`
- [X] T026 [US3] Implement trimming/slicing functions in `android/app/src/main/java/com/drivetuner/audio/AudioTrimmer.kt`
- [X] T027 [US3] Build Workspace Screen UI and ViewModel in `android/app/src/main/java/com/drivetuner/ui/workspace/WorkspaceScreen.kt` and `android/app/src/main/java/com/drivetuner/ui/workspace/WorkspaceViewModel.kt`

**Checkpoint**: Audio trimmer, splitter, and tag editor fully functional.

---

## Phase 6: User Story 4 - Pre-Flight Player & Sync Engine (Priority: P2)

**Goal**: Preview audio tracks and transcode/sync them to the physical USB drive using SAF.

**Independent Test**: Queue a FLAC file, sync it, and verify a transcoded 320kbps MP3 is saved on the USB drive.

### Tests for User Story 4
- [X] T028 [P] [US4] Write integration tests for background SyncWorker copy in `android/app/src/androidTest/java/com/drivetuner/worker/SyncWorkerTest.kt`

### Implementation for User Story 4
- [X] T029 [P] [US4] Implement audio preview player using ExoPlayer/MediaPlayer in `android/app/src/main/java/com/drivetuner/audio/PreviewPlayer.kt`
- [X] T030 [P] [US4] Implement background sync and transcode execution in `android/app/src/main/java/com/drivetuner/worker/SyncWorker.kt`
- [X] T031 [US4] Design Sync Screen checklist interface in `android/app/src/main/java/com/drivetuner/ui/sync/SyncScreen.kt`
- [X] T032 [US4] Bind Sync Screen ViewModel and progress state flow in `android/app/src/main/java/com/drivetuner/ui/sync/SyncViewModel.kt`

**Checkpoint**: Preview playing and background storage sync complete.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: Optimization, compliance reviews, and final end-to-end verification.

For additional context about technologies to be used, project structure,
shell commands, and other important information, read the current plan
at specs/001-drivetuner-core-app/plan.md

- [X] T033 Profile memory usage during transcoding to ensure active heap footprint is under 150MB
- [X] T034 Verify that no network analytics or telemetry SDKs are active
- [X] T035 Execute full end-to-end validation scenarios described in `quickstart.md`

---

## Dependencies & Execution Order

### Phase Dependencies
- **Setup (Phase 1)**: Can start immediately.
- **Foundational (Phase 2)**: Depends on Setup (Phase 1) completion.
- **User Story 1 (Phase 3)**: Depends on Foundational (Phase 2) completion.
- **User Story 2 (Phase 4)**: Depends on User Story 1 (Phase 3) completion for storage repository integrations.
- **User Story 3 (Phase 5)**: Depends on Foundational (Phase 2) completion.
- **User Story 4 (Phase 6)**: Depends on all previous user stories (US1, US2, US3) completion to build on database and audio engine structures.
- **Polish (Phase 7)**: Depends on Phase 6 completion.

### Parallel Opportunities
- Foundational Tasks (T006 and T008) can run in parallel.
- Test tasks (T009 and T010 for US1; T015 and T016 for US2; T021 and T022 for US3) can run in parallel before implementation.
- Setup Tasks (T003 and T004) can run in parallel.
