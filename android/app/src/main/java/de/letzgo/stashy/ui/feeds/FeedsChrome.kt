package de.letzgo.stashy.ui.feeds

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.ui.composed
import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import de.letzgo.stashy.data.FeedsRepository
import de.letzgo.stashy.data.IdName
import de.letzgo.stashy.data.ReelsModeType
import de.letzgo.stashy.data.tools.AITagSuggestions
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.components.AITagSuggestionBar
import de.letzgo.stashy.ui.components.TagChipRow
import de.letzgo.stashy.ui.components.TagChips
import de.letzgo.stashy.ui.components.showsTagRow
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.oCounterIcon
import de.letzgo.stashy.ui.stashyGlass
import kotlin.math.roundToInt

/** iOS: `StashyExpandingDock` metrics shared by the Feeds chrome. */
object FeedsDock {
    const val inactiveIconOpacity = 0.72f
    val itemSpacing = 10.dp
    val circleSize = 40.dp
    val iconSize = 18.dp
    val activeHeight = 40.dp
    /** Round overlay buttons (Play · Mute · Rating · O-Counter). */
    val stackedButtonSize = 48.dp
    val activeHorizontalPadding = 14.dp
    val iconLabelSpacing = 8.dp
    val edgePadding = 16.dp
    val hashtagForeground = Color.White.copy(alpha = 0.8f)
}

/** iOS mode icons (`ReelsMode.icon`). */
val ReelsModeType.icon: ImageVector get() = when (this) {
    ReelsModeType.Scenes -> SF.film
    ReelsModeType.Verticals -> SF.rectangleGrid1x2
    ReelsModeType.Markers -> SF.bookmarkFill
    ReelsModeType.Clips -> SF.photoOnRectangleAngled
    ReelsModeType.Previews -> SF.playRectangleOnRectangleFill
    ReelsModeType.Pics -> SF.cameraFill
}

private val Capsule = RoundedCornerShape(50)

/** iOS: `StashyChromePillStyle` (glass capsule, min 40 pt). */
fun Modifier.chromePill(height: Dp = FeedsDock.activeHeight, width: Dp? = null): Modifier =
    this.height(height)
        .let { if (width != null) it.width(width) else it.widthIn(min = FeedsDock.circleSize) }
        .stashyGlass(Capsule)

/**
 * iOS: `StashySectionChromeBar` + `reelsNavBar` — the Feeds top bar: the feed dropdown
 * (`reelsModeDock`) at the leading edge, then trailing [delete] · sort dropdown
 * (`reelsSortMenu`) · Filter & Sort (`reelsFilterSortPill`). [onDelete] is null when the item on
 * screen has no delete button (setting off, Pics, markers).
 */
@Composable
fun FeedsTopBar(
    modes: List<ReelsModeType>,
    selected: ReelsModeType,
    onSelect: (ReelsModeType) -> Unit,
    sort: FeedsSortMenuState,
    onDelete: (() -> Unit)?,
    onFilterSort: () -> Unit,
    modifier: Modifier = Modifier,
) {
    // Over video the font scale is capped (OverlayMaxFontScale) so the bar does not eat the picture.
    de.letzgo.stashy.ui.CappedFontScale {
        Column(
            // iOS `.background(.bar)` + bottom divider, dark over the feed.
            modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.55f))
                .windowInsetsPadding(WindowInsets.statusBars),
        ) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = FeedsDock.activeHeight)
                    .padding(horizontal = FeedsDock.edgePadding).padding(top = 6.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(Modifier.weight(1f)) { FeedModeMenu(modes, selected, onSelect) }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    onDelete?.let { ChromePillIcon(SF.trash, tr(R.string.action_delete), it) }
                    FeedsSortMenu(sort)
                    ChromePillIcon(SF.sliderHorizontal3, tr(R.string.action_filter_and_sort_2), onFilterSort)
                }
            }
            HorizontalDivider(color = Color.White.copy(alpha = 0.15f))
        }
    }
}

/** iOS: icon-only `StashyChromePillStyle` button of the top bar (Delete, Filter & Sort). */
@Composable
private fun ChromePillIcon(icon: ImageVector, description: String, onClick: () -> Unit) {
    Box(
        Modifier.chromePill(width = FeedsDock.circleSize).noIndicationClick(onClick)
            .semantics { role = Role.Button },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, description, tint = Color.White.copy(alpha = FeedsDock.inactiveIconOpacity), modifier = Modifier.size(FeedsDock.iconSize))
    }
}

