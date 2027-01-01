package de.letzgo.stashy.ui.filter

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import de.letzgo.stashy.ui.NativeGroupShape
import de.letzgo.stashy.ui.SF
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.data.CatalogCardColumnScope
import de.letzgo.stashy.data.CatalogCardColumns
import de.letzgo.stashy.data.CatalogPrefs
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.ListLivePresetTag
import de.letzgo.stashy.data.SortCatalog
import de.letzgo.stashy.data.StashSortFieldName
import de.letzgo.stashy.data.SortOption
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.NativeSheetAction
import de.letzgo.stashy.ui.NativeSheetTopBar
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.NativeTextField
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.NativeDivider
import de.letzgo.stashy.ui.NativeSectionHeader
import de.letzgo.stashy.ui.NativeTextButton
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.catalog.CatalogController
import de.letzgo.stashy.ui.stashyGlass

/**
 * iOS: the unified catalog "Settings" sheet (`PerformersCatalogFilterSortSheet`,
 * `SceneLiveFilterSheet`, `ImagesCatalogFilterSortSheet`, `GroupsCatalogFilterSortSheet` …):
 * chrome bar (Reset · Settings · Save · Done), Filter picker card (None / Stash saved filters /
 * on-device presets), Sort card, optional [extraCards], then quick filters and the collapsible
 * criteria editor ([CatalogFilterCriteriaBody]).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CatalogFilterSortSheet(
    controller: CatalogController<*>,
    /** Resets chip state the controller does not own (images "Type") before the criteria reset. */
    onReset: () -> Unit = {},
    /** List-specific sorts offered first in the sort menu (performer "Appears with": Shared scenes). */
    extraSorts: List<SortOption> = controller.extraSorts,
    extraCards: @Composable () -> Unit = {},
) {
    if (!controller.isSheetPresented) return
    val p = Theme.palette
    LaunchedEffect(Unit) { controller.onSheetAppear() }
    var showSaveChoice by remember { mutableStateOf(false) }
    var nameDialog by remember { mutableStateOf<NameDialog?>(null) }
    var showDelete by remember { mutableStateOf(false) }
    val hasPreset = controller.presetRow.isNotEmpty()

    ModalBottomSheet(
        onDismissRequest = { controller.isSheetPresented = false },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = p.background,
    ) {
        Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding()) {
            SheetChromeBar(
                onReset = { onReset(); controller.reset() },
                onSave = if (canSavePreset(controller.presetRow)) ({ showSaveChoice = true }) else null,
                onDone = { controller.isSheetPresented = false },
            )
            // iOS sheet metrics: 8 top inset, 16 between cards, quick filters 8 below the last
            // card, 32 bottom padding. Cards and quick sections share the 16 dp left edge.
            Column(Modifier.verticalScroll(rememberScrollState()).padding(top = 8.dp, bottom = 32.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    if (controller.supportsNameRegex) NameRegexSearchField(controller.nameRegex) { controller.commitNameRegex(it) }
                    Column {
                        // Header text lines up with the group's row text (Material settings look).
                        NativeSectionHeader(tr(R.string.action_filter_and_sort), Modifier.padding(horizontal = 16.dp))
                        ControlGroup {
                            FilterPickerCard(controller)
                            NativeDivider()
                            // Groups use the generic card too (their field kinds live in `SortCatalog`).
                            SortCard(controller.mode, controller.sort, extraSorts) { controller.changeSort(it) }
                        }
                    }
                    extraCards()
                }
                Spacer(Modifier.height(8.dp))
                CatalogFilterCriteriaBody(controller.criteria, onChange = { controller.applyLive() })
            }
        }
    }

    if (showSaveChoice) SaveChoiceDialog(
        presetName = controller.selectedPresetName,
        hasPreset = hasPreset,
        onUpdate = { showSaveChoice = false; controller.saveOverwrite() },
        onSaveAs = { showSaveChoice = false; nameDialog = NameDialog.SaveAs },
        onRename = { showSaveChoice = false; nameDialog = NameDialog.Rename },
        onDelete = { showSaveChoice = false; showDelete = true },
        onCancel = { showSaveChoice = false },
    )
    nameDialog?.let { kind ->
        NameInputDialog(
            title = if (kind == NameDialog.SaveAs) tr(R.string.action_save_as_new) else tr(R.string.action_rename),
            message = if (kind == NameDialog.SaveAs) tr(R.string.hint_save_current_sort_filter_and) else tr(R.string.hint_rename_this_preset_or_saved),
            initial = if (kind == NameDialog.SaveAs) "" else controller.renameSeed,
            onSave = { name -> nameDialog = null; if (kind == NameDialog.SaveAs) controller.saveAs(name) else controller.rename(name) },
            onCancel = { nameDialog = null },
        )
    }
    if (showDelete) AlertDialog(
        onDismissRequest = { showDelete = false },
        title = { Text(tr(R.string.confirm_delete_filter)) },
        text = { Text(controller.deleteConfirmationText) },
        confirmButton = { TextButton({ showDelete = false; controller.delete() }) { Text(tr(R.string.action_delete), color = StashyColors.systemRed) } },
        dismissButton = { TextButton({ showDelete = false }) { Text(tr(R.string.action_cancel)) } },
        containerColor = p.secondaryBackground, titleContentColor = p.text, textContentColor = p.secondaryText,
    )
}

