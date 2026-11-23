package com.privateiptv.private_iptv

import android.app.UiModeManager
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Secure settings blob: AES-256-GCM with a non-exportable Android Keystore key,
 * stored in the app's private files dir. Exposed on channel "private_iptv/secure".
 */
class MainActivity : FlutterActivity() {
    private val alias = "private_iptv_settings"
    private val file by lazy { File(filesDir, "settings.bin") }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "private_iptv/secure").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> result.success(read())
                    "write" -> { write(call.argument<String>("value")); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("secure", e.message, null)
            }
        }
        // Device info + "Back at the root sends the app to the background"
        // (instead of finishing the activity, which makes Android start a
        // fresh Flutter engine, reload everything and leak the old one).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "private_iptv/device").setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> {
                    val ui = getSystemService(UI_MODE_SERVICE) as UiModeManager
                    val tv = ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
                    val model = listOf(Build.MANUFACTURER, Build.MODEL).filter { it.isNotBlank() }.distinct().joinToString(" ")
                    result.success(mapOf("tv" to tv, "model" to model))
                }
                "moveToBack" -> result.success(moveTaskToBack(true))
                else -> result.notImplemented()
            }
        }
    }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    private fun read(): String? {
        if (!file.exists()) return null
        val data = file.readBytes()
        if (data.size < 13) return null
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data, 0, 12))
        return String(c.doFinal(data, 12, data.size - 12), Charsets.UTF_8)
    }

    private fun write(value: String?) {
        if (value == null) { file.delete(); return }
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val tmp = File(filesDir, "settings.bin.tmp")
        tmp.writeBytes(c.iv + c.doFinal(value.toByteArray(Charsets.UTF_8)))
        tmp.renameTo(file)
    }
}
