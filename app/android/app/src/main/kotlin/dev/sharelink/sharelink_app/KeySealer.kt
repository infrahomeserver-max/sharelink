package dev.sharelink.sharelink_app

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.IOException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypts the device key with a key that never leaves Android's key store. The core decides when,
 * and keeps the result in its own file. See docs/adr/0001.
 */
object KeySealer {
    private const val STORE = "AndroidKeyStore"
    private const val ALIAS = "device-key"
    private const val CIPHER = "AES/GCM/NoPadding"
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128

    /** Always makes a new key, which also replaces one that the system can no longer use. */
    fun seal(secret: ByteArray): ByteArray {
        // Three options are left out on purpose. Requiring an unlocked device would stop transfers
        // with the screen off, and loses keys on Android 12 to 14. Requiring the user to
        // authenticate loses the key with the screen lock. StrongBox is not on every device.
        val purposes = KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        val options = KeyGenParameterSpec.Builder(ALIAS, purposes)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
        generator.init(options)
        val cipher = Cipher.getInstance(CIPHER)
        // Android chooses a random IV, and refuses one from the app.
        cipher.init(Cipher.ENCRYPT_MODE, generator.generateKey())
        val iv = cipher.iv
        if (iv.size != IV_BYTES) throw IOException("unexpected IV size")
        return iv + cipher.doFinal(secret)
    }

    /** Fails if the data was changed, or if the key is gone. */
    fun open(sealed: ByteArray): ByteArray {
        if (sealed.size <= IV_BYTES) throw IOException("the key file is damaged")
        val store = KeyStore.getInstance(STORE).apply { load(null) }
        val key = store.getKey(ALIAS, null) as? SecretKey ?: throw IOException("the key is gone")
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, sealed, 0, IV_BYTES))
        return cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)
    }
}
