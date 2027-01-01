package de.letzgo.stashy.ui.scene

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import de.letzgo.stashy.ui.NativeGroup
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import de.letzgo.stashy.data.Gallery
import de.letzgo.stashy.data.GalleryCover
import de.letzgo.stashy.data.GroupStub
import de.letzgo.stashy.data.ImagePaths
import de.letzgo.stashy.data.Performer
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SceneEditing
import de.letzgo.stashy.data.SceneGalleryStub
import de.letzgo.stashy.data.SceneGroupEntry
import de.letzgo.stashy.data.SceneMarker
import de.letzgo.stashy.data.SceneTitleNormalizer
import de.letzgo.stashy.data.Studio
import de.letzgo.stashy.data.Tag
import de.letzgo.stashy.data.TagCountContext
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.NativeSearchField
import de.letzgo.stashy.ui.NativeTextField
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.NativeDivider
import de.letzgo.stashy.ui.NativeListItem
import de.letzgo.stashy.ui.NativeSearchField
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.nativeAccent
import de.letzgo.stashy.ui.player.PlaybackFormat
import de.letzgo.stashy.ui.player.PlayerIcons
import kotlinx.coroutines.launch

/** Text field row of a form section — the shared Material field ([NativeTextField]). */
@Composable
fun FormTextField(value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier, singleLine: Boolean = true, keyboardType: KeyboardType = KeyboardType.Text, textAlign: TextAlign = TextAlign.Start, onDone: (() -> Unit)? = null) {
    NativeTextField(
        value, onChange, label = null, modifier = modifier.padding(horizontal = 12.dp, vertical = 8.dp),
        placeholder = placeholder.ifEmpty { null },
        keyboard = keyboardType,
        singleLine = singleLine, minLines = 5,
        autoCorrect = true,
        textAlign = textAlign,
        imeAction = if (onDone != null) androidx.compose.ui.text.input.ImeAction.Done else androidx.compose.ui.text.input.ImeAction.Default,
        keyboardActions = onDone?.let { done -> androidx.compose.foundation.text.KeyboardActions(onDone = { done() }) } ?: androidx.compose.foundation.text.KeyboardActions.Default,
    )
}

/** Search row of a form section — the shared Material search pill on the card. */
@Composable
private fun FormSearchField(value: String, onChange: (String) -> Unit, placeholder: String) =
    NativeSearchField(value, onChange, placeholder, Modifier.padding(horizontal = 12.dp, vertical = 8.dp), containerColor = Theme.palette.background)

@Composable
private fun FormRow(onClick: (() -> Unit)? = null, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    // Material list item metrics (56 dp, 16 dp insets, bodyLarge), like the Settings rows.
    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.material3.LocalTextStyle provides NativeType.bodyLarge) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 56.dp).then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = content,
        )
    }
}

@Composable
private fun LoadingRow(text: String = tr(R.string.loading_ellipsis)) {
    NativeListItem(text, headlineColor = Theme.palette.secondaryText, leading = {
        CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp, color = Theme.palette.secondaryText)
    })
}

/** iOS: `EditSceneTitleSheet` ("Edit Scene": Title + Description). */
@Composable
fun EditSceneTitleSheet(scene: Scene, onDismiss: () -> Unit, currentProductionDate: String? = null, onProductionDateSaved: (String?) -> Unit = {}, onCodeSaved: (String) -> Unit = {}, onSaved: (String?, String?) -> Unit) {
    val showsProductionDate = de.letzgo.stashy.data.ServerCapabilities.supports032
    // Studio code only with Show Studio Code on.
    val showsCode = remember { de.letzgo.stashy.data.TabManager.sceneShowStudioCode }
    var code by remember { mutableStateOf(scene.code.orEmpty()) }
    var productionDate by remember { mutableStateOf(currentProductionDate.orEmpty()) }
    var title by remember { mutableStateOf(scene.displayTitle) }
    var details by remember { mutableStateOf(scene.details.orEmpty()) }
    var saving by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    SceneModalSheet(tr(R.string.action_edit_scene), onDismiss, actionTitle = tr(R.string.action_save), actionEnabled = !saving, actionBusy = saving, onAction = {
        val newDate = productionDate.trim()
        if (showsProductionDate && !SceneEditing.isValidProductionDate(newDate)) {
            SceneToast.show(tr(R.string.action_use_yyyy_yyyy_mm_or), PlayerIcons.close, SceneToast.Style.Error)
            return@SceneModalSheet
        }
        saving = true
        val t = title.ifEmpty { null }; val d = details.ifEmpty { null }
        // Written only when shown and changed; null leaves the code as it is.
        val newCode = code.trim().takeIf { showsCode && it != scene.code.orEmpty().trim() }
        scope.launch {
            val saved = runCatching {
                SceneEditing.updateTitleAndDetails(scene.id, t, d, newCode)
                newCode?.let(onCodeSaved)
                if (showsProductionDate && newDate != currentProductionDate.orEmpty()) {
                    SceneEditing.updateProductionDate(scene.id, newDate)
                    onProductionDateSaved(newDate.ifEmpty { null })
                }
            }.isSuccess
            if (saved) { onSaved(t, d); onDismiss() }
            else { saving = false; SceneToast.show(tr(R.string.error_update_scene), PlayerIcons.close, SceneToast.Style.Error) }
        }
    }) {
        FormSection(tr(R.string.title)) {
            FormTextField(title, { title = it }, tr(R.string.title), Modifier.fillMaxWidth())
            if (SceneTitleNormalizer.normalized(title) != title) {
                de.letzgo.stashy.ui.NativeTextButton(tr(R.string.normalize), Modifier.padding(start = 4.dp)) { title = SceneTitleNormalizer.normalized(title) }
            }
        }
        if (showsCode) FormSection(tr(R.string.scene_code)) {
            FormTextField(code, { code = it }, tr(R.string.scene_code), Modifier.fillMaxWidth())
        }
        FormSection(tr(R.string.description)) {
            FormTextField(details, { details = it }, "", Modifier.fillMaxWidth().heightIn(min = 120.dp), singleLine = false)
            if (SceneTitleNormalizer.normalizedDescription(details) != details) {
                de.letzgo.stashy.ui.NativeTextButton(tr(R.string.normalize), Modifier.padding(start = 4.dp)) { details = SceneTitleNormalizer.normalizedDescription(details) }
            }
        }
        if (showsProductionDate) FormSection(tr(R.string.production_date)) { FormTextField(productionDate, { productionDate = it }, tr(R.string.placeholder_date), Modifier.fillMaxWidth()) }
    }
}

