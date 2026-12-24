package de.letzgo.stashy.tv

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Icon
import androidx.tv.material3.Text
import de.letzgo.stashy.data.Prefs
import kotlinx.coroutines.delay
import androidx.compose.ui.platform.LocalContext
import de.letzgo.stashy.data.LockMarkers
import de.letzgo.stashy.data.PasscodeVault
import de.letzgo.stashy.data.PrefsSecurityStore
import de.letzgo.stashy.data.Secrets
import de.letzgo.stashy.data.resetAppData

/**
 * iOS: `TVSecurityManager` — the Apple TV PIN lock (4 digits, salted SHA-256). Locks at launch and
 * whenever the app goes to the background; switching it on never locks immediately.
 *
 * Unlike tvOS the hash lies in [Secrets], and wrong PINs lock the entry out like on the phone
 * ([PasscodeVault]). Older versions kept `tv_pin_salt` / `tv_pin_hash` in the settings: moved once.
 */
object TvSecurity {
    private const val ENABLED = "tv_pin_lock_enabled"
    private const val OLD_SALT = "tv_pin_salt"
    private const val OLD_HASH = "tv_pin_hash"
    val KEYS = PasscodeVault.Keys("tv_pin_v1", "tv_pin_failed_attempts", "tv_pin_lockout_until")

    private val vault = PasscodeVault(PrefsSecurityStore, KEYS)

    var isAppLocked by mutableStateOf(false); private set
    var isPinSet by mutableStateOf(false); private set
    var isPinLockEnabled by mutableStateOf(false); private set
    /** A PIN is set but can't be read (Keystore failure): stays locked, the PIN screen offers the reset. */
    var isPinUnreadable by mutableStateOf(false); private set
    var lockoutRemainingSeconds by mutableStateOf(0); private set
    private var loaded = false

    fun ensureLoaded() {
        if (loaded) return
        loaded = true
        moveOldPin()
        val readable = vault.hasPasscode
        if (readable && Secrets.isAvailable) LockMarkers.set(LockMarkers.TV, true)
        isPinUnreadable = !readable && LockMarkers.isSet(LockMarkers.TV)
        isPinLockEnabled = Prefs.bool(ENABLED)
        isPinSet = readable || isPinUnreadable
        refreshLockout()
        if (isPinLockEnabled && isPinSet) isAppLocked = true
    }

    private fun moveOldPin() {
        val salt = Prefs.string(OLD_SALT)?.takeIf { it.isNotEmpty() }
        val hash = Prefs.string(OLD_HASH)?.takeIf { it.isNotEmpty() }
        if (salt != null && hash != null) {
            // Nothing is deleted before the new place really has it.
            if (!vault.hasPasscode && !vault.adopt(salt, hash)) return
            if (!Secrets.isAvailable) return
        }
        Prefs.remove(OLD_SALT)
        Prefs.remove(OLD_HASH)
    }

    fun setLockEnabled(enabled: Boolean) {
        isPinLockEnabled = enabled
        Prefs.setBool(ENABLED, enabled)
        if (!enabled) isAppLocked = false
    }

    fun lock() { if (isPinLockEnabled && isPinSet) isAppLocked = true }
    fun unlock() { isAppLocked = false }

    fun setPin(pin: String) {
        if (!vault.setPasscode(pin)) return
        LockMarkers.set(LockMarkers.TV, Secrets.isAvailable)
        isPinSet = true
        refreshLockout()
        setLockEnabled(true)
    }

    fun removePin() {
        vault.removePasscode()
        LockMarkers.set(LockMarkers.TV, false)
        isPinSet = false
        refreshLockout()
        setLockEnabled(false)
        isAppLocked = false
    }

    fun verify(pin: String): Boolean = vault.verify(pin).also { refreshLockout() }

    fun refreshLockout() { lockoutRemainingSeconds = vault.lockoutRemainingSeconds() }
}

/** iOS: `TVPasscodeEntryView` — Back never bypasses the lock. */
@Composable
fun TvPasscodeEntry() {
    var pin by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var shake by remember { mutableStateOf(false) }
    if (TvSecurity.isPinUnreadable) { TvPinUnreadable(); return }
    val lockout = TvSecurity.lockoutRemainingSeconds
    BackHandler { error = tr(R.string.enter_pin_to_unlock); shake = !shake }
    LaunchedEffect(lockout > 0) {
        while (TvSecurity.lockoutRemainingSeconds > 0) { delay(1000); TvSecurity.refreshLockout() }
    }
    LaunchedEffect(pin) {
        if (pin.length != 4) return@LaunchedEffect
        if (TvSecurity.verify(pin)) TvSecurity.unlock()
        else {
            error = tr(R.string.wrong_pin); shake = !shake
            delay(350)
            pin = ""; error = null
        }
    }
    PinScreen(
        tr(R.string.enter_pin), pin.length, if (lockout > 0) tr(R.string.hint_too_many_attempts_try_again, lockout) else error, shake,
        onDigit = { if (lockout == 0 && pin.length < 4) pin += it }, onDelete = { pin = pin.dropLast(1) }, onCancel = null,
    )
}

