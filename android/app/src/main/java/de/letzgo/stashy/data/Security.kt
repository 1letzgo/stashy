package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.ceil

/** Storage seen by [PasscodeVault] — UserDefaults + Keychain on iOS, [Prefs] + [Secrets] here. */
interface SecurityStore {
    fun secret(key: String): String?
    fun setSecret(key: String, value: String?)
    fun int(key: String): Int
    fun setInt(key: String, value: Int)
    fun double(key: String): Double
    fun setDouble(key: String, value: Double)
    fun has(key: String): Boolean
    fun remove(key: String)
}

/**
 * Pure PIN logic of iOS `SecurityManager` + `KeychainManager` (salted SHA-256, progressive
 * lockout). Platform-free so it is unit-tested; [SecurityManager] wraps it with Compose state.
 */
class PasscodeVault(
    private val store: SecurityStore,
    private val keys: Keys = Keys(),
    private val now: () -> Double = { System.currentTimeMillis() / 1000.0 },
) {
    /** Storage keys: the phone lock and the TV lock keep separate PINs and counters. */
    data class Keys(
        val passcode: String = PASSCODE_KEY,
        val failedAttempts: String = FAILED_ATTEMPTS_KEY,
        val lockoutUntil: String = LOCKOUT_UNTIL_KEY,
    )

    companion object {
        /** iOS Keychain account `app_passcode_v1`, payload `v1:<salt>:<sha256hex>`. */
        const val PASSCODE_KEY = "app_passcode_v1"
        const val FAILED_ATTEMPTS_KEY = "kPasscodeFailedAttempts"
        const val LOCKOUT_UNTIL_KEY = "kPasscodeLockoutUntil"
        /** Lock after every 5 failures: 30 s, 1 m, 2 m, 5 m, then 15 m capped. */
        val lockoutDelays = listOf(30.0, 60.0, 120.0, 300.0, 900.0)

        fun sha256Hex(input: String): String =
            MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }

        fun isValidPin(pin: String) = pin.length == 4 && pin.all { it in '0'..'9' }
    }

    data class Record(val salt: String, val hash: String)

    /** Takes over a salted hash stored elsewhere (same formula), without knowing the PIN. */
    fun adopt(salt: String, hash: String): Boolean {
        store.setSecret(keys.passcode, "v1:$salt:$hash")
        return record() == Record(salt, hash)
    }

    fun record(): Record? {
        val parts = store.secret(keys.passcode)?.split(":", limit = 3) ?: return null
        if (parts.size != 3 || parts[0] != "v1" || parts[1].isEmpty() || parts[2].isEmpty()) return null
        return Record(parts[1], parts[2])
    }

    val hasPasscode: Boolean get() = record() != null

    /** Stores a new 4-digit PIN; false for invalid input. */
    fun setPasscode(pin: String, salt: String = UUID.randomUUID().toString().uppercase()): Boolean {
        if (!isValidPin(pin)) return false
        store.setSecret(keys.passcode, "v1:$salt:${sha256Hex("$pin:$salt")}")
        resetFailedAttempts()
        return true
    }

    fun removePasscode() {
        store.setSecret(keys.passcode, null)
        resetFailedAttempts()
    }

    /** Seconds until entry is allowed again (0 = not locked out). */
    fun lockoutRemainingSeconds(): Int {
        val until = store.double(keys.lockoutUntil)
        if (until <= 0) return 0
        val remaining = ceil(until - now()).toInt()
        if (remaining <= 0) { store.remove(keys.lockoutUntil); return 0 }
        return remaining
    }

    val failedAttempts: Int get() = store.int(keys.failedAttempts)

    /** iOS `verifyPasscode` — checks the salted hash and counts failures. */
    fun verify(input: String): Boolean {
        if (lockoutRemainingSeconds() > 0) return false
        if (input.length != 4) return false
        val rec = record() ?: return false
        if (sha256Hex("$input:${rec.salt}") == rec.hash) { resetFailedAttempts(); return true }
        registerFailedAttempt()
        return false
    }

    private fun registerFailedAttempt() {
        val attempts = store.int(keys.failedAttempts) + 1
        store.setInt(keys.failedAttempts, attempts)
        if (attempts % 5 != 0) return
        val tier = attempts / 5
        val delay = lockoutDelays[minOf(tier, lockoutDelays.size) - 1]
        store.setDouble(keys.lockoutUntil, now() + delay)
    }

    fun resetFailedAttempts() {
        store.remove(keys.failedAttempts)
        store.remove(keys.lockoutUntil)
    }
}

/** Pure lock decisions of [SecurityManager] and the lock window (unit-tested). */
object AppLockPolicy {
    /**
     * iOS `lockIfAutoLockOnBackground`: the app left the foreground. A configuration change
     * (rotation, dark mode) is no leaving; a running picture-in-picture window keeps it unlocked.
     */
    fun locksOnBackground(passcodeSet: Boolean, autoLockOnBackground: Boolean, pipActive: Boolean, changingConfigurations: Boolean): Boolean =
        passcodeSet && autoLockOnBackground && !pipActive && !changingConfigurations

