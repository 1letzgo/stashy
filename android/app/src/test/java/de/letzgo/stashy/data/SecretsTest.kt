package de.letzgo.stashy.data

import de.letzgo.stashy.tv.TvPinHash
import de.letzgo.stashy.tv.TvSecurity
import de.letzgo.stashy.ui.player.SceneNowPlaying
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** TV PIN in the vault, the unreadable-store rule and what leaves the device. */
class SecretsTest {
    private class Store : SecurityStore {
        val secrets = mutableMapOf<String, String>()
        val values = mutableMapOf<String, Any>()
        override fun secret(key: String) = secrets[key]
        override fun setSecret(key: String, value: String?) { if (value == null) secrets.remove(key) else secrets[key] = value }
        override fun int(key: String) = values[key] as? Int ?: 0
        override fun setInt(key: String, value: Int) { values[key] = value }
        override fun double(key: String) = values[key] as? Double ?: 0.0
        override fun setDouble(key: String, value: Double) { values[key] = value }
        override fun has(key: String) = key in values
        override fun remove(key: String) { values.remove(key) }
    }

    @Test fun oldTvPinKeepsWorkingAfterTheMove() {
        val vault = PasscodeVault(Store(), TvSecurity.KEYS, now = { 0.0 })
        assertTrue(vault.adopt("SALT-1", TvPinHash.hash("1234", "SALT-1")))
        assertFalse(vault.verify("4321"))
        assertTrue(vault.verify("1234"))
    }

    @Test fun tvPinLocksOutAndLeavesThePhoneLockAlone() {
        val store = Store()
        var now = 1000.0
        val tv = PasscodeVault(store, TvSecurity.KEYS, now = { now })
        val phone = PasscodeVault(store, now = { now })
        tv.setPasscode("1111"); phone.setPasscode("2222")
        repeat(5) { assertFalse(tv.verify("0000")) }
        assertEquals(30, tv.lockoutRemainingSeconds())
        assertFalse("even the right PIN waits", tv.verify("1111"))
        assertEquals(0, phone.lockoutRemainingSeconds())
        assertTrue(phone.verify("2222"))
        now += 31
        assertTrue(tv.verify("1111"))
    }

    @Test fun pinNeverTravelsInASettingsFile() {
        listOf("tv_pin_salt", "tv_pin_hash", "tv_pin_lock_enabled", "tv_pin_failed_attempts", "tv_pin_lockout_until", "tv_pin_v1")
            .forEach { assertFalse(it, SettingsTransfer.isTransferable(it)) }
    }

    @Test fun unreadableStoreIsReplacedOnlyWithoutALock() {
        assertFalse(SecretStorePolicy.replacesStore(1, false))
        assertTrue(SecretStorePolicy.replacesStore(3, false))
        assertFalse(SecretStorePolicy.replacesStore(99, true))
    }

    @Test fun sessionArtworkCarriesNoApiKey() {
        val now = SceneNowPlaying("t", null, null, null, "http://stash:9999/scene/1/screenshot?t=5&apikey=SECRET")
        assertEquals("http://stash:9999/scene/1/screenshot?t=5", now.publicArtworkUrl)
    }
}
