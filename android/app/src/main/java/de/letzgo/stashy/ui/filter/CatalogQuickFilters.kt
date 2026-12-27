package de.letzgo.stashy.ui.filter

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import de.letzgo.stashy.data.CatalogQuickSortCatalog
import de.letzgo.stashy.data.CriteriaDocument
import de.letzgo.stashy.data.CriterionKind
import de.letzgo.stashy.data.CriterionModifier
import de.letzgo.stashy.data.FilterFieldCatalog
import de.letzgo.stashy.data.FilterMapper
import de.letzgo.stashy.data.PickerKind
import de.letzgo.stashy.data.QuickFilterCatalog
import de.letzgo.stashy.data.QuickFilterSection
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.NativeSearchField
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.catalog.CatalogController
import de.letzgo.stashy.ui.tools.ToolsTokens
import de.letzgo.stashy.ui.feeds.FeedsDock
import de.letzgo.stashy.ui.stashyGlass
import androidx.compose.ui.draw.shadow
import de.letzgo.stashy.ui.settings.Segmented
import kotlinx.serialization.json.JsonObject

// iOS: `CatalogQuickFilters.swift` — quick sort strip and active-filter chips above every
// catalog list, plus the quick-filter section at the top of the filter sheets. Logic lives in
// `data/QuickFilters.kt`.

/**
 * Lets a full-width row ignore the [horizontal] content padding of its lazy list, so the chip
 * rows scroll edge to edge (iOS puts the 16 pt inset inside the horizontal `ScrollView`).
 */
fun Modifier.bleedHorizontally(horizontal: Dp): Modifier = layout { measurable, constraints ->
    val extra = (horizontal * 2).roundToPx()
    val placeable = measurable.measure(constraints.copy(minWidth = constraints.minWidth + extra, maxWidth = constraints.maxWidth + extra))
    layout(placeable.width, placeable.height) { placeable.place(0, 0) }
}

/**
 * iOS: `CatalogListQuickBar` — sits at the top of a catalog list and scrolls away with it (not
 * pinned): a filters button and one chip per curated sort field, then (only when something is
 * active) a removable chip for the selected saved filter / preset and one per criterion.
 */
@Composable
fun CatalogListQuickBar(
    controller: CatalogController<*>,
    modifier: Modifier = Modifier,
    /** Home breadcrumb: the settings button and sort live in the strip; only the chips row here. */
    chipsOnly: Boolean = false,
) {
    val mode = controller.mode
    val sort = controller.sort
    val document = controller.criteria
    val presetName = controller.activePresetName
    val dict = document.sanitizedObjectFilter
    val keys = document.criterionKeys(emptyList()).filter { dict[it] != null }.let { ordered ->
        ordered + dict.keys.filter { it !in ordered }.sorted()
    }
    // Entity names for "#Tag" chips: make sure the matching option lists are loaded.
    val entityKinds = keys.mapNotNull { key ->
        val kind = FilterFieldCatalog.field(key, mode)?.kind
        if (kind == CriterionKind.multi || kind == CriterionKind.hierarchicalMulti) PickerKind.forCriterion(key, mode) else null
    }.distinct()
    LaunchedEffect(entityKinds) { entityKinds.forEach { FilterPickerOptionsStore.load(it) } }
    val names = if (entityKinds.isEmpty()) emptyMap() else FilterPickerOptionsStore.knownLabelsAcrossKinds()

    // iOS `ToolsPillMenuRow` metrics (Tools pages): Tools content padding, menu top padding; the
    // list's own 12 dp gutter below is the menu bottom padding. 8 between the two rows.
    Column(
        modifier.fillMaxWidth().padding(top = ToolsTokens.menuTopPadding),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // The settings button is pinned at the leading edge; only the sort pills scroll. The 12 dp
        // gap sits outside the scroll area (like Merge Scenes' template row), so pills scrolled
        // left are cut off 12 dp from the button instead of sliding up to it.
        if (!chipsOnly) Row(
            Modifier.fillMaxWidth().padding(start = ToolsTokens.contentPadding),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            FiltersButton(isActive = presetName != null || keys.isNotEmpty()) { controller.isSheetPresented = true }
            Row(
                Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(end = ToolsTokens.contentPadding),
                horizontalArrangement = Arrangement.spacedBy(QuickPillSpacing),
                verticalAlignment = Alignment.CenterVertically,
            ) {
            val ownFields = controller.extraSorts.distinctBy { it.field }
                .map { CatalogQuickSortCatalog.Field(it.field, it.label.substringBefore(" (")) }
            (ownFields + CatalogQuickSortCatalog.availableFields(mode)).forEach { field ->
                val active = CatalogQuickSortCatalog.isActive(sort, field.field)
                val icon = when {
                    !active -> null
                    CatalogQuickSortCatalog.isRandom(field.field) -> SF.shuffle
                    sort.isAscending -> SF.arrowUp
                    else -> SF.arrowDown
                }
                SortChip(field.label, active, icon) { controller.quickSort(field.field) }
            }
            }
        }
        if (keys.isNotEmpty() || presetName != null) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = ToolsTokens.contentPadding),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                // Same as the sheet's Reset: clear preset and criteria, refetch.
                if (presetName != null) RemovableChip(SF.bookmarkFill, presetName) { controller.reset() }
                keys.forEach { key ->
                    val label = QuickFilterCatalog.chipLabel(key, dict[key]!!, mode, names)
                    RemovableChip(null, label) {
                        document.removeCriterion(key)
                        controller.applyLive()
                    }
                }
            }
        }
    }
}

