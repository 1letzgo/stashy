package de.letzgo.stashy.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.R
import de.letzgo.stashy.data.IdentifyField
import de.letzgo.stashy.data.IdentifySelection
import de.letzgo.stashy.data.IdentifySelectionStore
import de.letzgo.stashy.data.IdentifyServerSetup
import de.letzgo.stashy.data.IdentifyStrategy
import de.letzgo.stashy.data.ServerCapabilities
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.ServerTaskKind
import de.letzgo.stashy.data.ServerTaskOptionsStore
import de.letzgo.stashy.data.ServerTasksRepository
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.NativeListItem
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.SFS
import de.letzgo.stashy.ui.Screen
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.bottomBarContentPadding
import de.letzgo.stashy.ui.nativeAccent
import de.letzgo.stashy.ui.textAccent
import de.letzgo.stashy.ui.tools.showToast
import kotlinx.coroutines.launch

// iOS: `ServerTaskPages.swift` — the task entries of Settings › Server and one page per task.
// Scan, Generate and Auto Tag show their options grouped with a line of explanation and start ONE
// job with everything ticked; Identify shows the server's saved setup and runs it; Maintenance
// holds Clean, Clean generated files, Optimize and Backup.

/** iOS `ServerTaskEntry`. */
enum class ServerTaskEntry(private val titleRes: Int, private val hintRes: Int) {
    Scan(R.string.action_scan, R.string.hint_task_scan),
    Generate(R.string.action_generate, R.string.hint_task_generate),
    AutoTag(R.string.auto_tag, R.string.hint_task_auto_tag),
    Identify(R.string.action_identify, R.string.hint_task_identify_sources),
    Maintenance(R.string.maintenance, R.string.hint_task_maintenance);

    val title: String get() = tr(titleRes)
    val hint: String get() = tr(hintRes)
    val icon: ImageVector
        get() = when (this) {
            Scan -> SFS.arrowTriangle2Circle
            Generate -> SF.wand
            AutoTag -> SF.tag
            Identify -> SFS.personCropSquare
            Maintenance -> SF.gear
        }

    fun open() = Nav.push(
        when (this) {
            Scan -> ServerTaskOptionsScreen(ServerTaskKind.Scan)
            Generate -> ServerTaskOptionsScreen(ServerTaskKind.Generate)
            AutoTag -> ServerTaskOptionsScreen(ServerTaskKind.AutoTag)
            Identify -> ServerIdentifyTaskScreen()
            Maintenance -> ServerMaintenanceScreen()
        }
    )
}

/** Icons of the options, by input field (the model stays free of UI types). */
private fun optionIcon(key: String): ImageVector = when (key) {
    "covers", "scanGenerateCovers" -> SFS.photoFill
    "previews", "scanGeneratePreviews" -> SFS.playRectangleFill
    "imagePreviews", "scanGenerateImagePreviews" -> SF.photoOnRectangleAngled
    "sprites", "scanGenerateSprites" -> SFS.squareGrid3x3
    "phashes", "scanGeneratePhashes" -> SFS.numberSquareFill
    "transcodes" -> SFS.filmStack
    "interactiveHeatmapsSpeeds" -> SFS.waveformEcg
    "markers" -> SFS.mappinEllipse
    "markerImagePreviews" -> SFS.mappinCircleFill
    "markerScreenshots" -> SFS.cameraFill
    "imageThumbnails", "scanGenerateThumbnails" -> SFS.photoOnRectangle
    "clipPreviews", "scanGenerateClipPreviews" -> SFS.playRectOnRectFill
    "imagePhashes", "scanGenerateImagePhashes" -> SFS.numberCircleFill
    "overwrite" -> SFS.arrowTriangle2Circle
    "rescan" -> SF.arrowClockwise
    "performers" -> SF.person2
    "studios" -> SF.building2
    "tags" -> SF.tag
    else -> SFS.circle
}

