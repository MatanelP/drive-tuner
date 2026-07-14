# DriveTuner — agent notes

Flutter app (Dart 3.9, zero runtime pub deps) with a Kotlin/Java platform host and pure-Java Jump3r/LAME encoder. The app-owned audio path has no C/C++, JNI, NDK, or CMake. The legacy Kotlin/Compose app was replaced in-place; see git history for it.

- App code: `lib/src/…` (see README for the layer map). Platform channels: `lib/src/platform/gateways.dart` ↔ `android/app/src/main/kotlin/com/drivetuner/drive_tuner/`.
- Verify changes with `flutter analyze` and `flutter test`; `flutter build apk --debug` also compiles the Kotlin/Java host and pure-Java encoder.
- Tests inject fakes from `test/fakes.dart`; keep controllers gateway-injected so that stays possible.
- Historic product specs live in `specs/001-drivetuner-core-app/` (written for the old Kotlin app; feature intent still applies).