    /**
     * The lock window is there at once when the lock goes up (no slide-in that would show the
     * library first) and stays after unlocking until its fade-out has run.
     */
    fun showsLockWindow(visibleNow: Boolean, locked: Boolean): Boolean = visibleNow || locked

    /**
     * FLAG_SECURE on the app's windows: whenever the app locks on leaving, Recents (every API
     * level) and screenshots show nothing of the library. Dialogs and sheets inherit the flag
     * (Compose `SecureFlagPolicy.Inherit`), so an open sheet can't show in Recents either.
     * Without a PIN or with auto-lock off nothing changes.
     */
    fun securesWindows(passcodeSet: Boolean, autoLockOnBackground: Boolean): Boolean = passcodeSet && autoLockOnBackground

    /**
     * Padding (in px) that keeps the lock window's content inside what is really visible of it:
     * the lock window's rectangle on screen intersected with each of [visibleAreas] (its visible
     * display frame, the activity's window bounds, the display's safe area — all on-screen).
     * Insets alone were wrong in split screen (top half: 0 / delete under the divider, taps lost)
     * and after PiP (the stale PiP rectangle), so no single source is trusted: a source that
     * would leave less than [minWidth] × [minHeight] (a stale PiP rectangle) is skipped.
     */
    fun lockPadding(lock: PxRect, visibleAreas: List<PxRect>, minWidth: Int, minHeight: Int): PxInsets {
        var visible = lock
        for (area in visibleAreas) {
            val next = visible.intersect(area)
            if (next.width >= minWidth && next.height >= minHeight) visible = next
        }
        return PxInsets(visible.left - lock.left, visible.top - lock.top, lock.right - visible.right, lock.bottom - visible.bottom)
    }
}

/** A rectangle in screen pixels. */
data class PxRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    val width: Int get() = right - left
    val height: Int get() = bottom - top
    fun intersect(o: PxRect) = PxRect(maxOf(left, o.left), maxOf(top, o.top), minOf(right, o.right), minOf(bottom, o.bottom))
    override fun toString() = "[$left,$top][$right,$bottom]"
}

/** Padding per side in pixels. */
data class PxInsets(val left: Int, val top: Int, val right: Int, val bottom: Int)

/**
 * Size of the passcode screen, from the room its window has (insets already taken off), in dp.
 * Portrait: header above the keypad, 70 dp keys as on iOS. Wider than high (landscape phone,
 * split screen): header beside the keypad. Keys shrink until all four rows fit. The screen can
 * always scroll as a safety net; below [MIN_KEY] it has to.
 */
object PasscodeLayout {
    const val MAX_KEY = 70f
    const val MIN_KEY = 36f
    /** Icon, title, a message line and the dots, without the space above. */
    const val HEADER = 150f
    /** Header ↔ keypad and keypad ↔ bottom edge in portrait. */
    const val PORTRAIT_GAPS = 54f
    const val PORTRAIT_MAX_WIDTH = 320f
    /** A keypad row is three keys and two gaps of 0.3 key each. */
    const val WIDTH_PER_KEY = 3.6f

    data class Spec(val sideBySide: Boolean, val keySize: Float, val rowGap: Float, val topSpace: Float, val scrolls: Boolean) {
        val keypadHeight: Float get() = 4 * keySize + 3 * rowGap
    }

    fun spec(width: Float, height: Float): Spec {
        val side = width > height
        val topSpace = if (side) 0f else if (height >= 640f) 80f else 24f
        val widthBudget = if (side) width / 2 - 16f else minOf(width, PORTRAIT_MAX_WIDTH)
        val heightBudget = if (side) height - 32f else height - topSpace - HEADER - PORTRAIT_GAPS
        val rowGap = if (heightBudget >= 4 * MAX_KEY + 3 * 12f) 12f else 8f
        val key = minOf(MAX_KEY, widthBudget / WIDTH_PER_KEY, (heightBudget - 3 * rowGap) / 4)
        return Spec(side, maxOf(key, MIN_KEY), rowGap, topSpace, scrolls = key < MIN_KEY)
    }
}

/** [SecurityStore] on [Prefs] (UserDefaults keys) and [Secrets] (PIN hash). */
internal object PrefsSecurityStore : SecurityStore {
    override fun secret(key: String) = Secrets.get(key)
    override fun setSecret(key: String, value: String?) = Secrets.set(key, value)
    override fun int(key: String) = Prefs.int(key)
    override fun setInt(key: String, value: Int) = Prefs.setInt(key, value)
    override fun double(key: String) = Prefs.string(key)?.toDoubleOrNull() ?: 0.0
    override fun setDouble(key: String, value: Double) = Prefs.setString(key, value.toString())
    override fun has(key: String) = Prefs.has(key)
    override fun remove(key: String) = Prefs.remove(key)
}

/**
 * iOS: `SecurityManager` — app lock with a 4-digit PIN, optional biometrics, lockout and
 * auto-lock when the app goes to the background.
 */
object SecurityManager {
    private const val BIOMETRICS_KEY = "kBiometricsEnabled"
    private const val AUTO_LOCK_KEY = "kAutoLockOnBackground"

