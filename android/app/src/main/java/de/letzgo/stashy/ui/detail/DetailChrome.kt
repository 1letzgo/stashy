package de.letzgo.stashy.ui.detail

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import de.letzgo.stashy.ui.scaledIconSize
import android.widget.Toast
import androidx.compose.material.icons.automirrored.filled.Sort
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import coil3.compose.SubcomposeAsyncImage
import de.letzgo.stashy.data.Prefs
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.MainTab
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.OverflowItem
import de.letzgo.stashy.ui.TopBarAction
import de.letzgo.stashy.ui.TopBarOverflowMenu
import de.letzgo.stashy.ui.nativeTopBarPadding
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.NativeTextField
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.Tokens
import de.letzgo.stashy.ui.cardShadow
import de.letzgo.stashy.ui.floatingShadow
import de.letzgo.stashy.ui.noRippleClickable
import de.letzgo.stashy.ui.stashyGlass
import kotlinx.coroutines.launch

/** iOS: `StashyExpandingDock` metrics. */
internal object Dock {
    val circleSize = 40.dp
    val iconSize = 18.dp
    val activeHeight = 40.dp
    val stackedButtonSize = 48.dp
    const val inactiveIconOpacity = 0.72f
    val edgePadding = 16.dp
    val activeHorizontalPadding = 14.dp
    /** Height of [DetailNavBar] (pill + 8pt vertical padding). */
    val barHeight = 56.dp
}

/** Section icons in the detail chrome bar (iOS `PerformerDetailView.DetailTab` & co.). */
enum class DetailTab(@androidx.annotation.StringRes private val titleRes: Int) {
    Scenes(R.string.scenes), Galleries(R.string.galleries), Studios(R.string.studios), Performers(R.string.performers),
    Tags(R.string.tags), Groups(R.string.groups), Images(R.string.images),
    /** Performer detail only: performers who share scenes with this one ([de.letzgo.stashy.data.CoPerformersRepository]). */
    AppearsWith(R.string.appears_with);
    /** Read on use: a constant must not freeze its text at class load. */
    val title: String get() = tr(titleRes)

    val icon: ImageVector get() = when (this) {
        Scenes -> SF.film; Galleries -> SF.photoStack; Studios -> SF.building2; Performers -> SF.personFill
        Tags -> SF.tag; Groups -> SF.rectangleStackFill; Images -> SF.photo; AppearsWith -> SF.person2
    }
}

/** Short status message (iOS `ToastManager.shared.show`). */
internal fun detailToast(message: String) {
    de.letzgo.stashy.ui.tools.showToast(message)
}

/** Height of the [DetailTopBar] row below the status bar (48dp row + hairline, like the Home breadcrumb strip). */
internal val DetailTopBarHeight: Dp = 48.5.dp

/** Top padding for detail content under [DetailTopBar]. */
@Composable
internal fun detailTopPadding(): Dp =
    WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + DetailTopBarHeight + Tokens.Chrome.contentTopGap

/** iOS: `StashyChromePillStyle` round icon button (glass, optional tint fill) — media overlays only. */
@Composable
internal fun DockIconButton(
    icon: ImageVector,
    contentDescription: String,
    modifier: Modifier = Modifier,
    selected: Boolean = false,
    iconTint: Color = Color.White.copy(alpha = Dock.inactiveIconOpacity),
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Box(
        modifier
            .size(Dock.circleSize)
            .floatingShadow()
            .stashyGlass(CircleShape, if (selected) Appearance.tint else null)
            .clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription, tint = if (selected) Color.White else iconTint, modifier = Modifier.size(Dock.iconSize))
    }
}

/**
 * iOS: `DetailBreadcrumbRow` in a `StashySectionChromeBar`, built like the overviews' Home
 * breadcrumb ([de.letzgo.stashy.ui.catalog.HomeBreadcrumbStrip]): Back · a dropdown naming the
 * shown section ([tabs], [selected]; one section is a plain label) and at the right the
 * section's controls — active slots (download running / done), favorite, the section's sort
 * menu ([sort]), its filter & sort settings ([settings]) and the "⋮" overflow with the other
 * slots (download, select …) and Edit. There is no title and no tab strip any more; the
 * entity's name is in the hero header.
 *
 * Without [selected] (gallery selection mode) the row shows [title] and every slot as an icon.
 */
