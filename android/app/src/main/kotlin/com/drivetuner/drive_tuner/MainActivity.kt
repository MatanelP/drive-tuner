package com.drivetuner.drive_tuner

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.PackageInstaller
import android.hardware.usb.UsbManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.Settings
import android.system.Os
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.pm.PackageInfoCompat
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newFixedThreadPool(3)
    private val cancelFlags = ConcurrentHashMap<String, AtomicBoolean>()
    private val driveCopyLock = Any()
    private lateinit var media: MediaEngine

    private var progressSink: EventChannel.EventSink? = null
    private var playerSink: EventChannel.EventSink? = null
    private var usbSink: EventChannel.EventSink? = null

    private var pendingTreePick: MethodChannel.Result? = null
    private var pendingAudioPick: MethodChannel.Result? = null
    private var pendingImagePick: MethodChannel.Result? = null

    /** Text shared into the app (ACTION_SEND), waiting for Dart to consume. */
    private var pendingSharedText: String? = null
    private var shareSink: EventChannel.EventSink? = null
    private var pendingUsbAttach = false

    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                UsbManager.ACTION_USB_DEVICE_ATTACHED -> {
                    Log.i(TAG, "USB device attached")
                    usbSink?.success(true)
                }
                UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                    Log.i(TAG, "USB device detached")
                    usbSink?.success(false)
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        media = MediaEngine(applicationContext)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetuner/progress")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink) { progressSink = sink }
                override fun onCancel(args: Any?) { progressSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetuner/player")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                    playerSink = sink
                    media.onPlayerState = { state -> mainHandler.post { playerSink?.success(state) } }
                }
                override fun onCancel(args: Any?) { playerSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetuner/usb")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                    usbSink = sink
                    if (pendingUsbAttach) {
                        sink.success(true)
                        pendingUsbAttach = false
                    }
                }
                override fun onCancel(args: Any?) { usbSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetuner/share")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                    shareSink = sink
                    pendingSharedText?.let { text ->
                        sink.success(text)
                        pendingSharedText = null
                    }
                }
                override fun onCancel(args: Any?) { shareSink = null }
            })
        handleShareIntent(intent)
        handleUsbIntent(intent)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetuner/methods")
            .setMethodCallHandler { call, result ->
                try {
                    handleMethod(call.method, call.arguments as? Map<*, *> ?: emptyMap<String, Any>(), result)
                } catch (e: Exception) {
                    result.error("error", e.message ?: "Unknown error", null)
                }
            }

        val filter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(usbReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(usbReceiver, filter)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShareIntent(intent)
        handleUsbIntent(intent)
    }

    private fun handleShareIntent(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        val text = listOfNotNull(
            intent.getStringExtra(Intent.EXTRA_TEXT),
            intent.getStringExtra(Intent.EXTRA_SUBJECT)
        )
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .joinToString("\n")
            .takeIf { it.isNotEmpty() }
            ?: return
        val sink = shareSink
        if (sink != null) {
            sink.success(text)
        } else {
            pendingSharedText = text
        }
        // Consume so rotation doesn't re-trigger the import.
        intent.removeExtra(Intent.EXTRA_TEXT)
        intent.removeExtra(Intent.EXTRA_SUBJECT)
        intent.action = Intent.ACTION_MAIN
    }

    private fun handleUsbIntent(intent: Intent?) {
        if (intent?.action != UsbManager.ACTION_USB_DEVICE_ATTACHED) return
        val sink = usbSink
        if (sink != null) {
            sink.success(true)
        } else {
            pendingUsbAttach = true
        }
        intent.action = Intent.ACTION_MAIN
    }

    override fun onDestroy() {
        try { unregisterReceiver(usbReceiver) } catch (_: Exception) {}
        media.stopPlayer()
        executor.shutdownNow()
        super.onDestroy()
    }

    // ------------------------------------------------------------- dispatch

    private fun handleMethod(method: String, args: Map<*, *>, result: MethodChannel.Result) {
        when (method) {
            "appDirs" -> result.success(
                mapOf("filesDir" to filesDir.absolutePath, "cacheDir" to cacheDir.absolutePath)
            )
            "pickDriveRoot" -> {
                pendingTreePick = result
                startActivityForResult(
                    Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        .addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                        ),
                    REQ_TREE
                )
            }
            "restorePersistedDrive" -> runAsync(result) { persistedDriveInfo() }
            "releaseDrive" -> { releasePersisted(); result.success(null) }
            "driveStats" -> runAsync(result) { driveInfo(Uri.parse(args["uri"] as String)) }
            "listEntries" -> runAsync(result) { listEntries(args["uri"] as String) }
            "deleteEntry" -> runAsync(result) {
                DocumentFile.fromSingleUri(this, Uri.parse(args["uri"] as String))?.delete() ?: false
            }
            "copyToDrive" -> copyToDrive(args, result)
            "pickAudioFiles" -> {
                pendingAudioPick = result
                startActivityForResult(
                    Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        // Video containers can carry an audio track. They are
                        // converted to MP3 by the existing MediaEngine after
                        // the document is copied into app storage.
                        type = "*/*"
                        putExtra(
                            Intent.EXTRA_MIME_TYPES,
                            arrayOf("audio/*", "video/*"),
                        )
                        addCategory(Intent.CATEGORY_OPENABLE)
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    },
                    REQ_AUDIO
                )
            }
            "pickImageFile" -> {
                if (pendingImagePick != null) {
                    result.error("picker_busy", "The image picker is already open", null)
                    return
                }
                pendingImagePick = result
                try {
                    startActivityForResult(
                        Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "image/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        },
                        REQ_IMAGE
                    )
                } catch (e: Exception) {
                    pendingImagePick = null
                    throw e
                }
            }
            "copyDocumentToFile" -> runAsync(result) {
                val src = Uri.parse(args["srcUri"] as String)
                val dest = File(args["destPath"] as String)
                dest.parentFile?.mkdirs()
                contentResolver.openInputStream(src)!!.use { input ->
                    dest.outputStream().use { output -> input.copyTo(output) }
                }
                null
            }
            "metadata" -> runAsync(result) { media.metadata(args["path"] as String) }
            "envelope" -> {
                val opId = args["opId"] as? String ?: ""
                val cancelled = AtomicBoolean(false)
                if (opId.isNotEmpty()) cancelFlags[opId] = cancelled
                runAsync(result) {
                    try {
                        val data = media.envelope(
                            args["path"] as String,
                            (args["bucketMs"] as Number).toInt(),
                            cancelled
                        ) { progress ->
                            if (opId.isNotEmpty()) emitProgress(opId, progress, done = false)
                        }
                        if (cancelled.get()) throw InterruptedException("Cancelled")
                        data.toList()
                    } finally {
                        if (opId.isNotEmpty()) cancelFlags.remove(opId)
                    }
                }
            }
            "consumeSharedText" -> {
                result.success(pendingSharedText)
                pendingSharedText = null
            }
            "transcodeToMp3" -> transcode(args, result)
            "renderAudioProject" -> renderAudioProject(args, result)
            "cancelOp" -> { cancelFlags[args["opId"] as String]?.set(true); result.success(null) }
            "playerPlay" -> {
                media.play(
                    path = args["path"] as String,
                    startMs = (args["startMs"] as? Number)?.toInt() ?: 0,
                    endMs = (args["endMs"] as? Number)?.toInt(),
                    loop = args["loop"] as? Boolean ?: false,
                )
                result.success(null)
            }
            "playerPlayClipSequence" -> {
                val clips = (args["clips"] as? List<*>)?.mapIndexed { index, raw ->
                    val clip = raw as? Map<*, *>
                        ?: throw IllegalArgumentException("Player clip $index is not a map")
                    SourceClipRange(
                        sourceStartMs = (clip["sourceStartMs"] as Number).toInt(),
                        sourceEndMs = (clip["sourceEndMs"] as Number).toInt(),
                    )
                } ?: throw IllegalArgumentException("clips is required")
                media.playClipSequence(
                    sourcePath = args["path"] as String,
                    playbackId = args["playbackId"] as String,
                    clips = clips,
                    startMs = (args["startMs"] as? Number)?.toInt() ?: 0,
                    endMs = (args["endMs"] as? Number)?.toInt(),
                    loop = args["loop"] as? Boolean ?: false,
                )
                result.success(null)
            }
            "playerPause" -> { media.pause(); result.success(null) }
            "playerResume" -> { media.resume(); result.success(null) }
            "playerSetLoop" -> {
                media.setLoop(args["loop"] as? Boolean ?: false)
                result.success(null)
            }
            "playerSeek" -> {
                media.seek(
                    (args["positionMs"] as Number).toInt(),
                    (args["requestId"] as? Number)?.toInt() ?: 0,
                )
                result.success(null)
            }
            "playerStop" -> { media.stopPlayer(); result.success(null) }
            "setBusy" -> {
                DriveTunerService.start(this, args["title"] as String, args["text"] as String)
                result.success(null)
            }
            "setIdle" -> { DriveTunerService.stop(this); result.success(null) }
            "notify" -> { postNotification(args); result.success(null) }
            "requestNotificationPermission" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) {
                    requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFY)
                }
                result.success(null)
            }
            "appPackageInfo" -> {
                val info = packageManager.getPackageInfo(packageName, 0)
                result.success(
                    mapOf(
                        "versionName" to (info.versionName ?: "0.0.0"),
                        "versionCode" to PackageInfoCompat.getLongVersionCode(info),
                    )
                )
            }
            "validateUpdateApk" -> runAsync(result) {
                validateUpdateApk(
                    args["path"] as String,
                    args["expectedSha256"] as String,
                    args["expectedVersionName"] as String,
                )
            }
            "canRequestPackageInstalls" -> result.success(
                packageManager.canRequestPackageInstalls()
            )
            "openInstallPermissionSettings" -> {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName"),
                    )
                )
                result.success(null)
            }
            "installUpdateApk" -> installUpdateApk(args, result)
            else -> result.notImplemented()
        }
    }

    private fun validateUpdateApk(
        path: String,
        expectedSha256: String,
        expectedVersionName: String,
    ): Map<String, Any> {
        val file = File(path)
        if (!file.isFile || file.length() <= 0) {
            return mapOf("valid" to false, "message" to "The downloaded APK is missing")
        }
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buffer = ByteArray(COPY_BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        val actualSha = digest.digest().toHex()
        if (!actualSha.equals(expectedSha256, ignoreCase = true)) {
            return mapOf("valid" to false, "message" to "The update checksum does not match")
        }
        @Suppress("DEPRECATION")
        val archive = packageManager.getPackageArchiveInfo(
            file.absolutePath,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                PackageManager.GET_SIGNATURES
            },
        ) ?: return mapOf("valid" to false, "message" to "Android could not read the update package")
        if (archive.packageName != packageName) {
            return mapOf("valid" to false, "message" to "The update belongs to a different app")
        }
        if (archive.versionName != expectedVersionName) {
            return mapOf("valid" to false, "message" to "The update version does not match its release")
        }
        val installed = packageManager.getPackageInfo(packageName, 0)
        if (PackageInfoCompat.getLongVersionCode(archive) <= PackageInfoCompat.getLongVersionCode(installed)) {
            return mapOf("valid" to false, "message" to "The update is not newer than this installation")
        }
        @Suppress("DEPRECATION")
        val signer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            archive.signingInfo?.apkContentsSigners?.singleOrNull()
        } else {
            archive.signatures?.singleOrNull()
        }
            ?: return mapOf("valid" to false, "message" to "The update signature is missing")
        val signerSha = MessageDigest.getInstance("SHA-256").digest(signer.toByteArray()).toHex()
        if (!signerSha.equals(RELEASE_CERT_SHA256, ignoreCase = true)) {
            return mapOf("valid" to false, "message" to "The update signature is not trusted")
        }
        return mapOf("valid" to true, "message" to "Update verified")
    }

    private fun installUpdateApk(args: Map<*, *>, result: MethodChannel.Result) {
        if (!packageManager.canRequestPackageInstalls()) {
            result.error("permission_required", "Install permission is required", null)
            return
        }
        val file = File(args["path"] as String)
        executor.execute {
            var sessionId: Int? = null
            try {
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                    .apply {
                        setAppPackageName(packageName)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
                        }
                    }
                sessionId = packageManager.packageInstaller.createSession(params)
                packageManager.packageInstaller.openSession(sessionId).use { session ->
                    session.openWrite("DriveTuner.apk", 0, file.length()).use { output ->
                        FileInputStream(file).use { input -> input.copyTo(output, COPY_BUFFER_SIZE) }
                        session.fsync(output)
                    }
                    val callback = PendingIntent.getBroadcast(
                        this,
                        sessionId,
                        Intent(this, UpdateInstallReceiver::class.java),
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
                    )
                    session.commit(callback.intentSender)
                }
                mainHandler.post { result.success(null) }
            } catch (e: Exception) {
                sessionId?.let { id ->
                    try { packageManager.packageInstaller.abandonSession(id) } catch (_: Exception) {}
                }
                mainHandler.post {
                    result.error("install_failed", e.message ?: "Could not start installer", null)
                }
            }
        }
    }

    private fun <T> runAsync(result: MethodChannel.Result, block: () -> T) {
        executor.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (e: Exception) {
                mainHandler.post { result.error("error", e.message ?: "Operation failed", null) }
            }
        }
    }

    // --------------------------------------------------------------- SAF

    private fun prefs() = getSharedPreferences("drivetuner", Context.MODE_PRIVATE)

    private fun persistedUri(): Uri? {
        val raw = prefs().getString("driveUri", null)
        val held = contentResolver.persistedUriPermissions.filter {
            it.isReadPermission &&
                it.isWritePermission &&
                DocumentsContract.isTreeUri(it.uri)
        }
        val saved = raw?.let(Uri::parse)?.takeIf { uri ->
            held.any { permission -> permission.uri == uri }
        }
        val uri = saved ?: held.maxByOrNull { it.persistedTime }?.uri
        if (uri != null && uri.toString() != raw) {
            prefs().edit().putString("driveUri", uri.toString()).commit()
        }
        return uri
    }

    private fun persistedDriveInfo(): Map<String, Any?>? {
        val info = persistedUri()?.let(::driveInfo)
        if (info != null) Log.i(TAG, "Restored persisted drive access")
        return info
    }

    private fun releasePersisted() {
        persistedUri()?.let { uri ->
            try {
                contentResolver.releasePersistableUriPermission(
                    uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            } catch (_: Exception) {}
        }
        prefs().edit().remove("driveUri").apply()
    }

    private fun driveInfo(treeUri: Uri): Map<String, Any?>? {
        return try {
            val doc = DocumentFile.fromTreeUri(this, treeUri) ?: return null
            if (!doc.exists()) return null
            var total = 0L
            var free = 0L
            try {
                val docUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri, DocumentsContract.getTreeDocumentId(treeUri)
                )
                contentResolver.openFileDescriptor(docUri, "r")?.use { pfd ->
                    val stats = Os.fstatvfs(pfd.fileDescriptor)
                    total = stats.f_blocks * stats.f_frsize
                    free = stats.f_bavail * stats.f_frsize
                }
            } catch (_: Exception) {}
            mapOf(
                "rootUri" to treeUri.toString(),
                "name" to (doc.name ?: "USB drive"),
                "totalBytes" to total,
                "freeBytes" to free
            )
        } catch (e: Exception) {
            null
        }
    }

    private fun listEntries(uriString: String): List<Map<String, Any?>> {
        val uri = Uri.parse(uriString)
        val dir = DocumentFile.fromTreeUri(this, uri) ?: return emptyList()
        // For sub-folder URIs, resolve the specific document within the tree.
        val target = if (dir.uri.toString() == uriString) {
            dir
        } else {
            findDocument(dir, uri) ?: dir
        }
        if (!target.isDirectory) return emptyList()
        return target.listFiles().filterNot { isPartialDocument(it.name) }.map { doc ->
            mapOf(
                "uri" to doc.uri.toString(),
                "name" to (doc.name ?: "?"),
                "isDir" to doc.isDirectory,
                "size" to doc.length(),
                "modified" to doc.lastModified()
            )
        }
    }

    private fun findDocument(root: DocumentFile, uri: Uri): DocumentFile? {
        // DocumentFile.fromTreeUri always returns the tree root; rebuild a
        // DocumentFile pointing at the requested document id when they differ.
        return try {
            val docId = DocumentsContract.getDocumentId(uri)
            val docUri = DocumentsContract.buildDocumentUriUsingTree(root.uri, docId)
            val treeDoc = DocumentFile.fromTreeUri(this, docUri)
            treeDoc
        } catch (_: Exception) {
            null
        }
    }

    private fun copyToDrive(args: Map<*, *>, result: MethodChannel.Result) {
        val opId = args["opId"] as String
        val dirUri = Uri.parse(args["dirUri"] as String)
        val name = args["name"] as String
        val srcPath = args["srcPath"] as String
        val cancelled = AtomicBoolean(false)
        cancelFlags[opId] = cancelled
        executor.execute {
            synchronized(driveCopyLock) {
                var cleanupUri: Uri? = null
                try {
                    val dir = DocumentFile.fromTreeUri(this, dirUri)
                        ?: throw IllegalStateException("Drive is not accessible")
                    if (!dir.exists() || !dir.isDirectory || !dir.canWrite()) {
                        throw IllegalStateException("Drive folder is no longer writable")
                    }
                    cleanupStalePartials(dir)

                    val src = File(srcPath)
                    val srcSize = src.length()
                    if (!src.isFile || srcSize <= 0L) {
                        throw IllegalStateException("Source file is empty or missing")
                    }

                    val mime = mimeForName(name)
                    val partialName = "$PARTIAL_PREFIX$opId-$name"
                    val partial = dir.createFile(mime, partialName)
                        ?: throw IllegalStateException("Could not create a temporary file on the drive")
                    cleanupUri = partial.uri

                    val sourceDigest = MessageDigest.getInstance("SHA-256")
                    var copied = 0L
                    val outputPfd = contentResolver.openFileDescriptor(partial.uri, "rwt")
                        ?: throw IllegalStateException("Could not open the drive for writing")
                    android.os.ParcelFileDescriptor.AutoCloseOutputStream(outputPfd).use { output ->
                        src.inputStream().use { input ->
                            val buffer = ByteArray(COPY_BUFFER_SIZE)
                            while (true) {
                                if (cancelled.get()) throw InterruptedException("Cancelled")
                                val read = input.read(buffer)
                                if (read < 0) break
                                if (read == 0) continue
                                output.write(buffer, 0, read)
                                sourceDigest.update(buffer, 0, read)
                                copied += read
                                emitProgress(
                                    opId,
                                    COPY_PROGRESS_SHARE * copied.toDouble() / srcSize,
                                    done = false,
                                    stage = "copying"
                                )
                            }
                        }
                        output.flush()
                        output.fd.sync()
                    }
                    if (copied != srcSize) {
                        throw IllegalStateException(
                            "Copy verification failed: wrote $copied of $srcSize bytes"
                        )
                    }

                    val sourceHash = sourceDigest.digest().toHex()
                    emitProgress(
                        opId,
                        COPY_PROGRESS_SHARE,
                        done = false,
                        stage = "verifying"
                    )
                    val verified = digestDocument(partial.uri, srcSize, cancelled) { read ->
                        emitProgress(
                            opId,
                            COPY_PROGRESS_SHARE +
                                VERIFY_PROGRESS_SHARE * read.toDouble() / srcSize,
                            done = false,
                            stage = "verifying"
                        )
                    }
                    if (verified.bytes != srcSize) {
                        throw IllegalStateException(
                            "Copy verification failed: read back ${verified.bytes} of $srcSize bytes"
                        )
                    }
                    if (!verified.sha256.equals(sourceHash, ignoreCase = true)) {
                        throw IllegalStateException("Copy verification failed: SHA-256 mismatch")
                    }
                    Log.i(TAG, "Drive copy readback verified: $srcSize bytes")
                    if (cancelled.get()) throw InterruptedException("Cancelled")

                    val finalUri = DocumentsContract.renameDocument(
                        contentResolver,
                        partial.uri,
                        name
                    ) ?: throw IllegalStateException("Verified file could not be finalized on the drive")
                    cleanupUri = finalUri
                    val finalDoc = DocumentFile.fromSingleUri(this, finalUri)
                        ?: throw IllegalStateException("Final file is not accessible on the drive")
                    val finalName = finalDoc.name?.takeIf { it.isNotBlank() } ?: name

                    val response = mapOf(
                        "name" to finalName,
                        "sizeBytes" to verified.bytes,
                        "sha256" to verified.sha256
                    )
                    cleanupUri = null
                    Log.i(TAG, "Verified drive copy finalized")
                    mainHandler.post { result.success(response) }
                    emitProgress(opId, 1.0, done = true, stage = "done")
                } catch (e: Exception) {
                    cleanupUri?.let(::deleteDocumentQuietly)
                    val message = if (e is InterruptedException) {
                        "Cancelled"
                    } else {
                        e.message ?: "Copy failed"
                    }
                    mainHandler.post { result.error("error", message, null) }
                    emitProgress(opId, 0.0, done = true, error = message, stage = "failed")
                } finally {
                    cancelFlags.remove(opId)
                }
            }
        }
    }

    private data class DigestResult(val bytes: Long, val sha256: String)

    private fun digestDocument(
        uri: Uri,
        expectedBytes: Long,
        cancelled: AtomicBoolean,
        onProgress: (Long) -> Unit
    ): DigestResult {
        val digest = MessageDigest.getInstance("SHA-256")
        var readBack = 0L
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("Could not reopen the copied file for verification")
        input.use {
            val buffer = ByteArray(COPY_BUFFER_SIZE)
            while (true) {
                if (cancelled.get()) throw InterruptedException("Cancelled")
                val read = it.read(buffer)
                if (read < 0) break
                if (read == 0) continue
                digest.update(buffer, 0, read)
                readBack += read
                if (readBack > expectedBytes) {
                    throw IllegalStateException(
                        "Copy verification failed: destination is larger than the source"
                    )
                }
                onProgress(readBack)
            }
        }
        return DigestResult(readBack, digest.digest().toHex())
    }

    private fun ByteArray.toHex(): String =
        joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }

    private fun mimeForName(name: String): String = when {
        name.endsWith(".mp3", ignoreCase = true) -> "audio/mpeg"
        name.endsWith(".m4a", ignoreCase = true) -> "audio/mp4"
        name.endsWith(".aac", ignoreCase = true) -> "audio/aac"
        name.endsWith(".wav", ignoreCase = true) -> "audio/wav"
        name.endsWith(".flac", ignoreCase = true) -> "audio/flac"
        name.endsWith(".ogg", ignoreCase = true) -> "audio/ogg"
        else -> "application/octet-stream"
    }

    private fun isPartialDocument(name: String?): Boolean =
        name?.startsWith(PARTIAL_PREFIX, ignoreCase = true) == true

    private fun cleanupStalePartials(dir: DocumentFile) {
        dir.listFiles()
            .filter { isPartialDocument(it.name) }
            .forEach { partial -> try { partial.delete() } catch (_: Exception) {} }
    }

    private fun deleteDocumentQuietly(uri: Uri) {
        try {
            if (!DocumentsContract.deleteDocument(contentResolver, uri)) {
                DocumentFile.fromSingleUri(this, uri)?.delete()
            }
        } catch (_: Exception) {
            try { DocumentFile.fromSingleUri(this, uri)?.delete() } catch (_: Exception) {}
        }
    }

    // ----------------------------------------------------------- transcode

    private fun transcode(args: Map<*, *>, result: MethodChannel.Result) {
        val opId = args["opId"] as String
        val cancelled = AtomicBoolean(false)
        cancelFlags[opId] = cancelled
        mainHandler.post { result.success(null) } // completion arrives via progress events
        executor.execute {
            try {
                media.transcodeToMp3(
                    args["srcPath"] as String,
                    args["destPath"] as String,
                    (args["bitrateKbps"] as Number).toInt(),
                    (args["startMs"] as Number).toLong(),
                    (args["endMs"] as Number).toLong(),
                    cancelled
                ) { progress -> emitProgress(opId, progress, done = false) }
                emitProgress(opId, 1.0, done = true)
            } catch (e: Exception) {
                emitProgress(opId, 0.0, done = true, error = e.message ?: "Transcode failed")
            } finally {
                cancelFlags.remove(opId)
            }
        }
    }

    private fun renderAudioProject(args: Map<*, *>, result: MethodChannel.Result) {
        val opId = args["opId"] as String
        val clips = (args["clips"] as? List<*>)?.mapIndexed { index, value ->
            value as? Map<*, *>
                ?: throw IllegalArgumentException("Editor clip $index is not a map")
        } ?: throw IllegalArgumentException("clips is required")
        val cancelled = AtomicBoolean(false)
        cancelFlags[opId] = cancelled
        mainHandler.post { result.success(null) }
        executor.execute {
            try {
                media.renderProject(
                    clips = clips,
                    destPath = args["destPath"] as String,
                    bitrateKbps = (args["bitrateKbps"] as Number).toInt(),
                    outputFormat = args["outputFormat"] as? String ?: "mp3",
                    outputSampleRate = (args["outputSampleRate"] as? Number)?.toInt(),
                    outputChannels = (args["outputChannels"] as? Number)?.toInt(),
                    cancelled = cancelled,
                ) { progress, stage ->
                    emitProgress(opId, progress, done = false, stage = stage)
                }
                emitProgress(opId, 1.0, done = true, stage = "done")
            } catch (e: Exception) {
                if (cancelled.get() || e is InterruptedException) {
                    Log.i(TAG, "Audio project render cancelled ($opId)")
                } else {
                    Log.e(
                        TAG,
                        "Audio project render failed ($opId, ${clips.size} clips)",
                        e,
                    )
                }
                emitProgress(
                    opId,
                    0.0,
                    done = true,
                    error = e.message ?: "Audio project render failed",
                    stage = if (cancelled.get()) "cancelled" else "failed",
                )
            } finally {
                cancelFlags.remove(opId)
            }
        }
    }

    private fun emitProgress(
        opId: String,
        fraction: Double,
        done: Boolean,
        error: String? = null,
        stage: String? = null
    ) {
        mainHandler.post {
            progressSink?.success(
                mapOf(
                    "opId" to opId,
                    "fraction" to fraction.coerceIn(0.0, 1.0),
                    "done" to done,
                    "error" to error,
                    "stage" to stage
                )
            )
        }
    }

    // ------------------------------------------------------- notifications

    private fun postNotification(args: Map<*, *>) {
        DriveTunerService.ensureChannel(this)
        val success = args["success"] as? Boolean ?: true
        val notification = NotificationCompat.Builder(this, DriveTunerService.CHANNEL_ID)
            .setContentTitle(args["title"] as String)
            .setContentText(args["text"] as String)
            .setSmallIcon(R.drawable.ic_stat_drivetuner)
            .setAutoCancel(true)
            .build()
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(System.currentTimeMillis().toInt(), notification)
        } catch (_: Exception) {}
    }

    // ---------------------------------------------------- activity results

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        when (requestCode) {
            REQ_TREE -> {
                val result = pendingTreePick ?: return
                pendingTreePick = null
                val uri = data?.data
                if (resultCode != RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                try {
                    val previousUri = persistedUri()
                    val takeFlags = data.flags and (
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        )
                    val requiredFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    if ((takeFlags and requiredFlags) != requiredFlags) {
                        throw SecurityException("Read and write access to the drive was not granted")
                    }
                    contentResolver.takePersistableUriPermission(
                        uri,
                        takeFlags
                    )
                    val info = driveInfo(uri)
                        ?: throw IllegalStateException("The selected drive is not accessible")
                    if (!prefs().edit().putString("driveUri", uri.toString()).commit()) {
                        throw IllegalStateException("Could not remember the selected drive")
                    }
                    if (previousUri != null && previousUri != uri) {
                        try {
                            contentResolver.releasePersistableUriPermission(
                                previousUri,
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                            )
                        } catch (_: Exception) {}
                    }
                    result.success(info)
                } catch (e: Exception) {
                    result.error("error", e.message ?: "Could not access the drive", null)
                }
            }
            REQ_AUDIO -> {
                val result = pendingAudioPick ?: return
                pendingAudioPick = null
                if (resultCode != RESULT_OK || data == null) {
                    result.success(emptyList<Map<String, Any?>>())
                    return
                }
                val uris = mutableListOf<Uri>()
                data.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri) }
                data.data?.let { if (uris.isEmpty()) uris.add(it) }
                val docs = uris.mapNotNull { uri ->
                    try {
                        val doc = DocumentFile.fromSingleUri(this, uri)
                        mapOf("uri" to uri.toString(), "name" to (doc?.name ?: "audio"), "size" to (doc?.length() ?: 0L))
                    } catch (_: Exception) { null }
                }
                result.success(docs)
            }
            REQ_IMAGE -> {
                val result = pendingImagePick ?: return
                pendingImagePick = null
                val uri = data?.data
                if (resultCode != RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                try {
                    val doc = DocumentFile.fromSingleUri(this, uri)
                    result.success(
                        mapOf(
                            "uri" to uri.toString(),
                            "name" to (doc?.name ?: "artwork"),
                            "size" to (doc?.length() ?: 0L),
                        )
                    )
                } catch (e: Exception) {
                    result.error("error", e.message ?: "Could not access the selected image", null)
                }
            }
            else -> super.onActivityResult(requestCode, resultCode, data)
        }
    }

    companion object {
        private const val TAG = "DriveTuner"
        private const val COPY_BUFFER_SIZE = 256 * 1024
        private const val COPY_PROGRESS_SHARE = 0.80
        private const val VERIFY_PROGRESS_SHARE = 0.19
        private const val PARTIAL_PREFIX = ".drivetuner-partial-"
        private const val REQ_TREE = 9001
        private const val REQ_AUDIO = 9002
        private const val REQ_NOTIFY = 9003
        private const val REQ_IMAGE = 9004
        private const val RELEASE_CERT_SHA256 =
            "348d31f5c48ab49ad7086fa324771ba1547ea6185862546699dc350cb565163c"
    }
}