/** A row of a picker list (iOS sheets: name, "N scenes", checkmark; optional avatar). */
data class PickerEntry(val id: String, val name: String, val subtitle: String?, val imageURL: String? = null)

/**
 * iOS: `AddPerformerToSceneSheet` / `AddStudioToSceneSheet` / `AddTagToSceneSheet` /
 * `AddGroupToSceneSheet` — search field, first 30 matches, tap to toggle, "Create "<text>""
 * when nothing matches, Save writes the selection.
 *
 * Optional extras: [serverSearch] runs a server-side name search (debounced) whose hits are merged
 * into the list (so entries outside the first loaded page are reachable); [avatars] shows a
 * round image per row ([PickerEntry.imageURL]); [lockedIds] stay selected and cannot be
 * toggled and read greyed (add-only pickers); [actionTitle] replaces "Save";
 * [requireNewSelection] keeps the action disabled until something beyond [initialSelection]
 * is picked.
 */
@Composable
fun EntityPickerSheet(
    title: String,
    searchHeader: String,
    initialSelection: Set<String>,
    multiple: Boolean,
    load: suspend () -> List<PickerEntry>,
    create: suspend (String) -> PickerEntry,
    createFailedText: String,
    save: suspend (List<String>) -> Unit,
    saveFailedText: String,
    onSaved: (List<PickerEntry>) -> Unit,
    onDismiss: () -> Unit,
    serverSearch: (suspend (String) -> List<PickerEntry>)? = null,
    /** Every entry instead of the first 30 matches. */
    showsAll: Boolean = false,
    /** False: no "Create <search>" row (a picker of existing entries only). */
    allowsCreate: Boolean = true,
    avatars: Boolean = false,
    lockedIds: Set<String> = emptySet(),
    actionTitle: String = tr(R.string.action_save),
    requireNewSelection: Boolean = false,
) {
    val p = Theme.palette
    val scope = rememberCoroutineScope()
    val entries = remember { mutableStateListOf<PickerEntry>() }
    val selected = remember { mutableStateListOf<String>().apply { addAll(initialSelection + lockedIds) } }
    var loading by remember { mutableStateOf(true) }
    var search by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var creating by remember { mutableStateOf(false) }
    var saveError by remember { mutableStateOf<String?>(null) }
    /** Ids the server search returned for the current term (alias matches have no name hit). */
    var hitIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var searching by remember { mutableStateOf(false) }
    fun merge(list: List<PickerEntry>) {
        val known = entries.map { it.id }.toMutableSet()
        list.forEach { if (known.add(it.id)) entries.add(it) }
    }
    LaunchedEffect(Unit) { merge(runCatching { load() }.getOrDefault(emptyList())); loading = false }
    if (serverSearch != null) LaunchedEffect(search) {
        val term = search.trim()
        hitIds = emptySet()
        if (term.isEmpty()) { searching = false; return@LaunchedEffect }
        searching = true
        kotlinx.coroutines.delay(300)
        runCatching { serverSearch(term) }.onSuccess { hits -> merge(hits); hitIds = hits.map { it.id }.toSet() }
        searching = false
    }
    // Chosen entries always lead the list, whatever the search says; the search narrows only the
    // unchosen rest, so a chosen entry never vanishes.
    val pinned = entries.filter { it.id in selected }
    val filtered = entries.filter { it.id !in selected && (search.isEmpty() || it.name.contains(search, ignoreCase = true) || it.id in hitIds) }
    val anyMatch = filtered.isNotEmpty() || pinned.any { it.name.contains(search, ignoreCase = true) }

    val hasNewSelection = selected.any { it !in initialSelection && it !in lockedIds }
    SceneModalSheet(title, onDismiss, actionTitle = actionTitle, actionEnabled = !saving && (!requireNewSelection || hasNewSelection), actionBusy = saving, onAction = {
        saving = true
        saveError = null
        val ids = selected.toList()
        scope.launch {
            if (runCatching { save(ids) }.isSuccess) { onSaved(entries.filter { it.id in ids }); onDismiss() }
            else { saving = false; saveError = saveFailedText; SceneToast.show(saveFailedText, PlayerIcons.close, SceneToast.Style.Error) }
        }
    }) {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            NativeSearchField(search, { search = it }, searchHeader, Modifier.padding(top = 8.dp), loading = searching)
            saveError?.let { Text(it, Modifier.padding(horizontal = 16.dp, vertical = 8.dp), style = NativeType.bodyMedium, color = androidx.compose.material3.MaterialTheme.colorScheme.error) }
            FormSection(null) {
                if (loading) LoadingRow()
                else {
                    (if (showsAll) entries.filter { search.isEmpty() || it.name.contains(search, ignoreCase = true) } else pinned + filtered.take(30)).forEachIndexed { index, e ->
                        if (index > 0) NativeDivider()
                        val locked = e.id in lockedIds
                        FormRow(if (locked) null else ({ if (e.id in selected) selected.remove(e.id) else { if (!multiple) selected.clear(); selected.add(e.id) } })) {
                            if (avatars) {
                                Box(Modifier.size(40.dp).clip(androidx.compose.foundation.shape.CircleShape).background(Appearance.tint.copy(alpha = 0.12f)), contentAlignment = Alignment.Center) {
                                    Icon(de.letzgo.stashy.ui.SF.personFill, null, tint = Appearance.tint.copy(alpha = 0.5f), modifier = Modifier.size(20.dp))
                                    e.imageURL?.let { AsyncImage(it, null, Modifier.size(40.dp), contentScale = ContentScale.Crop, alignment = Alignment.TopCenter) }
                                }
                                Spacer(Modifier.width(16.dp))
                            }
                            Text(e.name, Modifier.weight(1f), color = if (locked) p.secondaryText else p.text)
                            e.subtitle?.let { Text(it, style = NativeType.bodyMedium, color = p.secondaryText) }
                            if (e.id in selected) { Spacer(Modifier.width(8.dp)); Icon(PlayerIcons.check, null, tint = if (locked) p.secondaryText else nativeAccent(), modifier = Modifier.size(24.dp)) }
                        }
                    }
                    if (!showsAll && filtered.size > 30) Text(tr(R.string.type_more_to_refine_menu), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                    if (allowsCreate && search.isNotEmpty() && !anyMatch && !searching) {
                        FormRow(if (creating) null else ({
                            creating = true
                            val name = search
                            scope.launch {
                                runCatching { create(name) }.onSuccess { e ->
                                    merge(listOf(e)); if (!multiple) selected.clear(); selected.add(e.id); search = ""
                                }.onFailure { SceneToast.show(createFailedText, PlayerIcons.close, SceneToast.Style.Error) }
                                creating = false
                            }
                        })) {
                            Icon(PlayerIcons.plusCircle, null, tint = Appearance.tint, modifier = Modifier.size(20.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(tr(R.string.action_create_arg, search), color = de.letzgo.stashy.ui.textAccent())
                        }
                    }
                }
            }
        }
    }
}

private fun count(n: Int?, unit: String) = n?.let { "$it $unit" }

@Composable
fun EditPerformersSheet(scene: Scene, onDismiss: () -> Unit, onSaved: (List<Performer>) -> Unit) =
    PerformersPickerSheet(
        itemKey = "scene-${scene.id}",
        current = scene.performers.map { PickerEntry(it.id, it.name, it.disambiguation?.takeIf { d -> d.isNotBlank() } ?: it.sceneCount?.let { n -> tr(if (n == 1) R.string.arg_count_scene else R.string.arg_count_scenes, n) }, it.imageURL) },
        known = scene.performers,
        save = { ids, _ -> SceneEditing.updatePerformers(scene.id, ids) },
        onDismiss = onDismiss, onSaved = onSaved,
    )

/** Performer picker for any owner (scene, gallery): `save` writes the chosen ids. */
@Composable
fun EditPerformersSheet(initialIds: Set<String>, save: suspend (List<String>) -> Unit, onDismiss: () -> Unit, onSaved: (List<Performer>) -> Unit) =
    PerformersPickerSheet(
        itemKey = initialIds.sorted().joinToString(","),
        current = emptyList(), initialIds = initialIds,
        save = { ids, _ -> save(ids) },
        onDismiss = onDismiss, onSaved = onSaved,
    )

/**
 * The one performer picker (scene detail "Edit Performers", gallery detail, and the add-only
 * "+" after the performer names in Feeds, the fullscreen image viewer and the image feed
 * header): the shared [EntityPickerSheet] with avatars (profile pictures), the most used
 * performers first, server-side search (`findPerformers(q:)`) and "Create" for a missing name.
 *
 * [current] are the owner's performers (listed first with their pictures, so they show even
 * outside the first loaded page); [known] seeds the full [Performer]s handed to [onSaved].
 * Edit mode: the selection is free, Save hands the full id list to [save]. [addOnly]:
 * [current] stay ticked, greyed and marked "Added" (locked), the action reads "Done" and stays
 * disabled until a new performer is picked; [save] still gets the full selection plus the newly
 * picked performers (callers write existing ∪ picked). A failed [save] (throw) keeps the sheet
 * open with the error; the ✕ cancels without writing.
 */
@Composable
fun PerformersPickerSheet(
    itemKey: String,
    current: List<PickerEntry>,
    save: suspend (ids: List<String>, added: List<Performer>) -> Unit,
    onDismiss: () -> Unit,
    onSaved: (List<Performer>) -> Unit = {},
    addOnly: Boolean = false,
    initialIds: Set<String> = current.map { it.id }.toSet(),
    known: List<Performer> = emptyList(),
) {
    val byId = remember(itemKey) { known.associateBy { it.id }.toMutableMap() }
    val own = remember(itemKey) { current }
    val startIds = remember(itemKey) { initialIds }
    fun entry(p: Performer): PickerEntry {
        byId[p.id] = p
        val sub = p.disambiguation?.takeIf { it.isNotBlank() } ?: count(p.sceneCount ?: 0, "scenes")
        return PickerEntry(p.id, p.name, sub, p.imageURL)
    }
    EntityPickerSheet(
        title = if (addOnly) tr(R.string.action_add_performers) else tr(R.string.action_edit_performers),
        searchHeader = tr(R.string.search_performers),
        initialSelection = startIds,
        multiple = true,
        load = {
            val head = own.map { if (addOnly) it.copy(subtitle = tr(R.string.added)) else it }
            val loaded = (if (addOnly) SceneEditing.findPerformers(null, 60) else SceneEditing.allPerformers()).map(::entry)
            // The scene sends its performers without a scene count; the loaded page has it.
            val subtitles = loaded.associate { it.id to it.subtitle }
            head.map { if (it.subtitle == null) it.copy(subtitle = subtitles[it.id]) else it } + loaded
        },
        create = { name -> entry(SceneEditing.createPerformer(name)) },
        createFailedText = tr(R.string.error_create_performer),
        save = { ids -> save(ids, ids.filter { it !in startIds }.mapNotNull { byId[it] }) },
        saveFailedText = if (addOnly) tr(R.string.error_add_performers) else tr(R.string.error_update_performers),
        onSaved = { picked -> onSaved(picked.map { byId[it.id] ?: Performer(id = it.id, name = it.name) }) },
        onDismiss = onDismiss,
        serverSearch = { q -> SceneEditing.findPerformers(q, 40).map(::entry) },
        avatars = true,
        lockedIds = if (addOnly) startIds else emptySet(),
        actionTitle = if (addOnly) tr(R.string.action_done) else tr(R.string.action_save),
        requireNewSelection = addOnly,
    )
}

@Composable
fun EditStudioSheet(scene: Scene, onDismiss: () -> Unit, onSaved: (Studio?) -> Unit) =
    EditStudioSheet(scene.studio?.id, { SceneEditing.updateStudio(scene.id, it) }, onDismiss, onSaved = onSaved)

/** Studio picker for any owner (scene, gallery): `save` writes the chosen id (null clears it). */
@Composable
fun EditStudioSheet(
    initialId: String?, save: suspend (String?) -> Unit, onDismiss: () -> Unit,
    /**
     * Left out of the list: a studio cannot be its own parent. Set = the sheet picks a parent
     * studio: every studio by name, with its number of sub-studios instead of scenes.
     */
    excludeId: String? = null,
    onSaved: (Studio?) -> Unit,
) {
    val byId = remember { mutableMapOf<String, Studio>() }
    val picksParent = excludeId != null
    fun subStudios(n: Int): String? =
        if (n > 0) tr(if (n == 1) R.string.arg_count_sub_studio else R.string.arg_count_sub_studios, n) else null
    EntityPickerSheet(
        tr(R.string.action_set_studio), tr(R.string.search_studio), setOfNotNull(initialId), multiple = false,
        showsAll = picksParent,
        load = {
            if (picksParent) SceneEditing.allStudiosByName().filter { it.id != excludeId }.onEach { byId[it.id] = it }
                .map { PickerEntry(it.id, it.name, subStudios(it.subStudioCount)) }
            else SceneEditing.allStudios().onEach { byId[it.id] = it }.map { PickerEntry(it.id, it.name, count(it.sceneCount ?: 0, "scenes")) }
        },
        create = { name -> SceneEditing.createStudio(name).also { byId[it.id] = it }.let { PickerEntry(it.id, it.name, count(it.sceneCount ?: 0, "scenes")) } },
        createFailedText = tr(R.string.error_create_studio),
        save = { save(it.firstOrNull()) }, saveFailedText = tr(R.string.error_update_studio),
        onSaved = { picked -> onSaved(picked.firstOrNull()?.let { byId[it.id] }) }, onDismiss = onDismiss,
    )
}

@Composable
fun EditTagsSheet(scene: Scene, onDismiss: () -> Unit, onSaved: (List<Tag>) -> Unit) =
    EditTagsSheet(scene.tags.orEmpty().map { it.id }.toSet(), { SceneEditing.updateTags(scene.id, it) }, onDismiss, TagCountContext.Scenes, onSaved = onSaved)

/**
 * Tag picker for any owner (scene, gallery, performer): `save` writes the chosen ids.
 * [countContext] (iOS `AddTagToSceneSheet.countContext`): each row shows the count of the kind
 * being edited and the list is ordered by it.
 */
@Composable
fun EditTagsSheet(
    initialIds: Set<String>,
    save: suspend (List<String>) -> Unit,
    onDismiss: () -> Unit,
    countContext: TagCountContext,
    onSaved: (List<Tag>) -> Unit,
) {
    val byId = remember { mutableMapOf<String, Tag>() }
    fun detail(t: Tag): String? = countContext.label(t)
    EntityPickerSheet(
        tr(R.string.action_edit_tags), tr(R.string.search_tags), initialIds, multiple = true,
        load = {
            SceneEditing.allTags(countContext)
                .onEach { byId[it.id] = it }.map { PickerEntry(it.id, it.name, detail(it)) }
        },
        create = { name -> SceneEditing.createTag(name).also { byId[it.id] = it }.let { PickerEntry(it.id, it.name, detail(it)) } },
        createFailedText = tr(R.string.error_create_tag),
        save = save, saveFailedText = tr(R.string.error_update_tags),
        onSaved = { picked -> onSaved(picked.mapNotNull { byId[it.id] }) }, onDismiss = onDismiss,
    )
}

/**
 * iOS: `ParentTagsPickerSheet` — the tags a tag belongs to: every tag by name, [tagId] itself
 * left out, each with its number of sub-tags. [save] writes at once; [onSaved] gets the picked
 * tags (as loaded: id, name) in name order.
 */
@Composable
fun EditParentTagsSheet(tagId: String, current: List<de.letzgo.stashy.data.IdName>, save: suspend (List<String>) -> Unit, onDismiss: () -> Unit, onSaved: (List<de.letzgo.stashy.data.IdName>) -> Unit) {
    EntityPickerSheet(
        tr(R.string.parent_tags), tr(R.string.search_tags), current.map { it.id }.toSet(), multiple = true,
        showsAll = true, allowsCreate = false,
        load = {
            SceneEditing.allTagsByName().filter { it.id != tagId }.map { t ->
                val n = t.childCount ?: 0
                PickerEntry(t.id, t.name, if (n > 0) tr(if (n == 1) R.string.arg_count_sub_tag else R.string.arg_count_sub_tags, n) else null)
            }
        },
        create = { error("not offered") }, createFailedText = tr(R.string.error_create_tag),
        save = save, saveFailedText = tr(R.string.error_update_tags),
        onSaved = { picked -> onSaved(picked.map { de.letzgo.stashy.data.IdName(it.id, it.name) }) }, onDismiss = onDismiss,
    )
}

@Composable
fun EditGroupsSheet(scene: Scene, onDismiss: () -> Unit, onSaved: (List<SceneGroupEntry>) -> Unit) {
    val byId = remember { mutableMapOf<String, GroupStub>() }
    EntityPickerSheet(
        tr(R.string.action_edit_groups), tr(R.string.search_groups), scene.groups.orEmpty().map { it.group.id }.toSet(), multiple = true,
        load = {
            SceneEditing.allGroups().onEach { byId[it.id] = GroupStub(it.id, it.name, it.frontImagePath, it.updatedAt) }
                .map { PickerEntry(it.id, it.name, count(it.sceneCount, "scenes")) }
        },
        create = { name -> SceneEditing.createGroup(name).also { byId[it.id] = GroupStub(it.id, it.name, it.frontImagePath, it.updatedAt) }.let { PickerEntry(it.id, it.name, count(it.sceneCount, "scenes")) } },
        createFailedText = tr(R.string.error_create_group),
        save = { SceneEditing.updateGroups(scene.id, it) }, saveFailedText = tr(R.string.error_update_groups),
        onSaved = { picked -> onSaved(picked.mapNotNull { byId[it.id] }.map { SceneGroupEntry(it, null) }) }, onDismiss = onDismiss,
    )
}

/**
 * iOS: `AddGalleryToSceneSheet` — galleries of the scene's performers first ("Galleries from
 * Scene Performers"); typing searches all galleries ("Other Galleries").
 */
@Composable
fun EditGalleriesSheet(scene: Scene, onDismiss: () -> Unit, onSaved: (List<SceneGalleryStub>) -> Unit) {
    val p = Theme.palette
    val scope = rememberCoroutineScope()
    val performerIds = scene.performers.map { it.id }
    val selected = remember { mutableStateListOf<String>().apply { addAll(scene.galleries.orEmpty().map { it.id }) } }
    var performerGalleries by remember { mutableStateOf<List<Gallery>>(emptyList()) }
    var allGalleries by remember { mutableStateOf<List<Gallery>>(emptyList()) }
    var didLoadAll by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var search by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (performerIds.isNotEmpty()) performerGalleries = runCatching { SceneEditing.galleriesForEdit(performerIds) }.getOrDefault(emptyList())
        else { allGalleries = runCatching { SceneEditing.galleriesForEdit(emptyList()) }.getOrDefault(emptyList()); didLoadAll = true }
        loading = false
    }
    val searching = search.isNotBlank()
    LaunchedEffect(searching) {
        if (searching && !didLoadAll) {
            didLoadAll = true; loading = true
            allGalleries = runCatching { SceneEditing.galleriesForEdit(emptyList()) }.getOrDefault(emptyList()); loading = false
        }
    }
    fun filter(list: List<Gallery>): List<Gallery> {
        val q = search.trim().lowercase()
        return if (q.isEmpty()) list else list.filter { it.displayTitle.lowercase().contains(q) }
    }
    val performerSet = performerGalleries.map { it.id }.toSet()

    @Composable
    fun row(g: Gallery, divider: Boolean) {
        if (divider) NativeDivider()
        FormRow({ if (g.id in selected) selected.remove(g.id) else selected.add(g.id) }) {
            Box(Modifier.size(52.dp).clip(RoundedCornerShape(8.dp)).background(Appearance.tint.copy(alpha = 0.12f)), contentAlignment = Alignment.Center) {
                Icon(PlayerIcons.gallery, null, tint = Appearance.tint.copy(alpha = 0.5f), modifier = Modifier.size(18.dp))
                g.coverURL?.let { AsyncImage(it, null, Modifier.size(52.dp), contentScale = ContentScale.Crop) }
            }
            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                Text(g.displayTitle, color = p.text, maxLines = 2)
                g.imageCount?.let { Text(tr(if (it == 1) R.string.arg_count_image else R.string.arg_count_images, it), style = NativeType.bodyMedium, color = p.secondaryText) }
            }
            Icon(if (g.id in selected) PlayerIcons.checkCircle else PlayerIcons.circle, null, tint = if (g.id in selected) Appearance.tint else p.secondaryText)
        }
    }

    SceneModalSheet(tr(R.string.action_edit_galleries), onDismiss, actionTitle = tr(R.string.action_save), actionEnabled = !saving, actionBusy = saving, onAction = {
        saving = true
        val ids = selected.toList()
        scope.launch {
            if (runCatching { SceneEditing.updateGalleries(scene.id, ids) }.isSuccess) {
                val byId = (scene.galleries.orEmpty().map { SceneGalleryStub(it.id, it.title, it.date, it.imageCount, it.updatedAt, it.cover) } +
                    (performerGalleries + allGalleries).map { SceneGalleryStub(it.id, it.title, it.date, it.imageCount, it.updatedAt, it.cover) }).associateBy { it.id }
                onSaved(ids.mapNotNull { byId[it] }); onDismiss()
            } else { saving = false; SceneToast.show(tr(R.string.error_update_galleries), PlayerIcons.close, SceneToast.Style.Error) }
        }
    }) {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            NativeSearchField(search, { search = it }, tr(R.string.search_galleries), Modifier.padding(top = 8.dp))
            if (loading && performerGalleries.isEmpty() && allGalleries.isEmpty()) FormSection(null) { LoadingRow() }
            else {
                if (performerIds.isNotEmpty()) FormSection(if (searching) tr(R.string.from_scene_performers) else tr(R.string.galleries_from_scene_performers)) {
                    val list = filter(performerGalleries)
                    if (list.isEmpty()) Text(if (searching) tr(R.string.empty_matching_performer_galleries) else tr(R.string.empty_galleries_for_linked_performers), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                    else list.take(if (searching) 30 else 50).forEachIndexed { i, g -> row(g, i > 0) }
                }
                if (searching) FormSection(if (performerIds.isEmpty()) tr(R.string.galleries) else tr(R.string.other_galleries)) {
                    val others = filter(allGalleries).filter { it.id !in performerSet }
                    when {
                        !didLoadAll || loading -> LoadingRow()
                        others.isEmpty() -> Text(tr(R.string.empty_matching_galleries), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                        else -> {
                            others.take(30).forEachIndexed { i, g -> row(g, i > 0) }
                            if (others.size > 30) Text(tr(R.string.type_more_to_refine_menu), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                        }
                    }
                } else if (performerIds.isEmpty()) FormSection(tr(R.string.all_galleries)) {
                    allGalleries.take(30).forEachIndexed { i, g -> row(g, i > 0) }
                    if (allGalleries.size > 30) Text(tr(R.string.type_to_search_menu), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                }
            }
        }
    }
}

/**
 * iOS: `AddSceneToGallerySheet` — the scenes of a gallery (`galleryUpdate(scene_ids:)`), the
 * reverse of a scene's "Edit Galleries". Picked scenes are listed first ("Selected"); typing
 * searches the server (title, path, studio code), otherwise the recently added scenes are offered.
 */
@Composable
fun EditGalleryScenesSheet(galleryId: String, current: List<Scene>, onDismiss: () -> Unit, onSaved: (List<Scene>) -> Unit) {
    val p = Theme.palette
    val scope = rememberCoroutineScope()
    val limit = 30
    val selected = remember { mutableStateListOf<Scene>().apply { addAll(current) } }
    var results by remember { mutableStateOf<List<Scene>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var search by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    val query = search.trim()
    LaunchedEffect(query) {
        // Debounce: one request per pause in typing.
        if (query.isNotEmpty()) kotlinx.coroutines.delay(300)
        loading = true
        results = runCatching {
            if (query.isEmpty()) de.letzgo.stashy.data.ScenesRepository.find(de.letzgo.stashy.data.FindFilter(1, limit, "created_at", "DESC")).items
            else de.letzgo.stashy.data.UniversalSearchRepository.scenes(query, limit)
        }.getOrDefault(emptyList())
        loading = false
    }
    val selectedIds = selected.map { it.id }.toSet()

    @Composable
    fun row(scene: Scene, divider: Boolean) {
        val isSelected = scene.id in selectedIds
        if (divider) NativeDivider()
        FormRow({ if (isSelected) selected.removeAll { it.id == scene.id } else selected.add(scene) }) {
            Box(Modifier.width(80.dp).height(45.dp).clip(RoundedCornerShape(6.dp)).background(Appearance.tint.copy(alpha = 0.12f)), contentAlignment = Alignment.Center) {
                Icon(PlayerIcons.film, null, tint = Appearance.tint.copy(alpha = 0.5f), modifier = Modifier.size(18.dp))
                scene.thumbnailURL?.let { AsyncImage(it, null, Modifier.width(80.dp).height(45.dp), contentScale = ContentScale.Crop) }
            }
            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                Text(scene.displayTitle, color = p.text, maxLines = 2)
                listOfNotNull(scene.studio?.name, scene.date).filter { it.isNotBlank() }.joinToString(" · ").takeIf { it.isNotEmpty() }?.let {
                    Text(it, style = NativeType.bodyMedium, color = p.secondaryText, maxLines = 1)
                }
            }
            Icon(if (isSelected) PlayerIcons.checkCircle else PlayerIcons.circle, null, tint = if (isSelected) Appearance.tint else p.secondaryText)
        }
    }

    SceneModalSheet(tr(R.string.action_edit_scenes), onDismiss, actionTitle = tr(R.string.action_save), actionEnabled = !saving, actionBusy = saving, onAction = {
        saving = true
        val picked = selected.toList()
        scope.launch {
            if (runCatching { de.letzgo.stashy.data.DetailRepository.updateGalleryScenes(galleryId, picked.map { it.id }, current.map { it.id }) }.isSuccess) {
                onSaved(picked); onDismiss()
            } else { saving = false; SceneToast.show(tr(R.string.error_update_scenes), PlayerIcons.close, SceneToast.Style.Error) }
        }
    }) {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            NativeSearchField(search, { search = it }, tr(R.string.search_scenes), Modifier.padding(top = 8.dp))
            if (selected.isNotEmpty()) FormSection(tr(R.string.selected)) {
                selected.toList().forEachIndexed { i, scene -> row(scene, i > 0) }
            }
            FormSection(if (query.isEmpty()) tr(R.string.recently_added) else tr(R.string.scenes)) {
                val shown = results.filter { it.id !in selectedIds }
                when {
                    loading && results.isEmpty() -> LoadingRow()
                    shown.isEmpty() -> Text(tr(R.string.empty_matching_scenes), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                    else -> {
                        shown.forEachIndexed { i, scene -> row(scene, i > 0) }
                        if (results.size >= limit) Text(
                            tr(if (query.isEmpty()) R.string.type_to_search_menu else R.string.type_more_to_refine_menu),
                            Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText,
                        )
                    }
                }
            }
        }
    }
}

/**
 * iOS: `AddMarkerSheet` — start time, optional end time (seconds or MM:SS, quick picks
 * +30/+60/+90 s), primary tag (scene tags first, 20 shown). The marker is named after its tag.
 * After creating: refresh, then generate marker previews and screenshots (refresh again when done).
 *
 * "Custom" (beside the quick picks) opens [MarkerCutEditor]: start and end to the frame. With
 * [editing] the same sheet changes that marker ("Edit Marker") and starts there. [hostPlayer] is
 * the video below the sheet, stopped while the editor is open.
 */
@Composable
fun AddMarkerSheet(
    scene: Scene, seconds: Double, frame: android.graphics.Bitmap?, onDismiss: () -> Unit,
    editing: SceneMarker? = null, hostPlayer: de.letzgo.stashy.ui.player.StashPlayer? = null,
    onComplete: (SceneMarker) -> Unit,
) {
    val p = Theme.palette
    val scope = rememberCoroutineScope()
    val sceneTagIds = scene.tags.orEmpty().map { it.id }.toSet()
    var tags by remember { mutableStateOf<List<Tag>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var primaryTagId by remember { mutableStateOf(editing?.primaryTag?.id.orEmpty()) }
    var search by remember { mutableStateOf("") }
    val storedEnd = editing?.endSeconds?.let { PlaybackFormat.exactTime(it) }.orEmpty()
    var endText by remember { mutableStateOf(storedEnd) }
    var quick by remember { mutableStateOf<Int?>(null) }
    var creating by remember { mutableStateOf(false) }
    // iOS `isCompactHeight`: the window is too short for the time card, the search field and
    // its results in one column (a phone in landscape: with the IME and the top bar not even
    // one result row fits below the field). Then the results get a column of their own beside
    // the field. From the window's height (split screen included), not the orientation; the
    // layout never changes with the focus.
    val compactHeight = androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp < 500
    // The primary tag names a marker: the tags used on markers most come first.
    LaunchedEffect(Unit) { tags = runCatching { SceneEditing.allTags(TagCountContext.Markers) }.getOrDefault(emptyList()); loading = false }
    val tagName = tags.firstOrNull { it.id == primaryTagId }?.name ?: editing?.primaryTag?.takeIf { it.id == primaryTagId }?.name.orEmpty()
    val canCut = scene.originalVideoURL != null
    var cutting by remember { mutableStateOf(if (editing != null && canCut) MarkerCutState(scene, seconds, editing.endSeconds, snapsFirstFrame = false) else null) }
    // Leaving Custom or the sheet frees the second player's decoder.
    androidx.compose.runtime.DisposableEffect(cutting) { val open = cutting; onDispose { open?.release() } }
    val base = if (search.isEmpty()) tags else tags.filter { it.name.lowercase().contains(search.lowercase()) }
    val filtered = base.filter { it.id in sceneTagIds } + base.filter { it.id !in sceneTagIds }
    fun quickEnd(d: Int) = PlaybackFormat.exactTime(seconds + d)

    SceneModalSheet(
        tr(if (editing != null) R.string.action_edit_marker else R.string.action_add_marker), onDismiss,
        actionTitle = tr(if (editing != null) R.string.action_save else R.string.action_add),
        actionEnabled = primaryTagId.isNotEmpty() && tagName.isNotEmpty() && !creating, actionBusy = creating, showsDragHandle = !compactHeight, onAction = {
        creating = true
        val open = cutting
        scope.launch {
            open?.pause()
            val start = open?.cut?.start ?: seconds
            val end = when {
                open != null -> open.cut.end
                // An end left alone keeps its fraction of a second.
                editing != null && endText == storedEnd -> editing.endSeconds
                else -> PlaybackFormat.parseTime(endText)
            }
            val unmoved = editing != null && MarkerCutMath.sameTime(start, editing.seconds) && MarkerCutMath.sameTime(end, editing.endSeconds)
            // The picture at the chosen start stands in until Stash rendered the still.
            val still = when { unmoved -> null; open != null -> open.captureStart(); else -> frame }
            val saved = runCatching {
                if (editing == null) SceneEditing.createMarker(scene.id, tagName, start, end, primaryTagId)
                else SceneEditing.editMarker(
                    editing, scene.id, MarkerCutMath.editedTitle(editing.title, editing.primaryTag?.name, tagName),
                    start, end, de.letzgo.stashy.data.IdName(primaryTagId, tagName),
                )
            }
            creating = false
            val marker = saved.getOrNull() ?: run {
                de.letzgo.stashy.ui.tools.showToast(tr(if (editing != null) R.string.error_update_marker else R.string.error_marker_not_created))
                return@launch
            }
            // iOS `seedMarkerThumbnailCache`: the captured frame stands in until Stash rendered the still.
            if (!unmoved) de.letzgo.stashy.data.ImageRefresh.markerCreated(marker, still)
            if (editing != null) de.letzgo.stashy.ui.tools.showToast(tr(R.string.marker_updated))
            onDismiss()
            onComplete(marker)
            if (unmoved) return@launch
            // Not in this sheet's scope: dismissing cancelled it, so the jobs never reached Stash.
            // The screenshot URL is stable: drop the frame / any cached miss and reload (iOS `invalidateMarkerScreenshot`).
            SceneEditing.generateForNewMarker(marker, scene.id) {
                de.letzgo.stashy.data.ImageRefresh.markerScreenshotReady(marker, scene.id)
                onComplete(marker)
            }
        }
    }) {
        // Read inside the sheet: ModalBottomSheet is a window of its own, and the focus manager
        // of the screen below can't take the focus from the sheet's search field.
        val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
        val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
        val markerDetails: @Composable () -> Unit = {
            FormSection(tr(R.string.marker_details)) {
                cutting?.let { MarkerCutEditor(it, scene, hostPlayer) } ?: FormRow {
                    Text(markerTimeLabel(R.string.action_start_time), Modifier.weight(1f), color = p.text)
                    Text(PlaybackFormat.exactTime(seconds), style = NativeType.bodyLarge.copy(fontFeatureSettings = "tnum"), color = p.secondaryText)
                }
                NativeDivider()
                if (cutting == null) Row(Modifier.fillMaxWidth().padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    // A long label wraps; the field keeps room for "1:01:35.500".
                    Text(markerTimeLabel(R.string.end_time_optional), Modifier.weight(1f), color = p.text)
                    // "95" or "1:35" takes the format of the start once the field is left.
                    var typing by remember { mutableStateOf(false) }
                    FormTextField(
                        endText, { v -> endText = v; quick?.let { if (v != quickEnd(it)) quick = null } }, tr(R.string.seconds_or_mm_ss),
                        Modifier.weight(1.25f).onFocusChanged {
                            if (typing && !it.hasFocus) PlaybackFormat.parseTime(endText)?.let { end -> endText = PlaybackFormat.exactTime(end) }
                            typing = it.hasFocus
                        },
                        keyboardType = KeyboardType.Number, textAlign = TextAlign.End, onDone = { focusManager.clearFocus() },
                    )
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf(30, 60, 90).forEach { d ->
                        val on = quick == d
                        Text(
                            "+${d}s",
                            Modifier.weight(1f).clip(RoundedCornerShape(50)).background(if (on) Appearance.tint else p.background)
                                .clickable { cutting = null; if (on) { quick = null; endText = "" } else { quick = d; endText = quickEnd(d) } }.padding(vertical = 8.dp),
                            style = IosTypography.subheadline.copy(fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center),
                            color = if (on) Color.White else p.text,
                        )
                    }
                    if (canCut) Text(
                        tr(R.string.custom),
                        Modifier.weight(1.6f).clip(RoundedCornerShape(50)).background(if (cutting != null) Appearance.tint else p.background)
                            .clickable {
                                cutting = if (cutting != null) null else {
                                    focusManager.clearFocus()
                                    MarkerCutState(scene, seconds, PlaybackFormat.parseTime(endText), snapsFirstFrame = editing == null)
                                }
                                quick = null
                            }.padding(vertical = 8.dp, horizontal = 4.dp),
                        style = IosTypography.subheadline.copy(fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center),
                        color = if (cutting != null) Color.White else p.text, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    )
                }
            }
        }
        val searchField: @Composable () -> Unit = {
            NativeSearchField(search, { search = it }, tr(R.string.placeholder_search_tags), Modifier.padding(8.dp))
        }
        val results: @Composable () -> Unit = {
            when {
                loading -> LoadingRow(tr(R.string.loading_tags))
                tags.isEmpty() -> Text(tr(R.string.empty_tags_found_on_server), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                else -> {
                    filtered.take(20).forEachIndexed { index, tag ->
                        if (index > 0 || !compactHeight) NativeDivider()
                        FormRow({
                            primaryTagId = tag.id
                            // On a short sheet the IME hides most of it: a pick ends the search.
                            if (compactHeight) {
                                focusManager.clearFocus()
                                keyboard?.hide()
                            }
                        }) {
                            Text(tag.name, Modifier.weight(1f), color = p.text)
                            TagCountContext.Markers.label(tag)?.let { Text(it, style = NativeType.bodyMedium, color = p.secondaryText) }
                            if (primaryTagId == tag.id) { Spacer(Modifier.width(8.dp)); Icon(PlayerIcons.check, null, tint = nativeAccent(), modifier = Modifier.size(24.dp)) }
                        }
                    }
                    if (filtered.size > 20) Text(tr(R.string.type_more_to_refine_search_menu), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                    else if (search.isNotEmpty() && filtered.isEmpty()) Text(tr(R.string.empty_tags_match_arg, search), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                }
            }
        }
        if (compactHeight) {
            // iOS: two Forms side by side — field, picked tag and times on the left, the results
            // alone on the right from the top bar down to the IME.
            // The row takes the sheet's whole remaining height, so the columns end where the sheet
            // ends instead of growing with their content past the IME. The gap between the columns
            // is the sheet's own 16 dp side padding, so both cards keep the same distance all round.
            Row(Modifier.fillMaxWidth().weight(1f), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Column(Modifier.weight(1f).fillMaxHeight().verticalScroll(rememberScrollState())) {
                    // The editor needs the height the open column has at its top.
                    if (cutting != null) markerDetails()
                    FormSection(tr(R.string.primary_tag)) {
                        searchField()
                        tags.firstOrNull { it.id == primaryTagId }?.let { picked ->
                            NativeDivider()
                            FormRow {
                                Icon(PlayerIcons.check, null, tint = nativeAccent(), modifier = Modifier.size(24.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(picked.name, Modifier.weight(1f), color = p.text)
                            }
                        }
                    }
                    if (cutting == null) markerDetails()
                }
                // Results only, flush with the top bar (no header, no section padding), and ending
                // above the IME. The sheet pads its own content for the IME already, which consumes
                // the inset, so this `imePadding` adds nothing then; it only counts if the IME
                // overlays the sheet instead.
                Column(Modifier.weight(1f).fillMaxHeight().imePadding().verticalScroll(rememberScrollState())) {
                    NativeGroup { results() }
                    Spacer(Modifier.height(8.dp))
                }
            }
        } else {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                markerDetails()
                FormSection(tr(R.string.primary_tag)) {
                    searchField()
                    results()
                }
            }
        }
    }
}

/**
 * iOS: `SetTagImageFromFrameSheet` ("Generate Tag Cover") — the captured frame, scene tags
 * first (most used first), search over all tags; Apply sets the tag image.
 */
@Composable
fun SetTagImageFromFrameSheet(imageDataURL: String, sceneTags: List<Tag>, onDismiss: () -> Unit) {
    val p = Theme.palette
    val scope = rememberCoroutineScope()
    var allTags by remember { mutableStateOf<List<Tag>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var search by remember { mutableStateOf("") }
    var selectedId by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    val preview = remember(imageDataURL) {
        runCatching {
            val bytes = Base64.decode(imageDataURL.substringAfter(','), Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
        }.getOrNull()
    }
    LaunchedEffect(Unit) {
        // A tag image from this scene's frame: ranked by scene use (`sortedByFrequency`).
        val ranked = sortedByFrequency(runCatching { SceneEditing.allTags(TagCountContext.Scenes, withImage = true) }.getOrDefault(emptyList()))
        allTags = ranked; loading = false
        if (selectedId == null) {
            val byId = ranked.associateBy { it.id }
            selectedId = (sortedByFrequency(sceneTags.map { byId[it.id] ?: it }).firstOrNull() ?: ranked.firstOrNull())?.id
        }
    }
    val source = when {
        search.isNotEmpty() -> allTags
        sceneTags.isNotEmpty() -> { val byId = allTags.associateBy { it.id }; sceneTags.map { byId[it.id] ?: it } }
        else -> allTags
    }
    val selectable = sortedByFrequency(if (search.isEmpty()) source else source.filter { it.name.lowercase().contains(search.lowercase()) })

    SceneModalSheet(tr(R.string.action_generate_tag_cover), onDismiss, actionTitle = tr(R.string.action_apply), actionEnabled = selectedId != null, actionBusy = saving, onAction = {
        val tagId = selectedId ?: return@SceneModalSheet
        saving = true
        scope.launch {
            val ok = runCatching { SceneEditing.setTagImage(tagId, imageDataURL) }.isSuccess
            saving = false
            if (ok) {
                val name = (sceneTags + allTags).firstOrNull { it.id == tagId }?.name ?: tr(R.string.tag)
                SceneToast.show(tr(R.string.image_updated_for_arg, name), PlayerIcons.tag, SceneToast.Style.Success)
                onDismiss()
            } else SceneToast.show(tr(R.string.error_update_tag_image), PlayerIcons.close, SceneToast.Style.Error)
        }
    }) {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            preview?.let { Image(it, null, Modifier.fillMaxWidth().height(160.dp).padding(top = 4.dp, bottom = 8.dp).clip(RoundedCornerShape(12.dp)), contentScale = ContentScale.Fit) }
            FormSection(if (search.isEmpty() && sceneTags.isNotEmpty()) tr(R.string.scene_tags) else tr(R.string.tags), footer = tr(R.string.hint_selected_tags_image_will_be)) {
                NativeSearchField(search, { search = it }, tr(R.string.placeholder_search_tags), Modifier.padding(8.dp))
                when {
                    loading && allTags.isEmpty() -> LoadingRow(tr(R.string.loading_tags))
                    selectable.isEmpty() -> Text(if (search.isEmpty()) tr(R.string.empty_tags_available) else tr(R.string.empty_tags_match_arg, search), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                    else -> {
                        selectable.take(40).forEach { tag ->
                            NativeDivider()
                            FormRow({ selectedId = tag.id }) {
                                Box(Modifier.size(64.dp, 36.dp).clip(RoundedCornerShape(8.dp)).background(Color.Gray.copy(alpha = 0.2f)), contentAlignment = Alignment.Center) {
                                    if (tag.hasImage) AsyncImage(tag.imageURL, null, Modifier.size(64.dp, 36.dp), contentScale = ContentScale.Crop)
                                    else Icon(PlayerIcons.tag, null, tint = p.secondaryText, modifier = Modifier.size(14.dp))
                                }
                                Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
                                    Text(tag.name, color = p.text)
                                    if (sceneTags.any { it.id == tag.id }) Text(tr(R.string.on_this_scene), style = NativeType.bodyMedium, color = p.secondaryText)
                                }
                                if (selectedId == tag.id) Icon(PlayerIcons.check, null, tint = nativeAccent(), modifier = Modifier.size(24.dp))
                            }
                        }
                        if (selectable.size > 40) Text(tr(R.string.type_more_to_refine_search_menu), Modifier.padding(16.dp), style = NativeType.bodyMedium, color = p.secondaryText)
                    }
                }
            }
        }
    }
}

/** Most-used tags first (`scene_count` desc), name as tiebreaker. */
internal fun sortedByFrequency(tags: List<Tag>): List<Tag> =
    tags.sortedWith(compareByDescending<Tag> { it.sceneCount ?: 0 }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name })

