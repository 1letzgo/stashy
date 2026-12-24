package de.letzgo.stashy.ui.detail

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import de.letzgo.stashy.R
import de.letzgo.stashy.data.BackCoverChange
import de.letzgo.stashy.data.ContainingGroupEntry
import de.letzgo.stashy.data.DetailRepository
import de.letzgo.stashy.data.GroupDurationText
import de.letzgo.stashy.data.GroupEditFields
import de.letzgo.stashy.data.GroupEditing
import de.letzgo.stashy.data.GroupStub
import de.letzgo.stashy.data.IdName
import de.letzgo.stashy.data.StashGroup
import de.letzgo.stashy.data.TagCountContext
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.NativeDivider
import de.letzgo.stashy.ui.NativeGroup
import de.letzgo.stashy.ui.NativeListItem
import de.letzgo.stashy.ui.NativeSectionFooter
import de.letzgo.stashy.ui.NativeSectionHeader
import de.letzgo.stashy.ui.NativeTextField
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.SFS
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.scene.EditStudioSheet
import de.letzgo.stashy.ui.scene.EditTagsSheet
import de.letzgo.stashy.ui.scene.EntityPickerSheet
import de.letzgo.stashy.ui.scene.PickerEntry
import de.letzgo.stashy.ui.scene.toDataURL
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A newly picked cover: what the sheet shows and what Save sends (iOS `GroupCoverUpload`). */
private class GroupCoverUpload(val preview: Bitmap, val dataURL: String)

private enum class GroupPicker { Studio, Tags, ContainingGroups }

/**
 * iOS: `EditGroupSheet`. The fields beyond the list ones (aliases, duration, director, studio,
 * tags, URLs, containing groups) appear once they were loaded and only then go into the save, so
 * a failed load never clears them. Nothing is written before Save, the pickers included.
 */
