package com.ozilane.aluta

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.telecom.CallAudioState
import android.telecom.DisconnectCause
import android.telecom.PhoneAccount
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.FlutterInjector
import android.media.SoundPool
import android.media.AudioManager
import android.media.ToneGenerator
import android.media.AudioAttributes
import android.content.ContentValues
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

// Extends AudioServiceFragmentActivity (audio_service media buttons) which is a
// FlutterFragmentActivity (needed by local_auth's BiometricPrompt).
class MainActivity : AudioServiceFragmentActivity() {
    private val reliabilityChannel = "aluta/reliability"
    private val audioCaptureChannel = "aluta/audiocapture"
    private val telecomChannel = "aluta/telecom"
    private val connectedContactsChannel = "aluta/connected_contacts"
    private val downloadsChannel = "aluta/downloads"
    // Held while attachment downloads run (DownloadManager.dart → holdAwake),
    // so turning the screen off / the phone sleeping doesn't stall the
    // transfer: CPU stays up, Wi-Fi stays in full-performance mode.
    private var dlWake: android.os.PowerManager.WakeLock? = null
    private var dlWifi: android.net.wifi.WifiManager.WifiLock? = null
    private val keystrokeChannel = "aluta/keystroke"
    // Smooth motion: what the screen can do + asking for its fastest rate
    // (SmoothMotion.dart decides; many phones keep apps at 60 Hz otherwise).
    private val displayChannel = "aluta/display"
    private var keystrokeSoundPool: SoundPool? = null
    private val keystrokeSoundIds = HashMap<String, Int>()

    // Channel for the "Connected apps" (ContactsContract) integration, plus a
    // stash for an action tapped from the system Contacts app before Dart is
    // listening (cold start) — consumed via "consumePendingAction".
    private var contactsMc: MethodChannel? = null
    private var pendingContactAction: HashMap<String, String>? = null

    // MediaProjection consent → internal audio capture ("identify song").
    private val reqCapture = 7331
    private var captureResult: MethodChannel.Result? = null
    private var captureDurationMs = 9000

    // Channel for pushing telecom events (car/BT answer/end) up to Dart.
    private var telecomMc: MethodChannel? = null
    // The caller's ringback ("tuuu… tuuu…") while the friend's phone rings —
    // the phone's own standard tone on the call audio stream, like a real call.
    private var ringback: ToneGenerator? = null