@Composable
internal fun DetailTopBar(
    title: String,
    tabs: List<DetailTab>,
    selected: DetailTab?,
    onSelect: (DetailTab) -> Unit,
    slots: List<ChromeSlot> = emptyList(),
    settings: de.letzgo.stashy.ui.catalog.CatalogChromeSlot? = null,
    sort: de.letzgo.stashy.ui.catalog.CatalogController<*>? = null,
    isFavorite: Boolean? = null,
    favoriteBusy: Boolean = false,
    onFavorite: () -> Unit = {},
    onEdit: (() -> Unit)? = null,
    editLabel: String = tr(R.string.action_edit),
    /** A page may name a section differently (a tag's Tags section is "Sub-Tags"). */
    tabTitle: (DetailTab) -> String = { it.title },
) {
    val p = Theme.palette
    val breadcrumb = selected != null
    val inline = slots.filter { !it.inOverflow && (!breadcrumb || it.isActive) }
    val overflow = slots.filter { it !in inline }
    val canEdit = onEdit != null && Appearance.isEditModeEnabled
    Column(
        Modifier.fillMaxWidth().background(p.background)
            .windowInsetsPadding(WindowInsets.statusBars),
    ) {
        Row(
            Modifier.fillMaxWidth().height(DetailTopBarHeight - 0.5.dp).padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = { Nav.pop() }) {
                Icon(androidx.compose.material.icons.Icons.AutoMirrored.Filled.ArrowBack, tr(R.string.back), tint = p.text)
            }
            // Takes the free width, so a long section name shortens instead of pushing the icons out.
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                if (selected != null) {
                    de.letzgo.stashy.ui.catalog.BreadcrumbSectionMenu(
                        current = selected,
                        items = if (selected in tabs) tabs else listOf(selected),
                        title = tabTitle,
                        icon = { it.icon },
                        onSelect = onSelect,
                    )
                } else {
                    Text(
                        title, Modifier.padding(horizontal = 8.dp), style = MaterialTheme.typography.titleLarge,
                        color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            CompositionLocalProvider(LocalContentColor provides p.text) {
                inline.forEach { s ->
                    TopBarAction(s.icon, s.label, tint = if (s.isActive) Appearance.tint else null, onClick = s.onClick)
                }
                if (isFavorite != null && de.letzgo.stashy.data.ServerAccess.canEdit) {
                    TopBarAction(
                        if (isFavorite) SF.heartFill else SF.heart,
                        if (isFavorite) tr(R.string.action_remove_favorite) else tr(R.string.action_add_favorite),
                        tint = if (isFavorite) StashyColors.systemRed else null,
                        enabled = !favoriteBusy,
                        onClick = onFavorite,
                    )
                }
                sort?.let { de.letzgo.stashy.ui.catalog.SortMenu(it, offersForYou = false) }
                settings?.let { de.letzgo.stashy.ui.catalog.FilterSortAction(it) }
                if (overflow.isNotEmpty() || canEdit) {
                    TopBarOverflowMenu { dismiss ->
                        overflow.forEach { s -> OverflowItem(s.label, s.icon, dismiss, onClick = s.onClick) }
                        if (canEdit) OverflowItem(editLabel, SF.pencil, dismiss) { onEdit?.invoke() }
                    }
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(p.separator))
    }
}

/** Optional hook for the "Feeds" pill in detail headers (wired by the Feeds port). */
object DetailFeedsLink {
    sealed interface Target {
        data class Performer(val id: String, val name: String) : Target
        data class Studio(val id: String, val name: String) : Target
        data class Tag(val id: String, val name: String) : Target
    }
    var open: ((Target) -> Unit)? = null

    fun navigate(target: Target) {
        open?.invoke(target) ?: when (target) {
            is Target.Performer -> de.letzgo.stashy.ui.feeds.FeedsNav.openFiltered(performer = de.letzgo.stashy.data.IdName(target.id, target.name))
            is Target.Studio -> de.letzgo.stashy.ui.feeds.FeedsNav.openFiltered(studio = de.letzgo.stashy.data.IdName(target.id, target.name))
            is Target.Tag -> de.letzgo.stashy.ui.feeds.FeedsNav.openFiltered(tags = listOf(de.letzgo.stashy.data.IdName(target.id, target.name)))
        }
    }
}

/**
 * iOS `DetailHeroFeedsButton`: compact 24dp capsule, tint-washed fill, pill-accent icon + "Feeds".
 * [contentColor] overrides the accent (over a picture).
 */
@Composable
internal fun FeedsPill(contentColor: Color? = null, onClick: () -> Unit) {
    HeroPill(tr(R.string.action_open_in_feeds), onClick, contentColor) { color ->
        Icon(SF.playRectangleOnRectangle, null, tint = color, modifier = Modifier.size(13.dp))
        Text(tr(R.string.feeds), fontSize = 12.sp, lineHeight = 14.sp, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
    }
}

/** Expand/collapse chevron pill, same chrome and height as [FeedsPill] (iOS `detailHeroPill`). */
@Composable
internal fun ExpandPill(expanded: Boolean, onToggle: () -> Unit) {
    HeroPill(if (expanded) tr(R.string.action_show_less) else tr(R.string.action_show_more), onToggle) { color ->
        Icon(if (expanded) SF.chevronUp else SF.chevronDown, null, tint = color, modifier = Modifier.size(13.dp))
    }
}

/** iOS `DetailHeroPillModifier`: 24pt capsule, 10pt horizontal padding, tint 0.15 fill. */
@Composable
private fun HeroPill(label: String, onClick: () -> Unit, contentColor: Color? = null, content: @Composable RowScope.(Color) -> Unit) {
    val color = contentColor ?: Theme.palette.pillAccent
    Row(
        Modifier.heightIn(min = 24.dp).clip(CircleShape)
            .background(if (contentColor != null) Color.Black.copy(alpha = 0.45f) else Appearance.tint.copy(alpha = 0.15f))
            .clickable(onClickLabel = label, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label }
            .padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) { content(color) }
}

/** Columns of the legacy [DetailHeaderCard] grid; collapsed headers show whole rows of it. */
internal const val DetailGridColumns = 2

/** iOS `DetailHeroCard.infoGrid`: `min(max(count, 2), 4)` flexible columns. */
internal fun heroGridColumns(count: Int): Int = count.coerceIn(2, 4)

/**
 * Label/value grid of the detail headers (11 sp secondary label, 11 sp medium value, one line each).
 * [shadow] adds the iOS text shadow used on a picture.
 */
@Composable
internal fun DetailItemsGrid(
    items: List<DetailItem>,
    labelColor: Color = Theme.palette.secondaryText,
    valueColor: Color = Theme.palette.text,
    columns: Int = DetailGridColumns,
    shadow: Boolean = false,
) {
    val textShadow = if (shadow) Shadow(Color.Black.copy(alpha = 0.4f), Offset(0f, 2f), 4f) else null
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items.chunked(columns).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { d ->
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(d.label, fontSize = 11.sp, lineHeight = 13.sp, color = labelColor, maxLines = 1, overflow = TextOverflow.Ellipsis, style = TextStyle(shadow = textShadow))
                        Text(d.value, fontSize = 11.sp, lineHeight = 13.sp, fontWeight = FontWeight.Medium, color = valueColor, maxLines = 1, overflow = TextOverflow.Ellipsis, style = TextStyle(shadow = textShadow))
                    }
                }
                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

/** Round expand/collapse chevron at the header's bottom-right ([DetailHeaderCard]). */
@Composable
internal fun BoxScope.HeaderExpandButton(expanded: Boolean, onToggle: () -> Unit) {
    Box(
        Modifier.align(Alignment.BottomEnd).padding(8.dp).size(scaledIconSize(22.dp)).clip(CircleShape)
            .background(Appearance.tint.copy(alpha = 0.15f)).clickable(onClick = onToggle),
        contentAlignment = Alignment.Center,
    ) {
        Icon(if (expanded) SF.chevronUp else SF.chevronDown, if (expanded) tr(R.string.collapse) else tr(R.string.expand), tint = Theme.palette.pillAccent, modifier = Modifier.size(scaledIconSize(14.dp)))
    }
}

/** Card container shared by all detail headers (secondary background, hairline, shadow). */
@Composable
internal fun HeaderCardFrame(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    val p = Theme.palette
    val shape = RoundedCornerShape(Tokens.Radius.card)
    Box(
        modifier.fillMaxWidth().cardShadow(shape).clip(shape).background(p.secondaryBackground)
            .border(0.5.dp, p.text.copy(alpha = 0.1f), shape).animateContentSize(),
        content = content,
    )
}

/**
 * iOS: the Performer/Tag/Group/Gallery header — 72pt thumbnail strip flush left (min 115pt),
 * name (title2 bold), optional Feeds pill, the first four details (all when expanded), extra
 * text when expanded and the expand chevron when there is more to show.
 */
@Composable
internal fun DetailHeaderCard(
    title: String,
    imageUrl: String?,
    placeholderIcon: ImageVector,
    items: List<DetailItem>,
    expandable: Boolean,
    expanded: Boolean,
    onToggle: () -> Unit,
    titleMaxLines: Int = 1,
    imageContent: (@Composable BoxScope.() -> Unit)? = null,
    onFeeds: (() -> Unit)? = null,
    expandedContent: (@Composable ColumnScope.() -> Unit)? = null,
) {
    val p = Theme.palette
    HeaderCardFrame {
        // The text column sets the height; the strip matches it (no intrinsics: Coil's
        // SubcomposeAsyncImage cannot answer intrinsic measurements).
        Box(Modifier.fillMaxWidth().heightIn(min = 115.dp)) {
            Box(Modifier.matchParentSize()) {
            Box(
                Modifier.width(72.dp).fillMaxHeight()
                    .background(Color.Gray.copy(alpha = 0.1f)),
            ) {
                if (imageContent != null) imageContent()
                else if (imageUrl != null) {
                    SubcomposeAsyncImage(
                        imageUrl, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, alignment = Alignment.TopCenter,
                        loading = { Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator(Modifier.size(16.dp), color = p.secondaryText, strokeWidth = 2.dp) } },
                        error = { HeaderPlaceholder(placeholderIcon) },
                    )
                } else HeaderPlaceholder(placeholderIcon)
            }
            }
            Column(
                Modifier.fillMaxWidth().heightIn(min = 115.dp).padding(start = 72.dp + 12.dp, end = 12.dp, top = 10.dp, bottom = 10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        title, Modifier.weight(1f), style = IosTypography.title2.copy(fontWeight = FontWeight.Bold), color = p.text,
                        maxLines = if (expanded) Int.MAX_VALUE else titleMaxLines, overflow = TextOverflow.Ellipsis,
                    )
                    if (onFeeds != null) FeedsPill(onClick = onFeeds)
                }
                val visible = if (expanded) items else items.take(4)
                if (visible.isNotEmpty()) DetailItemsGrid(visible)
                if (expanded && expandedContent != null) expandedContent()
                if (expandable) Spacer(Modifier.height(scaledIconSize(18.dp)))
            }
        }
        if (expandable) HeaderExpandButton(expanded, onToggle)
    }
}

@Composable
private fun HeaderPlaceholder(icon: ImageVector) {
    Box(Modifier.fillMaxSize(), Alignment.Center) {
        Icon(icon, null, tint = StashyColors.appAccent.copy(alpha = 0.5f), modifier = Modifier.size(28.dp))
    }
}

/** Header URL row (iOS: "URL" label + tinted link). */
@Composable
internal fun HeaderLink(url: String) {
    val handler = LocalUriHandler.current
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("URL", fontSize = 11.sp, color = Theme.palette.secondaryText)
        Text(
            url, fontSize = 11.sp, fontWeight = FontWeight.Bold, color = de.letzgo.stashy.ui.textAccent(), maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.clickable { runCatching { handler.openUri(url) } },
        )
    }
}

/** Header link list (iOS performer header, expanded): "Links" label + one tinted row per URL (host + path, tap opens it). */
@Composable
internal fun HeaderLinks(urls: List<String>) {
    val handler = LocalUriHandler.current
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(tr(R.string.links).uppercase(), fontSize = 11.sp, color = Theme.palette.secondaryText)
        urls.forEach { link ->
            val target = if (link.contains("://")) link else "https://$link"
            val label = link.substringAfter("://").removePrefix("www.").trimEnd('/')
            Text(
                label, fontSize = 11.sp, fontWeight = FontWeight.Bold, color = de.letzgo.stashy.ui.textAccent(), maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth().clickable { runCatching { handler.openUri(target) } }.padding(vertical = 2.dp),
            )
        }
    }
}

