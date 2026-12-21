package com.example.alert_phone

import android.Manifest
import android.app.*
import android.content.*
import android.media.*
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.VibrationEffect
import android.os.Vibrator
import android.graphics.Color
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager

class MainActivity : FlutterActivity() {
    companion object {
        private var visibleActivity: java.lang.ref.WeakReference<MainActivity>? = null

        fun presentAlertWhenVisible(title: String, body: String, ids: ArrayList<String>) {
            val activity = visibleActivity?.get() ?: return
            activity.runOnUiThread {
                if (visibleActivity?.get() !== activity || activity.isFinishing || activity.isDestroyed) return@runOnUiThread
                activity.startActivity(Intent(activity, AlarmScreen::class.java)
                    .putExtra("title", title)
                    .putExtra("body", body)
                    .putExtra("count", ids.size)
                    .putStringArrayListExtra("stop_ids", ids))
            }
        }
    }

    override fun onResume() {
        super.onResume()
        visibleActivity = java.lang.ref.WeakReference(this)
    }

    override fun onPause() {
        if (visibleActivity?.get() === this) visibleActivity = null
        super.onPause()
    }
    private var notificationPermissionResult: MethodChannel.Result? = null
    private var previewPlayer: MediaPlayer? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        flutterEngine?.let {
            MethodChannel(it.dartExecutor.binaryMessenger, "alert/test")
                .invokeMethod("inviteReceived", intent.dataString)
            intent.data = null
        }
    }

    private fun notificationsEnabled(): Boolean {
        val manager = getSystemService(NotificationManager::class.java)
        val channel = if (Build.VERSION.SDK_INT >= 26) manager.getNotificationChannel("urgent_test") else null
        return manager.areNotificationsEnabled() && channel?.importance != NotificationManager.IMPORTANCE_NONE
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        if (!getSharedPreferences("acknowledgements", MODE_PRIVATE).getStringSet("pending", emptySet()).isNullOrEmpty()) {
            val request = OneTimeWorkRequestBuilder<AcknowledgementWorker>()
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
            WorkManager.getInstance(this).enqueueUniqueWork("alert-ack", ExistingWorkPolicy.APPEND_OR_REPLACE, request)
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "alert/test").setMethodCallHandler { call, result ->
            when (call.method) {
                "register" -> {
                    LocalRegistration.register(applicationContext) { id, error ->
                        runOnUiThread { if (error == null) result.success(id) else result.error("registration", error, null) }
                    }
                }
                "createKey" -> {
                    LocalRegistration.createKey(applicationContext) { key, error ->
                        runOnUiThread { if (error == null) result.success(key) else result.error("registration", error, null) }
                    }
                }
                "getProfile", "saveProfile", "memberDetails", "setTopicSound", "createTopic", "deleteTopic", "joinTopic", "createInvite", "redeemInvite", "previewInvite", "rotateTopic", "listTopics", "listMembers", "removeMember", "listKeys", "revokeKey" -> {
                    val topic = call.argument<String>("topic")
                    val value = call.argument<String>("value")
                    LocalRegistration.topicRequest(applicationContext, call.method, topic, value) { response, error ->
                        runOnUiThread { if (error == null) result.success(response) else result.error("topic", error, null) }
                    }
                }
                "notificationStatus" -> result.success(notificationsEnabled())
                "notificationReadiness" -> {
                    val manager = getSystemService(NotificationManager::class.java)
                    val channel = if (Build.VERSION.SDK_INT >= 26) manager.getNotificationChannel("urgent_test") else null
                    val audio = getSystemService(AUDIO_SERVICE) as AudioManager
                    val selected = getSharedPreferences("alarm", MODE_PRIVATE).getString("sound", null)
                    val uri = selected?.let(Uri::parse) ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                    val soundName = try {
                        RingtoneManager.getRingtone(this, uri)?.getTitle(this) ?: "Default alarm sound"
                    } catch (_: Exception) {
                        "Selected alert sound"
                    }
                    result.success(mapOf(
                        "notificationsEnabled" to manager.areNotificationsEnabled(),
                        "alertChannelEnabled" to (channel?.importance != NotificationManager.IMPORTANCE_NONE),
                        "fullScreenAllowed" to (Build.VERSION.SDK_INT < 34 || manager.canUseFullScreenIntent()),
                        "soundName" to soundName,
                        "alarmVolume" to audio.getStreamVolume(AudioManager.STREAM_ALARM),
                        "alarmVolumeMax" to audio.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                    ))
                }
                "onboardingSeen" -> {
                    val seen = getSharedPreferences("onboarding", MODE_PRIVATE).getBoolean("seen", false)
                    val registered = getSharedPreferences("identity", MODE_PRIVATE).contains("credential")
                    result.success(seen || registered)
                }
                "completeOnboarding" -> {
                    getSharedPreferences("onboarding", MODE_PRIVATE).edit().putBoolean("seen", true).apply()
                    result.success(null)
                }
                "inviteLink" -> {
                    result.success(intent?.dataString)
                    intent?.data = null
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= 33 && !notificationsEnabled()) {
                        notificationPermissionResult = result
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 10)
                    } else {
                        result.success(notificationsEnabled())
                    }
                }
                "notificationSettings" -> {
                    startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                    result.success(null)
                }
                "previewTopicSound" -> {
                    previewPlayer?.release()
                    previewPlayer = null
                    try {
                        val player = MediaPlayer.create(this, AlertSound.uri(this, call.argument<String>("soundId")))
                        if (player == null) {
                            result.error("sound", "Could not preview this sound.", null)
                        } else {
                            previewPlayer = player
                            player.setOnCompletionListener {
                                if (previewPlayer === it) previewPlayer = null
                                it.release()
                            }
                            player.start()
                            android.os.Handler(mainLooper).postDelayed({
                                if (previewPlayer === player) {
                                    previewPlayer = null
                                    player.release()
                                }
                            }, 3000)
                            result.success(null)
                        }
                    } catch (error: Exception) {
                        previewPlayer?.release()
                        previewPlayer = null
                        result.error("sound", "Could not preview this sound.", null)
                    }
                }
                "sound" -> {
                    val picker = Intent(RingtoneManager.ACTION_RINGTONE_PICKER)
                    picker.putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, RingtoneManager.TYPE_ALARM)
                    picker.putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                    startActivityForResult(picker, 11)
                    result.success(null)
                }
                "schedule" -> {
                    val alarms = getSystemService(ALARM_SERVICE) as AlarmManager
                    if (Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms()) {
                        startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName")))
                        result.error("permission", "Allow alarms and reminders, then tap Start test again.", null)
                    } else if (Build.VERSION.SDK_INT >= 34 && !getSystemService(NotificationManager::class.java).canUseFullScreenIntent()) {
                        startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName")))
                        result.error("permission", "Allow full-screen alerts, then tap Start test again.", null)
                    } else {
                        val trigger = PendingIntent.getBroadcast(this, 1, Intent(this, AlarmReceiver::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                        val show = PendingIntent.getActivity(this, 2, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
                        alarms.setAlarmClock(AlarmManager.AlarmClockInfo(System.currentTimeMillis() + 30000, show), trigger)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 10) {
            notificationPermissionResult?.success(notificationsEnabled())
            notificationPermissionResult = null
        }
    }

    override fun onDestroy() {
        previewPlayer?.release()
        previewPlayer = null
        super.onDestroy()
    }
    @Deprecated("Activity result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 11 && resultCode == RESULT_OK) {
            @Suppress("DEPRECATION")
            val uri = data?.getParcelableExtra<Uri>(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
            if (uri != null) getSharedPreferences("alarm", MODE_PRIVATE).edit().putString("sound", uri.toString()).apply()
        }
    }
}

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        context.startForegroundService(Intent(context, AlarmService::class.java))
    }
}

