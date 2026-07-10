<!--
SYNC IMPACT REPORT
- Version change: none -> 1.0.0
- List of modified principles:
  * [PRINCIPLE_1_NAME] -> Principle I: Local-First Robust Audio Processing & File I/O
  * [PRINCIPLE_2_NAME] -> Principle II: Strict OTG & Lifecycle Testing Discipline
  * [PRINCIPLE_3_NAME] -> Principle III: Single-Task Audio Transfer & UI Responsiveness
  * [PRINCIPLE_4_NAME] -> Principle IV: Resource-Constrained Performance & Battery Efficiency
  * [PRINCIPLE_5_NAME] -> Principle V: Offline Sovereignty & Zero-Telemetry Privacy
- Added sections:
  * Android Platform & Storage Constraints
  * Development Workflow & Quality Gates
- Removed sections: None
- Templates requiring updates:
  * .specify/templates/plan-template.md (✅ updated - verified compatibility with new principles)
  * .specify/templates/spec-template.md (✅ updated - verified compatibility with new principles)
  * .specify/templates/tasks-template.md (✅ updated - verified compatibility with new principles)
- Follow-up TODOs: None
-->

# DriveTuner Constitution

## Core Principles

### Principle I: Local-First Robust Audio Processing & File I/O
All audio transcoding, ID3 tag parsing, and file manipulations MUST occur locally with explicit resource management and error boundaries. Memory allocations for audio buffers MUST be recycled or closed properly to avoid leaks.
Rationale: Physical USB drives on Android can be disconnected or write-protected mid-operation. Audio files vary widely in corruption levels and formatting quirks.

### Principle II: Strict OTG & Lifecycle Testing Discipline
Test suites MUST cover edge cases including abrupt USB disconnection, Scoped Storage permission revocations, audio buffer overflows, and corrupted media files. Unit testing is mandatory for all metadata parsers and conversion routines.
Rationale: OS lifecycle events, custom USB permissions, and SAF (Storage Access Framework) introduce non-deterministic failures on Android.

### Principle III: Single-Task Audio Transfer & UI Responsiveness
All resource-intensive tasks (decoding, tag writing, copying) MUST run on background threads using Android WorkManager or Coroutines. The UI thread MUST never block, maintaining 60+ FPS, and must provide real-time transfer progress and cancellation options.
Rationale: Blocking the main thread triggers Android Application Not Responding (ANR) warnings, destroying user confidence in a critical utility app.

### Principle IV: Resource-Constrained Performance & Battery Efficiency
CPU usage during transcoding MUST be throttled or optimized, and memory usage must remain under a strict threshold (e.g., < 150MB active heap). Temporary cached files MUST be garbage collected or deleted immediately after completion.
Rationale: Mobile devices run hot and consume battery quickly during sustained raw audio decoding and high-speed OTG USB transfers.

### Principle V: Offline Sovereignty & Zero-Telemetry Privacy
DriveTuner MUST function entirely offline. No analytics, tracking libraries, or remote APIs are permitted. Storage and processing are strictly confined to the host device and attached USB media.
Rationale: Users rely on the tool in remote areas (workouts, road trips) and expect perfect privacy regarding their music libraries.

## Android Platform & Storage Constraints
All components MUST strictly adhere to Android's Scoped Storage and Storage Access Framework (SAF) protocols. Raw USB OTG access MUST be handled safely via standard system providers or approved low-level USB Host APIs. The minimum SDK target MUST be API 26 (Android 8.0) to ensure maximum compatibility with older or dedicated workout/transfer devices.

## Development Workflow & Quality Gates
1. Static analysis using Detekt/Lint MUST pass with zero warnings before any merge.
2. Code changes that alter storage access or audio decoding require manual verification on at least one physical device with OTG.
3. Unit test coverage for all new utility classes and business logic must be maintained.

## Governance
This constitution serves as the source of truth for design, performance, and testing decisions. Any implementation plan or feature specification that deviates from these principles must explicitly document the violation and justify why a simpler, compliant alternative was not chosen. Amendments to this document require a MINOR version bump and approval.

**Version**: 1.0.0 | **Ratified**: 2026-06-09 | **Last Amended**: 2026-06-09