/**
 * One list action of a detail page (iOS `CatalogChromeSlot`) — an app bar icon of
 * [DetailTopBar], or an overflow menu entry when [inOverflow].
 */
internal class ChromeSlot(
    val icon: ImageVector,
    val label: String,
    val isActive: Boolean = false,
    val inOverflow: Boolean = false,
    val onClick: () -> Unit,
)

// MARK: - Edit sheets

/** A text row of the iOS edit `Form`. */
internal class EditField(
    val label: String,
    initial: String,
    val keyboard: KeyboardType = KeyboardType.Text,
    val multiline: Boolean = false,
    /** `YYYY-MM-DD` field: date picker + validation; Save stays disabled while it is invalid. */
    val isDate: Boolean = false,
    /** Extra validation; Save stays disabled while it fails. */
    private val isValid: (String) -> Boolean = { true },
) {
    /** False hides the row (a field whose value is not loaded). */
    var isShown by mutableStateOf(true)
    var value by mutableStateOf(initial)
    /** Empty or (for a date field) a real `YYYY-MM-DD` date. */
    val isAcceptable: Boolean get() = isValid(value) && (!isDate || de.letzgo.stashy.ui.components.StashDateInput.isAcceptable(value))
    val trimmed: String get() = value.trim()
    /** iOS `optionalTrimmed`. */
    val optional: String? get() = trimmed.ifEmpty { null }
}