@Composable
internal fun EditGroupSheet(group: StashGroup, onDismiss: () -> Unit, onParentsSaved: (List<GroupStub>) -> Unit, onSaved: (StashGroup) -> Unit) {
    val name = remember(group.id) { EditField(tr(R.string.name), group.name) }
    val aliases = remember(group.id) { EditField(tr(R.string.aliases), "").apply { isShown = false } }
    val date = remember(group.id) { EditField(tr(R.string.date_yyyy_mm_dd), group.date ?: "", KeyboardType.Ascii, isDate = true) }
    val duration = remember(group.id) {
        EditField(tr(R.string.duration_h_mm_ss), "", KeyboardType.Ascii, isValid = { GroupDurationText.parse(it) != GroupDurationText.Parsed.Invalid })
            .apply { isShown = false }
    }
    val rating = remember(group.id) { EditField(tr(R.string.rating_0_100), group.rating100?.toString() ?: "", KeyboardType.Number) }
    val director = remember(group.id) { EditField(tr(R.string.director), "").apply { isShown = false } }
    val synopsis = remember(group.id) { EditField(tr(R.string.synopsis), group.synopsis ?: "", multiline = true) }
    val sections = remember(group.id) {
        listOf(
            EditSection(tr(R.string.identity), listOf(name, aliases, date, duration, rating, director)),
            EditSection(tr(R.string.synopsis), listOf(synopsis)),
        )
    }

    // Null until loaded.
    var loaded by remember(group.id) { mutableStateOf<GroupEditFields?>(null) }
    var studio by remember(group.id) { mutableStateOf<IdName?>(null) }
    var tags by remember(group.id) { mutableStateOf<List<IdName>>(emptyList()) }
    var urls by remember(group.id) { mutableStateOf<List<String>>(emptyList()) }
    var parentEntries by remember(group.id) { mutableStateOf<List<ContainingGroupEntry>>(emptyList()) }
    // The group itself and everything below it may not contain it.
    var excludedParentIds by remember(group.id) { mutableStateOf(setOf(group.id)) }
    var picker by remember { mutableStateOf<GroupPicker?>(null) }
    var newFront by remember(group.id) { mutableStateOf<GroupCoverUpload?>(null) }
    var newBack by remember(group.id) { mutableStateOf<GroupCoverUpload?>(null) }
    var removeBack by remember(group.id) { mutableStateOf(false) }

    LaunchedEffect(group.id) {
        runCatching { DetailRepository.groupEditFields(group.id) }
            .onSuccess { f ->
                aliases.value = f.aliases.orEmpty()
                duration.value = GroupDurationText.format(f.duration)
                director.value = f.director.orEmpty()
                studio = f.studio
                tags = f.tags.orEmpty()
                urls = f.urls.orEmpty()
                parentEntries = f.containingGroups.orEmpty()
                listOf(aliases, duration, director).forEach { it.isShown = true }
                loaded = f
            }
            .onFailure { detailToast(tr(R.string.error_load_all_group_fields)) }
    }
    LaunchedEffect(group.id) {
        // Unknown descendants: the server refuses a loop anyway, so the picker stays usable.
        runCatching { DetailRepository.descendantGroupIds(group.id) }.onSuccess { excludedParentIds = it + group.id }
    }

    when (picker) {
        // The pickers hand over the chosen ids first: an entry outside their loaded list keeps its name.
        GroupPicker.Studio -> {
            var chosen by remember { mutableStateOf<String?>(null) }
            EditStudioSheet(studio?.id, { chosen = it }, { picker = null }) { picked ->
                studio = if (chosen == null) null else picked?.let { IdName(it.id, it.name) } ?: studio
            }
        }
        GroupPicker.Tags -> {
            var chosen by remember { mutableStateOf<List<String>>(emptyList()) }
            EditTagsSheet(tags.map { it.id }.toSet(), { chosen = it }, { picker = null }, TagCountContext.Groups) { picked ->
                val known = tags.associateBy { it.id } + picked.associate { it.id to IdName(it.id, it.name) }
                tags = chosen.mapNotNull { known[it] }.sortedBy { it.name.orEmpty().lowercase() }
            }
        }
        GroupPicker.ContainingGroups -> ContainingGroupsPicker(parentEntries, excludedParentIds, { parentEntries = it }) { picker = null }
        null -> Unit
    }

    EditEntitySheet(
        title = tr(R.string.action_edit_group), sections = sections,
        deleteLabel = tr(R.string.action_delete_group), deleteTitle = tr(R.string.action_delete_group), entityName = group.name,
        onDismiss = onDismiss,
        onSave = {
            val before = loaded
            val extra = before?.let {
                GroupEditFields(
                    aliases = aliases.value, duration = (GroupDurationText.parse(duration.value) as? GroupDurationText.Parsed.Seconds)?.value,
                    director = director.value, urls = urls, studio = studio, tags = tags, containingGroups = parentEntries,
                )
            }
            val r = EditParsing.rating(rating.value)
            val back = newBack
            val ok = DetailRepository.updateGroup(
                GroupEditing.input(
                    group.id, name.value, date.value, synopsis.value, r, extra,
                    frontCover = newFront?.dataURL,
                    backCover = if (back != null) BackCoverChange.Replace(back.dataURL) else if (removeBack) BackCoverChange.Remove else BackCoverChange.Keep,
                )
            )
            if (ok) {
                if (extra != null && GroupEditing.hierarchyChanged(before.containingGroups.orEmpty(), parentEntries)) {
                    onParentsSaved(parentEntries.map { it.group })
                    DetailRepository.groupHierarchyChanged(group.id)
                }
                // Reload: the new `updated_at` refreshes the cover URLs, and a new back cover only
                // appears once `back_image_path` comes back set.
                val fresh = runCatching { DetailRepository.group(group.id) }.getOrNull()
                onSaved(fresh ?: group.copy(name = name.trimmed, date = date.optional, synopsis = synopsis.optional, rating100 = r))
                detailToast(tr(R.string.group_updated))
            } else detailToast(tr(R.string.error_update_group))
            ok
        },
        onDelete = {
            DetailRepository.deleteGroup(group.id)
            detailToast(tr(R.string.group_deleted))
            Nav.pop()
        },
        leadingSection = {
            NativeSectionHeader(tr(R.string.covers))
            NativeGroup {
                Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                    CoverColumn(tr(R.string.front), newFront?.preview, groupThumbnailURL(group), onPicked = { newFront = it }, onRemove = null)
                    val currentBack = if (removeBack) null else group.backImageURL
                    CoverColumn(
                        tr(R.string.back), newBack?.preview, currentBack, onPicked = { newBack = it; removeBack = false },
                        onRemove = if (newBack != null || currentBack != null) ({ newBack = null; removeBack = true }) else null,
                    )
                }
            }
        },
        extraSections = {
            if (loaded != null) {
                Spacer(Modifier.height(20.dp))
                NativeSectionHeader(tr(R.string.studio_and_tags))
                NativeGroup {
                    NativeListItem(tr(R.string.studio), supporting = studio?.name ?: tr(R.string.none), icon = SF.pencil, onClick = { picker = GroupPicker.Studio })
                    NativeDivider()
                    NativeListItem(
                        tr(R.string.tags), supporting = tags.joinToString(", ") { it.name.orEmpty() }.ifEmpty { tr(R.string.none) },
                        icon = SF.pencil, onClick = { picker = GroupPicker.Tags },
                    )
                }

                Spacer(Modifier.height(20.dp))
                ContainingGroupsSection(parentEntries, { parentEntries = it }) { picker = GroupPicker.ContainingGroups }

                Spacer(Modifier.height(20.dp))
                NativeSectionHeader("URLs")
                NativeGroup {
                    urls.forEachIndexed { i, url ->
                        Row(Modifier.padding(start = 4.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                            NativeTextField(
                                url, { text -> urls = urls.mapIndexed { n, u -> if (n == i) text else u } }, null,
                                Modifier.weight(1f), placeholder = "https://…", keyboard = KeyboardType.Uri,
                            )
                            IconButton({ urls = urls.filterIndexed { n, _ -> n != i } }) {
                                Icon(SFS.minusCircleFill, tr(R.string.action_remove_url), tint = StashyColors.systemRed)
                            }
                        }
                    }
                    if (urls.isNotEmpty()) NativeDivider()
                    NativeListItem(tr(R.string.action_add_url), icon = SF.plusCircleFill, onClick = { urls = urls + "" })
                }
            }
        },
    )
}

