# Implementation Plan: DriveTuner Core App

**Branch**: `[001-drivetuner-core-app]` | **Date**: 2026-06-09 | **Spec**: [spec.md](file:///home/mpataky/p_dev/drive-tuner/specs/001-drivetuner-core-app/spec.md)

**Input**: Feature specification from `specs/001-drivetuner-core-app/spec.md`

**Note**: This template is filled in by the `/speckit-plan` command. See `.specify/templates/plan-template.md` for the execution workflow.

## Summary

DriveTuner is a comprehensive Kotlin Android application that enables users to manage and load files directly onto physical USB MP3 players via OTG. The app detects OTG drives, downloads audio using external stream extraction APIs, and provides a local "Forge" workspace to trim, split, and edit metadata. Tracks are transcoded on-the-fly to 320kbps MP3 and synchronized to the attached drive using Android's Storage Access Framework (SAF), eliminating any PC dependency.

## Technical Context

**Language/Version**: Kotlin 1.9+ / Android SDK API 26+ (Android 8.0)

**Primary Dependencies**: Jetpack Compose, Kotlin Coroutines & Flow, WorkManager, Room, OkHttp, JNI-based LAME MP3 Encoder

**Storage**: SQLite via Room (Workspace tracks database), persistent SAF Uri cache

**Testing**: JUnit 5, Mockk, AndroidX Test Library (Instrumented tests for SAF/Storage)

**Target Platform**: Android devices supporting OTG USB (API 26+)

**Project Type**: mobile-app (Android)

**Performance Goals**: UI thread maintains 60+ FPS; audio splitter runs in under 15 seconds for a 1-hour podcast

**Constraints**: Memory footprint < 150MB heap, strict background WorkManager execution limits, offline-only data containment

**Scale/Scope**: Local workstation and transfer hub, direct single-user device

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **Principle I (Local-First Audio Processing)**: Passed. All transcoding, ID3 tag editing, and splitting occur locally.
- **Principle II (OTG Lifecycle Testing)**: Passed. Integration tests will specifically mock SAF permissions and abrupt OTG drive disconnections.
- **Principle III (Background Execution & UI responsiveness)**: Passed. All heavy tasks run in background Workers, leaving the Compose main thread free.
- **Principle IV (Resource Constrained Optimization)**: Passed. Decoders stream file chunks rather than loading entire tracks to heap, limiting active usage.
- **Principle V (Offline Sovereignty & No Telemetry)**: Passed. No tracking packages are included. Network queries are isolated to the resolver.

All Core Principles are fully satisfied. No violations identified.

## Project Structure

### Documentation (this feature)

```text
specs/001-drivetuner-core-app/
├── plan.md              # This file (/speckit-plan command output)
├── research.md          # Phase 0 output (/speckit-plan command)
├── data-model.md        # Phase 1 output (/speckit-plan command)
├── quickstart.md        # Phase 1 output (/speckit-plan command)
├── contracts/           # Phase 1 output (/speckit-plan command)
│   └── contracts.md
└── tasks.md             # Phase 2 output (/speckit-tasks command)
```

### Source Code (repository root)

```text
android/
├── app/
│   ├── src/
│   │   ├── main/
│   │   │   ├── java/com/drivetuner/
│   │   │   │   ├── data/           # Database, Models, Repositories
│   │   │   │   ├── ui/             # Jetpack Compose Screens, ViewModels
│   │   │   │   ├── worker/         # WorkManager Background Sync/Downloads
│   │   │   │   └── audio/          # Transcoder JNI & ID3 Tag editor
│   │   │   └── cpp/                # LAME JNI Native source
│   └── tests/                  # Unit and Instrumented integration tests
```

**Structure Decision**: Mobile App option (Kotlin Android project located in `android/` directory).

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| None      | N/A        | N/A                                 |