/**
 * iOS `reelsModeDock`: one menu named after the open feed (tinted capsule: icon · name ·
 * up/down chevron); it lists every enabled feed with its icon and a checkmark on the open one.
 */
@Composable
private fun FeedModeMenu(modes: List<ReelsModeType>, selected: ReelsModeType, onSelect: (ReelsModeType) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val colors = feedsMenuItemColors()
    Box {
        Row(
            Modifier
                .height(FeedsDock.activeHeight)
                .stashyGlass(Capsule, Appearance.tint)
                .noIndicationClick { open = true }
                .padding(horizontal = FeedsDock.activeHorizontalPadding)
                .semantics(mergeDescendants = true) { role = Role.Button; contentDescription = tr(R.string.label_feed_arg, selected.title) },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(selected.icon, null, tint = Color.White, modifier = Modifier.size(16.dp))
            Text(
                selected.title, style = IosTypography.subheadline.copy(fontWeight = FontWeight.SemiBold),
                color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
            Icon(SF.chevronUpChevronDown, null, tint = Color.White, modifier = Modifier.size(14.dp))
        }
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = de.letzgo.stashy.ui.Theme.palette.secondaryBackground, shape = RoundedCornerShape(12.dp)) {
            modes.forEach { m ->
                DropdownMenuItem(
                    text = { Text(m.title) },
                    leadingIcon = { Icon(m.icon, null) },
                    trailingIcon = { if (m == selected) Icon(SF.checkmark, tr(R.string.selected)) },
                    colors = colors,
                    // Same as tapping a mode pill did; the open feed again is a no-op.
                    onClick = { open = false; if (m != selected) onSelect(m) },
                )
            }
        }
    }
}

/** iOS: `reelsCriterionChipsRow` — active performer / studio / tags, tap removes. */
@Composable
fun FeedsCriterionChips(
    performer: IdName?,
    studio: IdName?,
    tags: List<IdName>,
    onClearPerformer: () -> Unit,
    onClearStudio: () -> Unit,
    onRemoveTag: (IdName) -> Unit,
    modifier: Modifier = Modifier,
) {
    // Same metrics as the tag chips: 32 dp chips in a 40 dp touch row, 8 dp apart (font scale capped over video).
    de.letzgo.stashy.ui.CappedFontScale { androidx.compose.runtime.CompositionLocalProvider(androidx.compose.material3.LocalMinimumInteractiveComponentSize provides TagChips.rowHeight) {
        Row(
            modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                .padding(horizontal = FeedsDock.edgePadding, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(TagChips.spacing),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            performer?.let { CriterionChip(it.name ?: "") { onClearPerformer() } }
            studio?.let { CriterionChip(it.name ?: "") { onClearStudio() } }
            tags.forEach { t -> CriterionChip("#${t.name}") { onRemoveTag(t) } }
        }
    } }
}

/** Active criterion as a Material `InputChip` (tap removes), styled like the tag chips over media. */
@Composable
private fun CriterionChip(label: String, onClick: () -> Unit) {
    androidx.compose.material3.InputChip(
        selected = false,
        onClick = onClick,
        label = { Text(label, style = androidx.compose.material3.MaterialTheme.typography.labelLarge, maxLines = 1) },
        trailingIcon = { Icon(SF.xmark, tr(R.string.action_remove), Modifier.size(androidx.compose.material3.InputChipDefaults.IconSize)) },
        colors = androidx.compose.material3.InputChipDefaults.inputChipColors(
            containerColor = Color.Black.copy(alpha = 0.45f),
            labelColor = Color.White,
            trailingIconColor = Color.White,
        ),
        border = androidx.compose.material3.InputChipDefaults.inputChipBorder(
            enabled = true, selected = false, borderColor = Color.White.copy(alpha = 0.25f),
        ),
    )
}

/** iOS: `ChromePillIconButton` (48 pt glass circle). Also used by the image fullscreen viewers. */
@Composable
fun ChromePillIconButton(icon: ImageVector, description: String, enabled: Boolean = true, onClick: () -> Unit) {
    Box(
        Modifier.size(FeedsDock.stackedButtonSize).stashyGlass(CircleShape)
            .let { if (enabled) it.noIndicationClick(onClick) else it },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, description, tint = if (enabled) FeedsDock.hashtagForeground else Color.White.copy(alpha = 0.35f), modifier = Modifier.size(FeedsDock.iconSize))
    }
}

