package com.example.alert_phone

import android.content.Context
import android.media.RingtoneManager
import android.net.Uri

object AlertSound {
    fun uri(context: Context, soundId: String?): Uri {
        val resource = when (soundId) {
            "chime" -> R.raw.chime
            "pulse" -> R.raw.pulse
            else -> null
        }
        if (resource != null) return Uri.parse("android.resource://${context.packageName}/$resource")
        val selected = context.getSharedPreferences("alarm", Context.MODE_PRIVATE).getString("sound", null)
        return selected?.let(Uri::parse) ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
    }
}
