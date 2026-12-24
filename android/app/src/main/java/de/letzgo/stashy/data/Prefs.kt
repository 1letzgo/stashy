package de.letzgo.stashy.data

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * UserDefaults counterpart. Keys are the same strings as on iOS (incl. the per-server suffix
 * `<key>_<serverID>`), so settings logic can be ported 1:1.
 * [Secrets] replaces the Keychain (API keys, PIN hash, custom headers).
 */
object Prefs {
    lateinit var prefs: SharedPreferences
        private set
    lateinit var appContext: Context
        private set

    fun init(context: Context) {
        appContext = context.applicationContext
        prefs = context.getSharedPreferences("stashy", Context.MODE_PRIVATE)
        Secrets.init(context)
    }

    // Typed reads tolerate a value of another type (an imported settings file can bring an int
    // where this app keeps a float, see `SettingsTransfer`): the fast typed getter first, the
    // conversion only on a mismatch, never an exception.
    fun string(key: String): String? = try { prefs.getString(key, null) } catch (_: ClassCastException) {
        prefs.all[key]?.takeIf { it !is Set<*> }?.toString()
    }
    fun setString(key: String, value: String?) = prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
    /** Synchronous write (`commit`) for data that must survive an immediate process kill. */
    fun commitString(key: String, value: String?) =
        prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.commit()
    fun bool(key: String, default: Boolean = false): Boolean = try { prefs.getBoolean(key, default) } catch (_: ClassCastException) {
        when (val v = prefs.all[key]) { is String -> v.toBooleanStrictOrNull() ?: default; is Number -> v.toInt() != 0; else -> default }
    }
    fun setBool(key: String, value: Boolean) = prefs.edit().putBoolean(key, value).apply()
    fun int(key: String, default: Int = 0): Int = try { prefs.getInt(key, default) } catch (_: ClassCastException) {
        when (val v = prefs.all[key]) { is Number -> v.toInt(); is String -> v.toIntOrNull() ?: v.toDoubleOrNull()?.toInt() ?: default; else -> default }
    }
    fun setInt(key: String, value: Int) = prefs.edit().putInt(key, value).apply()
    fun float(key: String, default: Float = 0f): Float = try { prefs.getFloat(key, default) } catch (_: ClassCastException) {
        when (val v = prefs.all[key]) { is Number -> v.toFloat(); is String -> v.toFloatOrNull() ?: default; else -> default }
    }
    fun setFloat(key: String, value: Float) = prefs.edit().putFloat(key, value).apply()
    fun has(key: String) = prefs.contains(key)
    fun remove(key: String) = prefs.edit().remove(key).apply()

    /** Per-server key like iOS (`"<key>_<serverID>"`). */
    fun serverKey(key: String): String =
        ServerConfigManager.activeConfig?.id?.let { "${key}_$it" } ?: key
}

/** What to do with the encrypted store at launch. Pure (unit-tested). */
object SecretStorePolicy {
    /** Launches in a row that failed before an unreadable store is given up (a restart often heals the Keystore). */
    const val GIVE_UP_AFTER = 3

    /**
     * An unreadable store is only replaced by an empty one when it stayed unreadable over several
     * launches and guards no app lock: with a PIN set, an empty store would open the app.
     */
    fun replacesStore(failedLaunches: Int, lockSet: Boolean): Boolean = failedLaunches >= GIVE_UP_AFTER && !lockSet
}

/**
 * Keychain counterpart: values encrypted with a Keystore master key.
 *
 * When the Keystore fails, nothing is ever written in plain text: values then live in memory until
 * the app closes ([isAvailable] = false, [SecretsNotice] tells the user), and an app lock stays
 * closed ([LockMarkers]).
 */
object Secrets {
    private const val FILE = "stashy_secure"
    /** Plain-text store of older versions; only read to move its values over, then deleted. */
    private const val OLD_FALLBACK = "stashy_secure_fallback"
    private const val FAILED_LAUNCHES = "stashy_secure_failed_launches"

    private var prefs: SharedPreferences? = null
    private val session = java.util.concurrent.ConcurrentHashMap<String, String>()

    /** False when the encrypted store can't be opened in this run. */
    val isAvailable: Boolean get() = prefs != null

    fun init(context: Context) {
        LockMarkers.init(context)
        val state = context.getSharedPreferences(LockMarkers.FILE, Context.MODE_PRIVATE)
        var opened = open(context)
        if (opened == null) {
            val failed = state.getInt(FAILED_LAUNCHES, 0) + 1
            state.edit().putInt(FAILED_LAUNCHES, failed).commit()
            if (SecretStorePolicy.replacesStore(failed, LockMarkers.any)) {
                context.deleteSharedPreferences(FILE)
                runCatching { java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(MasterKey.DEFAULT_MASTER_KEY_ALIAS) }
                opened = open(context)
            }
        }
        if (opened != null && state.contains(FAILED_LAUNCHES)) state.edit().remove(FAILED_LAUNCHES).apply()
        prefs = opened
        adoptOldFallback(context)
    }

    private fun open(context: Context): SharedPreferences? {
        repeat(3) { attempt ->
            try {
                val key = MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build()
                return EncryptedSharedPreferences.create(
                    context, FILE, key,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
                )
            } catch (e: Exception) {
                android.util.Log.w("StashySecrets", "Encrypted store not readable (attempt ${attempt + 1}): ${e.javaClass.simpleName}")
                if (attempt < 2) Thread.sleep(120)
            }
        }
        return null
    }

    private fun adoptOldFallback(context: Context) {
        val old = context.getSharedPreferences(OLD_FALLBACK, Context.MODE_PRIVATE)
        val values = old.all.mapNotNull { (k, v) -> (v as? String)?.let { k to it } }
        if (values.isEmpty()) return
        val secure = prefs
        if (secure == null) { session.putAll(values); return }
        val editor = secure.edit()
        values.forEach { (k, v) -> if (get(k) == null) editor.putString(k, v) }
        if (editor.commit()) context.deleteSharedPreferences(OLD_FALLBACK)
    }

    fun get(key: String): String? {
        val secure = prefs ?: return session[key]
        // One damaged entry throws; it reads as missing instead of crashing the launch.
        return try { secure.getString(key, null) } catch (e: Exception) { null }
    }

    fun set(key: String, value: String?) {
        val secure = prefs
        if (secure == null) { if (value.isNullOrEmpty()) session.remove(key) else session[key] = value; return }
        secure.edit().apply { if (value.isNullOrEmpty()) remove(key) else putString(key, value) }.commit()
    }
}

/**
 * "A PIN is set", without the PIN: if the PIN itself can't be read, the app stays locked instead of
 * opening. A file of its own because it must not travel in a device backup (the PIN doesn't either).
 */
object LockMarkers {
    const val FILE = "stashy_lock"
    const val PHONE = "app_lock_set"
    const val TV = "tv_lock_set"

    private var prefs: SharedPreferences? = null

    fun init(context: Context) { prefs = context.getSharedPreferences(FILE, Context.MODE_PRIVATE) }
    fun isSet(key: String): Boolean = prefs?.getBoolean(key, false) == true
    fun set(key: String, value: Boolean) { prefs?.edit()?.putBoolean(key, value)?.commit() }
    val any: Boolean get() = isSet(PHONE) || isSet(TV)
}

/** Android's own "clear storage": PIN, keys, settings and downloads go together, then the app closes. */
fun resetAppData(context: Context) {
    (context.getSystemService(Context.ACTIVITY_SERVICE) as? android.app.ActivityManager)?.clearApplicationUserData()
}