class AlarmScreen : Activity() {
    private var iconAnimation: android.animation.AnimatorSet? = null
    private val stopped = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { finish() }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        fun background(color: Int, radius: Int) = android.graphics.drawable.GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(radius).toFloat()
        }
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(28), dp(24), dp(28), dp(32))
            setBackgroundColor(Color.rgb(7, 13, 27))
        }
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, dp(48), 0, dp(24))
        }
        val icon = android.widget.ImageView(this).apply {
            setImageResource(android.R.drawable.ic_dialog_alert)
            setColorFilter(Color.rgb(181, 211, 255))
            setPadding(dp(26), dp(26), dp(26), dp(26))
            background = background(Color.rgb(24, 42, 66), 28)
            contentDescription = "Urgent alert"
        }
        content.addView(icon, LinearLayout.LayoutParams(dp(112), dp(112)))
        val scaleX = android.animation.ObjectAnimator.ofFloat(icon, "scaleX", 1f, 1.08f).apply {
            duration = 1000
            repeatCount = android.animation.ValueAnimator.INFINITE
            repeatMode = android.animation.ValueAnimator.REVERSE
        }
        val scaleY = android.animation.ObjectAnimator.ofFloat(icon, "scaleY", 1f, 1.08f).apply {
            duration = 1000
            repeatCount = android.animation.ValueAnimator.INFINITE
            repeatMode = android.animation.ValueAnimator.REVERSE
        }
        iconAnimation = android.animation.AnimatorSet().apply {
            playTogether(scaleX, scaleY)
            start()
        }
        content.addView(TextView(this).apply {
            text = "URGENT ALERT"
            textSize = 12f
            letterSpacing = 0.12f
            gravity = Gravity.CENTER
            setTextColor(Color.rgb(143, 180, 230))
            setPadding(0, dp(32), 0, dp(12))
        })
        content.addView(TextView(this).apply {
            text = intent.getStringExtra("title") ?: "Test alert"
            textSize = 28f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        content.addView(TextView(this).apply {
            text = intent.getStringExtra("body") ?: ""
            textSize = 17f
            gravity = Gravity.CENTER
            setTextColor(Color.rgb(188, 202, 222))
            setLineSpacing(dp(4).toFloat(), 1f)
            setPadding(0, dp(16), 0, 0)
        })
        val scroll = android.widget.ScrollView(this).apply {
            isFillViewport = true
            addView(content)
        }
        layout.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        layout.addView(Button(this).apply {
            text = if (intent.getIntExtra("count", 1) > 1) "Stop all" else "Stop alert"
            textSize = 16f
            isAllCaps = false
            setTextColor(Color.rgb(7, 13, 27))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = background(Color.rgb(184, 215, 255), 16)
            setOnClickListener {
                startService(Intent(this@AlarmScreen, AlarmService::class.java).setAction("stop:screen")
                    .putStringArrayListExtra("stop_ids", intent.getStringArrayListExtra("stop_ids")))
                finish()
            }
        }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(56)))
        setContentView(layout)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(stopped, IntentFilter("com.example.alert_phone.STOPPED"), RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(stopped, IntentFilter("com.example.alert_phone.STOPPED"))
        }
    }

    override fun onDestroy() {
        iconAnimation?.cancel()
        iconAnimation = null
        unregisterReceiver(stopped)
        super.onDestroy()
    }
}