/** iOS: `reelsRateChrome` — O-Counter (tap +1, long press menu) and Rating (menu). */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun FeedsRateChrome(item: FeedItem, onOCounter: (FeedsRepository.OMutation) -> Unit, onRating: (Int?) -> Unit, onAddMarker: (() -> Unit)? = null) {
    val oCount = item.oCounter ?: 0
    val stars = ((item.rating100 ?: 0) / 20.0).roundToInt().coerceIn(0, 5)
    var oMenu by remember { mutableStateOf(false) }
    var ratingMenu by remember { mutableStateOf(false) }
    Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box {
            StackedPill(
                icon = oCounterIcon(Appearance.oCounterIcon, filled = oCount > 0),
                value = "$oCount",
                active = oCount > 0,
                modifier = Modifier.combinedClickable(
                    interactionSource = remember { MutableInteractionSource() }, indication = null,
                    onClick = { onOCounter(FeedsRepository.OMutation.Increment) },
                    onLongClick = { if (oCount > 0) oMenu = true },
                ),
            )
            // iOS `oCounterRemovalMenu`.
            de.letzgo.stashy.ui.components.OCounterMenu(
                oMenu, oCount, onDismiss = { oMenu = false },
                onDecrement = { onOCounter(FeedsRepository.OMutation.Decrement) }, onReset = { onOCounter(FeedsRepository.OMutation.Reset) },
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box {
            StackedPill(SF.starFill, "$stars", stars > 0, Modifier.noIndicationClick { ratingMenu = true })
            DropdownMenu(ratingMenu, onDismissRequest = { ratingMenu = false }) {
                DropdownMenuItem(
                    text = { Text(tr(R.string.action_clear_rating)) },
                    trailingIcon = { if (stars == 0) Icon(SF.checkmark, null) },
                    onClick = { ratingMenu = false; onRating(0) },
                )
                HorizontalDivider()
                for (s in 1..5) DropdownMenuItem(
                    text = { Text("★".repeat(s)) },
                    trailingIcon = { if (stars == s) Icon(SF.checkmark, null) },
                    onClick = { ratingMenu = false; onRating(s * 20) },
                )
            }
        }
        // Optional (Settings › Feeds): a marker at the current position of a whole scene.
        if (onAddMarker != null) ChromePillIconButton(de.letzgo.stashy.ui.player.PlayerIcons.addMarker, tr(R.string.action_add_marker), onClick = onAddMarker)
        }
    }
}

/**
 * Round count button of the trailing control stack (O-Counter · Rating): icon over the count.
 * Shared with the image fullscreen viewers so both stacks always look identical.
 */
