package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

// Core Stash models (iOS: `StashDBViewModel.swift` ~8640–10780). Every field optional so the
// same class decodes list fragments, detail fragments and nested stubs.

@Serializable
data class IdName(val id: String, val name: String? = null, val title: String? = null)

@Serializable
data class StashID(val endpoint: String? = null, @SerialName("stash_id") val stashId: String? = null)

@Serializable
data class VideoCaption(@SerialName("language_code") val languageCode: String? = null, @SerialName("caption_type") val captionType: String? = null)

@Serializable
data class SceneFile(
    val id: String? = null,
    val path: String? = null,
    /** Bytes (`BaseFile.size`); only some queries ask for it. */
    val size: Long? = null,
    val format: String? = null,
    val width: Int? = null,
    val height: Int? = null,
    val duration: Double? = null,
    @SerialName("video_codec") val videoCodec: String? = null,
    @SerialName("audio_codec") val audioCodec: String? = null,
    @SerialName("bit_rate") val bitRate: Long? = null,
    @SerialName("frame_rate") val frameRate: Double? = null,
)

@Serializable
data class ScenePaths(
    val screenshot: String? = null,
    val preview: String? = null,
    val stream: String? = null,
    val webp: String? = null,
    val vtt: String? = null,
    val sprite: String? = null,
    val funscript: String? = null,
    @SerialName("interactive_heatmap") val interactiveHeatmap: String? = null,
    val caption: String? = null,
)

@Serializable
data class Studio(
    val id: String,
    val name: String = "",
    val url: String? = null,
    val details: String? = null,
    @SerialName("image_path") val imagePath: String? = null,
    @SerialName("scene_count") val sceneCount: Int? = null,
    @SerialName("performer_count") val performerCount: Int? = null,
    @SerialName("gallery_count") val galleryCount: Int? = null,
    @SerialName("image_count") val imageCount: Int? = null,
    val favorite: Boolean? = null,
    val rating100: Int? = null,
    @SerialName("parent_studio") val parentStudio: IdName? = null,
    /** Direct sub-studios (ids only; `child_studios { id }` of the shared fragment). */
    @SerialName("child_studios") val childStudios: List<IdName>? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    /** Scenes of this studio and all its sub-studios; only from [SubStudios.withSceneCountAll]. */
    @SerialName("scene_count_all") val sceneCountAll: Int? = null,
) {
    val subStudioCount: Int get() = childStudios?.size ?: 0

    /** Stash returns `…/image?default=true` when the studio has no logo. */
    val hasImage: Boolean get() = imagePath != null && !imagePath.contains("default=true")
    val imageURL: String? get() = imagePath?.let { Net.signed(it) }
}

@Serializable
data class Performer(
    val id: String,
    val name: String = "",
    val disambiguation: String? = null,
    val birthdate: String? = null,
    val country: String? = null,
    @SerialName("image_path") val imagePath: String? = null,
    @SerialName("scene_count") val sceneCount: Int? = null,
    @SerialName("image_count") val imageCount: Int? = null,
    @SerialName("gallery_count") val galleryCount: Int? = null,
    val gender: String? = null,
    val ethnicity: String? = null,
    @SerialName("height_cm") val heightCm: Int? = null,
    val weight: Int? = null,
    val measurements: String? = null,
    @SerialName("fake_tits") val fakeTits: String? = null,
    @SerialName("penis_length") val penisLength: Double? = null,
    @SerialName("career_length") val careerLength: String? = null,
    val tattoos: String? = null,
    val piercings: String? = null,
    @SerialName("alias_list") val aliasList: List<String>? = null,
    val favorite: Boolean? = null,
    val rating100: Int? = null,
    @SerialName("o_counter") val oCounter: Int? = null,
    @SerialName("custom_fields") val customFields: JsonObject? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
) {
    /** `image_path`, plus the cache-buster of a just-changed image ([ImageRefresh.performerImageChanged]). */
    val imageURL: String? get() = imagePath?.let { Net.signed(ImageBusters.apply(it, ImageBusters.Kind.Performer, id)) }
}