/** Page body: the list above, the one Start button at the bottom (above the tab bar). */
@Composable
private fun TaskPageBody(topPadding: Dp, startBar: @Composable () -> Unit, content: LazyListScope.() -> Unit) {
    Column(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = topPadding + 12.dp, bottom = 8.dp),
            content = content,
        )
        startBar()
    }
}

/** iOS `ServerTaskStartBar`. */
@Composable
private fun StartBar(canStart: Boolean, isStarting: Boolean, note: String?, onStart: () -> Unit) {
    val p = Theme.palette
    Box(Modifier.fillMaxWidth().background(p.background), contentAlignment = Alignment.Center) {
        Column(
            // A readable width on tablets and foldables.
            Modifier.widthIn(max = 560.dp).fillMaxWidth()
                .padding(horizontal = 16.dp).padding(top = 8.dp, bottom = bottomBarContentPadding()),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (note != null) Text(note, style = NativeType.bodySmall, color = p.secondaryText, textAlign = TextAlign.Center)
            PrimaryButton(tr(R.string.action_start), enabled = canStart && !isStarting, busy = isStarting, onClick = onStart)
        }
    }
}

/** iOS `ServerTaskOptionsView` — Scan, Generate and Auto Tag. */
class ServerTaskOptionsScreen(private val kind: ServerTaskKind) : Screen {
    override val key = "server-task-${kind.raw}"

    @Composable override fun Content() = SettingsDetailScaffold(kind.title) { top ->
        val scope = rememberCoroutineScope()
        val serverId = ServerConfigManager.activeConfig?.id
        var selection by remember { mutableStateOf<Map<String, Boolean>>(emptyMap()) }
        var serverDefaults by remember { mutableStateOf<Map<String, Boolean>?>(null) }
        var hasSaved by remember { mutableStateOf(false) }
        var loaded by remember { mutableStateOf(false) }
        var starting by remember { mutableStateOf(false) }
        var confirmAutoTag by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf<String?>(null) }
        var reloadToken by remember { mutableStateOf(0) }

        LaunchedEffect(serverId, reloadToken) {
            loaded = false
            val saved = ServerTaskOptionsStore.saved(kind)
            hasSaved = saved != null
            if (saved != null) { selection = saved; loaded = true }
            val defaults = ServerTaskOptionsStore.fetchServerDefaults()?.get(kind)
            serverDefaults = defaults
            if (saved == null) selection = defaults ?: kind.fallbackSelection
            loaded = true
        }

        val canStart = loaded && kind.canStart(selection)
        fun start() {
            if (!canStart || starting) return
            starting = true
            scope.launch {
                val result = ServerTasksRepository.start(kind, selection)
                starting = false
                if (result.ok) {
                    showToast(tr(R.string.hint_added_to_servers_job_queue))
                    // Back to the overview, where the job now shows in the list.
                    Nav.pop()
                } else error = result.error ?: tr(R.string.hint_server_did_not_start_task)
            }
        }

        TaskPageBody(top, startBar = {
            StartBar(canStart, starting, if (loaded && !canStart) tr(R.string.hint_turn_on_one_option_to_start) else null) {
                if (kind == ServerTaskKind.AutoTag) confirmAutoTag = true else start()
            }
        }) {
            kind.groups.forEach { group ->
                settingsSection(header = tr(group.titleRes), footer = group.footerRes?.let { tr(it) }, key = group.id) {
                    group.options.forEachIndexed { i, option ->
                        SettingsToggleRow(
                            tr(option.titleRes), selection[option.key] == true,
                            icon = optionIcon(option.key), subtitle = tr(option.hintRes), enabled = loaded,
                        ) { isOn ->
                            selection = kind.toggled(selection, option.key, isOn)
                            ServerTaskOptionsStore.save(kind, selection)
                            hasSaved = true
                        }
                        if (i < group.options.lastIndex) SettingsDivider()
                    }
                }
            }
            settingsSection(footer = tr(R.string.hint_task_options_remembered), key = "reset") {
                NativeListItem(
                    tr(R.string.action_reset_to_server_defaults), icon = SF.counterclockwise, enabled = hasSaved,
                    headlineColor = if (hasSaved) Theme.palette.text else Theme.palette.secondaryText,
                    onClick = {
                        ServerTaskOptionsStore.clear(kind)
                        hasSaved = false
                        val defaults = serverDefaults
                        // Not asked yet or the server was away: ask again.
                        if (defaults != null) selection = defaults else reloadToken++
                    },
                )
            }
        }

