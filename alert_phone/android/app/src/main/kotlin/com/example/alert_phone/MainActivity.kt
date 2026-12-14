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
    private var notificationPermissionResult: MethodChannel.Result? = null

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
                "createTopic", "deleteTopic", "joinTopic", "createInvite", "redeemInvite", "previewInvite", "rotateTopic", "listTopics", "listMembers", "removeMember", "listKeys", "revokeKey" -> {
                    val topic = call.argument<String>("topic")
                    val value = call.argument<String>("value")
                    LocalRegistration.topicRequest(applicationContext, call.method, topic, value) { response, error ->
                        runOnUiThread { if (error == null) result.success(response) else result.error("topic", error, null) }
                    }
                }
                "notificationStatus" -> result.success(notificationsEnabled())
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
    private val stopped = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { finish() }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(48, 48, 48, 48)
            setBackgroundColor(Color.rgb(16, 18, 25))
        }
        layout.addView(TextView(this).apply {
            text = "⚠"
            textSize = 100f
            gravity = Gravity.CENTER
            setTextColor(Color.rgb(255, 190, 92))
            animate().scaleX(1.12f).scaleY(1.12f).setDuration(800)
                .setInterpolator(android.view.animation.AccelerateDecelerateInterpolator())
                .setListener(object : android.animation.AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: android.animation.Animator) {
                        animate().scaleX(if (scaleX > 1f) 1f else 1.12f)
                            .scaleY(if (scaleY > 1f) 1f else 1.12f).setDuration(800).start()
                    }
                }).start()
        })
        layout.addView(TextView(this).apply {
            text = intent.getStringExtra("title") ?: "Test alert"
            textSize = 32f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
        })
        layout.addView(TextView(this).apply {
            text = intent.getStringExtra("body") ?: ""
            textSize = 18f
            gravity = Gravity.CENTER
            setTextColor(Color.LTGRAY)
        })
        layout.addView(Button(this).apply {
            text = if (intent.getIntExtra("count", 1) > 1) "Stop all" else "Stop"
            setOnClickListener {
                startService(Intent(this@AlarmScreen, AlarmService::class.java).setAction("stop:screen")
                    .putStringArrayListExtra("stop_ids", intent.getStringArrayListExtra("stop_ids")))
                finish()
            }
        })
        setContentView(layout)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(stopped, IntentFilter("com.example.alert_phone.STOPPED"), RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(stopped, IntentFilter("com.example.alert_phone.STOPPED"))
        }
    }

    override fun onDestroy() {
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
        if (player == null) {
            val vibrator = getSystemService(VIBRATOR_SERVICE) as Vibrator
            if (vibrator.hasVibrator()) {
                vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 500, 500), 0))
            }
            val sound = getSharedPreferences("alarm", MODE_PRIVATE).getString("sound", null)
            val uri = sound?.let(Uri::parse) ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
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