/** iOS `StashyExpandingDockChip` metrics — the same as the chrome / Feeds dock ([FeedsDock]). */
private val QuickPillSpacing = FeedsDock.itemSpacing
private val QuickPillHeight = FeedsDock.activeHeight

/**
 * iOS: the quick bar's pinned settings button — the chrome's glass circle (40 dp) with the
 * slider icon (18 dp, white 72 %), tint dot top-right while a preset or criterion is active.
 */
@Composable
private fun FiltersButton(isActive: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Box(modifier.size(FeedsDock.circleSize).semantics(mergeDescendants = true) { contentDescription = tr(R.string.action_filter_and_sort_settings) }) {
        Box(
            Modifier.matchParentSize().stashyGlass(CircleShape).clickable(onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            Icon(SF.sliderHorizontal3, null, tint = Color.White.copy(alpha = FeedsDock.inactiveIconOpacity), modifier = Modifier.size(FeedsDock.iconSize))
        }
        if (isActive) Box(Modifier.align(Alignment.TopEnd).size(9.dp).clip(CircleShape).background(Appearance.tint))
    }
}

/**
 * iOS `StashyExpandingDockChip` (chrome palette), like the Feeds mode chips: glass capsule 40 dp
 * high, 14 dp horizontal padding; selected = tinted glass with white text, inactive = plain
 * glass with white text at 72 %. No shadow.
 */
@Composable
private fun SortChip(label: String, active: Boolean, icon: ImageVector?, onClick: () -> Unit) {
    val shape = RoundedCornerShape(50)
    val fg = if (active) Color.White else Color.White.copy(alpha = FeedsDock.inactiveIconOpacity)
    Row(
        Modifier.height(QuickPillHeight)
            .let { if (active) it.stashyGlass(shape, Appearance.tint) else it.stashyGlass(shape) }
            .clickable(onClick = onClick).padding(horizontal = FeedsDock.activeHorizontalPadding)
            .semantics { contentDescription = tr(R.string.action_sort_by_arg, label) },
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, style = IosTypography.subheadline.copy(fontWeight = FontWeight.SemiBold), color = fg, maxLines = 1)
        if (icon != null) Icon(icon, null, tint = fg, modifier = Modifier.size(14.dp))
    }
}

@Composable
private fun RemovableChip(icon: ImageVector?, text: String, onRemove: () -> Unit) {
    val tint = Appearance.tint
    Row(
        Modifier.height(26.dp).clip(RoundedCornerShape(50)).background(tint.copy(alpha = 0.15f))
            .clickable(onClick = onRemove).padding(horizontal = 10.dp)
            .semantics { contentDescription = tr(R.string.action_remove_arg, text) },
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) Icon(icon, null, tint = tint, modifier = Modifier.size(12.dp))
        Text(text, fontSize = 12.sp, fontWeight = FontWeight.Medium, color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Icon(SF.xmark, null, tint = tint, modifier = Modifier.size(12.dp))
    }
}

// MARK: - Sheet body: quick filters + collapsible advanced editor

