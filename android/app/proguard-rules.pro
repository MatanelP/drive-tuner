# Keep Flutter embedding and platform-channel host classes reachable through
# the Android manifest, reflection, and generated plugin registration.
-keep class io.flutter.** { *; }
-keep class com.drivetuner.drive_tuner.** { *; }
-dontwarn io.flutter.embedding.**
