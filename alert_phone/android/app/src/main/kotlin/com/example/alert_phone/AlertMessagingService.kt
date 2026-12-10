package com.example.alert_phone

import android.content.Intent
import android.os.Build
import android.util.Log
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager

class AlertMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        val id = message.data["id"] ?: return
        val expiry = message.data["expires_at"]?.toLongOrNull() ?: return
        if (System.currentTimeMillis() >= expiry) return

        val intent = Intent(this, AlarmService::class.java).apply {
            putExtra("id", id)
            putExtra("title", message.data["title"] ?: "Alert")
            putExtra("body", message.data["body"] ?: "")
        }
        try {
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent) else startService(intent)
        } catch (error: IllegalStateException) {
            Log.e("AlertDelivery", "Android declined foreground alarm startup", error)
            val selected = getSharedPreferences("alarm", MODE_PRIVATE).getString("sound", null)
            val uri = selected?.let(Uri::parse) ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            val channelId = "fallback_${uri.toString().hashCode()}"
            val channel = NotificationChannel(channelId, "Urgent alerts", NotificationManager.IMPORTANCE_HIGH)
            channel.setSound(uri, AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build())
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(channel)
            val open = PendingIntent.getActivity(this, 20, Intent(this, MainActivity::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val notification = Notification.Builder(this, channelId)
                .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
                .setContentTitle(message.data["title"] ?: "Alert")
                .setContentText(message.data["body"] ?: "")
                .setCategory(Notification.CATEGORY_ALARM)
                .setContentIntent(open)
                .setAutoCancel(true)
                .build()
            manager.notify(id.hashCode(), notification)
        }
    }

    override fun onNewToken(token: String) {
        synchronized(LocalRegistration) {
            getSharedPreferences("alarm", MODE_PRIVATE).edit().putString("fcm_token", token).commit()
        }
        val request = OneTimeWorkRequestBuilder<TokenWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
        WorkManager.getInstance(this).enqueueUniqueWork("token-registration", ExistingWorkPolicy.APPEND_OR_REPLACE, request)
    }
}