@Serializable
data class Tag(
    val id: String,
    val name: String = "",
    val description: String? = null,
    @SerialName("image_path") val imagePath: String? = null,
    @SerialName("scene_count") val sceneCount: Int? = null,
    @SerialName("image_count") val imageCount: Int? = null,
    @SerialName("gallery_count") val galleryCount: Int? = null,
    @SerialName("scene_marker_count") val sceneMarkerCount: Int? = null,
    @SerialName("performer_count") val performerCount: Int? = null,
    /** Only the group tag picker requests it ([TagCountContext.Groups]). */
    @SerialName("group_count") val groupCount: Int? = null,
    val favorite: Boolean? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    /** Only `findTag` (detail) requests them; `null` = not loaded, never "no aliases". */
    val aliases: List<String>? = null,
    /** The tags this one belongs to (a tag can have several) — only `findTags` / `findTag`. */
    val parents: List<IdName>? = null,
    /** Number of direct sub-tags — only `findTags` / `findTag`. */
    @SerialName("child_count") val childCount: Int? = null,
    /** Counts over all sub-tags; only while "Include sub-tag content" is on ([SubTags.withCountsAll]). */
    @SerialName("scene_count_all") val sceneCountAll: Int? = null,
    @SerialName("image_count_all") val imageCountAll: Int? = null,
    @SerialName("gallery_count_all") val galleryCountAll: Int? = null,
    @SerialName("scene_marker_count_all") val sceneMarkerCountAll: Int? = null,
    @SerialName("performer_count_all") val performerCountAll: Int? = null,
) {
    val hasImage: Boolean get() = imagePath != null && !imagePath.contains("default=true")
    val imageURL: String? get() = imagePath?.let { Net.signed(it) }
}

@Serializable
data class ImagePaths(val thumbnail: String? = null, val preview: String? = null, val image: String? = null)

@Serializable
data class GalleryCover(val id: String? = null, val paths: ImagePaths? = null)

@Serializable
data class Gallery(
    val id: String,
    val title: String? = null,
    val details: String? = null,
    val url: String? = null,
    val date: String? = null,
    val rating100: Int? = null,
    val organized: Boolean? = null,
    @SerialName("image_count") val imageCount: Int? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    /** Full [Studio] / [Performer] rows (logo, portrait, birthdate, counts) for the gallery detail cards. */
    val studio: Studio? = null,
    val performers: List<Performer>? = null,
    val tags: List<IdName>? = null,
    val cover: GalleryCover? = null,
) {
    val displayTitle: String get() = title?.takeIf { it.isNotBlank() } ?: tr(R.string.untitled)
    val coverURL: String? get() = Net.signed(cover?.paths?.thumbnail)
}

@Serializable
data class VisualFile(
    @SerialName("__typename") val typename: String? = null,
    val path: String? = null,
    val basename: String? = null,
    val width: Int? = null,
    val height: Int? = null,
    val duration: Double? = null,
)

@Serializable
data class StashImage(
    val id: String,
    val title: String? = null,
    val rating100: Int? = null,
    val organized: Boolean? = null,
    @SerialName("o_counter") val oCounter: Int? = null,
    val date: String? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    val paths: ImagePaths? = null,
    @SerialName("visual_files") val visualFiles: List<VisualFile>? = null,
    val galleries: List<IdName>? = null,
    val performers: List<IdName>? = null,
    val studio: IdName? = null,
    val tags: List<IdName>? = null,
) {
    val isVideo: Boolean get() = visualFiles?.firstOrNull()?.typename == "VideoFile"
    /** Title for downloads: the title, else the file name without extension. */
    val downloadTitle: String? get() = visualFiles?.firstOrNull().let { DownloadsMetadataCodec.imageTitle(title, it?.basename, it?.path) }
    val thumbnailURL: String? get() = Net.signed(paths?.thumbnail)
    val imageURL: String? get() = Net.signed(paths?.image)
    val aspectRatio: Float? get() = visualFiles?.firstOrNull()?.let { f ->
        if ((f.width ?: 0) > 0 && (f.height ?: 0) > 0) f.width!!.toFloat() / f.height!! else null
    }
}

