package de.letzgo.stashy.ui.scene

import de.letzgo.stashy.data.filePart
import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.letzgo.stashy.data.Downloads
import de.letzgo.stashy.data.Net
import de.letzgo.stashy.data.OCounterMutation
import de.letzgo.stashy.data.Prefs
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SceneEditing
import de.letzgo.stashy.data.SceneEvent
import de.letzgo.stashy.data.ImageRefresh
import de.letzgo.stashy.data.PerformerEvent
import de.letzgo.stashy.data.SceneEvents
import de.letzgo.stashy.data.SceneStamps
import de.letzgo.stashy.data.SceneStart
import de.letzgo.stashy.data.ScenesRepository
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.ServerTasksRepository
import de.letzgo.stashy.data.VideoCaption
import de.letzgo.stashy.ui.player.MiniPlayerRules
import de.letzgo.stashy.ui.player.MiniPlayerStore
import de.letzgo.stashy.ui.player.PlayCountCredit
import de.letzgo.stashy.ui.player.PlaybackActivityTracker
import de.letzgo.stashy.ui.player.PlayerIcons
import de.letzgo.stashy.ui.player.PlayerMute
import de.letzgo.stashy.ui.player.PlayerSettings
import de.letzgo.stashy.ui.player.PlayerWindow
import de.letzgo.stashy.ui.player.SceneNowPlaying
import de.letzgo.stashy.ui.player.SceneScrubSprites
import de.letzgo.stashy.ui.player.StashPlayer
import de.letzgo.stashy.ui.player.TimeBarMarker
import de.letzgo.stashy.data.tools.SimilarScenes
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.util.Locale

// MARK: - Scene helpers (iOS `Scene+AetherPlayback.swift`)

/** iOS: `Scene.aetherVideoURL` — local download first, else the original stream (never a transcode). */
val Scene.originalVideoURL: String? get() = streamURL

/** iOS: `Scene.transcodeFallbackURLs` — `stream.m3u8`, then `stream.mp4`; empty for local downloads. */
val Scene.transcodeFallbackURLs: List<String> get() {
    if (Downloads.localVideo(id) != null) return emptyList()
    val base = ServerConfigManager.activeConfig?.baseURL ?: return emptyList()
    return listOfNotNull(Net.signed("$base/scene/$id/stream.m3u8"), Net.signed("$base/scene/$id/stream.mp4"))
}

/** iOS: `Scene.timeBarMarkers` — start + title, falling back to the primary tag's name. */
val Scene.timeBarMarkers: List<TimeBarMarker> get() = sceneMarkers.orEmpty().map { m ->
    TimeBarMarker(m.seconds, m.title?.trim()?.takeIf { it.isNotEmpty() } ?: m.primaryTag?.name)
}

/** iOS: `Scene.normalizedDirector`. */
val Scene.normalizedDirector: String? get() = director?.trim()?.takeIf { it.isNotEmpty() }

val Scene.hasStashID: Boolean get() = !stashIds.isNullOrEmpty()

/** iOS: `StashCaptionURL.url(for:scene:)` — `paths.caption` (or `/scene/<id>/caption`) with `lang` + `type`. */
fun captionURL(caption: VideoCaption, scene: Scene): String? {
    val raw = scene.paths?.caption?.trim()?.takeIf { it.isNotEmpty() }
    val config = ServerConfigManager.activeConfig
    val base = when {
        raw == null -> config?.let { "${it.baseURL}/scene/${scene.id}/caption" }
        raw.startsWith("http://") || raw.startsWith("https://") -> raw
        config != null -> "${config.baseURL}/${raw.removePrefix("/")}"
        else -> raw
    } ?: return null
    val uri = android.net.Uri.parse(base)
    val builder = uri.buildUpon().clearQuery()
    uri.queryParameterNames.filter { it.lowercase() !in setOf("lang", "type", "apikey") }.forEach { n ->
        uri.getQueryParameters(n).forEach { builder.appendQueryParameter(n, it) }
    }
    builder.appendQueryParameter("lang", caption.languageCode.orEmpty())
    builder.appendQueryParameter("type", caption.captionType.orEmpty())
    return Net.signed(builder.build().toString())
}