/** The PIN is set but the protected storage can't be read: say so, stay locked, offer the reset. */
@Composable
private fun TvPinUnreadable() {
    val context = LocalContext.current
    val button = remember { FocusRequester() }
    var confirming by remember { mutableStateOf(false) }
    BackHandler { }
    Column(
        Modifier.fillMaxSize().background(Color.Black).padding(horizontal = pt(240)),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(pt(32), Alignment.CenterVertically),
    ) {
        Icon(TvIcons.lock, null, Modifier.size(pt(64)), tint = Color.White)
        Text(tr(R.string.pin_cant_be_checked), style = TvType.title, color = Color.White, textAlign = TextAlign.Center)
        Text(tr(R.string.hint_pin_cant_be_checked), style = TvType.title3, color = TvColors.secondary, textAlign = TextAlign.Center)
        TvButton({ confirming = true }, Modifier.focusRequester(button)) { Text(tr(R.string.action_reset_app), style = TvType.title3) }
    }
    TvRequestFocus(button, "pin.reset", delayMs = 80)
    if (confirming) TvConfirmDialog(tr(R.string.hint_reset_app), tr(R.string.action_reset_app), { resetAppData(context) }, { confirming = false })
}

/** iOS: `TVPasscodeSetupView` — set, then confirm; Back cancels. */
@Composable
fun TvPasscodeSetup(onDone: () -> Unit) {
    var step by remember { mutableStateOf(1) }
    var pin by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var shake by remember { mutableStateOf(false) }
    BackHandler { onDone() }
    LaunchedEffect(pin) { if (step == 1 && pin.length == 4) step = 2 }
    LaunchedEffect(confirm) {
        if (step != 2 || confirm.length != 4) return@LaunchedEffect
        if (pin == confirm) { TvSecurity.setPin(pin); onDone() }
        else {
            error = tr(R.string.pins_do_not_match); shake = !shake
            delay(500)
            pin = ""; confirm = ""; step = 1; error = null
        }
    }
    PinScreen(
        if (step == 1) tr(R.string.action_set_pin) else tr(R.string.confirm_pin), if (step == 1) pin.length else confirm.length, error, shake,
        onDigit = { d -> if (step == 1) { if (pin.length < 4) pin += d } else if (confirm.length < 4) confirm += d },
        onDelete = { if (step == 1) pin = pin.dropLast(1) else confirm = confirm.dropLast(1) },
        onCancel = onDone,
    )
}

@Composable
private fun PinScreen(title: String, count: Int, error: String?, shake: Boolean, onDigit: (String) -> Unit, onDelete: () -> Unit, onCancel: (() -> Unit)?) {
    val five = remember { FocusRequester() }
    val offset by animateDpAsState(if (shake) pt(12) else pt(0), label = "shake")
    Column(Modifier.fillMaxSize().background(Color.Black).padding(horizontal = pt(80)), horizontalAlignment = Alignment.CenterHorizontally) {
        Spacer(Modifier.height(pt(80)))
        Icon(TvIcons.lock, null, Modifier.size(pt(52)), tint = Color.White)
        Spacer(Modifier.height(pt(16)))
        Text(title, style = TvType.largeTitle, color = Color.White)
        if (error != null) { Spacer(Modifier.height(pt(16))); Text(error, style = TvType.title3, color = TvColors.red) }
        Spacer(Modifier.height(pt(24)))
        Row(Modifier.offset(x = offset), horizontalArrangement = Arrangement.spacedBy(pt(18))) {
            repeat(4) { i -> Box(Modifier.size(pt(14)).clip(CircleShape).background(if (i < count) Color.White else Color.White.copy(alpha = 0.25f))) }
        }
        Spacer(Modifier.weight(1f))
        Column(verticalArrangement = Arrangement.spacedBy(pt(18)), horizontalAlignment = Alignment.CenterHorizontally) {
            for (row in 0 until 3) {
                Row(horizontalArrangement = Arrangement.spacedBy(pt(18))) {
                    for (col in 1..3) {
                        val digit = "${row * 3 + col}"
                        PinKey(digit, if (digit == "5") Modifier.focusRequester(five) else Modifier) { onDigit(digit) }
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(pt(18))) {
                if (onCancel != null) PinKey(tr(R.string.action_cancel), small = true, onClick = onCancel) else Spacer(Modifier.width(pt(140)))
                PinKey("0") { onDigit("0") }
                TvButton(onDelete, Modifier.width(pt(140)).height(pt(80)), contentPadding = PaddingValues(0.dp)) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Icon(TvIcons.delete, tr(R.string.action_delete), Modifier.size(pt(36))) }
                }
            }
        }
        Spacer(Modifier.height(pt(60)))
    }
    TvRequestFocus(five, "pin.5", delayMs = 80)
}

@Composable
private fun PinKey(label: String, modifier: Modifier = Modifier, small: Boolean = false, onClick: () -> Unit) {
    TvButton(onClick, modifier.width(pt(140)).height(pt(80)), contentPadding = PaddingValues(0.dp)) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text(label, style = if (small) TvType.title3 else TvType.title, textAlign = TextAlign.Center, maxLines = 1)
        }
    }
}