@Serializable
data class GroupStub(
    val id: String,
    val name: String = "",
    @SerialName("front_image_path") val frontImagePath: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
)

@Serializable
data class SceneGroupEntry(val group: GroupStub, @SerialName("scene_index") val sceneIndex: Int? = null)

/** One `containing_groups { group { id name } description }` entry (the parent a group sits in). */
@Serializable
data class ContainingGroupEntry(val group: GroupStub, val description: String? = null)

@Serializable
data class StashGroup(
    val id: String,
    val name: String = "",
    val aliases: String? = null,
    val duration: Int? = null,
    val date: String? = null,
    val rating100: Int? = null,
    val studio: IdName? = null,
    val director: String? = null,
    val synopsis: String? = null,
    val urls: List<String>? = null,
    val tags: List<IdName>? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    @SerialName("front_image_path") val frontImagePath: String? = null,
    @SerialName("back_image_path") val backImagePath: String? = null,
    @SerialName("scene_count") val sceneCount: Int? = null,
    @SerialName("performer_count") val performerCount: Int? = null,
    @SerialName("sub_group_count") val subGroupCount: Int? = null,
    /** Parent groups; not in the shared findGroups document, fetched by [de.letzgo.stashy.data.DetailRepository.containingGroups]. */
    @SerialName("containing_groups") val containingGroups: List<ContainingGroupEntry>? = null,
) {
    val frontImageURL: String? get() = Net.signed(frontImagePath)
    /** Null without a back cover (iOS `backImageURL`). */
    val backImageURL: String? get() = Net.signed(backImagePath)
}

@Serializable
data class SceneMarker(
    val id: String,
    val title: String? = null,
    val seconds: Double = 0.0,
    @SerialName("end_seconds") val endSeconds: Double? = null,
    val screenshot: String? = null,
    val preview: String? = null,
    val stream: String? = null,
    @SerialName("primary_tag") val primaryTag: IdName? = null,
    val tags: List<IdName>? = null,
    val scene: Scene? = null,
) {
    val displayTitle: String get() = title?.takeIf { it.isNotBlank() } ?: primaryTag?.name ?: tr(R.string.marker)

    /** This marker with the edited fields of [updated]; the scene a list loaded with it stays. */
    fun takingEdit(updated: SceneMarker): SceneMarker =
        if (updated.id != id) this
        else copy(title = updated.title, seconds = updated.seconds, endSeconds = updated.endSeconds, primaryTag = updated.primaryTag)

    /**
     * iOS: `SceneMarker.thumbnailURL` — the signed screenshot. Its URL never changes, so a new
     * marker's stamp ([ImageRefresh.markerCreated] / [ImageRefresh.markerScreenshotReady])
     * makes the cards reload once Stash generated the still.
     */
    val screenshotURL: String? get() = screenshot?.takeIf { it.isNotBlank() }?.let { Net.signed(ImageBusters.apply(it, ImageBusters.Kind.Marker, id)) }
}

@Serializable
data class SceneGalleryStub(
    val id: String,
    val title: String? = null,
    val date: String? = null,
    @SerialName("image_count") val imageCount: Int? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    val cover: GalleryCover? = null,
)