@Composable
fun StackedPill(icon: ImageVector, value: String, active: Boolean, modifier: Modifier = Modifier, contentDescription: String? = null) {
    Column(
        // Min 48 dp circle; grows (to a rounded capsule) if the capped font scale needs more room.
        Modifier.sizeIn(minWidth = FeedsDock.stackedButtonSize, minHeight = FeedsDock.stackedButtonSize).stashyGlass(RoundedCornerShape(50)).then(modifier).padding(4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(icon, contentDescription, tint = Color.White.copy(alpha = if (active) 1f else FeedsDock.inactiveIconOpacity), modifier = Modifier.size(FeedsDock.iconSize))
        Text(value, style = IosTypography.caption2.copy(fontWeight = FontWeight.SemiBold), color = Color.White.copy(alpha = FeedsDock.inactiveIconOpacity))
    }
}

/**
 * iOS: `reelsInfoOverlay` — avatar · performer / title on the leading side, the control stack
 * (O-Counter, Rating, Mute; Play only for animated clips, videos play / pause in the time bar) trailing (Delete sits in the top bar), hashtags in their own row below.
 */
@Composable
fun FeedsInfoOverlay(
    item: FeedItem,
    mode: ReelsModeType,
    isMuted: Boolean,
    isPlaying: Boolean,
    onPerformerFilter: (FeedPerformer) -> Unit,
    onPerformerOpen: (FeedPerformer) -> Unit,
    onTitle: () -> Unit,
    onTag: (IdName) -> Unit,
    onAddTags: () -> Unit,
    onRemoveTag: (IdName) -> Unit,
    onOCounter: (FeedsRepository.OMutation) -> Unit,
    onRating: (Int?) -> Unit,
    onToggleMute: () -> Unit,
    onTogglePlay: () -> Unit,
    pausesAdvance: Boolean,
    onAddPerformers: (() -> Unit)? = null,
    onAddMarker: (() -> Unit)? = null,
    /** False while a tap hid the chrome but the O Count and rating stay ("Keep Rating Visible"): the rest fades out, keeping its space. */
    chrome: Boolean = true,
) {
    // Over video: text follows the system font scale up to OverlayMaxFontScale (1.3×) so the
    // overlay never covers most of the clip; containers below wrap their content.
    de.letzgo.stashy.ui.CappedFontScale { FeedsInfoOverlayContent(
        item, mode, isMuted, isPlaying, onPerformerFilter, onPerformerOpen, onTitle, onTag, onAddTags,
        onRemoveTag, onOCounter, onRating, onToggleMute, onTogglePlay, pausesAdvance, onAddPerformers, onAddMarker, chrome,
    ) }
}

@Composable
private fun FeedsInfoOverlayContent(
    item: FeedItem,
    mode: ReelsModeType,
    isMuted: Boolean,
    isPlaying: Boolean,
    onPerformerFilter: (FeedPerformer) -> Unit,
    onPerformerOpen: (FeedPerformer) -> Unit,
    onTitle: () -> Unit,
    onTag: (IdName) -> Unit,
    onAddTags: () -> Unit,
    onRemoveTag: (IdName) -> Unit,
    onOCounter: (FeedsRepository.OMutation) -> Unit,
    onRating: (Int?) -> Unit,
    onToggleMute: () -> Unit,
    onTogglePlay: () -> Unit,
    pausesAdvance: Boolean,
    onAddPerformers: (() -> Unit)?,
    onAddMarker: (() -> Unit)?,
    chrome: Boolean,
) {
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = FeedsDock.edgePadding), verticalAlignment = Alignment.Bottom) {
            Row(Modifier.weight(1f).chromePart(chrome), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                // All performers, like the Pics header (`ImageCatalogFeedHeader`): overlapping
                // avatars (tap → performer detail) and the names joined by "&" (tap → filter).
                // Both rows scroll horizontally when they overflow and start over per item.
                val performers = item.performers
                if (performers.isNotEmpty()) PerformerAvatarStack(item.id, performers, onPerformerOpen)
                Column(Modifier.weight(1f, fill = false), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    // "+" right after the names (also for a row without performers): adds
                    // performers to the scene / parent scene / image (`AddPerformersSheet`).
                    if (performers.isNotEmpty() || onAddPerformers != null) Row(verticalAlignment = Alignment.CenterVertically) {
                        if (performers.isNotEmpty()) PerformerNamesRow(item.id, performers, onPerformerFilter, Modifier.weight(1f, fill = false))
                        onAddPerformers?.let { AddPerformerButton(leading = performers.isEmpty(), onClick = it) }
                    }
                    item.title?.takeIf { it.isNotEmpty() }?.let { title ->
                        Text(
                            title, color = Color.White.copy(alpha = 0.85f), fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = if (item.titleLinkScene != null) Modifier.noIndicationClick(onTitle) else Modifier,
                        )
                    }
                }
            }
            Spacer(Modifier.width(8.dp))
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (mode != ReelsModeType.Pics && item.canRate) FeedsRateChrome(item, onOCounter, onRating, onAddMarker)
                Box(Modifier.chromePart(chrome)) { ChromePillIconButton(if (isMuted) SF.speakerSlashFill else SF.speakerWave2Fill, if (isMuted) tr(R.string.unmute) else tr(R.string.mute), enabled = item.isVideo, onClick = onToggleMute) }
                // Videos play and pause from the time bar ([FeedsScrubber]); only an animated clip,
                // which has no time bar, keeps a button here (iOS parity).
                if (!item.isVideo && pausesAdvance) {
                    Box(Modifier.chromePart(chrome)) { ChromePillIconButton(if (isPlaying) SF.pauseFill else SF.playFill, if (isPlaying) tr(R.string.action_pause) else tr(R.string.action_play), onClick = onTogglePlay) }
                }
            }
        }
        // Hashtags on their own full-width row (iOS: top 8): the shared Material [TagChipRow] —
        // pinned "Add tag" (edit mode, opens `AddTagsSheet`), scrolling `#tag` chips (tap toggles
        // the tag filter, long press → "Remove tag" in edit mode) and the Tag Suggestion chips
        // (stashy+) inline, so the row also exists for an untagged item. The 40 dp slot is kept
        // even without a row, so the overlay does not jump between clips.
        val showsRow = showsTagRow(item.tags)
        Box(Modifier.padding(top = 8.dp - TagChips.touchInset).fillMaxWidth().heightIn(min = TagChips.rowHeight).chromePart(chrome)) {
            if (showsRow) {
                TagChipRow(
                    itemId = item.id,
                    tags = item.tags,
                    modifier = Modifier.padding(horizontal = FeedsDock.edgePadding),
                    onAddTag = onAddTags,
                    onTagClick = onTag,
                    onRemoveTag = onRemoveTag,
                    canRemove = { it.id != item.primaryTagId },
                ) {
                    // iOS: `AITagSuggestionBar(target: item.aiTagTarget)` inline after the tags;
                    // the row follows through the `TagsUpdated` patch of [FeedsModel].
                    AITagSuggestionBar(item.aiTagTarget) { }
                }
            }
        }
    }
}

