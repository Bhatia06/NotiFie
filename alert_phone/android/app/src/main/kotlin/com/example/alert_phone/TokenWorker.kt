package com.example.alert_phone

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

class TokenWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result {
        val token = applicationContext.getSharedPreferences("alarm", Context.MODE_PRIVATE).getString("fcm_token", null)
            ?: return Result.success()
        return try {
            LocalRegistration.registerToken(applicationContext, token)
            Result.success()
        } catch (_: Exception) { Result.retry() }
    }
}