/**
 * iOS: `CatalogFilterCriteriaBody` — replaces the bare criteria editor in every filter sheet:
 * quick chips first, the full Stash criteria editor behind a collapsible "Advanced criteria"
 * header (collapsed by default, open when the document holds criteria the chips can't show).
 */
@Composable
fun CatalogFilterCriteriaBody(document: CriteriaDocument, onChange: () -> Unit) {
    val sections = QuickFilterCatalog.sections(document.mode)
    val advancedOnly = QuickFilterCatalog.advancedOnlyCount(document.sanitizedObjectFilter, document.mode)
    var showsAdvanced by rememberSaveable { mutableStateOf<Boolean?>(null) }
    val expanded = showsAdvanced ?: (advancedOnly > 0)
    // Opened by itself, it stays open: a criterion being typed is incomplete and leaves the count,
    // which closed the editor under the text field.
    LaunchedEffect(advancedOnly > 0) {
        if (advancedOnly > 0 && showsAdvanced == null) showsAdvanced = true
    }
    // iOS metrics: 20 between the quick sections and the "Advanced criteria" header.
    Column {
        // A studio's page: "Include sub-studio content" tops the criteria area of every sheet.
        if (LocalShowsSubStudioContentOption.current) {
            SubStudioOptionsCard(showsHide = false)
            Spacer(Modifier.height(16.dp))
        }
        // A tag's page: "Include sub-tag content" tops the criteria area of every sheet.
        if (LocalShowsSubTagContentOption.current) {
            SubTagOptionsCard(showsHide = false)
            Spacer(Modifier.height(16.dp))
        }
        if (sections.isNotEmpty()) {
            QuickFiltersCard(document, sections, onChange)
            Spacer(Modifier.height(20.dp))
        }
        AdvancedHeader(expanded, advancedOnly) { showsAdvanced = !expanded }
        if (expanded) {
            Spacer(Modifier.height(16.dp))
            FilterCriteriaEditor(document, onChange = onChange)
        }
    }
}

@Composable
private fun AdvancedHeader(expanded: Boolean, count: Int, onToggle: () -> Unit) {
    val p = Theme.palette
    Row(
        Modifier.controlCardChrome().background(p.secondaryBackground).clickable(onClick = onToggle)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(SF.sliderHorizontal3, null, tint = p.secondaryText, modifier = Modifier.size(20.dp))
        Text(tr(R.string.advanced_criteria), style = IosTypography.subheadline.copy(fontWeight = FontWeight.SemiBold), color = p.text)
        if (count > 0) Text(
            "$count",
            Modifier.clip(RoundedCornerShape(50)).background(p.secondaryText.copy(alpha = 0.2f)).padding(horizontal = 7.dp, vertical = 2.dp),
            style = IosTypography.caption.copy(fontWeight = FontWeight.Bold), color = p.text,
        )
        Spacer(Modifier.weight(1f))
        Icon(SF.chevronDown, null, tint = p.secondaryText, modifier = Modifier.size(20.dp).rotate(if (expanded) 180f else 0f))
    }
}

/** iOS: `QuickFiltersCard`. */
@Composable
private fun QuickFiltersCard(document: CriteriaDocument, sections: List<QuickFilterSection>, onChange: () -> Unit) {
    // Flat like iOS (no header): sections on the cards' 16 dp edge, 22 apart.
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        sections.forEach { section ->
            when (section) {
                is QuickFilterSection.Choices -> ChoiceSection(document, section, onChange)
                is QuickFilterSection.Entities -> QuickEntityFilterSection(document, section.key, section.title, onChange)
            }
        }
    }
}

@Composable
private fun SectionTitle(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, style = IosTypography.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Theme.palette.secondaryText)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ChoiceSection(document: CriteriaDocument, section: QuickFilterSection.Choices, onChange: () -> Unit) {
    val current = document.sanitizedObjectFilter[section.key]
    val selected = QuickFilterCatalog.matchingChoice(section.key, current, document.mode)
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionTitle(section.title)
        QuickChipRow {
            CatalogFilterChip(section.anyLabel, current == null) {
                if (current != null) { document.removeCriterion(section.key); onChange() }
            }
            section.choices.forEach { choice ->
                CatalogFilterChip(choice.label, selected?.id == choice.id) {
                    if (selected?.id == choice.id) document.removeCriterion(section.key)
                    else document.setCriterion(section.key, choice.value)
                    onChange()
                }
            }
        }
    }
}