/** Max avatars visible side by side before the stack scrolls (keeps room for the names). */
private const val VisibleAvatarCount = 3
private val AvatarOverlap = 10.dp

@Composable
private fun PerformerAvatarStack(itemId: String, performers: List<FeedPerformer>, onOpen: (FeedPerformer) -> Unit) {
    val scroll = remember(itemId) { ScrollState(0) }
    val step = FeedsDock.circleSize - AvatarOverlap
    val maxWidth = FeedsDock.circleSize + step * (VisibleAvatarCount - 1)
    Row(
        Modifier.widthIn(max = maxWidth).horizontalScroll(scroll),
        horizontalArrangement = Arrangement.spacedBy(-AvatarOverlap),
    ) {
        performers.forEach { p -> PerformerThumbnail(p) { onOpen(p) } }
    }
}

@Composable
private fun PerformerNamesRow(itemId: String, performers: List<FeedPerformer>, onFilter: (FeedPerformer) -> Unit, modifier: Modifier = Modifier) {
    val scroll = remember(itemId) { ScrollState(0) }
    Row(
        modifier.horizontalScroll(scroll),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        performers.forEachIndexed { i, p ->
            Text(
                p.name, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 1,
                modifier = Modifier.noIndicationClick { onFilter(p) },
            )
            if (i < performers.size - 1) Text("&", color = Color.White.copy(alpha = 0.75f), fontSize = 15.sp, maxLines = 1)
        }
    }
}

/**
 * Small glass "+" (26 dp) after the performer names. The 48 dp touch target is laid out only
 * horizontally; vertically it overhangs the 26 dp the row reports, so the names / title stack
 * keeps its height. As the row's first element ([leading]) the glass circle sits flush with the
 * title below; the target then overhangs to the left instead.
 */
@Composable
fun AddPerformerButton(leading: Boolean, onClick: () -> Unit) {
    val visual = 26.dp
    val target = 48.dp
    Box(
        Modifier
            .layout { measurable, constraints ->
                val t = target.roundToPx(); val v = visual.roundToPx()
                val placeable = measurable.measure(constraints.copy(minWidth = t, maxWidth = t, minHeight = t, maxHeight = t))
                val inset = if (leading) (t - v) / 2 else 0
                layout(t - inset, v) { placeable.place(-inset, (v - t) / 2) }
            }
            .semantics { role = Role.Button }
            .noIndicationClick(onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(visual).stashyGlass(CircleShape), contentAlignment = Alignment.Center) {
            Icon(SF.plus, tr(R.string.action_add_performer), tint = Color.White, modifier = Modifier.size(16.dp))
        }
    }
}

