package de.letzgo.stashy.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.text.font.FontWeight
import androidx.tv.material3.Icon
import androidx.tv.material3.Text
import de.letzgo.stashy.R
import de.letzgo.stashy.data.StashyPlus
import de.letzgo.stashy.tr
import kotlinx.coroutines.delay

/**
 * iOS: `TVDiscoverView` — the stashy+ tools Match and RateMe. While stashy+ is locked the tiles
 * stay with a lock and open the stashy+ page.
 */
@Composable
fun TvDiscover(memory: TvFocusMemory) {
    Column(
        Modifier.fillMaxSize().background(TvColors.background).verticalScroll(rememberScrollState()).padding(horizontal = pt(60), vertical = pt(40)),
        verticalArrangement = Arrangement.spacedBy(pt(40)),
    ) {
        Text(tr(R.string.discover), style = TvType.largeTitle.copy(fontWeight = FontWeight.Bold), color = Color.White)
        Row(horizontalArrangement = Arrangement.spacedBy(pt(48))) {
            // Match writes the ratings of performers, which a viewer may not.
            if (de.letzgo.stashy.data.ServerAccess.canEdit) Tile(tr(R.string.match), TvIcons.flame, Modifier.tvFocusMemory(memory, "match")) { TvMatchRoute() }
            Tile("RateMe", TvIcons.star, Modifier.tvFocusMemory(memory, "rateMe")) { TvRateMeRoute() }
        }
        if (!StashyPlus.isUnlocked) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(pt(12))) {
            Icon(TvIcons.lock, null, Modifier.size(pt(28)), tint = TvColors.secondary)
            Text(tr(R.string.hint_match_and_rateme_are_part), style = TvType.headline, color = TvColors.secondary)
        }
    }
}

@Composable
private fun Tile(title: String, icon: ImageVector, modifier: Modifier, route: () -> TvRoute) {
    val locked = !StashyPlus.isUnlocked
    TvCardButton({ TvNav.push(if (locked) TvSettingsPageRoute(TvSettingsEntry.StashyPlus) else route()) }, modifier) {
        Column(Modifier.width(pt(560)).height(pt(240)).background(Color.White.copy(alpha = 0.08f)).alpha(if (locked) 0.75f else 1f).padding(pt(36))) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                Icon(icon, null, Modifier.size(pt(72)), tint = TvColors.tint)
                Spacer(Modifier.weight(1f))
                if (locked) TvPill("stashy+", icon = TvIcons.lock)
            }
            Spacer(Modifier.weight(1f))
            Text(title, style = TvType.title2.copy(fontWeight = FontWeight.Bold), color = Color.White, maxLines = 1)
        }
    }
}

/** Re-checks the entitlement on an open tool: an expiring subscription must not leave it open behind the lock. */
@Composable
fun TvPlusGate(content: @Composable () -> Unit) {
    if (StashyPlus.isUnlocked) content()
    else remember { TvSettingsPageRoute(TvSettingsEntry.StashyPlus) }.Content()
}

/** iOS: `TVOptionPickerButton` — header button with the current value, Select opens the options. */
@Composable
fun <T> TvPickerButton(title: String, icon: ImageVector, options: List<TvOption<T>>, selection: T, onSelect: (T) -> Unit, modifier: Modifier = Modifier) {
    var open by remember { mutableStateOf(false) }
    TvChromeButton(icon, options.firstOrNull { it.value == selection }?.label ?: title, { open = true }, modifier)
    if (open) TvOptionDialog(title, options, selection, onSelect, onDismiss = { open = false })
}

/** iOS: `TVMatchActionLabel` — the wide action buttons of Match and RateMe. */
@Composable
fun TvToolButton(icon: ImageVector, title: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    TvButton(onClick, modifier.widthIn(min = pt(220)).height(pt(72)), contentPadding = PaddingValues(horizontal = pt(32))) {
        Row(Modifier.fillMaxHeight(), Arrangement.spacedBy(pt(12)), Alignment.CenterVertically) {
            Icon(icon, null, Modifier.size(pt(32)))
            Text(title, style = TvType.headline, maxLines = 1)
        }
    }
}

/**
 * Keeps the remote on the page of a tool whose content changes under it: the opening focus, then
 * [requester] again whenever [stage] changes and took the focused button with it. A null [stage]
 * (loading) has nothing to focus. While the user is in the header, the focus stays there.
 */
@Composable
fun TvStageFocus(memory: TvFocusMemory, requester: FocusRequester, stage: Any?, headerHasFocus: () -> Boolean) {
    TvInitialFocus(memory, requester, enabled = stage != null, name = "tool")
    val inputMode = LocalInputModeManager.current
    val last = remember { arrayOfNulls<Any>(1) }
    LaunchedEffect(stage) {
        if (stage == null) return@LaunchedEffect
        val previous = last[0]
        last[0] = stage
        if (previous == null || previous == stage || headerHasFocus()) return@LaunchedEffect
        repeat(5) {
            delay(60)
            inputMode.requestKeyboardMode()
            if (runCatching { requester.requestFocus() }.isSuccess && TvNav.contentHasFocus) return@LaunchedEffect
        }
    }
}