internal class EditSection(val title: String, val fields: List<EditField>)

/**
 * iOS: `Edit…Sheet` — Form with sections, "Save" (enabled with a non-empty first field),
 * destructive "Delete …" row with confirmation "Delete '<name>'? This cannot be undone."
 */
@Composable
internal fun EditEntitySheet(
    title: String,
    sections: List<EditSection>,
    deleteLabel: String,
    deleteTitle: String,
    entityName: String,
    onDismiss: () -> Unit,
    onSave: suspend () -> Boolean,
    onDelete: suspend () -> Unit,
    /** Extra form sections after the text [sections], before the delete row (tag aliases). */
    extraSections: @Composable ColumnScope.() -> Unit = {},
    /** Form section above the text [sections] (group covers). */
    leadingSection: (@Composable ColumnScope.() -> Unit)? = null,
) {
    val p = Theme.palette
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var saving by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val canSave = sections.firstOrNull()?.fields?.firstOrNull()?.trimmed?.isNotEmpty() == true &&
        sections.all { s -> s.fields.all { it.isAcceptable } }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(p.background)) {
            Column(Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(top = nativeTopBarPadding()).navigationBarsPadding().padding(16.dp)) {
                leadingSection?.invoke(this)
                sections.forEachIndexed { index, section ->
                    if (index > 0 || leadingSection != null) Spacer(Modifier.height(20.dp))
                    de.letzgo.stashy.ui.NativeSectionHeader(section.title)
                    de.letzgo.stashy.ui.NativeGroup(Modifier.padding(0.dp)) {
                        Column(Modifier.padding(horizontal = 4.dp, vertical = 4.dp)) {
                        section.fields.filter { it.isShown }.forEach { f ->
                            if (f.isDate) de.letzgo.stashy.ui.components.NativeDateField(f.value, { f.value = it }, f.label)
                            else de.letzgo.stashy.ui.NativeTextField(
                                f.value, { f.value = it }, f.label,
                                keyboard = f.keyboard,
                                singleLine = !f.multiline, minLines = if (f.multiline) 5 else 1,
                                autoCorrect = true,
                            )
                        }
                        }
                    }
                }
                extraSections()
                // Settings › Design › Editing › Show Delete Button.
                if (de.letzgo.stashy.data.DeleteActions.isShown) {
                    Spacer(Modifier.height(20.dp))
                    de.letzgo.stashy.ui.NativeGroup {
                        de.letzgo.stashy.ui.NativeListItem(
                            deleteLabel,
                            icon = SF.trash, iconTint = StashyColors.systemRed, headlineColor = StashyColors.systemRed,
                            enabled = !saving && !deleting,
                            onClick = { confirmDelete = true },
                            leading = if (deleting) ({ CircularProgressIndicator(Modifier.size(24.dp), color = StashyColors.systemRed, strokeWidth = 2.dp) }) else null,
                        )
                    }
                }
                Spacer(Modifier.height(40.dp))
            }
            // iOS `stashyModalSheetChrome(title, onBack:)` + trailing "Save" → Material app bar.
            de.letzgo.stashy.ui.NativeSheetTopBar(
                title, onClose = onDismiss,
                windowInsets = androidx.compose.foundation.layout.WindowInsets.statusBars,
            ) {
                if (saving) {
                    de.letzgo.stashy.ui.NativeSheetProgress()
                } else {
                    de.letzgo.stashy.ui.NativeSheetAction(tr(R.string.action_save), enabled = canSave) {
                        saving = true
                        scope.launch {
                            val ok = onSave()
                            saving = false
                            if (ok) onDismiss()
                        }
                    }
                }
            }
        }
    }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text(deleteTitle) },
            text = { Text(tr(R.string.hint_delete_arg_this_cannot_be, entityName)) },
            confirmButton = {
                TextButton({
                    confirmDelete = false
                    deleting = true
                    scope.launch {
                        try {
                            onDelete()
                            onDismiss()
                        } catch (e: Exception) {
                            detailToast(e.message ?: tr(R.string.error_delete))
                        } finally {
                            deleting = false
                        }
                    }
                }) { Text(tr(R.string.action_delete), color = StashyColors.systemRed) }
            },
            dismissButton = { TextButton({ confirmDelete = false }) { Text(tr(R.string.action_cancel)) } },
        )
    }
}