/** iOS: `videoFrameDataURL(from:)` — JPEG (0.88 unless given) as `data:image/jpeg;base64,…`. */
fun Bitmap.toDataURL(quality: Int = 88): String {
    val out = ByteArrayOutputStream()
    compress(Bitmap.CompressFormat.JPEG, quality, out)
    return "data:image/jpeg;base64," + Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
}

/**
 * State and playback logic of one scene detail page (iOS: the `@State` + private functions of
 * `SceneDetailView`). Lives as long as the pushed [SceneDetailScreen], so leaving the page for a
 * pushed screen or another tab and coming back resumes where it was (iOS `resumeOnReturn`).
 */
class SceneDetailModel(
    initial: Scene,
    private val autoPlay: Boolean,
    /**
     * iOS `stashyScenePlayerOnly`: the page runs only its player module inside the mini player's
     * Now Playing view. It takes the player from the mini player, hands it back on leaving even
     * when paused, and advances Now Playing to the next watchlist entry at the end.
     */
    val playerOnly: Boolean = false,
    /** Reopened from the mini player ("Details"): plays here like before. */
    private val openedFromMiniPlayer: Boolean = false,
    /**
     * iOS `autoPlayStartAt`: with [autoPlay], start exactly here (`stashy://` links, a marker
     * tapped in Markers, Search, the Dashboard or a Feeds marker's title), also when
     * the page takes over the same scene's player from the mini player, which otherwise keeps
     * its position. Used once.
     */
    forcedStart: Double? = null,
) {
    private val linkStart = de.letzgo.stashy.data.OnceStart(forcedStart)

    /**
     * iOS `playsInNowPlaying`. Experiment: Play always plays on this page, also with the mini
     * player on; the video moves to the bar only when the page is left. `true` sends Play to
     * Now Playing instead, as before:
     * `!playerOnly && !openedFromMiniPlayer && MiniPlayerStore.isEnabled`.
     */
    private val playsInNowPlaying: Boolean get() = false

    /** Outlives the composition: activity saves on leaving must still go out. */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    var scene by mutableStateOf(initial)
    var player by mutableStateOf<StashPlayer?>(null); private set
    var isPlaybackStarted by mutableStateOf(false); private set
    var isFullscreen by mutableStateOf(false)
    var isMuted by mutableStateOf(true)
    var currentPlaybackTime by mutableDoubleStateOf(0.0); private set
    var isScrubbing = false
    var scrubSprites by mutableStateOf<SceneScrubSprites?>(null); private set
    var isPreviewing by mutableStateOf(false)
    var isHeaderExpanded by mutableStateOf(false)
    var isTagsExpanded by mutableStateOf(false)

    /** iOS `similarScenes` / `isLoadingSimilarScenes` — this page's own result (stashy+). */
    var similarScenes by mutableStateOf<List<Scene>>(emptyList()); private set
    var isLoadingSimilarScenes by mutableStateOf(false); private set

    // Sheets / alerts
    var showDeleteConfirmation by mutableStateOf(false)
    var showAddMarker by mutableStateOf(false)
    var capturedMarkerTime by mutableDoubleStateOf(0.0)
    /** The frame on screen when "Add Marker" opened (iOS `frameDataURL`): shown until Stash generated the still. */
    var capturedMarkerFrame: android.graphics.Bitmap? = null
    var showReplaceCoverConfirm by mutableStateOf(false)
    var tagImageDataURL by mutableStateOf<String?>(null)
    var isCapturing by mutableStateOf(false); private set

    var isDeleting by mutableStateOf(false); private set
    var isIdentifying by mutableStateOf(false); private set
    var isStartingRescan by mutableStateOf(false); private set
    var rescanError by mutableStateOf<String?>(null)

    /** Count-as-played: real watch time of this page, not the playhead (a resume is not watching). */
    private val playCredit = PlayCountCredit(0.0)
    private var didAnnounceTranscodeFallback = false
    private var resumeOnReturn: Pair<Boolean, Double>? = null
    private var hasAppeared = false
    private val tracker = PlaybackActivityTracker(scope)
    /** AI Subtitles + caption translation of the player's "…" menu (iOS `ScenePlayerExtrasController`). */
    val aiSubtitles by lazy { SceneAiSubtitles(this) }

    /**
     * iOS: `loadSimilarScenes()` — only spins while nothing is on screen yet; a refresh with
     * fuller metadata keeps the current row until the new one is in. A result for an older
     * version of the scene is dropped.
     */
    suspend fun loadSimilarScenes() {
        if (!SimilarScenes.isActive) {
            similarScenes = emptyList()
            isLoadingSimilarScenes = false
            return
        }
        val requested = scene
        if (similarScenes.isEmpty()) isLoadingSimilarScenes = true
        // Cancelled (page covered): the finder caches, the effect's next run fills the row.
        val found = SimilarScenes.find(requested)
        if (SimilarScenes.signature(scene) != SimilarScenes.signature(requested)) return
        similarScenes = found
        isLoadingSimilarScenes = false
    }

    // MARK: Lifecycle

    /** iOS: `handleOnAppear`. */
    fun onAppear() {
        isFullscreen = false
        refreshScrubSprites()
        val s = scene
        if (!hasAppeared || s.performers.isEmpty() || s.tags.isNullOrEmpty() || s.groups == null || s.sceneMarkers == null || s.captions == null) {
            refreshDetails()
        }
        hasAppeared = true
        // The mini player runs this scene (left it earlier, or reopened from the bar): play on
        // in the page with the same player — no cover, no reload, no seek.
        if (!isPlaybackStarted && MiniPlayerStore.showsScene(s.id) && !playsInNowPlaying) {
            resumeOnReturn = null
            startPlayback(false, forcedStart = consumeForcedStart())
            return
        }
        resumeOnReturn?.let { (wasPlaying, position) ->
            resumeOnReturn = null
            if (position > 1) scene = scene.copy(resumeTime = position)
            if (wasPlaying) scope.launch { delay(300); if (!isPlaybackStarted) startPlayback(true) }
            return
        }
        if (autoPlay) scope.launch { delay(300); if (!isPlaybackStarted) startPlayback(true, forcedStart = consumeForcedStart()) }
    }

    private fun consumeForcedStart(): Double? = linkStart.take()?.takeIf { autoPlay }

    /**
     * A `stashy://` link with a time to this scene while its page is on top (`DeepLink.Route.InPlace`):
     * seek and play there, or start there. Replaces whatever start was still pending.
     */
    fun applyLinkStart(seconds: Double) {
        linkStart.take()
        resumeOnReturn = null
        scene = scene.copy(resumeTime = seconds)
        if (isPlaybackStarted && player != null) seekTo(seconds) else startPlayback(true, forcedStart = seconds)
    }

    /** iOS: `handleOnDisappear` + `finishDisappearTeardown`. */
    fun onDisappear() {
        isPreviewing = false
        val p = player
        if (isDeleting) { p?.pause(); return }
        persistPlaybackActivity(stopTracking = true)
        SceneEvents.post(SceneEvent.Updated(scene))
        // A playing scene moves to the mini player instead of stopping (Settings › Playback).
        // Player-only (Now Playing) always gives the player back, paused or not.
        val handOff = p != null && (
            (playerOnly && isPlaybackStarted) || MiniPlayerRules.handsOff(
                MiniPlayerStore.isEnabled, isPlaybackStarted, p.playWhenReady && !p.didEnd, isDeleting, PlayerWindow.isInPictureInPicture,
            )
        )
        if (p != null && isPlaybackStarted) {
            // Handed off: back on the page the mini player normally still runs it ([onAppear]);
            // if it was closed meanwhile, the page waits on the cover at the last position.
            resumeOnReturn = (p.playWhenReady && !handOff) to p.currentTime
        }
        if (handOff && p != null) {
            // Live captions belong to the page; the bar only plays.
            aiSubtitles.stopLiveCaptionsIfNeeded()
            p.onReachedEnd = null
            MiniPlayerStore.adopt(scene, p, playCredit.watchedSeconds, playCredit.isCredited, ServerConfigManager.activeConfig?.id)
        } else {
            // Stopped here without a hand-off: a saved mini player session of this scene is stale.
            if (p != null && isPlaybackStarted) MiniPlayerStore.forgetLastSession(scene.id, ServerConfigManager.activeConfig?.id)
            p?.pause()
            p?.release()
        }
        player = null
        isPlaybackStarted = false
        if (isFullscreen) { isFullscreen = false; PlayerWindow.setImmersive(false); PlayerWindow.releaseOrientation() }
    }

    /** App went to the background: write the activity now (process may die later). */
    fun onStop() = persistPlaybackActivity(stopTracking = false)

    /** iOS: `refreshSceneDetails` — keeps a local resume time and the newer `updated_at`. */
    fun refreshDetails() {
        refreshCustomFields()
        scope.launch {
            val updated = runCatching { ScenesRepository.scene(scene.id) }.getOrNull() ?: return@launch
            val preserved = scene.resumeTime
            var next = updated
            if (preserved != null && preserved > 0) next = next.copy(resumeTime = preserved)
            next = next.copy(updatedAt = newerUpdatedAt(next.updatedAt, scene.updatedAt), customFields = scene.customFields)
            scene = next
            player?.nowPlaying = SceneNowPlaying.of(next)
            refreshScrubSprites()
        }
    }

    private var customFieldsJob: kotlinx.coroutines.Job? = null

    /** The server answered which spoken language the scene has; until then "none" is not known. */
    var customFieldsLoaded = false
        private set
    val customFieldsLoading: Boolean get() = customFieldsJob?.isActive == true

    suspend fun awaitCustomFields() { customFieldsJob?.join() }

    /** The spoken language for the subtitles; the scene itself never waits for it. */
    private fun refreshCustomFields() {
        val id = scene.id
        val before = scene.customFields
        customFieldsJob?.cancel()
        customFieldsJob = scope.launch {
            val fields = ScenesRepository.customFields(id) ?: return@launch
            customFieldsLoaded = true
            // A language picked meanwhile wins.
            if (scene.id == id && scene.customFields == before) scene = scene.copy(customFields = fields)
        }
    }

    /** iOS `PerformerImageUpdated` on the scene page: the performer row shows the new image. */
    fun applyPerformerEvent(event: PerformerEvent) {
        event.applyTo(scene)?.let { scene = it }
    }

    /**
     * iOS `SceneMarkerDeleted`: a deleted marker leaves the strip and the time bar without a reload.
     * iOS `GallerySceneLinksChanged`: Edit Gallery added or removed this scene, so its Galleries card reloads.
     */
    fun applyLibraryEvent(event: de.letzgo.stashy.data.LibraryEvent) {
        if (event is de.letzgo.stashy.data.LibraryEvent.GallerySceneLinksChanged) {
            if (scene.id in event.sceneIds) refreshDetails()
            return
        }
        if (event is de.letzgo.stashy.data.LibraryEvent.SceneMarkerUpdated) {
            val markers = scene.sceneMarkers ?: return
            if (markers.any { it.id == event.marker.id }) scene = scene.copy(sceneMarkers = markers.map { it.takingEdit(event.marker) })
            return
        }
        if (event !is de.letzgo.stashy.data.LibraryEvent.SceneMarkerDeleted) return
        val markers = scene.sceneMarkers ?: return
        if (markers.any { it.id == event.id }) scene = scene.copy(sceneMarkers = markers.filter { it.id != event.id })
    }

    private fun refreshScrubSprites() {
        scrubSprites = SceneScrubSprites.create(scene.paths?.vtt, scene.paths?.sprite)
    }

    // MARK: Playback

    /** iOS: `startPlayback(resume:)`. */
    fun startPlayback(resume: Boolean, startAt: Double? = null, forcedStart: Double? = null) {
        if (playsInNowPlaying) {
            MiniPlayerStore.openNowPlaying(scene, forcedStart ?: startAt ?: if (resume) null else 0.0)
            return
        }
        // Plays on this page (Now Playing's Details, its embedded player): listed right away,
        // not only once the page hands the video to the bar.
        if (MiniPlayerStore.isEnabled) MiniPlayerStore.notePlaying(scene)
        val url = scene.originalVideoURL ?: return
        // The mini player still runs this scene: take its player back instead of reloading.
        val wasPlayingInBar = MiniPlayerStore.session?.takeIf { it.scene.id == scene.id }?.player?.let { it.playWhenReady && !it.didEnd } ?: true
        val adopted = takeFromMiniPlayer()
        // An explicit start wins over the resume point and the adopted player's position: a
        // link's / marker page's (`forcedStart`), then a marker tapped before playback (`startAt`).
        // It goes into the load itself; 0 s is a start too.
        val resumeTarget = SceneStart.target(forcedStart, startAt, resume, adopted, scene.resumeTime)
        val explicitStart = forcedStart != null || startAt != null
        val existing = player
        if (existing == null) {
            val p = StashPlayer(Prefs.appContext, StashPlayer.Role.Main)
            isMuted = PlayerMute.initialValue()
            p.isMuted = isMuted
            wirePlayerCallbacks(p)
            p.fallbackSources = scene.transcodeFallbackURLs
            p.fallbackDeclaredDuration = scene.sceneDuration
            p.part = scene.filePart
            p.nowPlaying = SceneNowPlaying.of(scene)
            p.enableMediaSession()
            player = p
            p.load(url, SceneStart.loadStart(resumeTarget), autoplay = true)
            registerCaptions(p)
        } else if (resumeTarget != null) {
            existing.seek(resumeTarget)
            playCredit.noteSeek()
        }
        isPlaybackStarted = true
        // Now Playing took a paused player from the bar: it stays paused.
        if (explicitStart || !(playerOnly && adopted && !wasPlayingInBar)) player?.play()
        configureTracker()
        tracker.start()
        playCredit.thresholdSeconds = playCountThreshold
        if (playCredit.onStart()) registerPlay()
    }

    /**
     * iOS: `takeEngineFromMiniPlayer` — takes the player back when the mini player runs this
     * scene; any other scene it runs is closed, since this page is about to start its own.
     */
    private fun takeFromMiniPlayer(): Boolean {
        when (MiniPlayerRules.onPageStart(MiniPlayerStore.session?.scene?.id, scene.id, player != null)) {
            MiniPlayerRules.StartDecision.TakeBack -> {
                val handed = MiniPlayerStore.take(scene.id) ?: return false
                val p = handed.player
                // Same viewing: the watched seconds carry on, a credited play is not counted twice.
                playCredit.restore(handed.watchedSeconds, handed.playRegistered)
                wirePlayerCallbacks(p)
                player = p
                // The page's mute button follows the player.
                isMuted = p.isMuted
                currentPlaybackTime = p.currentTime
                tracker.setPosition(p.currentTime, if (p.duration > 0) p.duration else scene.sceneDuration ?: 0.0)
                return true
            }
            MiniPlayerRules.StartDecision.CloseOther -> MiniPlayerStore.yield(scene.id)
            MiniPlayerRules.StartDecision.Nothing -> {}
        }
        return false
    }

    /**
     * iOS: `wireEngineCallbacks` — page-side callbacks, set on a fresh player and again on one
     * the mini player hands back (it replaces them while it owns the player).
     */
    private fun wirePlayerCallbacks(p: StashPlayer) {
        p.onTime = { seconds, duration ->
            if (seconds >= 0) {
                currentPlaybackTime = seconds
                tracker.setPosition(seconds, if (duration > 0) duration else scene.sceneDuration ?: 0.0)
                if (p.isPlaying) { configureTracker(); tracker.start() }
            }
            creditIfDue(seconds, p.isPlaying && !isScrubbing)
        }
        p.onPlayingChanged = { playing -> handlePlayingChange(p, playing) }
        // Now Playing plays the watchlist on: the next entry when this one ends.
        p.onReachedEnd = if (playerOnly) ({ MiniPlayerStore.advanceNowPlaying(scene.id) }) else null
        p.onTranscodeFallback = {
            if (!didAnnounceTranscodeFallback) {
                didAnnounceTranscodeFallback = true
                SceneToast.show(tr(R.string.hint_original_could_not_be_played), PlayerIcons.reset, SceneToast.Style.Error)
            }
        }
    }

    /** Settings › Playback › "Count as played — Player". */
    private val playCountThreshold: Double get() = maxOf(0.0, PlayerSettings.playCountPlayerSeconds)

    private fun creditIfDue(position: Double, playing: Boolean) {
        playCredit.thresholdSeconds = playCountThreshold
        if (playCredit.onTime(position, playing, SystemClock.elapsedRealtime() / 1000.0)) registerPlay()
    }

    /** iOS: `registerAetherCaptions` — server captions as selectable external tracks. */
    private fun registerCaptions(p: StashPlayer) {
        scene.captions.orEmpty().forEach { caption ->
            val url = captionURL(caption, scene) ?: return@forEach
            val code = caption.languageCode?.takeIf { it.isNotEmpty() && it != "00" }
            val name = code?.let { Locale(it).getDisplayLanguage(Locale.ENGLISH).takeIf { n -> n.isNotEmpty() && n != it } ?: it.uppercase() } ?: tr(R.string.captions)
            p.addExternalSubtitleTrack(url, name, code)
        }
    }

    private fun handlePlayingChange(p: StashPlayer, playing: Boolean) {
        if (isScrubbing) return
        tracker.setPosition(p.currentTime, if (p.duration > 0) p.duration else scene.sceneDuration ?: 0.0)
        configureTracker()
        if (playing) tracker.start() else tracker.stop()
    }

    /** iOS: `seekTo` — starts playback first when needed. */
    fun seekTo(seconds: Double) {
        if (!isPlaybackStarted) {
            // Nothing loaded yet (a marker tapped on the cover): the load itself starts there,
            // instead of loading from the top and seeking after it. It replaces a start the page
            // was opened with, so coming back later never jumps to that one.
            linkStart.take()
            resumeOnReturn = null
            startPlayback(false, startAt = seconds)
            if (!playsInNowPlaying && isPlaybackStarted) tracker.noteSeek(seconds)
            return
        }
        val p = player ?: return
        p.seek(seconds)
        tracker.noteSeek(seconds)
        playCredit.noteSeek()
        if (!isScrubbing) p.play()
    }

    /** iOS: `commitScrub(to:)` — heatmap drag end. */
    fun commitScrub(seconds: Double) {
        val p = player ?: return
        p.seek(seconds)
        tracker.noteSeek(seconds)
        playCredit.noteSeek()
        p.play()
    }

    fun updateScrubbing(active: Boolean) {
        isScrubbing = active
        if (active) tracker.stop()
    }

    fun updateMuted(muted: Boolean) {
        isMuted = muted
        player?.isMuted = muted
    }

    /** iOS: `handlePeriodicSync` (every 10 s). */
    fun periodicSync() {
        if (isDeleting) return
        val p = player ?: return
        if (!p.isPlaying) return
        tracker.setPosition(p.currentTime, if (p.duration > 0) p.duration else scene.sceneDuration ?: 0.0)
        configureTracker()
        tracker.start()
    }

    private fun persistPlaybackActivity(stopTracking: Boolean) {
        player?.let { p ->
            val t = p.currentTime
            if (t.isFinite() && t >= 0) tracker.setPosition(t, if (p.duration > 0) p.duration else scene.sceneDuration ?: 0.0)
        }
        configureTracker()
        if (stopTracking) tracker.stop() else tracker.flush()
    }

    private fun configureTracker() {
        val sceneId = scene.id
        tracker.updatesResumeTime = true
        tracker.onSave = { resume, played ->
            scope.launch {
                val ok = runCatching { SceneEditing.saveActivity(sceneId, resume, played) }.isSuccess
                if (ok && resume != null) {
                    if (scene.id == sceneId) scene = scene.copy(resumeTime = resume)
                    SceneEvents.post(SceneEvent.ResumeTimeUpdated(sceneId, resume))
                }
            }
        }
    }

    /** iOS: `registerScenePlay` — `sceneAddPlay` once per page. */
    private fun registerPlay() {
        if (!de.letzgo.stashy.data.TabManager.tracksActivity(scene.id)) return
        val id = scene.id
        scope.launch {
            val count = runCatching { SceneEditing.addPlay(id) }.getOrNull()
            if (count != null && scene.id == id) scene = scene.copy(playCount = count)
            SceneEvents.post(SceneEvent.PlayAdded(id))
        }
    }

    fun beginAddMarker() {
        capturedMarkerTime = player?.currentTime ?: 0.0
        // Thumbnail size is plenty for the marker strip and cards.
        capturedMarkerFrame = runCatching { player?.captureFrame(640) }.getOrNull()
        showAddMarker = true
    }

    // MARK: Edits

    /** iOS: `applyLocalSceneEdit` — local state + list notification. */
    fun applyEdit(updated: Scene) {
        scene = updated
        player?.nowPlaying = SceneNowPlaying.of(updated)
        SceneEvents.post(SceneEvent.Updated(updated))
    }

    fun incrementO() {
        val id = scene.id
        scope.launch {
            val count = runCatching { SceneEditing.mutateOCounter(id, OCounterMutation.Increment) }.getOrNull() ?: return@launch
            scene = scene.copy(oCounter = count)
            SceneEvents.post(SceneEvent.OCounterUpdated(id, count))
        }
    }

    /** "Mark as Finished": optimistic, the old resume time comes back with a toast when the server refuses. */
    fun markAsFinished() {
        val previous = scene.resumeTime ?: 0.0
        if (previous <= 0) return
        val id = scene.id
        scene = scene.copy(resumeTime = 0.0)
        de.letzgo.stashy.data.SceneMarkAsFinished.run(id, previous) {
            if (scene.id == id) scene = scene.copy(resumeTime = previous)
            SceneToast.show(tr(R.string.error_mark_as_finished), PlayerIcons.close, SceneToast.Style.Error)
        }
    }

    /** Local hide from the Home row "Last Played" (nothing changes on the server). */
    fun toggleLastPlayedHidden() {
        val id = scene.id
        if (de.letzgo.stashy.data.LastPlayedHidden.isHidden(id, scene.lastPlayedAt)) {
            de.letzgo.stashy.data.LastPlayedHidden.unhide(id)
        } else {
            de.letzgo.stashy.data.LastPlayedHidden.hide(id)
            SceneToast.show(tr(R.string.removed_from_last_played), PlayerIcons.clock, SceneToast.Style.Success)
        }
    }

    /** iOS: `removeOCounter` — optimistic, rolled back with a toast on failure. */
    fun removeO(mutation: OCounterMutation) {
        val original = scene.oCounter ?: 0
        scene = scene.copy(oCounter = if (mutation == OCounterMutation.Reset) 0 else maxOf(0, original - 1))
        val id = scene.id
        scope.launch {
            val count = runCatching { SceneEditing.mutateOCounter(id, mutation) }.getOrNull()
            if (count != null) {
                scene = scene.copy(oCounter = count)
                SceneEvents.post(SceneEvent.OCounterUpdated(id, count))
            } else {
                scene = scene.copy(oCounter = original)
                SceneToast.show(tr(R.string.error_counter_update), PlayerIcons.close, SceneToast.Style.Error)
            }
        }
    }

    fun setRating(rating100: Int?) {
        val original = scene
        val rated = scene.copy(rating100 = rating100)
        scene = rated
        scope.launch {
            if (runCatching { SceneEditing.updateRating(rated.id, rating100) }.isSuccess) { SceneEvents.post(SceneEvent.Updated(rated)); SceneEvents.post(SceneEvent.RatingUpdated(rated.id, rating100)) }
            else { scene = original; SceneToast.show(tr(R.string.error_update_rating), PlayerIcons.close, SceneToast.Style.Error) }
        }
    }

    // MARK: Frame tools ("…" menu, iOS `ScenePlayerExtrasController`)

    fun captureTagImage() {
        if (isCapturing) return
        val bitmap = player?.captureFrame()
        if (bitmap == null) { SceneToast.show(tr(R.string.error_capture_video_frame), PlayerIcons.close, SceneToast.Style.Error); return }
        isCapturing = true
        scope.launch {
            tagImageDataURL = withContext(Dispatchers.Default) { bitmap.toDataURL() }
            isCapturing = false
        }
    }

    fun captureAndSetSceneCover() {
        if (isCapturing) return
        val bitmap = player?.captureFrame()
        if (bitmap == null) { SceneToast.show(tr(R.string.error_capture_video_frame), PlayerIcons.close, SceneToast.Style.Error); return }
        isCapturing = true
        val current = scene
        scope.launch {
            val dataURL = withContext(Dispatchers.Default) { bitmap.toDataURL() }
            val ok = runCatching { SceneEditing.setCoverImage(current.id, dataURL) }.isSuccess
            isCapturing = false
            if (ok) {
                // Drops the cached cover everywhere, then patches every list (iOS `SceneCoverUpdated`).
                val bust = ImageRefresh.sceneCoverChanged(current.id, listOf(current.thumbnailURL))
                scene = scene.copy(updatedAt = bust)
                SceneToast.show(tr(R.string.scene_cover_updated), PlayerIcons.photo, SceneToast.Style.Success)
            } else SceneToast.show(tr(R.string.error_update_scene_cover), PlayerIcons.close, SceneToast.Style.Error)
        }
    }

    // MARK: Identify / delete

    /** iOS: `startSceneIdentify` + `refreshSceneDetailsAfterIdentify`. */
    fun identify() {
        if (isIdentifying) return
        isIdentifying = true
        scope.launch {
            val started = runCatching { SceneEditing.identify(listOf(scene.id)) }
            val (message, jobId) = started.getOrElse {
                isIdentifying = false
                SceneToast.show(it.message?.removePrefix("GraphQL error: ") ?: tr(R.string.error_identify), PlayerIcons.close, SceneToast.Style.Error)
                return@launch
            }
            if (jobId == null) {
                isIdentifying = false
                SceneToast.show(message, PlayerIcons.checkCircle, SceneToast.Style.Success)
                return@launch
            }
            val (ok, jobMessage) = SceneEditing.waitForJob(jobId)
            val updated = runCatching { ScenesRepository.scene(scene.id) }.getOrNull()
            if (updated != null) {
                var next: Scene = updated.copy(customFields = scene.customFields)
                scene.resumeTime?.takeIf { it > 0 }?.let { next = next.copy(resumeTime = it) }
                if (ok) {
                    // Identify usually replaces the cover: bust like "Set as cover".
                    val bust = ImageRefresh.sceneCoverChanged(next.id, listOf(scene.thumbnailURL))
                    next = next.copy(updatedAt = bust)
                }
                scene = next
                SceneEvents.post(SceneEvent.Updated(next))
            }
            isIdentifying = false
            when {
                !ok -> SceneToast.show(jobMessage, PlayerIcons.close, SceneToast.Style.Error)
                scene.hasStashID -> SceneToast.show(tr(R.string.scene_identified), PlayerIcons.checkCircle, SceneToast.Style.Success)
                else -> SceneToast.show(tr(R.string.action_identify_finished_no_match), null, SceneToast.Style.Info)
            }
        }
    }

    /** iOS: `startRescan` — reads this scene's files again on the server. */
    fun rescan() {
        if (isStartingRescan) return
        isStartingRescan = true
        scope.launch {
            val result = ServerTasksRepository.rescanScene(scene.id)
            isStartingRescan = false
            if (result.ok) SceneToast.show(tr(R.string.hint_added_to_servers_job_queue), PlayerIcons.checkCircle, SceneToast.Style.Success)
            else rescanError = result.error ?: tr(R.string.hint_server_did_not_start_task)
        }
    }

    /** iOS: `deleteSceneWithFiles` — pops the page on success. */
    fun deleteSceneWithFiles(onDeleted: () -> Unit) {
        isDeleting = true
        player?.pause()
        val s = scene
        scope.launch {
            // Posts `SceneEvent.Deleted` itself.
            if (de.letzgo.stashy.data.SceneDeletion.delete(s)) {
                SceneToast.show(tr(R.string.scene_deleted), PlayerIcons.trash, SceneToast.Style.Success)
                player?.release(); player = null
                onDeleted()
            } else {
                isDeleting = false
                SceneToast.show(tr(R.string.error_delete_scene), PlayerIcons.close, SceneToast.Style.Error)
            }
        }
    }

    companion object {
        /** iOS: `Scene.newerUpdatedAt` — see [SceneStamps]. */
        fun newerUpdatedAt(a: String?, b: String?): String? = SceneStamps.newerUpdatedAt(a, b)
        fun parseUpdatedAt(raw: String): Long? = SceneStamps.parseUpdatedAt(raw)
    }
}
