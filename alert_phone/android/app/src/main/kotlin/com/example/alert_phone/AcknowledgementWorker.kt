package com.example.alert_phone

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

class AcknowledgementWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result {
        val prefs = applicationContext.getSharedPreferences("acknowledgements", Context.MODE_PRIVATE)
        val pending = prefs.getStringSet("pending", emptySet())?.toSet() ?: emptySet()
        for (id in pending) {
            try {
                LocalRegistration.acknowledge(applicationContext, id)
                synchronized(AcknowledgementWorker::class.java) {
                    val current = prefs.getStringSet("pending", emptySet())?.toMutableSet() ?: mutableSetOf()
                    current.remove(id)
                    prefs.edit().putStringSet("pending", current).commit()
                }
            } catch (_: Exception) { return Result.retry() }
        }
        return Result.success()
    }
}
