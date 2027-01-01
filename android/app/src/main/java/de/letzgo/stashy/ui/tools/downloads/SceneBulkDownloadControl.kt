package de.letzgo.stashy.ui.tools.downloads

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.data.Downloads
import de.letzgo.stashy.data.Gallery
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.Theme

/** iOS SF `arrow.down.doc` — the download glyph of the detail chrome. */
val DownloadGlyph: ImageVector get() = Icons.Outlined.FileDownload

/** One button of a download options alert; with [confirm] it asks first. */
data class DownloadOption(val label: String, val destructive: Boolean = false, val confirm: String? = null, val action: () -> Unit)

/** iOS `.alert` with stacked buttons + Cancel, used by all download option prompts. */
@Composable
fun DownloadOptionsAlert(title: String, message: String?, options: List<DownloadOption>, onDismiss: () -> Unit) {
    val p = Theme.palette
    var asking by remember { mutableStateOf<DownloadOption?>(null) }
    asking?.let { option ->
        de.letzgo.stashy.ui.NativeConfirmDialog(
            tr(R.string.confirm_delete_this_download), option.confirm, onDismiss = onDismiss,
            confirmLabel = option.label, destructive = option.destructive,
        ) { onDismiss(); option.action() }
        return
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = p.secondaryBackground,
        titleContentColor = p.text,
        textContentColor = p.secondaryText,
        title = { Text(title, style = IosTypography.headline) },
        text = message?.let { { Text(it, style = IosTypography.subheadline) } },
        confirmButton = {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(0.dp)) {
                options.forEach { option ->
                    TextButton(onClick = { if (option.confirm != null) asking = option else { onDismiss(); option.action() } }) {
                        Text(
                            option.label,
                            color = if (option.destructive) StashyColors.systemRed else Appearance.tint,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
                TextButton(onClick = onDismiss) { Text(tr(R.string.action_cancel), color = de.letzgo.stashy.ui.textAccent()) }
            }
        },
    )
}

/** A catalog title ("Images") inside a sentence: lower case, except in German, where nouns keep the capital. */
internal fun String.inSentence(locale: java.util.Locale = java.util.Locale.getDefault()): String =
    if (locale.language == "de") this else replaceFirstChar { it.lowercase(locale) }

/**
 * Newest-N / all buttons that never promise more than exist (iOS: `DownloadBatchOptions`).
 * A known count of at most [batch] items gets one "Download all N" button; otherwise
 * "Newest {batch}" plus "All N". An unknown count (null, or 0 from a not-yet-loaded model)
 * keeps both buttons without a number.
 */
internal fun newestOrAllOptions(count: Int?, batch: Int, singular: String, plural: String, download: (limit: Int?) -> Unit): List<DownloadOption> {
    val known = count?.takeIf { it > 0 }
    return when {
        known == 1 -> listOf(DownloadOption(tr(R.string.action_download_1_arg, singular)) { download(null) })
        known != null && known <= batch -> listOf(DownloadOption(tr(R.string.action_download_all_arg_arg, known, plural)) { download(null) })
        else -> listOf(
            DownloadOption(tr(R.string.newest_arg_arg, batch, plural)) { download(batch) },
            DownloadOption(if (known != null) tr(R.string.all_arg_arg, known, plural) else tr(R.string.all_arg, plural)) { download(null) },
        )
    }
}

/** "Sync newest" (all) plus "Sync newest {batch}" — the latter only when the set is larger than [batch]. */
internal fun syncNewestOptions(count: Int?, batch: Int, sync: (limit: Int?) -> Unit): List<DownloadOption> = buildList {
    if (!de.letzgo.stashy.data.ServerAccess.canDownload) return@buildList
    add(DownloadOption(tr(R.string.action_sync_newest)) { sync(null) })
    if (showsSyncNewestBatch(count, batch)) add(DownloadOption(tr(R.string.action_sync_newest_arg, batch)) { sync(batch) })
}

/** True unless the set is known to hold no more than [batch] items. */
internal fun showsSyncNewestBatch(count: Int?, batch: Int): Boolean = count == null || count <= 0 || count > batch

/**
 * iOS: `sceneBulkDownloadDialog(isPresented:scope:scopeName:sceneCount:)` (SceneBulkDownloadControl.swift) —
 * "Newest N scenes" / "All scenes" for a performer, studio, tag, group or saved filter.
 * [sceneCount] (the object's `scene_count`) collapses the choice to "Download all N" for small sets.
 * Show it while a flag is set; [onDismiss] clears the flag.
 */
@Composable
fun SceneBulkDownloadDialog(scope: Downloads.SceneDownloadScope, scopeName: String, sceneCount: Int? = null, onDismiss: () -> Unit) {
    DownloadOptionsAlert(
        title = tr(R.string.action_download_scenes),
        message = tr(R.string.scenes_already_downloaded_are_skipped),
        options = newestOrAllOptions(sceneCount, Downloads.sceneNewestBatchSize, tr(R.string.scene).inSentence(), tr(R.string.scenes).inSentence()) { limit ->
            Downloads.downloadScenes(scope, limit, scopeName)
        },
        onDismiss = onDismiss,
    )
}

/** iOS: `SceneBulkDownloadChrome.slot` — Material icon button that opens [SceneBulkDownloadDialog]. */
@Composable
fun SceneBulkDownloadButton(onClick: () -> Unit, modifier: Modifier = Modifier, size: Dp = DownloadsCircleSize) {
    IconButton(onClick, modifier.size(size)) { Icon(DownloadGlyph, tr(R.string.action_download_scenes)) }
}

/**
 * iOS: `SceneDetailView.sceneDownloadNavButton` — green check when downloaded, progress ring
 * while downloading (indeterminate until the size is known), else the "Save scene" button.
 * Android: a Material app bar action of the scene's `NativeTopBar` (48 dp touch target).
 */
@Composable
fun SceneDownloadNavButton(scene: Scene, modifier: Modifier = Modifier) {
    val downloaded = Downloads.downloads.any { it.id == scene.id }
    val active = Downloads.activeDownloads[scene.id]
    when {
        downloaded -> Box(modifier.size(48.dp), contentAlignment = Alignment.Center) {
            Icon(Icons.Filled.CheckCircle, tr(R.string.downloaded), tint = StashyColors.systemGreen)
        }
        active != null -> Box(modifier.size(48.dp), contentAlignment = Alignment.Center) {
            if (active.totalSize > 0) {
                CircularProgressIndicator(
                    progress = { active.progress.coerceIn(0.0, 1.0).toFloat() },
                    modifier = Modifier.size(22.dp), color = Appearance.tint,
                    trackColor = Appearance.tint.copy(alpha = 0.2f), strokeWidth = 2.5.dp,
                )
            } else {
                CircularProgressIndicator(
                    modifier = Modifier.size(22.dp), color = Appearance.tint,
                    trackColor = Appearance.tint.copy(alpha = 0.2f), strokeWidth = 2.5.dp,
                )
            }
        }
        !de.letzgo.stashy.data.ServerAccess.canDownload -> Unit
        else -> de.letzgo.stashy.ui.TopBarAction(DownloadGlyph, tr(R.string.action_save_scene), modifier) { Downloads.downloadScene(scene) }
    }
}

/**
 * iOS: `GalleryDownloadOptionsAlert` (ImagesView.swift) — download newest N / all images, or for a
 * downloaded gallery sync newest / sync newest N / remove.
 */
@Composable
fun GalleryDownloadOptionsDialog(gallery: Gallery, onDismiss: () -> Unit) {
    val stored = Downloads.galleryDownloads.firstOrNull { it.id == gallery.id }
    val batch = Downloads.galleryNewestBatchSize
    val message = when {
        stored != null && stored.serverImageCount != null -> tr(R.string.arg_of_arg_downloaded, stored.images.size, stored.serverImageCount)
        gallery.imageCount != null -> tr(R.string.arg_images_in_this_gallery, gallery.imageCount)
        else -> null
    }
    val count = gallery.imageCount ?: stored?.serverImageCount
    val options = if (stored != null) {
        syncNewestOptions(count, batch) { Downloads.syncGallery(gallery.id, it) } +
            DownloadOption(tr(R.string.action_remove_download), destructive = true, confirm = tr(R.string.hint_downloaded_images_are_removed_from)) { Downloads.deleteGalleryDownload(gallery.id) }
    } else {
        newestOrAllOptions(gallery.imageCount, batch, tr(R.string.image).inSentence(), tr(R.string.images).inSentence()) { Downloads.downloadGallery(gallery, it) }
    }
    DownloadOptionsAlert(tr(R.string.gallery), message, options, onDismiss)
}

/**
 * iOS: the "Tag images" alert of `TagDetailView`. Entry id is `tag-<tagId>`. [imageCount] is the
 * tag's `image_count` (depth 0, like the download's criterion).
 */
@Composable
fun TagImagesDownloadDialog(tagId: String, tagName: String, imageCount: Int? = null, onDismiss: () -> Unit) {
    val entryId = "tag-$tagId"
    val stored = Downloads.galleryDownloads.firstOrNull { it.id == entryId }
    val batch = Downloads.galleryNewestBatchSize
    val options = if (stored != null) {
        syncNewestOptions(imageCount ?: stored.serverImageCount, batch) { Downloads.syncTagImages(entryId, it) } +
            DownloadOption(tr(R.string.action_remove_download), destructive = true, confirm = tr(R.string.hint_downloaded_images_are_removed_from)) { Downloads.deleteGalleryDownload(entryId) }
    } else {
        newestOrAllOptions(imageCount, batch, tr(R.string.image).inSentence(), tr(R.string.images).inSentence()) { Downloads.downloadTagImages(tagId, tagName, it) }
    }
    DownloadOptionsAlert(tr(R.string.tag_images), null, options, onDismiss)
}

/**
 * iOS: `galleryDownloadSlot` / the tag equivalent — stop while downloading (tap cancels),
 * check when stored, else the download glyph. [onShowOptions] opens the options dialog.
 */
@Composable
fun ImageSetDownloadButton(entryId: String, onShowOptions: () -> Unit, modifier: Modifier = Modifier, size: Dp = DownloadsCircleSize) {
    val downloading = Downloads.activeDownloads[entryId] != null
    val stored = Downloads.galleryDownloads.any { it.id == entryId }
    when {
        downloading -> IconButton({ Downloads.cancelGalleryDownload(entryId) }, modifier.size(size)) {
            Icon(Icons.Outlined.StopCircle, tr(R.string.action_cancel_download), tint = StashyColors.systemRed)
        }
        stored -> IconButton(onShowOptions, modifier.size(size)) { Icon(Icons.Filled.CheckCircle, tr(R.string.downloaded), tint = Appearance.tint) }
        else -> IconButton(onShowOptions, modifier.size(size)) { Icon(DownloadGlyph, tr(R.string.action_download)) }
    }
}