    // "Call ended": three short beeps on the call stream, like a phone.
    private fun playEndTone() {
        try {
            setRingback(false)
            val tg = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 80)
            val h = android.os.Handler(android.os.Looper.getMainLooper())
            for (i in 0..2) {
                h.postDelayed({
                    try { tg.startTone(ToneGenerator.TONE_PROP_BEEP, 160) } catch (e: Exception) {}
                }, (i * 300).toLong())
            }
            h.postDelayed({ try { tg.release() } catch (e: Exception) {} }, 1200)
        } catch (e: Exception) {
        }
    }

    private fun setRingback(on: Boolean) {
        try {
            if (on) {
                if (ringback == null) {
                    ringback = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 85)
                }
                ringback?.startTone(ToneGenerator.TONE_SUP_RINGTONE)
            } else {
                ringback?.stopTone()
                ringback?.release()
                ringback = null
            }
        } catch (e: Exception) {
            ringback = null
        }
    }

    // OEM "Autostart" / "Auto-launch" screens. Component names differ per
    // manufacturer (and ROM version), so we try each until one resolves.
    private val autoStartComponents = listOf(
        ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
        ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
        ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"),
        ComponentName("com.oppo.safe", "com.oppo.safe.permission.startup.StartupAppListActivity"),
        ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
        ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
        ComponentName("com.letv.android.letvsafe", "com.letv.android.letvsafe.AutobootManageActivity"),
        ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
        ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity"),
        ComponentName("com.asus.mobilemanager", "com.asus.mobilemanager.entry.FunctionActivity"),
        ComponentName("com.transsion.phonemanager", "com.itel.autobootmanager.activity.AutoBootMgrActivity")
    )

    /** What the screen and phone can do, for SmoothMotion's choice. */
    private fun displayInfo(): HashMap<String, Any> {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
        val mem = android.app.ActivityManager.MemoryInfo()
        am.getMemoryInfo(mem)
        val pm = getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
        @Suppress("DEPRECATION")
        val disp = if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay
        val rates = ArrayList<Double>()
        disp?.supportedModes?.forEach { m ->
            val r = m.refreshRate.toDouble()
            if (rates.none { kotlin.math.abs(it - r) < 0.5 }) rates.add(r)
        }
        return hashMapOf(
            "rates" to rates,
            "current" to (disp?.refreshRate?.toDouble() ?: 60.0),
            "lowRam" to am.isLowRamDevice,
            "ramMb" to (mem.totalMem / (1024 * 1024)),
            "cores" to Runtime.getRuntime().availableProcessors(),
            "powerSave" to pm.isPowerSaveMode,
            "thermal" to (if (Build.VERSION.SDK_INT >= 29) pm.currentThermalStatus else 0),
        )
    }

    /** Ask for the mode with this screen's resolution and the refresh rate
     *  closest to [hz] (0 = let the system choose again). */
    private fun setRefreshRate(hz: Float): Boolean {
        @Suppress("DEPRECATION")
        val disp = (if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay)
            ?: return false
        val cur = disp.mode
        val attrs = window.attributes
        if (hz <= 0f) {
            attrs.preferredDisplayModeId = 0
            if (Build.VERSION.SDK_INT >= 30) attrs.preferredRefreshRate = 0f
        } else {
            val best = disp.supportedModes
                .filter { it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight }
                .minByOrNull { kotlin.math.abs(it.refreshRate - hz) } ?: return false
            attrs.preferredDisplayModeId = best.modeId
            attrs.preferredRefreshRate = best.refreshRate
        }
        window.attributes = attrs
        return true
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Wallet Diary: "Scan receipt" and statement PDFs, read on this phone.
        ReceiptReader.register(flutterEngine, this)
        // "Has the music library / address book changed?" — asked of Android.
        LibraryChanges.register(flutterEngine, this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, reliabilityChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canUseFullScreenIntent" -> result.success(canUseFullScreenIntent())
                    "manufacturer" -> result.success(Build.MANUFACTURER ?: "")
                    "openAutostartSettings" -> result.success(openAutostart())
                    "openPopupPermissionSettings" -> result.success(openPopupPermission())
                    "openAppDetailsSettings" -> { openAppDetails(); result.success(true) }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, displayChannel)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "info" -> result.success(displayInfo())
                        "setRate" -> {
                            result.success(setRefreshRate((call.argument<Double>("hz") ?: 0.0).toFloat()))
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.success(null)
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, audioCaptureChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isSupported" ->
                        result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                    "capture" ->
                        startInternalCapture(call.argument<Int>("durationMs") ?: 9000, result)
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, downloadsChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // The device's API level, so Dart can request the legacy
                    // storage permission only on Android 9 and below.
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    // The update: Android's installer opened on the APK
                    // directly (when the file opener plugin can't).
                    "installApk" -> {
                        try {
                            val f = File(call.argument<String>("path") ?: "")
                            if (!f.exists()) {
                                result.error("missing", "the update file is gone", null)
                            } else {
                                val uri = androidx.core.content.FileProvider.getUriForFile(
                                    this, "$packageName.updates", f)
                                val i = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(i)
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            result.error("install", e.javaClass.simpleName + ": " + (e.message ?: ""), null)
                        }
                    }
                    // The update card: room for the download + the install?
                    "freeBytes" -> {
                        try {
                            val p = call.argument<String>("path") ?: cacheDir.path
                            result.success(android.os.StatFs(p).availableBytes)
                        } catch (_: Exception) {
                            result.success(-1L)
                        }
                    }
                    "lastSavedRef" -> result.success(lastSavedRef)
                    "refExists" -> {
                        val ref = call.argument<String>("ref") ?: ""
                        Thread {
                            val ok = try {
                                refExists(ref)
                            } catch (_: SecurityException) {
                                true // can't tell → never claim it's gone
                            } catch (_: Exception) {
                                true
                            }
                            runOnUiThread { result.success(ok) }
                        }.start()
                    }
                    // Quiet overnight update: only on Wi-Fi + charging.
                    "power" -> {
                        try {
                            val bm = getSystemService(Context.BATTERY_SERVICE)
                                as android.os.BatteryManager
                            result.success(mapOf(
                                "charging" to bm.isCharging,
                                "level" to bm.getIntProperty(
                                    android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)))
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    // Secret hearts: block screenshots + the recents thumbnail
                    // while a heart / love letter is open (HeartLock.dart).
                    "setSecure" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        runOnUiThread {
                            try {
                                if (on) {
                                    window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
                                } else {
                                    window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
                                }
                            } catch (_: Exception) {}
                        }
                        result.success(null)
                    }
                    "holdAwake" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        try {
                            holdAwake(on)
                        } catch (_: Exception) {}
                        result.success(null)
                    }
                    // Write a file straight into the public Downloads folder
                    // (no "Save to" picker). Heavy I/O runs off the main thread.
                    "saveToDownloads" -> {
                        val srcPath = call.argument<String>("srcPath")
                        val fileName = call.argument<String>("fileName") ?: "aluta_file"
                        val mime = call.argument<String>("mimeType")
                        Thread {
                            val saved = try {
                                saveToDownloads(srcPath, fileName, mime)
                            } catch (e: Exception) {
                                null
                            }
                            runOnUiThread { result.success(saved) }
                        }.start()
                    }
                    // Read a song/media file Dart's File() can't open (Android
                    // 10 scoped storage, some EMUI/OEM builds): find it in
                    // MediaStore by its path and read it through the
                    // ContentResolver. Also accepts a content:// uri.
                    // A downloaded free song → Music/Aluta, indexed by the
                    // media library so the playlist (and other apps) see it.
                    // Returns the song's file path, or null.
                    "saveToMusic" -> {
                        val srcPath = call.argument<String>("srcPath")
                        val fileName = call.argument<String>("fileName") ?: "aluta_song.mp3"
                        Thread {
                            val saved = try {
                                saveToMusic(srcPath, fileName)
                            } catch (e: Exception) {
                                null
                            }
                            runOnUiThread { result.success(saved) }
                        }.start()
                    }
                    // Synced lyrics → Documents/Aluta Lyrics/<song>.lrc (the
                    // song's own folder usually isn't writable on Android 10+).
                    "saveLyrics" -> {
                        val fileName = call.argument<String>("fileName") ?: "lyrics.lrc"
                        val text = call.argument<String>("text") ?: ""
                        Thread {
                            val ok = try {
                                saveLyricsFile(fileName, text)
                            } catch (e: Exception) {
                                false
                            }
                            runOnUiThread { result.success(ok) }
                        }.start()
                    }
                    // Loudness of the whole song + its voice band per 100 ms
                    // (VocalProfile) — lyrics find where the singing starts.
                    "vocalProfile" -> {
                        val p = call.argument<String>("path")
                        Thread {
                            // Low priority: never compete with playback / UI.
                            android.os.Process.setThreadPriority(
                                android.os.Process.THREAD_PRIORITY_BACKGROUND)
                            val prof = try {
                                if (p.isNullOrEmpty()) null
                                else if (p.startsWith("content://"))
                                    VocalProfile.analyze(this, Uri.parse(p), null)
                                else VocalProfile.analyze(this, null, p)
                                    ?: mediaUriForPath(p)?.let {
                                        VocalProfile.analyze(this, it, null)
                                    }
                            } catch (e: Throwable) {
                                null
                            }
                            runOnUiThread { result.success(prof) }
                        }.start()
                    }
                    "readMedia" -> {
                        val p = call.argument<String>("path")
                        Thread {
                            val bytes = try {
                                readMedia(p)
                            } catch (e: Throwable) {
                                null
                            }
                            runOnUiThread { result.success(bytes) }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }

        val tmc = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, telecomChannel)
        telecomMc = tmc
        tmc.setMethodCallHandler { call, result -> handleTelecom(call, result) }
        // Forward system-driven call events (answer/end from the car / Bluetooth
        // device, mute changes) up to the Dart call engine.
        CallRegistry.listener = { event, callId, muted ->
            telecomMc?.invokeMethod(
                event, mapOf("callId" to callId, "muted" to muted)
            )
        }

        val cmc = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, connectedContactsChannel)
        contactsMc = cmc
        cmc.setMethodCallHandler { call, result ->
            when (call.method) {
                // ContactsContract reads/writes (queries + applyBatch) can be
                // slow — and on some OEMs (notably MIUI) can block for seconds or
                // stall on a permission gate. Run them OFF the main thread, or the
                // whole app ANRs ("Aluta is not responding") and audio playback
                // stalls with it. Results are posted back on the UI thread.
                "ensureAccount" -> Thread {
                    val ok = ConnectedContacts.ensureAccount(this)
                    runOnUiThread { result.success(ok) }
                }.start()
                "sync" -> {
                    @Suppress("UNCHECKED_CAST")
                    val list = (call.argument<List<Map<String, Any?>>>("matches")
                        ?: emptyList())
                    Thread {
                        val ok = ConnectedContacts.sync(this, list)
                        runOnUiThread { result.success(ok) }
                    }.start()
                }
                "clear" -> Thread {
                    ConnectedContacts.clearAll(this)
                    runOnUiThread { result.success(true) }
                }.start()
                "consumePendingAction" -> {
                    val p = pendingContactAction
                    pendingContactAction = null
                    result.success(p)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, keystrokeChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Build the SoundPool and preload the two tick sounds.
                    "load" -> result.success(ensureKeystrokePool())
                    // Fire a tick. SoundPool.play is a cheap, fire-and-forget
                    // native call that mixes overlapping streams itself and never
                    // takes audio focus, so fast typing can't jam the UI and the
                    // music keeps playing underneath.
                    "play" -> {
                        val sp = keystrokeSoundPool
                        val id = keystrokeSoundIds[call.argument<String>("which")] ?: 0
                        if (sp != null && id != 0) {
                            sp.play(id, 0.7f, 0.7f, 0, 0, 1.0f)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // If the app was cold-launched by tapping an Aluta row in the Contacts
        // app, stash that action for Dart to pick up via consumePendingAction.
        handleContactIntent(intent, deliver = false)
    }

    // ── Keystroke tick sounds (native SoundPool) ───────────────────────────
    // SoundPool is purpose-built for short, frequent UI sounds: play() returns
    // immediately and overlapping streams mix natively, so rapid typing never
    // backs up the way a general audio player's per-keystroke calls did.
    private fun ensureKeystrokePool(): Boolean {
        if (keystrokeSoundPool != null) return true
        return try {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val sp = SoundPool.Builder()
                .setMaxStreams(6)
                .setAudioAttributes(attrs)
                .build()
            keystrokeSoundIds["type"] = loadAssetSound(sp, "assets/sounds/type.wav")
            keystrokeSoundIds["delete"] = loadAssetSound(sp, "assets/sounds/delete.wav")
            keystrokeSoundIds["sent"] = loadAssetSound(sp, "assets/sounds/sent.wav")
            keystrokeSoundIds["received"] = loadAssetSound(sp, "assets/sounds/received.wav")
            keystrokeSoundPool = sp
            true
        } catch (e: Exception) {
            keystrokeSoundPool = null
            false
        }
    }

    // Copy a Flutter asset to a cache file (assets can be stored compressed in
    // the APK, so a direct file descriptor isn't guaranteed; a real file always
    // loads), then hand it to SoundPool.
    private fun loadAssetSound(sp: SoundPool, assetPath: String): Int {
        val key = FlutterInjector.instance().flutterLoader()
            .getLookupKeyForAsset(assetPath)
        val outFile = File(cacheDir, "ks_" + assetPath.substringAfterLast('/'))
        assets.open(key).use { input ->
            FileOutputStream(outFile).use { output -> input.copyTo(output) }
        }
        return sp.load(outFile.absolutePath, 1)
    }

    override fun onDestroy() {
        setRingback(false)
        keystrokeSoundPool?.release()
        keystrokeSoundPool = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // Tap on the ongoing-call notification → show the call screen.
        if (intent.action == "com.ozilane.aluta.OPEN_CALL") {
            telecomMc?.invokeMethod("openCall", mapOf("callId" to "dm_ongoing"))
        }
        // App already running → deliver straight to Dart.
        handleContactIntent(intent, deliver = true)
    }

    // Turn an ACTION_VIEW on one of Aluta's custom contact mimetypes into a
    // routing payload {action, number, userId}; deliver it now (warm) or stash
    // it for consumePendingAction (cold start).
    private fun handleContactIntent(intent: Intent?, deliver: Boolean) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return
        val type = intent.type ?: return
        if (type != ConnectedContacts.MIME_CALL && type != ConnectedContacts.MIME_MESSAGE) return
        val uri = intent.data ?: return
        val payload = ConnectedContacts.readAction(this, uri) ?: return
        val mc = contactsMc
        if (deliver && mc != null) {
            mc.invokeMethod("onAction", payload)
        } else {
            pendingContactAction = payload
        }
    }

    // ── Telecom (self-managed calls: car / Bluetooth answer-hangup) ──────────

    private fun handleTelecom(
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result
    ) {
        when (call.method) {
            "isSupported" ->
                result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            "register" -> result.success(registerTelecom())
            "reportIncoming" -> result.success(
                reportIncoming(
                    call.argument<String>("callId") ?: "",
                    call.argument<String>("name") ?: "Ozily"
                )
            )
            "startOutgoing" -> result.success(
                startOutgoing(
                    call.argument<String>("callId") ?: "",
                    call.argument<String>("name") ?: "Ozily"
                )
            )
            "ringback" -> {
                setRingback(call.argument<Boolean>("on") == true)
                result.success(true)
            }
            "endTone" -> {
                playEndTone()
                result.success(true)
            }
            // Ongoing-call notification service (see AlutaCallFgService).
            "ongoingStart", "ongoingUpdate" -> {
                try {
                    val i = Intent(this, AlutaCallFgService::class.java)
                        .putExtra(AlutaCallFgService.EXTRA_NAME, call.argument<String>("name") ?: "Ozily call")
                        .putExtra(AlutaCallFgService.EXTRA_SINCE,
                            (call.argument<Number>("since") ?: System.currentTimeMillis()).toLong())
                        .putExtra(AlutaCallFgService.EXTRA_MUTED, call.argument<Boolean>("muted") == true)
                        .putExtra(AlutaCallFgService.EXTRA_SPEAKER, call.argument<Boolean>("speaker") == true)
                    if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "ongoingStop" -> {
                try {
                    stopService(Intent(this, AlutaCallFgService::class.java))
                } catch (e: Exception) {
                }
                result.success(true)
            }
            // Answered from the banner: tuck Aluta away once the call is up.
            "moveToBack" -> {
                result.success(moveTaskToBack(true))
            }
            "setActive" -> {
                CallRegistry.get(call.argument<String>("callId") ?: "")?.setActive()
                result.success(true)
            }
            "endCall" -> {
                CallRegistry.get(call.argument<String>("callId") ?: "")
                    ?.close(DisconnectCause.LOCAL)
                result.success(true)
            }
            // The call is over: hand the audio back to music. WebRTC leaves
            // the phone in "communication" mode (mono, voice-processed, a
            // Bluetooth headset on its hands-free link) — songs afterwards
            // played flat with no stereo. Back to normal media audio.
            "resetAudioAfterCall" -> {
                try {
                    val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    if (Build.VERSION.SDK_INT >= 31) {
                        try { am.clearCommunicationDevice() } catch (_: Exception) {}
                    }
                    @Suppress("DEPRECATION")
                    try {
                        if (am.isBluetoothScoOn) {
                            am.stopBluetoothSco()
                            am.isBluetoothScoOn = false
                        }
                    } catch (_: Exception) {}
                    @Suppress("DEPRECATION")
                    try { am.isSpeakerphoneOn = false } catch (_: Exception) {}
                    try { am.mode = AudioManager.MODE_NORMAL } catch (_: Exception) {}
                } catch (_: Exception) {}
                result.success(true)
            }
            "setAudioRoute" -> {
                val id = call.argument<String>("callId") ?: ""
                val route = call.argument<Int>("route") ?: CallAudioState.ROUTE_EARPIECE
                try {
                    CallRegistry.get(id)?.setAudioRoute(route)
                } catch (_: Exception) {}
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun telecomHandle(): PhoneAccountHandle =
        PhoneAccountHandle(ComponentName(this, AlutaConnectionService::class.java), "aluta_voice")

    private fun registerTelecom(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            val tm = getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val account = PhoneAccount.builder(telecomHandle(), "Ozily")
                .setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED)
                .build()
            tm.registerPhoneAccount(account)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun reportIncoming(callId: String, name: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || callId.isEmpty()) return false
        return try {
            val tm = getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val app = Bundle().apply {
                putString(AlutaConnectionService.EXTRA_CALL_ID, callId)
                putString(AlutaConnectionService.EXTRA_CALLER_NAME, name)
            }
            val extras = Bundle().apply {
                putBundle(TelecomManager.EXTRA_INCOMING_CALL_EXTRAS, app)
            }
            tm.addNewIncomingCall(telecomHandle(), extras)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun startOutgoing(callId: String, name: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || callId.isEmpty()) return false
        return try {
            val tm = getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val app = Bundle().apply {
                putString(AlutaConnectionService.EXTRA_CALL_ID, callId)
                putString(AlutaConnectionService.EXTRA_CALLER_NAME, name)
            }
            val extras = Bundle().apply {
                putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, telecomHandle())
                putBundle(TelecomManager.EXTRA_OUTGOING_CALL_EXTRAS, app)
            }
            val uri = Uri.fromParts(PhoneAccount.SCHEME_SIP, "aluta", null)
            tm.placeCall(uri, extras)
            true
        } catch (e: SecurityException) {
            false
        } catch (e: Exception) {
            false
        }
    }

    // ── Internal audio capture ("identify song" → "from this phone") ─────────

    private fun startInternalCapture(durationMs: Int, result: MethodChannel.Result) {
        // Playback capture needs Android 10+.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(null)
            return
        }
        // One capture at a time.
        if (captureResult != null) {
            result.success(null)
            return
        }
        captureResult = result
        captureDurationMs = durationMs
        try {
            val mpm =
                getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            // On Android 14+ the consent dialog defaults to "Share one app",
            // which scopes AUDIO capture to a single app — so unless the user
            // picks the exact app that's playing, we capture silence. Requesting
            // the default display up front makes the picker default to "Entire
            // screen", and playback capture then covers ALL device audio.
            val intent = if (Build.VERSION.SDK_INT >= 34) {
                mpm.createScreenCaptureIntent(
                    MediaProjectionConfig.createConfigForDefaultDisplay()
                )
            } else {
                mpm.createScreenCaptureIntent()
            }
            startActivityForResult(intent, reqCapture)
        } catch (e: Exception) {
            captureResult = null
            result.success(null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != reqCapture) return
        val res = captureResult
        captureResult = null
        if (res == null) return
        // Denied / cancelled.
        if (resultCode != RESULT_OK || data == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            res.success(null)
            return
        }
        val output = File(cacheDir, "aluta_cap_${System.currentTimeMillis()}.wav").absolutePath
        // The service reports the finished WAV path (or null) here.
        AudioCaptureService.onDone = { path -> runOnUiThread { res.success(path) } }
        val svc = Intent(this, AudioCaptureService::class.java).apply {
            putExtra(AudioCaptureService.EXTRA_CODE, resultCode)
            putExtra(AudioCaptureService.EXTRA_DATA, data)
            putExtra(AudioCaptureService.EXTRA_DURATION, captureDurationMs)
            putExtra(AudioCaptureService.EXTRA_OUTPUT, output)
        }
        try {
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(svc) else startService(svc)
        } catch (e: Exception) {
            AudioCaptureService.onDone = null
            res.success(null)
        }
    }

    // ── Save straight into the public Downloads folder ───────────────────────

    // Streams [srcPath] into the device's Downloads directory and returns a
    // human-readable location ("Download/<name>") on success, else null.
    // Uses MediaStore on Android 10+ (scoped storage, no permission needed) and
    // a direct file write on Android 9 and below.
    private fun saveToMusic(srcPath: String?, fileName: String): String? {
        if (srcPath == null) return null
        val src = File(srcPath)
        if (!src.exists()) return null
        val safeName = fileName.ifBlank { "aluta_song.mp3" }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Audio.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Audio.Media.MIME_TYPE, "audio/mpeg")
                put(MediaStore.Audio.Media.RELATIVE_PATH,
                    Environment.DIRECTORY_MUSIC + "/Aluta")
                put(MediaStore.Audio.Media.IS_MUSIC, 1)
                put(MediaStore.Audio.Media.IS_PENDING, 1)
            }
            val collection =
                MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = resolver.insert(collection, values) ?: return null
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(src).use { input -> input.copyTo(out) }
                } ?: run {
                    resolver.delete(uri, null, null)
                    return null
                }
            } catch (e: Exception) {
                try { resolver.delete(uri, null, null) } catch (_: Exception) {}
                return null
            }
            resolver.update(uri,
                ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) },
                null, null)
            @Suppress("DEPRECATION")
            val dataCol = MediaStore.MediaColumns.DATA
            resolver.query(uri, arrayOf(dataCol), null, null, null)?.use { c ->
                if (c.moveToFirst()) return c.getString(0)
            }
            return null
        }
        @Suppress("DEPRECATION")
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC),
            "Aluta")
        if (!dir.exists()) dir.mkdirs()
        val dest = uniqueFile(dir, safeName)
        FileInputStream(src).use { input ->
            FileOutputStream(dest).use { out -> input.copyTo(out) }
        }
        android.media.MediaScannerConnection.scanFile(
            this, arrayOf(dest.absolutePath), arrayOf("audio/mpeg"), null)
        return dest.absolutePath
    }

    private fun saveLyricsFile(fileName: String, text: String): Boolean {
        val bytes = text.toByteArray(Charsets.UTF_8)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val rel = Environment.DIRECTORY_DOCUMENTS + "/Aluta Lyrics/"
            val collection = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            // Same song synced again → overwrite its file instead of "name (1)".
            var uri: Uri? = null
            resolver.query(
                collection, arrayOf(MediaStore.MediaColumns._ID),
                "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} = ?",
                arrayOf(fileName, rel), null
            )?.use { c ->
                if (c.moveToFirst()) {
                    uri = android.content.ContentUris.withAppendedId(collection, c.getLong(0))
                }
            }
            if (uri == null) {
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                    put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
                    put(MediaStore.MediaColumns.RELATIVE_PATH, rel)
                }
                uri = resolver.insert(collection, values) ?: return false
            }
            resolver.openOutputStream(uri!!, "wt")?.use { it.write(bytes) } ?: return false
            return true
        }
        @Suppress("DEPRECATION")
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS),
            "Aluta Lyrics")
        if (!dir.exists()) dir.mkdirs()
        File(dir, fileName).writeBytes(bytes)
        return true
    }

    /** Bytes of [path] via MediaStore (or a content:// uri), or null. */
    private fun readMedia(path: String?): ByteArray? {
        if (path.isNullOrEmpty()) return null
        val uri: Uri? = if (path.startsWith("content://")) {
            Uri.parse(path)
        } else {
            mediaUriForPath(path)
        }
        if (uri != null) {
            contentResolver.openInputStream(uri)?.use { return it.readBytes() }
        }
        // Last try: a plain native read (some OEMs allow it where Dart's
        // File() was refused).
        val f = File(path)
        return if (f.canRead()) FileInputStream(f).use { it.readBytes() } else null
    }

    private fun mediaUriForPath(path: String): Uri? {
        val tables = mutableListOf(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
        )
        tables.add(MediaStore.Files.getContentUri("external"))
        @Suppress("DEPRECATION")
        val dataCol = MediaStore.MediaColumns.DATA
        for (t in tables) {
            try {
                contentResolver.query(
                    t, arrayOf(MediaStore.MediaColumns._ID),
                    "$dataCol = ?", arrayOf(path), null
                )?.use { c ->
                    if (c.moveToFirst()) {
                        return android.content.ContentUris.withAppendedId(t, c.getLong(0))
                    }
                }
            } catch (_: Exception) {}
        }
        return null
    }

    private fun saveToDownloads(srcPath: String?, fileName: String, mime: String?): String? {
        if (srcPath == null) return null
        val src = File(srcPath)
        if (!src.exists()) return null
        val safeName = fileName.ifBlank { "aluta_file" }
        val resolvedMime = mime ?: guessMime(safeName)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                if (resolvedMime != null) put(MediaStore.Downloads.MIME_TYPE, resolvedMime)
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val collection =
                MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            // MediaStore auto-dedups the display name ("name (1).ext") when one
            // already exists in Downloads, so no manual uniquing is needed here.
            val uri = resolver.insert(collection, values) ?: return null
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(src).use { input -> input.copyTo(out) }
                } ?: run {
                    resolver.delete(uri, null, null)
                    return null
                }
            } catch (e: Exception) {
                try { resolver.delete(uri, null, null) } catch (_: Exception) {}
                return null
            }
            val done = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
            resolver.update(uri, done, null, null)
            lastSavedRef = uri.toString()
            return "Download/$safeName"
        }

        // Android 9 and below: write directly into the public Downloads dir.
        @Suppress("DEPRECATION")
        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        if (!dir.exists()) dir.mkdirs()
        val dest = uniqueFile(dir, safeName)
        FileInputStream(src).use { input ->
            FileOutputStream(dest).use { out -> input.copyTo(out) }
        }
        lastSavedRef = dest.absolutePath
        return dest.absolutePath
    }

    // Where the last saveToDownloads landed (content uri / path): the chat
    // remembers it so a saved file's download arrow can come back if the
    // file is later deleted from the phone.
    @Volatile private var lastSavedRef: String? = null

    private fun refExists(ref: String): Boolean {
        if (ref.startsWith("content://")) {
            return contentResolver.query(
                Uri.parse(ref), arrayOf(MediaStore.MediaColumns._ID), null, null, null
            )?.use { it.count > 0 } ?: false
        }
        return File(ref).exists()
    }

    // "name.ext" → "name (1).ext", "name (2).ext" … until a free name is found.
    private fun uniqueFile(dir: File, fileName: String): File {
        var candidate = File(dir, fileName)
        if (!candidate.exists()) return candidate
        val dot = fileName.lastIndexOf('.')
        val base = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var i = 1
        while (candidate.exists()) {
            candidate = File(dir, "$base ($i)$ext")
            i++
        }
        return candidate
    }

    private fun guessMime(name: String): String {
        val n = name.lowercase()
        return when {
            n.endsWith(".apk") -> "application/vnd.android.package-archive"
            n.endsWith(".mp3") -> "audio/mpeg"
            n.endsWith(".m4a") || n.endsWith(".aac") -> "audio/aac"
            n.endsWith(".wav") -> "audio/wav"
            n.endsWith(".ogg") -> "audio/ogg"
            n.endsWith(".flac") -> "audio/flac"
            n.endsWith(".mp4") -> "video/mp4"
            n.endsWith(".mov") -> "video/quicktime"
            n.endsWith(".jpg") || n.endsWith(".jpeg") -> "image/jpeg"
            n.endsWith(".png") -> "image/png"
            n.endsWith(".gif") -> "image/gif"
            n.endsWith(".webp") -> "image/webp"
            n.endsWith(".pdf") -> "application/pdf"
            n.endsWith(".zip") -> "application/zip"
            n.endsWith(".txt") -> "text/plain"
            n.endsWith(".doc") -> "application/msword"
            n.endsWith(".docx") ->
                "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            else -> "application/octet-stream"
        }
    }

    private fun canUseFullScreenIntent(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return true
        val nm = getSystemService(NotificationManager::class.java)
        return nm?.canUseFullScreenIntent() ?: true
    }

    // Try each OEM Autostart screen; returns true if one opened, else falls
    // back to the app details page.
    private fun openAutostart(): Boolean {
        for (cn in autoStartComponents) {
            try {
                val intent = Intent().setComponent(cn).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY) != null) {
                    startActivity(intent)
                    return true
                }
            } catch (_: Exception) {}
        }
        openAppDetails()
        return false
    }

    // MIUI "Other permissions" holds "Display pop-up windows while running in
    // the background". Elsewhere this falls back to the app details page.
    private fun openPopupPermission(): Boolean {
        try {
            val intent = Intent("miui.intent.action.APP_PERM_EDITOR").apply {
                setClassName("com.miui.securitycenter", "com.miui.permcenter.permissions.PermissionsEditorActivity")
                putExtra("extra_pkgname", packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY) != null) {
                startActivity(intent)
                return true
            }
        } catch (_: Exception) {}
        openAppDetails()
        return false
    }

    private fun openAppDetails() {
        try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } catch (_: Exception) {}
    }

    private fun holdAwake(on: Boolean) {
        if (on) {
            if (dlWake?.isHeld != true) {
                val pm = getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
                dlWake = pm.newWakeLock(
                    android.os.PowerManager.PARTIAL_WAKE_LOCK, "aluta:download"
                ).apply {
                    setReferenceCounted(false)
                    acquire(60 * 60 * 1000L) // safety cap: 1 hour
                }
            }
            if (dlWifi?.isHeld != true) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE)
                    as android.net.wifi.WifiManager
                @Suppress("DEPRECATION")
                dlWifi = wm.createWifiLock(
                    android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "aluta:download"
                ).apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }
        } else {
            try { if (dlWake?.isHeld == true) dlWake?.release() } catch (_: Exception) {}
            try { if (dlWifi?.isHeld == true) dlWifi?.release() } catch (_: Exception) {}
            dlWake = null
            dlWifi = null
        }
    }
}