        if (confirmAutoTag) ConfirmTaskDialog(
            // Only what is ticked, one per line: a list, not a sentence built from keys.
            tr(R.string.confirm_auto_tag_whole_library),
            tr(R.string.hint_auto_tag_confirm_arg, kind.options.filter { selection[it.key] == true }.joinToString("\n") { "• " + tr(it.titleRes) }),
            confirm = tr(R.string.auto_tag), onConfirm = { start() }, onDismiss = { confirmAutoTag = false },
        )
        error?.let { SimpleAlert(kind.title, it) { error = null } }
    }
}

/** A confirmation in the accent colour (not destructive). */
@Composable
private fun ConfirmTaskDialog(title: String, message: String, confirm: String, onConfirm: () -> Unit, onDismiss: () -> Unit) =
    de.letzgo.stashy.ui.NativeConfirmDialog(title, message, onDismiss, confirmLabel = confirm, onConfirm = { onConfirm(); onDismiss() })

/** iOS `ServerIdentifyTaskView` — Identify's sources, field strategies and options, prefilled
 *  from the server's setup (or the fallback), editable, remembered per server on this device and
 *  sent with the job only; the server's saved setup is never changed. */
class ServerIdentifyTaskScreen : Screen {
    override val key = "server-task-identify"

    private sealed interface LoadState {
        object Loading : LoadState
        object Failed : LoadState
        object NoStashBox : LoadState
        class Loaded(val setup: IdentifyServerSetup) : LoadState
    }

    @Composable override fun Content() = SettingsDetailScaffold(tr(R.string.action_identify)) { top ->
        val p = Theme.palette
        val scope = rememberCoroutineScope()
        val serverId = ServerConfigManager.activeConfig?.id
        var state by remember { mutableStateOf<LoadState>(LoadState.Loading) }
        var selection by remember { mutableStateOf<IdentifySelection?>(null) }
        var hasSaved by remember { mutableStateOf(false) }
        var starting by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf<String?>(null) }

        LaunchedEffect(serverId) {
            state = LoadState.Loading
            state = try {
                val setup = IdentifySelectionStore.fetchSetup()
                if (setup == null) LoadState.NoStashBox else {
                    val saved = IdentifySelectionStore.saved()
                    hasSaved = saved != null
                    selection = saved?.let { setup.aligned(it) } ?: setup.defaults
                    LoadState.Loaded(setup)
                }
            } catch (e: Exception) { LoadState.Failed }
        }

        fun update(change: (IdentifySelection) -> IdentifySelection) {
            val next = change(selection ?: return)
            selection = next
            IdentifySelectionStore.save(next)
            hasSaved = true
        }

