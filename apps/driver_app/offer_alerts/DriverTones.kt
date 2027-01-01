package com.alvzyo.ride.driver

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class DriverTones(private val activity: Activity) {
    private val manager = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val audio = activity.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
    private val resources = mapOf(
        "bold_pulse" to R.raw.alvzyo_bold_pulse,
        "electric_pulse" to R.raw.alvzyo_electric_pulse,
        "triple_strike" to R.raw.alvzyo_triple_strike
    )
    private var player: MediaPlayer? = null
    private var preview = false

    fun attach(messenger: BinaryMessenger) {
        if (Build.VERSION.SDK_INT >= 26) {
            for (tone in resources.keys) {
                val id = "ride_offers_$tone"
                if (manager.getNotificationChannel(id) != null) continue
                val name = "Ride requests · " + tone.replace('_', ' ')
                val channel = NotificationChannel(id, name, NotificationManager.IMPORTANCE_HIGH)
                channel.enableVibration(true)
                channel.setSound(Uri.parse("android.resource://${activity.packageName}/raw/alvzyo_$tone"), attributes)
                manager.createNotificationChannel(channel)
            }
        }
        MethodChannel(messenger, "alvzyo/offer_tones").setMethodCallHandler { call, result ->
            when (call.method) {
                "play", "preview" -> {
                    val key = call.arguments as? String
                    if (key == null || !resources.containsKey(key)) result.error("INVALID_TONE", null, null)
                    else try { result.success(play(key, call.method == "preview")) }
                    catch (_: Exception) { stop(); result.error("PLAYBACK", null, null) }
                }
                "stopPreview" -> { if (preview) stop(); result.success(null) }
                "stop" -> { stop(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    fun stop() {
        val old = player
        player = null
        old?.release()
    }

    private fun play(tone: String, sample: Boolean): Boolean {
        if (sample && !preview && player != null) return false
        if (audio.ringerMode != AudioManager.RINGER_MODE_NORMAL ||
            audio.getStreamVolume(AudioManager.STREAM_NOTIFICATION) == 0) return false
        var uri = Uri.parse("android.resource://${activity.packageName}/raw/alvzyo_$tone")
        if (!sample && Build.VERSION.SDK_INT >= 26) {
            val channel = manager.getNotificationChannel("ride_offers_$tone") ?: return false
            if (channel.importance < NotificationManager.IMPORTANCE_DEFAULT) return false
            uri = channel.sound ?: return false
        }
        stop()
        preview = sample
        val current = MediaPlayer()
        player = current
        current.setAudioAttributes(attributes)
        current.setDataSource(activity, uri)
        current.setOnCompletionListener { if (player === it) stop() }
        current.setOnErrorListener { mp, _, _ -> if (player === mp) stop(); true }
        current.setOnPreparedListener { if (player === it) it.start() }
        current.prepareAsync()
        return true
    }
}