private enum class NameDialog { SaveAs, Rename }

/**
 * Mini search field at the top of the catalog sheet: "Name or regex" → a live chip on the
 * entity's name / title ([de.letzgo.stashy.data.NameRegexFilter]). Commits only on IME
 * Search / Done and on clear — never per keystroke; [onCommit] returns false for an invalid
 * pattern, which stays in the field with "Invalid regex" and is not applied.
 */
@Composable
fun NameRegexSearchField(committed: String, onCommit: (String) -> Boolean) {
    val p = Theme.palette
    // Re-seeded whenever the committed value changes elsewhere (Reset, preset load).
    var draft by remember(committed) { mutableStateOf(committed) }
    var invalid by remember(committed) { mutableStateOf(false) }
    val focusManager = LocalFocusManager.current
    val commit = {
        if (onCommit(draft)) { invalid = false; focusManager.clearFocus() } else invalid = true
    }
    Column(Modifier.padding(horizontal = 16.dp)) {
        Row(
            Modifier.fillMaxWidth().height(44.dp).clip(NativeGroupShape).background(p.secondaryBackground)
                .padding(start = 12.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(SF.magnifyingglass, null, Modifier.size(20.dp), tint = p.secondaryText)
            Spacer(Modifier.width(8.dp))
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                if (draft.isEmpty()) Text(tr(R.string.name_or_regex), style = NativeType.bodyLarge, color = p.secondaryText, maxLines = 1)
                BasicTextField(
                    value = draft,
                    onValueChange = { draft = it; invalid = false },
                    singleLine = true,
                    textStyle = NativeType.bodyLarge.copy(color = if (invalid) StashyColors.systemRed else p.text),
                    cursorBrush = SolidColor(Appearance.tint),
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Text, imeAction = ImeAction.Search,
                    ),
                    keyboardActions = KeyboardActions(onSearch = { commit() }, onDone = { commit() }),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (draft.isNotEmpty() || committed.isNotEmpty()) {
                IconButton({ draft = ""; invalid = false; onCommit(""); focusManager.clearFocus() }, Modifier.size(40.dp)) {
                    Icon(SF.xmarkCircleFill, tr(R.string.action_clear), Modifier.size(18.dp), tint = p.secondaryText)
                }
            }
        }
        if (invalid) Text(
            tr(R.string.invalid_regex), Modifier.padding(start = 12.dp, top = 4.dp),
            style = NativeType.bodySmall, color = StashyColors.systemRed,
        )
    }
}

/** iOS: `CatalogSettingsSheetChromeBar` (Reset · "Settings" · Save · Done) → Material sheet top bar. */
@Composable
internal fun SheetChromeBar(onReset: () -> Unit, onSave: (() -> Unit)?, onDone: () -> Unit, title: String = tr(R.string.action_filter_and_sort)) {
    NativeSheetTopBar(title, onClose = onDone, closeDescription = tr(R.string.action_done)) {
        NativeSheetAction(tr(R.string.action_reset), destructive = true, onClick = onReset)
        if (onSave != null) NativeSheetAction(tr(R.string.action_save), onClick = onSave)
    }
}

/** iOS: `filterPickerCard` — None, server filters (section), local presets (section). */
@Composable
fun FilterPickerCard(controller: CatalogController<*>) {
    val entries = buildList {
        add(MenuEntry("", tr(R.string.none), 0))
        controller.serverFilters.forEach { add(MenuEntry(ListLivePresetTag.serverRow(it.id), it.name, 1)) }
        controller.localPresets.forEach { add(MenuEntry(ListLivePresetTag.localRow(it.id), it.name, 2)) }
    }
    ControlCard {
        ControlLabel(tr(R.string.filter))
        Spacer(Modifier.weight(1f))
        MenuPicker(
            controller.presetRow, entries,
            selectedLabel = entries.firstOrNull { it.value == controller.presetRow }?.label ?: controller.selectedFilter?.name ?: tr(R.string.none),
        ) { controller.selectPresetRow(it) }
    }
}

/**
 * iOS: `performerSortCard` / `sortControlsCard` — Asc / Desc chips (disabled for Random or an
 * unmapped server sort) and the sort field menu ("Other (field)" for unknown fields).
 */
@Composable
fun SortCard(mode: FilterMode, sort: SortOption, extraSorts: List<SortOption> = emptyList(), onChange: (SortOption) -> Unit) {
    val kinds = SortCatalog.fieldKinds(mode, extraSorts)
    val known = kinds.firstOrNull { it.field == sort.field }
    val orderDisabled = sort.isRandom || known == null
    ControlCard {
        ControlLabel(tr(R.string.action_sort))
        Row(Modifier.alpha(if (orderDisabled) 0.4f else 1f), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            CatalogFilterChip(tr(R.string.asc), sort.isAscending && !orderDisabled) {
                if (!orderDisabled) SortCatalog.optionFor(mode, sort.field, true, extraSorts)?.let(onChange)
            }
            CatalogFilterChip(tr(R.string.desc), !sort.isAscending && !orderDisabled) {
                if (!orderDisabled) SortCatalog.optionFor(mode, sort.field, false, extraSorts)?.let(onChange)
            }
        }
        Spacer(Modifier.weight(1f))
        val entries = buildList {
            if (known == null) add(MenuEntry(sort.field, tr(R.string.other_arg, StashSortFieldName.label(sort.field))))
            kinds.forEach { add(MenuEntry(it.field, it.menuLabel)) }
        }
        MenuPicker(sort.field, entries) { field ->
            if (kinds.any { it.field == field }) SortCatalog.optionAfterPickingField(mode, sort, field, extraSorts)?.let(onChange)
        }
    }
}

/** Saved filters are shared on the server and need the editor role; presets on the device do not. */
internal fun canSavePreset(presetRow: String): Boolean =
    de.letzgo.stashy.data.ServerAccess.canEdit || ListLivePresetTag.parseLocalId(presetRow) != null

/** iOS: `CatalogSettingsSheetChromeBar` save alert. */
@Composable
internal fun SaveChoiceDialog(
    presetName: String?,
    hasPreset: Boolean,
    onUpdate: () -> Unit,
    onSaveAs: () -> Unit,
    onRename: () -> Unit,
    onDelete: () -> Unit,
    onCancel: () -> Unit,
) {
    val p = Theme.palette
    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(tr(R.string.action_save_filter)) },
        text = {
            Column(Modifier.fillMaxWidth()) {
                if (hasPreset) DialogOption(presetName?.let { tr(R.string.action_update_arg, it) } ?: tr(R.string.action_update), Appearance.tint, onUpdate)
                // "Save as new" always creates a filter on the server.
                if (de.letzgo.stashy.data.ServerAccess.canEdit) DialogOption(tr(R.string.action_save_as_new), Appearance.tint, onSaveAs)
                if (hasPreset) {
                    DialogOption(tr(R.string.action_rename), Appearance.tint, onRename)
                    DialogOption(tr(R.string.action_delete), StashyColors.systemRed, onDelete)
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onCancel) { Text(tr(R.string.action_cancel)) } },
        containerColor = p.secondaryBackground, titleContentColor = p.text, textContentColor = p.text,
    )
}