class AlarmService : Service() {
    private var player: MediaPlayer? = null
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action?.startsWith("stop:") == true) {
            val activePrefs = getSharedPreferences("received_alerts", MODE_PRIVATE)
            val active = activePrefs.getStringSet("active", emptySet())?.toMutableSet() ?: mutableSetOf()
            val ids = (intent.getStringArrayListExtra("stop_ids") ?: arrayListOf()).filter { active.contains(it) }.toSet()
            if (ids.isNotEmpty()) {
                synchronized(AcknowledgementWorker::class.java) {
                    val prefs = getSharedPreferences("acknowledgements", MODE_PRIVATE)
                    val pending = prefs.getStringSet("pending", emptySet())?.toMutableSet() ?: mutableSetOf()
                    pending.addAll(ids)
                    prefs.edit().putStringSet("pending", pending).commit()
                    active.removeAll(ids)
                    activePrefs.edit().putStringSet("active", active).commit()
                }
                val request = OneTimeWorkRequestBuilder<AcknowledgementWorker>()
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
                WorkManager.getInstance(this).enqueueUniqueWork("alert-ack", ExistingWorkPolicy.APPEND_OR_REPLACE, request)
            }
            sendBroadcast(Intent("com.example.alert_phone.STOPPED").setPackage(packageName))
            if (active.isEmpty()) stopSelf()
            return START_NOT_STICKY
        }
        val alertId = intent?.getStringExtra("id")
        val seen = getSharedPreferences("received_alerts", MODE_PRIVATE)
        if (alertId != null && seen.contains(alertId)) {
            val active = seen.getStringSet("active", emptySet()) ?: emptySet()
            if (!active.contains(alertId) || player != null) {
                if (player == null) stopSelf()
                return START_NOT_STICKY
            }
        }
        val title = intent?.getStringExtra("title") ?: "Test alert"
        val body = intent?.getStringExtra("body") ?: "Tap Stop to silence the alarm"
        val activeIds = ArrayList(seen.getStringSet("active", emptySet()) ?: emptySet())
        if (alertId != null && !activeIds.contains(alertId)) activeIds.add(alertId)
        val activeCount = activeIds.size
        val channel = NotificationChannel("urgent_test", "Alarm test", NotificationManager.IMPORTANCE_HIGH)
        channel.setSound(null, null)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        val stop = PendingIntent.getService(this, 3, Intent(this, AlarmService::class.java).setAction("stop:${alertId ?: "test"}").putStringArrayListExtra("stop_ids", activeIds), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val fullScreen = PendingIntent.getActivity(this, 4, Intent(this, AlarmScreen::class.java).setAction("show:${alertId ?: "test"}").putExtra("title", title).putExtra("body", body).putExtra("count", activeCount).putStringArrayListExtra("stop_ids", activeIds).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, "urgent_test")
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle(title)
            .setContentText(body)
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_ALARM)
            .setContentIntent(fullScreen)
            .setFullScreenIntent(fullScreen, true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(Notification.Action.Builder(null, if (activeCount > 1) "Stop all ($activeCount)" else "Stop", stop).build())
            .build()
        startForeground(1, notification)
        if (alertId != null) {
            val active = seen.getStringSet("active", emptySet())?.toMutableSet() ?: mutableSetOf()
            active.add(alertId)
            seen.edit().putLong(alertId, System.currentTimeMillis()).putStringSet("active", active).commit()
        }
        MainActivity.presentAlertWhenVisible(title, body, activeIds)
        if (player == null) {
            val vibrator = getSystemService(VIBRATOR_SERVICE) as Vibrator
            if (vibrator.hasVibrator()) {
                vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 500, 500), 0))
            }
            val uri = AlertSound.uri(this, intent?.getStringExtra("sound_id"))
            try {
                player = MediaPlayer().apply {
                    setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
                    setDataSource(this@AlarmService, uri)
                    isLooping = true
                    prepare()
                    start()
                }
            } catch (e: Exception) {
                android.util.Log.e("AlarmTest", "Unable to play selected sound", e)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        (getSystemService(VIBRATOR_SERVICE) as Vibrator).cancel()
        player?.release()
        player = null
        super.onDestroy()
    }
}