@Serializable
data class Scene(
    val id: String,
    val title: String? = null,
    /** Stash's "Studio Code" (`OMG-013`); shown only with [de.letzgo.stashy.data.TabManager.sceneShowStudioCode]. */
    val code: String? = null,
    val details: String? = null,
    val director: String? = null,
    val date: String? = null,
    val duration: Double? = null,
    val organized: Boolean? = null,
    @SerialName("resume_time") val resumeTime: Double? = null,
    @SerialName("play_count") val playCount: Int? = null,
    @SerialName("play_duration") val playDuration: Double? = null,
    @SerialName("last_played_at") val lastPlayedAt: String? = null,
    @SerialName("o_counter") val oCounter: Int? = null,
    val rating100: Int? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
    val interactive: Boolean? = null,
    val studio: Studio? = null,
    val performers: List<Performer> = emptyList(),
    val tags: List<Tag>? = null,
    val files: List<SceneFile>? = null,
    val galleries: List<SceneGalleryStub>? = null,
    val groups: List<SceneGroupEntry>? = null,
    val paths: ScenePaths? = null,
    /** Stasharr: the scene is only this stretch of its file; use [filePart]. */
    val part: ScenePart? = null,
    val captions: List<VideoCaption>? = null,
    @SerialName("stash_ids") val stashIds: List<StashID>? = null,
    @SerialName("scene_markers") val sceneMarkers: List<SceneMarker>? = null,
    /** `findScenesFeed` only: marker times for the Feeds › Scenes start position (aliased so it never passes for [sceneMarkers]). */
    @SerialName("feed_marker_seconds") val feedMarkerSeconds: List<FeedMarkerSeconds>? = null,
    @SerialName("custom_fields") val customFields: JsonObject? = null,
) {
    /** iOS: `displayTitle` — title, else the file name without extension. */
    val displayTitle: String get() = title?.takeIf { it.isNotBlank() }
        ?: files?.firstOrNull()?.path?.substringAfterLast('/')?.substringBeforeLast('.')
        ?: tr(R.string.unknown_title)

    /** iOS: `studioCode` — the code, trimmed; null when empty. */
    val studioCode: String? get() = code?.trim()?.takeIf { it.isNotEmpty() }

    val isPortrait: Boolean get() = files?.firstOrNull()?.let { (it.height ?: 0) > (it.width ?: 0) } ?: false

    val sceneDuration: Double? get() = duration?.takeIf { it > 0 } ?: files?.mapNotNull { it.duration }?.maxOrNull()?.takeIf { it > 0 }

    /** iOS: `thumbnailURL` — screenshot at width 640 with cache-busting `t=`. */
    val thumbnailURL: String? get() {
        Downloads.localThumbnail(id)?.let { return it }
        val base = paths?.screenshot ?: ServerConfigManager.activeConfig?.let { "${it.baseURL}/scene/$id/screenshot" } ?: return null
        val sep = if (base.contains("?")) "&" else "?"
        var url = "$base${sep}width=640"
        updatedAt?.let { url += "&t=" + android.net.Uri.encode(it) }
        return Net.signed(ImageBusters.apply(url, ImageBusters.Kind.Scene, id))
    }

    val previewURL: String? get() = Net.signed(paths?.preview)
    val streamURL: String? get() = Downloads.localVideo(id) ?: Net.signed(paths?.stream ?: ServerConfigManager.activeConfig?.let { "${it.baseURL}/scene/$id/stream" })
    val spriteURL: String? get() = Net.signed(paths?.sprite)
    val vttURL: String? get() = Net.signed(paths?.vtt)
    val heatmapURL: String? get() = Net.signed(paths?.interactiveHeatmap)
    val hasFunscript: Boolean get() = paths?.funscript.let { !it.isNullOrEmpty() && it != "null" }
}

/** Paged list result: `{ count, <items> }`. */
data class Page<T>(val count: Int, val items: List<T>)

@Serializable
data class SavedFilter(
    val id: String,
    val name: String = "",
    val mode: String? = null,
    /** Legacy Stash UI filter JSON string (`sortby`, `c` criteria) — iOS `uiFilterJSON`. */
    val filter: String? = null,
    @SerialName("find_filter") val findFilter: JsonObject? = null,
    @SerialName("object_filter") val objectFilter: JsonElement? = null,
    @SerialName("ui_options") val uiOptions: JsonElement? = null,
)

/** One entry of `findScenesFeed`'s `feed_marker_seconds`. */
@Serializable
data class FeedMarkerSeconds(val seconds: Double = 0.0)