@Composable
private fun DialogOption(label: String, color: Color, action: () -> Unit) = Text(
    label, Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable(onClick = action).padding(vertical = 12.dp),
    style = IosTypography.body, color = color,
)

@Composable
internal fun NameInputDialog(title: String, message: String, initial: String, onSave: (String) -> Unit, onCancel: () -> Unit) {
    val p = Theme.palette
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(message, style = IosTypography.footnote, color = p.secondaryText)
                NativeTextField(text, { text = it }, label = null, placeholder = tr(R.string.name), autoCorrect = true)
            }
        },
        confirmButton = { TextButton({ onSave(text) }, enabled = text.isNotBlank()) { Text(tr(R.string.action_save)) } },
        dismissButton = { TextButton(onCancel) { Text(tr(R.string.action_cancel)) } },
        containerColor = p.secondaryBackground, titleContentColor = p.text, textContentColor = p.text,
    )
}

/** iOS: `imageMediaTypeCard` — Any / Image / Video. */
@Composable
fun ImageMediaTypeCard(kind: ImageListMediaKind, onChange: (ImageListMediaKind) -> Unit) {
    ControlCard {
        ControlLabel(tr(R.string.type))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            CatalogFilterChip(tr(R.string.any), kind == ImageListMediaKind.All) { onChange(ImageListMediaKind.All) }
            CatalogFilterChip(tr(R.string.image), kind == ImageListMediaKind.StillImage) { onChange(ImageListMediaKind.StillImage) }
            CatalogFilterChip(tr(R.string.video), kind == ImageListMediaKind.Video) { onChange(ImageListMediaKind.Video) }
        }
        Spacer(Modifier.weight(1f))
    }
}

