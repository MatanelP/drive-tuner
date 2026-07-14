# Third-Party Notices

DriveTuner includes or interoperates with third-party software and services. Third-party components remain governed by their own licenses and terms.

## Flutter and Dart

DriveTuner is built with Flutter and Dart. Flutter and Dart are provided by Google and contributors under their respective open-source licenses.

## Android

DriveTuner uses Android SDK, Android platform APIs, Android Storage Access Framework, Android MediaCodec, and Android foreground services. Android is provided by Google and the Android Open Source Project under their respective licenses and terms.

DriveTuner uses AndroidX Media3 1.10.1, including ExoPlayer for bounded preview playback and its pure-Java Sonic audio processor for pitch-preserving time stretching. AndroidX Media3 is provided by the Android Open Source Project under the Apache License 2.0.

## Jump3r / LAME

DriveTuner uses Jump3r 1.0.5, a pure-Java port of the LAME MP3 encoder, through an Android-specific primitive PCM adapter. Jump3r is distributed under the GNU Lesser General Public License, version 2.1 or (at your option) any later version.

The complete LGPL 2.1 license text is distributed with the application and is available in Settings → Open-source licenses. A standalone copy is kept at `assets/licenses/LGPL-2.1.txt`. Release shrinking rules preserve Jump3r's package and class names, and DriveTuner's binary license expressly permits reverse engineering and modification for debugging a recipient's modified LGPL library.

The unmodified dependency and its corresponding source are available from Maven Central at `de.sciss:jump3r:1.0.5`: https://repo1.maven.org/maven2/de/sciss/jump3r/1.0.5/. The exact `jump3r-1.0.5-sources.jar` archive is also packaged in every application binary under `assets/open_source/`, so it remains available offline alongside the executable.

The project source and license information are available at https://git.iem.at/sciss/jump3r and https://central.sonatype.com/artifact/de.sciss/jump3r/1.0.5. Jump3r and LAME remain governed by their own copyright notices and license terms.

## Online Services and Content Sources

DriveTuner may resolve metadata, artwork, podcasts, audio streams, and downloads from third-party sources at the user's request. These services are not owned by DriveTuner, and their terms, policies, rate limits, and availability apply independently.

## No Endorsement

Names of third-party projects, services, and platforms are used for identification only. They do not imply endorsement, sponsorship, or affiliation.