        val setup = (state as? LoadState.Loaded)?.setup
        val canStart = setup != null && selection?.hasSourceOn == true
        TaskPageBody(top, startBar = {
            StartBar(canStart, starting, if (setup != null && !canStart) tr(R.string.hint_turn_on_one_source) else null) {
                val current = selection ?: return@StartBar
                val s = setup ?: return@StartBar
                if (!canStart || starting) return@StartBar
                starting = true
                scope.launch {
                    val result = ServerTasksRepository.identify(s, current)
                    starting = false
                    if (result.ok) {
                        showToast(tr(R.string.action_identify_started_using_arg, s.names(current).joinToString(", ")))
                        Nav.pop()
                    } else error = result.error ?: tr(R.string.error_start_identify_please_check_your)
                }
            }
        }) {
            when (val st = state) {
                LoadState.Loading -> settingsSection(key = "loading") {
                    SettingsRow { RowProgress(); Text(tr(R.string.loading), style = NativeType.bodyLarge, color = p.secondaryText) }
                }
                LoadState.Failed -> settingsSection(key = "failed") {
                    NativeListItem(tr(R.string.hint_server_did_not_start_task), icon = SFS.exclamationTriangleFill, iconTint = p.secondaryText, headlineColor = p.secondaryText)
                }
                LoadState.NoStashBox -> settingsSection(key = "none") {
                    NativeListItem(tr(R.string.empty_stash_box_endpoints_configured_on), icon = SFS.circle, iconTint = p.secondaryText, headlineColor = p.secondaryText)
                }
                is LoadState.Loaded -> selection?.let { sel ->
                    identifySections(st.setup, sel, hasSaved, ::update) {
                        IdentifySelectionStore.clear()
                        hasSaved = false
                        selection = st.setup.defaults
                    }
                }
            }
        }
        error?.let { SimpleAlert(tr(R.string.action_identify), it) { error = null } }
    }

    private fun LazyListScope.identifySections(
        setup: IdentifyServerSetup,
        sel: IdentifySelection,
        hasSaved: Boolean,
        update: ((IdentifySelection) -> IdentifySelection) -> Unit,
        onReset: () -> Unit,
    ) {
        settingsSection(header = tr(R.string.identify_sources), footer = tr(R.string.hint_identify_sources_order), key = "sources") {
            sel.sources.forEachIndexed { i, choice ->
                val source = setup.source(choice.id) ?: return@forEachIndexed
                // Kind on the second line, "own options" below it: separate lines, no composed text.
                val subtitle = if (source.ownOptions != null) {
                    (if (source.isStashBox) tr(R.string.identify_source_stash_box) else tr(R.string.identify_source_scraper)) + "\n" + tr(R.string.hint_source_has_own_options)
                } else if (source.isStashBox) tr(R.string.identify_source_stash_box) else tr(R.string.identify_source_scraper)
                SettingsToggleRow(source.name, choice.on, icon = if (source.isStashBox) SFS.serverRack else SF.magnifyingglass, subtitle = subtitle) { on ->
                    update { s -> s.copy(sources = s.sources.mapIndexed { j, c -> if (j == i) c.copy(on = on) else c }) }
                }
                if (i < sel.sources.lastIndex) SettingsDivider()
            }
        }
        val fields = IdentifyField.all
        settingsSection(header = tr(R.string.identify_fields), footer = tr(R.string.hint_identify_fields_default), key = "fields") {
            fields.forEachIndexed { i, field ->
                val value = sel.field(field.key)
                SettingsPickerRow(field.title, IdentifyStrategy.entries, value.strategy, { it.title }) { strategy ->
                    update { s -> s.copy(fields = s.fields + (field.key to s.field(field.key).copy(strategy = strategy))) }
                }
                if (field.canCreateMissing && value.strategy != IdentifyStrategy.Ignore) {
                    SettingsToggleRow(tr(R.string.create_missing), value.createMissing) { on ->
                        update { s -> s.copy(fields = s.fields + (field.key to s.field(field.key).copy(createMissing = on))) }
                    }
                }
                if (i < fields.lastIndex) SettingsDivider()
            }
        }
        val rows = buildList<Triple<Int, Boolean, (IdentifySelection, Boolean) -> IdentifySelection>> {
            add(Triple(R.string.set_cover_image, sel.setCoverImage) { s: IdentifySelection, v: Boolean -> s.copy(setCoverImage = v) })
            add(Triple(R.string.set_organized_flag, sel.setOrganized) { s: IdentifySelection, v: Boolean -> s.copy(setOrganized = v) })
            add(Triple(R.string.skip_multiple_matches, sel.skipMultipleMatches) { s: IdentifySelection, v: Boolean -> s.copy(skipMultipleMatches = v) })
            add(Triple(R.string.skip_single_name_performers, sel.skipSingleNamePerformers) { s: IdentifySelection, v: Boolean -> s.copy(skipSingleNamePerformers = v) })
            if (!ServerCapabilities.supports031) add(Triple(R.string.include_male_performers, sel.includeMalePerformers) { s: IdentifySelection, v: Boolean -> s.copy(includeMalePerformers = v) })
        }
        settingsSection(
            header = tr(R.string.options), key = "options",
            footer = if (setup.skipMultipleMatchTag != null || setup.skipSingleNamePerformerTag != null) tr(R.string.hint_identify_skip_tags_from_server) else null,
        ) {
            rows.forEachIndexed { i, (titleRes, checked, apply) ->
                SettingsToggleRow(tr(titleRes), checked) { on -> update { s -> apply(s, on) } }
                if (i < rows.lastIndex) SettingsDivider()
            }
        }
        if (ServerCapabilities.supports031) {
            val ticked = sel.performerGenders ?: IdentifySelection.allGenders
            settingsSection(header = tr(R.string.performer_genders), footer = tr(R.string.hint_identify_genders), key = "genders") {
                IdentifySelection.allGenders.forEachIndexed { i, gender ->
                    val isOn = gender in ticked
                    // Stash reads an empty list as "everyone": the last one stays on.
                    SettingsToggleRow(genderTitle(gender), isOn, enabled = !(isOn && ticked.size == 1)) { on ->
                        update { s -> s.copy(performerGenders = genders(ticked, gender, on)) }
                    }
                    if (i < IdentifySelection.allGenders.lastIndex) SettingsDivider()
                }
            }
        }
        settingsSection(
            footer = if (setup.usesServerSetup) tr(R.string.hint_identify_prefilled_from_server) else tr(R.string.hint_identify_prefilled_fallback),
            key = "reset",
        ) {
            NativeListItem(
                tr(R.string.action_reset_to_server_defaults), icon = SF.counterclockwise, enabled = hasSaved,
                headlineColor = if (hasSaved) Theme.palette.text else Theme.palette.secondaryText,
                onClick = onReset,
            )
        }
    }

    /** All genders ticked = null: Stash then also adds performers without a gender. */
    private fun genders(ticked: List<String>, gender: String, on: Boolean): List<String>? {
        val next = ticked.filter { it != gender } + if (on) listOf(gender) else emptyList()
        val ordered = IdentifySelection.allGenders.filter { it in next }
        return if (ordered.size == IdentifySelection.allGenders.size) null else ordered
    }

    private fun genderTitle(raw: String): String = when (raw) {
        "MALE" -> tr(R.string.male)
        "FEMALE" -> tr(R.string.female)
        "TRANSGENDER_MALE" -> tr(R.string.transgender_male)
        "TRANSGENDER_FEMALE" -> tr(R.string.transgender_female)
        "INTERSEX" -> tr(R.string.intersex)
        "NON_BINARY" -> tr(R.string.non_binary)
        else -> raw
    }
}