/** "Containing Groups": the groups this one sits in, each with an optional description edited in place. */
@Composable
private fun ContainingGroupsSection(entries: List<ContainingGroupEntry>, onChange: (List<ContainingGroupEntry>) -> Unit, onAdd: () -> Unit) {
    NativeSectionHeader(tr(R.string.containing_groups))
    NativeGroup {
        entries.forEach { entry ->
            Column(Modifier.padding(horizontal = 4.dp, vertical = 4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    NativeListItem(entry.group.name, Modifier.weight(1f), icon = SF.rectangleStack)
                    IconButton({ onChange(entries.filter { it.group.id != entry.group.id }) }) {
                        Icon(SFS.minusCircleFill, tr(R.string.action_remove_arg, entry.group.name), tint = StashyColors.systemRed)
                    }
                }
                NativeTextField(
                    entry.description.orEmpty(),
                    { text -> onChange(entries.map { if (it.group.id == entry.group.id) it.copy(description = text) else it }) },
                    tr(R.string.description),
                    autoCorrect = true,
                )
            }
            NativeDivider()
        }
        NativeListItem(tr(R.string.action_add_group), icon = SF.plusCircleFill, onClick = onAdd)
    }
    NativeSectionFooter(tr(R.string.hint_containing_groups))
}

@Composable
private fun ContainingGroupsPicker(entries: List<ContainingGroupEntry>, excludedIds: Set<String>, onChange: (List<ContainingGroupEntry>) -> Unit, onDismiss: () -> Unit) {
    EntityPickerSheet(
        tr(R.string.containing_groups), tr(R.string.search_groups), entries.map { it.group.id }.toSet(), multiple = true,
        showsAll = true, allowsCreate = false, actionTitle = tr(R.string.action_done),
        load = {
            DetailRepository.allGroupsByName().filter { it.id !in excludedIds }.map { g ->
                val n = g.subGroupCount ?: 0
                PickerEntry(g.id, g.name, if (n > 0) tr(if (n == 1) R.string.arg_count_sub_group else R.string.arg_count_sub_groups, n) else null)
            }
        },
        create = { error("not offered") }, createFailedText = tr(R.string.error_create_group),
        // Nothing is written here: the sheet's Save sends the list with the other fields.
        save = {}, saveFailedText = tr(R.string.error_update_group),
        onSaved = { picked ->
            // Kept entries keep their description; new ones follow in the picked order.
            val kept = entries.filter { e -> picked.any { it.id == e.group.id } }
            val added = picked.filter { p -> kept.none { it.group.id == p.id } }.map { ContainingGroupEntry(GroupStub(it.id, it.name), null) }
            onChange(kept + added)
        },
        onDismiss = onDismiss,
    )
}