/**
 * iOS: `cardColumnsCard` — "Per row" 1 / 2 for the list's [scope] (Images catalog, opened
 * gallery); state lives in [CatalogPrefs], so the list recomposes on change.
 */
@Composable
fun CardColumnsCard(
    scope: CatalogCardColumnScope,
    /** iOS `forcedCardColumns` — shown instead of the stored value while a screen forces it. */
    forced: CatalogCardColumns? = null,
    /** iOS `onCardColumnsChange`. */
    onChange: () -> Unit = {},
) {
    val current = forced ?: CatalogPrefs.cardColumns(scope)
    ControlCard {
        ControlLabel(tr(R.string.per_row))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            CatalogFilterChip("1", current == CatalogCardColumns.One) { CatalogPrefs.setCardColumns(scope, CatalogCardColumns.One); onChange() }
            CatalogFilterChip("2", current == CatalogCardColumns.Two) { CatalogPrefs.setCardColumns(scope, CatalogCardColumns.Two); onChange() }
        }
        Spacer(Modifier.weight(1f))
    }
}

/** iOS: `ImageListMediaKind` — live `path` regex criterion for `findImages`. */
enum class ImageListMediaKind {
    All, StillImage, Video;

    val pathCriterion: kotlinx.serialization.json.JsonObject? get() = when (this) {
        All -> null
        StillImage -> de.letzgo.stashy.data.criterion(STILL_REGEX, "MATCHES_REGEX")
        Video -> de.letzgo.stashy.data.criterion(VIDEO_REGEX, "MATCHES_REGEX")
    }

    companion object {
        const val STILL_REGEX = "(?i)\\.(jpe?g|png|webp|gif)$"
        const val VIDEO_REGEX = "(?i)\\.(mp4|mov|m4v|webm|mkv)$"
    }
}