/** Centered loading footer / spinner. */
@Composable
internal fun LoadingFooter(message: String? = null) {
    val p = Theme.palette
    Column(Modifier.fillMaxWidth().padding(vertical = 20.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        CircularProgressIndicator(Modifier.size(22.dp), color = p.secondaryText, strokeWidth = 2.dp)
        if (message != null) Text(message, style = IosTypography.caption, color = p.secondaryText)
    }
}

/** A section that could not load: never "nothing found", but the error with a retry. */
@Composable
internal fun LoadErrorState(title: String = tr(R.string.server_not_reachable), onRetry: () -> Unit) =
    InlineEmptyState(SF.exclamationTriangle, title, tr(R.string.action_retry) to onRetry)

/** iOS: `InlineEmptyStateView(icon:title:)`. */
@Composable
internal fun InlineEmptyState(icon: ImageVector, title: String, action: Pair<String, () -> Unit>? = null) {
    val p = Theme.palette
    Column(Modifier.fillMaxWidth().padding(top = 40.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(icon, null, tint = p.secondaryText, modifier = Modifier.size(40.dp))
        Text(title, style = IosTypography.headline, color = p.secondaryText)
        action?.let { (label, onClick) -> de.letzgo.stashy.ui.NativeButton(label, onClick = onClick) }
    }
}
