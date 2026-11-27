package com.example.book_viewer

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class SmbCredentials(context: Context) {
    private val preferences = context.getSharedPreferences("smb_credentials", Context.MODE_PRIVATE)
    private val alias = "book_viewer_smb_credentials"

    @Synchronized
    private fun key(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(alias, null) as? SecretKey
        if (existing != null || !create) return existing
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(
                alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
            generateKey()
        }
    }

    fun load(host: String): List<String>? {
        val stored = preferences.getString(host, null) ?: return null
        val key = key(false) ?: return null
        return runCatching {
            val record = JSONArray(stored)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, Base64.decode(record.getString(0), Base64.NO_WRAP)))
            cipher.updateAAD(host.toByteArray(Charsets.UTF_8))
            val data = JSONArray(String(cipher.doFinal(Base64.decode(record.getString(1), Base64.NO_WRAP)), Charsets.UTF_8))
            listOf(data.getString(0), data.getString(1))
        }.getOrNull()
    }

    fun save(host: String, user: String, password: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(true))
        cipher.updateAAD(host.toByteArray(Charsets.UTF_8))
        val data = JSONArray(listOf(user, password)).toString().toByteArray(Charsets.UTF_8)
        val record = JSONArray(listOf(
            Base64.encodeToString(cipher.iv, Base64.NO_WRAP),
            Base64.encodeToString(cipher.doFinal(data), Base64.NO_WRAP)
        ))
        check(preferences.edit().putString(host, record.toString()).commit()) {
            "SMB認証情報を保存できませんでした"
        }
    }
}