/** iOS `ServerMaintenanceView` — Clean (with dry run), Clean generated files, Optimize, Backup. */
class ServerMaintenanceScreen : Screen {
    override val key = "server-task-maintenance"

    @Composable override fun Content() = SettingsDetailScaffold(tr(R.string.maintenance)) { top ->
        val p = Theme.palette
        val scope = rememberCoroutineScope()
        var running by remember { mutableStateOf<String?>(null) }
        var alert by remember { mutableStateOf<Pair<String, String>?>(null) }
        var confirmClean by remember { mutableStateOf(false) }
        var confirmCleanGenerated by remember { mutableStateOf(false) }
        var confirmOptimize by remember { mutableStateOf(false) }
        var confirmBackup by remember { mutableStateOf(false) }

        // The task's name as title and ONE text as message (`success`, by default the job queue line).
        fun run(title: String, taskId: String, success: String? = null, work: suspend () -> ServerTasksRepository.TaskResult) {
            running = taskId
            scope.launch {
                val result = work()
                running = null
                alert = title to if (result.ok) success ?: tr(R.string.hint_added_to_servers_job_queue)
                else result.error ?: tr(R.string.hint_server_did_not_start_task)
            }
        }

        @Composable
        fun TaskRow(label: String, icon: ImageVector, taskId: String, onStart: () -> Unit) {
            NativeListItem(label, icon = icon, onClick = { if (running == null) onStart() }, trailing = {
                if (running == taskId) Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) { RowProgress() }
                else FilledTonalIconButton(
                    onStart, enabled = running == null,
                    colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = nativeAccent().copy(alpha = 0.16f), contentColor = p.text),
                ) { Icon(Icons.Filled.PlayArrow, tr(R.string.action_run_arg, label)) }
            })
        }

        SettingsList(top) {
            settingsSection(header = tr(R.string.library), key = "library") {
                TaskRow(tr(R.string.clean), SF.trash, "clean") { confirmClean = true }
                SettingsDivider()
                TaskRow(tr(R.string.clean_generated_files), SF.squareStack3dUp, "clean_generated") { confirmCleanGenerated = true }
            }
            settingsSection(header = tr(R.string.database), key = "database") {
                TaskRow(tr(R.string.optimize_database), SF.server, "optimise") { confirmOptimize = true }
                SettingsDivider()
                TaskRow(tr(R.string.backup_database), SFS.arrowDownCircle, "backup") { confirmBackup = true }
            }
        }

        if (confirmClean) {
            // Three choices like iOS: Dry Run, Clean (destructive), Cancel.
            AlertDialog(
                onDismissRequest = { confirmClean = false },
                containerColor = p.secondaryBackground, titleContentColor = p.text, textContentColor = p.secondaryText,
                title = { Text(tr(R.string.confirm_clean_library), style = NativeType.headlineSmall) },
                text = { Text(tr(R.string.hint_removes_scenes_images_and_galleries), style = NativeType.bodyMedium) },
                confirmButton = {
                    TextButton({
                        confirmClean = false
                        run(tr(R.string.clean), "clean") { ServerTasksRepository.clean(dryRun = false) }
                    }) { Text(tr(R.string.clean), style = NativeType.labelLarge, color = StashyColors.systemRed) }
                },
                dismissButton = {
                    Row {
                        TextButton({ confirmClean = false }) { Text(tr(R.string.action_cancel), style = NativeType.labelLarge, color = textAccent()) }
                        TextButton({
                            confirmClean = false
                            run(tr(R.string.clean_dry_run), "clean", success = tr(R.string.hint_dry_run_queued)) { ServerTasksRepository.clean(dryRun = true) }
                        }) { Text(tr(R.string.dry_run), style = NativeType.labelLarge, color = textAccent()) }
                    }
                },
            )
        }
        if (confirmCleanGenerated) ConfirmAlert(
            tr(R.string.confirm_clean_generated_files), tr(R.string.hint_deletes_covers_previews_sprites_transcodes), tr(R.string.clean),
            onConfirm = { run(tr(R.string.clean_generated_files), "clean_generated") { ServerTasksRepository.cleanGenerated() } },
            onDismiss = { confirmCleanGenerated = false },
        )
        if (confirmOptimize) ConfirmTaskDialog(
            tr(R.string.confirm_optimize_database), tr(R.string.hint_optimize_database_locks), confirm = tr(R.string.action_optimize),
            onConfirm = { run(tr(R.string.optimize_database), "optimise") { ServerTasksRepository.optimiseDatabase() } },
            onDismiss = { confirmOptimize = false },
        )
        if (confirmBackup) ConfirmTaskDialog(
            tr(R.string.confirm_backup_database), tr(R.string.hint_backup_creates_file), confirm = tr(R.string.action_back_up),
            onConfirm = {
                run(tr(R.string.backup_database), "backup", success = tr(R.string.hint_backup_is_in_servers_backup)) { ServerTasksRepository.backupDatabase() }
            },
            onDismiss = { confirmBackup = false },
        )
        alert?.let { (t, m) -> SimpleAlert(t, m) { alert = null } }
    }
}
