# Quickstart & Verification: DriveTuner Core App

This guide outlines runnable end-to-end scenarios to validate the core features of DriveTuner.

## Prerequisites & Test Environment
1. **Device**: Physical Android device or Emulator running Android 8.0 (API 26) or higher.
2. **OTG Accessory**: USB OTG adapter and a compatible USB Flash Drive (FAT32 or exFAT).
3. **Workspace Path**: The application must run in debug mode with local storage and USB storage tree access granted.

---

## Scenario 1: USB Storage Dashboard & Safe Eject
Validate that connecting an OTG drive updates the UI, displays storage, and safely unmounts on user request.

### Setup
1. Open DriveTuner.
2. Connect a USB drive to the device using the OTG adapter.

### Action & Commands
1. Select the root directory of the USB drive in the system file picker to grant SAF persistent access.
2. View the storage dashboard on the main screen.
3. Tap the "Safe Eject" button.

### Expected Outcome
- Connect trigger immediately prompts app launch/focus.
- Storage stats match the hardware values (e.g. "Free: 14.2 GB / 16.0 GB").
- Clicking "Safe Eject" releases SAF persistent directory permissions and shows a Toast/Notification stating "Safe to remove USB drive".

---

## Scenario 2: Audio Workspace Processing (Trim, Split, and Tag)
Validate audio manipulation and metadata parsing functions.

### Setup
1. Import a sample 30-minute podcast or audio file from internal storage.
2. Ensure the track appears in the "Forge" workspace.

### Action
1. Set the trim boundaries to cut the first 10 seconds and last 10 seconds.
2. Run the **Auto-Splitter** with a target size of 10 minutes.
3. Edit the ID3 tags for the first split chunk:
   - Title: `Episode 1 - Part 1`
   - Artist: `Podcaster`
   - Album: `DriveTuner Test Series`
   - Track Number: `1`
4. Tap "Save changes".

### Expected Outcome
- The single 30-minute track is split into three separate parts (approx 10 minutes each, cut during silence gaps).
- The ID3 metadata for each part is verified using the "Preview Player" which displays the newly updated Title, Artist, Album, and track number correctly.
- The original source file remains untouched.

---

## Scenario 3: Transcoding Sync to USB Drive
Validate the background worker executes transcoding and copying to the OTG drive filesystem.

### Setup
1. Load a high-quality FLAC or WAV file into the workspace.
2. Ensure the USB drive is connected and authorized.

### Action
1. Select the track in the workspace checklist.
2. Tap "Sync to Drive".
3. Check the progress bar in the notification panel or workspace UI.
4. Once completed, disconnect the USB drive and inspect its contents on a media player.

### Expected Outcome
- A background `SyncWorker` is queued via `WorkManager`.
- The notification displays real-time progress (e.g. "Transcoding and syncing Track 1/1 (45%)").
- The file is converted from FLAC/WAV to a standard `320kbps MP3` and written to the USB drive.
- No memory leaks (heap footprint under 150MB throughout the transcode cycle).
