package com.example.alert_phone

import android.content.Context
import android.util.Base64
import com.google.firebase.messaging.FirebaseMessaging
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

/** Registration uses the configured relay URL. */
object LocalRegistration {
    private const val alias = "alert-installation"
    private val endpoint = BuildConfig.RELAY_URL.trimEnd('/')

    private fun credential(context: Context): String {
        val prefs = context.getSharedPreferences("identity", Context.MODE_PRIVATE)
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!store.containsAlias(alias)) {
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            generator.init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generator.generateKey()
        }
        val key = store.getKey(alias, null)
        val saved = prefs.getString("credential", null)
        if (saved != null) {
            val bytes = Base64.decode(saved, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
            return String(cipher.doFinal(bytes.copyOfRange(12, bytes.size)), Charsets.UTF_8)
        }
        val secret = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
        val value = Base64.encodeToString(secret, Base64.NO_WRAP or Base64.URL_SAFE)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val encoded = Base64.encodeToString(cipher.iv + cipher.doFinal(value.toByteArray()), Base64.NO_WRAP)
        check(prefs.edit().putString("credential", encoded).commit())
        return value
    }

    private fun request(method: String, path: String, body: JSONObject?, authorization: String? = null): String {
        val conn = URL(endpoint + path).openConnection() as HttpURLConnection
        try {
            conn.requestMethod = method
            conn.connectTimeout = 5000
            conn.readTimeout = 5000
            conn.doOutput = body != null
            conn.setRequestProperty("Content-Type", "application/json")
            if (authorization != null) conn.setRequestProperty("Authorization", "Bearer $authorization")
            if (body != null) conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            if (conn.responseCode !in 200..299) throw IllegalStateException("Relay returned HTTP ${conn.responseCode}")
            return conn.inputStream.bufferedReader().use { it.readText() }
        } finally { conn.disconnect() }
    }

    fun topicRequest(context: Context, method: String, topic: String?, value: String?, callback: (String?, String?) -> Unit) {
        Thread {
            try {
                val path: String
                var body: JSONObject? = null
                var verb = "POST"
                when (method) {
                    "getProfile" -> { path = "/v1/profile"; verb = "GET" }
                    "saveProfile" -> { path = "/v1/profile"; verb = "PUT"; body = JSONObject(value ?: "{}") }
                    "memberDetails" -> { path = "/v1/topics/${UriSafe(topic)}/members/details"; verb = "GET" }
                    "createTopic" -> { path = "/v1/topics"; body = JSONObject().put("name", value) }
                    "setTopicSound" -> { path = "/v1/topics/${UriSafe(topic)}/sound"; verb = "PUT"; body = JSONObject().put("sound", value) }
                    "deleteTopic" -> { path = "/v1/topics/${UriSafe(topic)}"; verb = "DELETE" }
                    "createInvite" -> { path = "/v1/topics/${UriSafe(topic)}/invites"; body = JSONObject() }
                    "redeemInvite" -> { path = "/v1/invites/redeem"; body = JSONObject().put("token", value) }
                    "previewInvite" -> { path = "/v1/invites/preview"; body = JSONObject().put("token", value) }
                    "joinTopic" -> { path = "/v1/topics/${UriSafe(topic)}/join"; body = JSONObject().put("join_key", value) }
                    "rotateTopic" -> { path = "/v1/topics/${UriSafe(topic)}/keys/${UriSafe(value)}/rotate"; body = JSONObject() }
                    "listTopics" -> { path = "/v1/topics"; verb = "GET" }
                    "listMembers" -> { path = "/v1/topics/${UriSafe(topic)}/members"; verb = "GET" }
                    "removeMember" -> { path = "/v1/topics/${UriSafe(topic)}/members/${UriSafe(value)}"; verb = "DELETE" }
                    "listKeys" -> { path = "/v1/send-keys"; verb = "GET" }
                    "revokeKey" -> { path = "/v1/send-keys/${UriSafe(value)}"; verb = "DELETE" }
                    else -> throw IllegalArgumentException("Unknown operation")
                }
                callback(request(verb, path, body, credential(context)), null)
            } catch (error: Exception) { callback(null, error.message ?: "Topic request failed") }
        }.start()
    }

    private fun UriSafe(value: String?): String {
        require(value != null && value.matches(Regex("[A-Za-z0-9_-]+"))) { "Invalid topic or key type" }
        return value
    }

    fun acknowledge(context: Context, id: String) {
        request("POST", "/v1/alerts/${UriSafe(id)}/acknowledge", JSONObject(), credential(context))
    }

    @Synchronized
    fun registerToken(context: Context, token: String): String {
        val latest = context.getSharedPreferences("alarm", Context.MODE_PRIVATE).getString("fcm_token", null)
        require(latest == null || latest == token) { "Push token changed. Try again." }
        return JSONObject(request("POST", "/v1/installations", JSONObject().put("credential", credential(context)).put("token", token))).getString("id")
    }

    fun register(context: Context, callback: (String?, String?) -> Unit) {
        FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
            if (!task.isSuccessful) {
                callback(null, task.exception?.message ?: "FCM token unavailable")
                return@addOnCompleteListener
            }
            Thread {
                try {
                    val id = registerToken(context, task.result)
                    callback(id, null)
                } catch (error: Exception) { callback(null, error.message ?: "Registration failed") }
            }.start()
        }
    }

    fun createKey(context: Context, callback: (String?, String?) -> Unit) {
        Thread {
            try {
                val key = JSONObject(request("POST", "/v1/send-keys", JSONObject().put("label", "Sender"), credential(context))).getString("key")
                callback(key, null)
            } catch (error: Exception) { callback(null, error.message ?: "Key creation failed") }
        }.start()
    }
}