/**
 * iOS: `QuickEntityFilterSection` — most-used tags as toggle chips plus a name search; writes
 * the same `value` id list the advanced editor's picker uses, keeping its modifier, depth and
 * exclusions. Options come from the shared [FilterPickerOptionsStore].
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun QuickEntityFilterSection(document: CriteriaDocument, key: String, title: String, onChange: () -> Unit) {
    val p = Theme.palette
    val kind = PickerKind.forCriterion(key, document.mode)
    var query by remember { mutableStateOf("") }
    LaunchedEffect(kind) { kind?.let { FilterPickerOptionsStore.load(it) } }

    val currentDict = document.objectFilter[key] as? JsonObject ?: JsonObject(emptyMap())
    val selectedIds = FilterMapper.idStrings(currentDict["value"])
    val modifier = QuickFilterCatalog.entityModifier(currentDict)
    val hierarchical = FilterFieldCatalog.field(key, document.mode)?.kind == CriterionKind.hierarchicalMulti
    val prefix = if (key == "tags") "#" else ""

    val visible = if (kind == null) emptyList() else {
        val all = FilterPickerOptionsStore.availableOptions(kind)
        val term = query.trim()
        if (term.isNotEmpty()) all.filter { it.name.contains(term, ignoreCase = true) }.take(30)
        else {
            val selected = selectedIds.toSet()
            val labels = FilterPickerOptionsStore.knownLabelsAcrossKinds()
            val byId = all.associateBy { it.id }
            val picked = selectedIds.mapNotNull { id -> byId[id] ?: labels[id]?.let { de.letzgo.stashy.data.FilterEntityOption(id, it) } }
            picked + FilterPickerOptionsStore.cached(kind).filter { it.id !in selected }.take(VISIBLE_ENTITY_COUNT)
        }
    }

    fun toggle(id: String) {
        val next = QuickFilterCatalog.toggledEntityCriterion(currentDict, id, hierarchical)
        if (next == null) document.removeCriterion(key) else document.setCriterion(key, next)
        onChange()
    }

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(title, Modifier.weight(1f))
            if (selectedIds.size > 1) {
                Segmented(
                    listOf(CriterionModifier.IncludesAll.raw, CriterionModifier.Includes.raw), modifier,
                    { if (it == CriterionModifier.IncludesAll.raw) tr(R.string.all) else tr(R.string.any) },
                    Modifier.width(140.dp),
                ) { raw ->
                    if (raw != modifier) {
                        document.setCriterion(key, JsonObject(LinkedHashMap(currentDict).apply { put("modifier", kotlinx.serialization.json.JsonPrimitive(raw)) }))
                        onChange()
                    }
                }
            }
        }
        if (kind != null) NativeSearchField(
            query, { query = it; FilterPickerOptionsStore.search(kind, it) }, if (key == "tags") tr(R.string.placeholder_search_tags) else tr(R.string.search_arg, title),
            loading = FilterPickerOptionsStore.isSearching(kind),
        )
        QuickChipRow {
            visible.forEach { option ->
                CatalogFilterChip(prefix + option.name, option.id in selectedIds) { toggle(option.id) }
            }
        }
        when {
            kind != null && FilterPickerOptionsStore.isLoading(kind) ->
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = p.secondaryText)
            visible.isEmpty() -> Text(
                if (query.isEmpty()) tr(R.string.search_to_find_arg, title.lowercase()) else tr(R.string.empty_matches),
                style = IosTypography.caption, color = p.secondaryText,
            )
        }
    }
}

private const val VISIBLE_ENTITY_COUNT = 12

/**
 * iOS `QuickChipRow`: one horizontally scrolling row of chips, never wrapping. It reaches past
 * the sheet body's 16 dp side padding so chips scroll edge to edge, starting aligned with the titles.
 */
@Composable
private fun QuickChipRow(content: @Composable RowScope.() -> Unit) {
    Row(
        Modifier.layout { measurable, constraints ->
            val bleed = 16.dp.roundToPx()
            val placeable = measurable.measure(constraints.copy(maxWidth = constraints.maxWidth + bleed * 2, minWidth = 0))
            layout(constraints.maxWidth, placeable.height) { placeable.place(-bleed, 0) }
        }.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        content = content,
    )
}