/** One cover: the current (or newly picked) image, Change / Remove below. */
@Composable
private fun CoverColumn(title: String, preview: Bitmap?, url: String?, onPicked: (GroupCoverUpload) -> Unit, onRemove: (() -> Unit)?) {
    val p = Theme.palette
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) scope.launch {
            val upload = withContext(Dispatchers.IO) { runCatching { readCover(context, uri) }.getOrNull() }
            if (upload != null) onPicked(upload) else detailToast(tr(R.string.error_read_that_image))
        }
    }
    val shape = RoundedCornerShape(4.dp)
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.size(100.dp, 142.dp), contentAlignment = Alignment.Center) {
            val description = tr(R.string.arg_cover, title)
            when {
                preview != null -> Image(remember(preview) { preview.asImageBitmap() }, description, Modifier.fillMaxSize().clip(shape), contentScale = ContentScale.Crop)
                url != null -> AsyncImage(url, description, Modifier.fillMaxSize().clip(shape).background(p.background), contentScale = ContentScale.Crop)
                else -> {
                    val line = p.secondaryText.copy(alpha = 0.5f)
                    Box(Modifier.fillMaxSize().drawBehind {
                        drawRoundRect(
                            line, cornerRadius = CornerRadius(4.dp.toPx()),
                            style = Stroke(1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx()))),
                        )
                    }, contentAlignment = Alignment.Center) { Icon(SF.photo, null, tint = p.secondaryText) }
                }
            }
        }
        Text(title, Modifier.padding(top = 8.dp), style = NativeType.bodyMedium, color = p.secondaryText)
        TextButton({ launcher.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }) {
            Text(if (url == null && preview == null) tr(R.string.action_add) else tr(R.string.action_change), color = de.letzgo.stashy.ui.textAccent())
        }
        if (onRemove != null) TextButton(onRemove) { Text(tr(R.string.action_remove), color = StashyColors.systemRed) }
    }
}

/** Longest side of an uploaded cover; a full camera picture would only cost memory here. */
private const val MAX_COVER_SIDE = 3000

/** The photo picker hands out HEIC, WebP …; Stash wants JPEG or PNG, so the pick is re-encoded as JPEG. */
private fun readCover(context: Context, uri: Uri): GroupCoverUpload {
    val resolver = context.contentResolver
    fun sample(w: Int, h: Int): Int { var n = 1; while (maxOf(w, h) / n > MAX_COVER_SIDE) n *= 2; return n }
    val bitmap = if (Build.VERSION.SDK_INT >= 28) {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetSampleSize(sample(info.size.width, info.size.height))
        }
    } else {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
        val options = BitmapFactory.Options().apply { inSampleSize = sample(bounds.outWidth, bounds.outHeight) }
        val raw = resolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, options) } ?: error("not an image")
        // Unlike ImageDecoder, BitmapFactory ignores the camera's orientation.
        val degrees = when (resolver.openInputStream(uri)!!.use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, 0) }) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90f
            ExifInterface.ORIENTATION_ROTATE_180 -> 180f
            ExifInterface.ORIENTATION_ROTATE_270 -> 270f
            else -> 0f
        }
        if (degrees == 0f) raw else Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, Matrix().apply { postRotate(degrees) }, true)
    }
    return GroupCoverUpload(bitmap, bitmap.toDataURL(quality = 90))
}