@Composable
private fun PerformerThumbnail(p: FeedPerformer, onClick: () -> Unit) {
    val size = FeedsDock.circleSize
    Box(
        Modifier.size(size).clip(CircleShape).background(Appearance.tint.copy(alpha = 0.2f))
            .border(2.dp, Appearance.tint, CircleShape).noIndicationClick(onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(SF.personFill, null, tint = Color.White.copy(alpha = 0.7f), modifier = Modifier.size(18.dp))
        p.thumbnailURL?.let {
            // Head-and-shoulders shots lose the face to a centred crop → top alignment.
            AsyncImage(it, p.name, contentScale = ContentScale.Crop, alignment = Alignment.TopCenter, modifier = Modifier.size(size).clip(CircleShape))
        }
    }
}

/**
 * iOS: `IsolatedScrubberBar` — the shared `AetherTimeBar` (44 pt glass capsule: elapsed · track ·
 * remaining · play / pause) with 16 pt sides and 8 pt above / below. The scrub preview shows
 * [previewImageAt] (Scenes / Markers: the scene's sprite tile, iOS `ReelsView` scrub stills)
 * when it has one for the scrubbed time, else the row's poster ([placeholderURL]).
 */
@Composable
fun FeedsScrubber(
    time: Double,
    duration: Double,
    placeholderURL: String?,
    aspectRatio: Float? = null,
    previewImageAt: ((Double) -> androidx.compose.ui.graphics.ImageBitmap?)? = null,
    /** Play / pause at the bar's trailing end (iOS `IsolatedScrubberBar.playPause`). */
    playPause: de.letzgo.stashy.ui.player.TimeBarPlayPause? = null,
    /** Dots on the track (Feeds › Scenes: the scene's markers). */
    markers: List<de.letzgo.stashy.ui.player.TimeBarMarker> = emptyList(),
    /** A swipe over the picture moves the bar: it shows the still like its own scrub. */
    isSwiping: Boolean = false,
    onScrub: (Double) -> Unit,
    onScrubEnd: (Double) -> Unit,
) {
    var scrubbing by remember { mutableStateOf(false) }
    var previewImage by remember(previewImageAt) { mutableStateOf<androidx.compose.ui.graphics.ImageBitmap?>(null) }
    LaunchedEffect(isSwiping, if (isSwiping) time else 0.0) {
        if (isSwiping) previewImageAt?.invoke(time)?.let { previewImage = it } else if (!scrubbing) previewImage = null
    }
    // Over video: capped font scale (the 44 dp capsule keeps its height up to 1.3×).
    de.letzgo.stashy.ui.CappedFontScale { de.letzgo.stashy.ui.player.TimeBar(
        currentTime = time,
        duration = duration,
        isScrubbing = scrubbing || isSwiping,
        previewImage = previewImage,
        previewPlaceholderURL = placeholderURL,
        previewAspectRatio = aspectRatio,
        markers = markers,
        modifier = Modifier.padding(horizontal = 16.dp).padding(top = 8.dp, bottom = 8.dp),
        playPause = playPause,
        onScrubChanged = { s ->
            scrubbing = true
            // A missing tile (sheet still loading, gap in the VTT) keeps the last still.
            previewImageAt?.invoke(s)?.let { previewImage = it }
            onScrub(s)
        },
        onScrubEnded = { s -> scrubbing = false; previewImage = null; onScrubEnd(s) },
    ) }
}

/** `m:ss` / `h:mm:ss`. */
fun formatTime(seconds: Double): String {
    val s = seconds.coerceAtLeast(0.0).toInt()
    val h = s / 3600; val m = (s % 3600) / 60; val sec = s % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, sec) else "%d:%02d".format(m, sec)
}

/** Click without ripple (iOS `.buttonStyle(.plain)`). */
fun Modifier.noIndicationClick(onClick: () -> Unit): Modifier = composed {
    clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onClick)
}

/**
 * Fades a part out with the chrome but keeps its space: once faded it is not placed, so it takes
 * no taps and everything else stays where it is ("Keep Rating Visible").
 */
fun Modifier.chromePart(visible: Boolean): Modifier = composed {
    val a by androidx.compose.animation.core.animateFloatAsState(if (visible) 1f else 0f, androidx.compose.animation.core.tween(200), label = "chromePart")
    alpha(a).layout { m, c ->
        val pl = m.measure(c)
        layout(pl.width, pl.height) { if (a > 0f) pl.place(0, 0) }
    }
}