    private val vault = PasscodeVault(PrefsSecurityStore)

    var isBiometricsEnabled by mutableStateOf(false); private set
    var autoLockOnBackground by mutableStateOf(false); private set
    var isPasscodeSet by mutableStateOf(false); private set
    var isAppLocked by mutableStateOf(false); private set
    /** A PIN is set but can't be read — the lock screen explains it and offers the reset. */
    var isPasscodeUnreadable by mutableStateOf(false); private set
    /** Set by the player while picture-in-picture runs — backgrounding then doesn't lock. */
    var isPiPActive by mutableStateOf(false)
    var lockoutRemainingSeconds by mutableIntStateOf(0); private set

    private val scope = CoroutineScope(Dispatchers.Main)
    private var timer: Job? = null
    private var initialized = false

    fun init() {
        if (initialized) return
        initialized = true
        clearOrphanedPasscodeIfNeeded()
        isBiometricsEnabled = Prefs.bool(BIOMETRICS_KEY)
        autoLockOnBackground = Prefs.bool(AUTO_LOCK_KEY)
        val readable = vault.hasPasscode
        if (readable && Secrets.isAvailable) LockMarkers.set(LockMarkers.PHONE, true)
        // PIN set but not readable (Keystore failure): stay locked, never open by accident.
        isPasscodeUnreadable = !readable && LockMarkers.isSet(LockMarkers.PHONE)
        isPasscodeSet = readable || isPasscodeUnreadable
        refreshLockout()
        if (isPasscodeSet) isAppLocked = true
    }

    /**
     * iOS clears a Keychain PIN that survived a reinstall. Android drops the encrypted prefs with
     * the app, but a restored backup can bring the PIN back without app data — same rule.
     */
    private fun clearOrphanedPasscodeIfNeeded() {
        val hasAppData = Prefs.has("stashy_server_config") || Prefs.has("stashy_saved_servers") || Prefs.has(BIOMETRICS_KEY) || Prefs.has(AUTO_LOCK_KEY)
        if (!hasAppData && vault.hasPasscode) vault.removePasscode()
    }

    fun updateBiometrics(enabled: Boolean) { isBiometricsEnabled = enabled; Prefs.setBool(BIOMETRICS_KEY, enabled) }
    fun updateAutoLock(enabled: Boolean) { autoLockOnBackground = enabled; Prefs.setBool(AUTO_LOCK_KEY, enabled) }

    fun lock() { if (isPasscodeSet) isAppLocked = true }

    fun unlock() {
        isAppLocked = false
        vault.resetFailedAttempts()
        refreshLockout()
    }

    fun setPasscode(pin: String) {
        val first = !isPasscodeSet
        if (!vault.setPasscode(pin)) return
        // First PIN and the toggle was never touched: a PIN that doesn't lock on background protects nothing.
        if (first && !Prefs.has(AUTO_LOCK_KEY)) updateAutoLock(true)
        LockMarkers.set(LockMarkers.PHONE, Secrets.isAvailable)
        isPasscodeSet = true
        refreshLockout()
    }

    fun removePasscode() {
        vault.removePasscode()
        LockMarkers.set(LockMarkers.PHONE, false)
        isPasscodeSet = false
        isAppLocked = false
        updateBiometrics(false)
        refreshLockout()
    }

    fun verifyPasscode(input: String): Boolean {
        val ok = vault.verify(input)
        refreshLockout()
        if (!ok) startLockoutTimerIfNeeded()
        return ok
    }

    fun refreshLockout() { lockoutRemainingSeconds = vault.lockoutRemainingSeconds() }

    fun startLockoutTimerIfNeeded() {
        refreshLockout()
        if (lockoutRemainingSeconds <= 0) return
        timer?.cancel()
        timer = scope.launch {
            while (isActive && lockoutRemainingSeconds > 0) { delay(1000); refreshLockout() }
        }
    }

    /** iOS `sceneDidEnterBackground`: auto-lock unless picture-in-picture is playing. */
    fun onAppBackgrounded(changingConfigurations: Boolean = false) {
        if (AppLockPolicy.locksOnBackground(isPasscodeSet, autoLockOnBackground, isPiPActive, changingConfigurations)) lock()
    }

    /** True when the device has enrolled biometrics (Face / fingerprint). */
    fun canUseBiometrics(context: android.content.Context): Boolean =
        BiometricManager.from(context).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) == BiometricManager.BIOMETRIC_SUCCESS

    /** iOS `authenticateWithBiometrics` — "Unlock Stashy library". */
    fun authenticateWithBiometrics(activity: FragmentActivity, completion: (Boolean) -> Unit) {
        if (!isBiometricsEnabled || !canUseBiometrics(activity)) { completion(false); return }
        val prompt = BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) { unlock(); completion(true) }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) = completion(false)
        })
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(tr(R.string.action_unlock_stashy_library))
            .setNegativeButtonText(tr(R.string.action_use_passcode))
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK)
            .build()
        runCatching { prompt.authenticate(info) }.onFailure { completion(false) }
    }
}
