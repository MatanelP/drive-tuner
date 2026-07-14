# Keep Flutter embedding and platform-channel host classes reachable through
# the Android manifest, reflection, and generated plugin registration.
-keep class io.flutter.** { *; }
-keep class com.drivetuner.drive_tuner.** { *; }
# Keep the Android-safe LGPL-covered Jump3r encoder modules as distinct, named
# classes so recipients can identify and replace them in the APK/Dex build
# without R8 folding them into DriveTuner implementation classes. Jump3r's
# unused desktop facade is intentionally excluded because it references
# `javax.sound.sampled`, which Android does not provide.
-keep class de.sciss.jump3r.mp3.** { *; }
-keep class de.sciss.jump3r.mpg.** { *; }
-dontwarn io.flutter.embedding.**
