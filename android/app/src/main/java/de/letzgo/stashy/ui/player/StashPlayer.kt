@file:OptIn(UnstableApi::class)

package de.letzgo.stashy.ui.player

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.view.TextureView
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import de.letzgo.stashy.data.FileClip
import de.letzgo.stashy.data.Net
import de.letzgo.stashy.data.ScenePart
import de.letzgo.stashy.data.StreamChoice
import de.letzgo.stashy.data.StreamQuality
import de.letzgo.stashy.data.StreamSourceMode
import de.letzgo.stashy.data.StreamSourcePlan
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.data.await
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.Request
import java.util.UUID
import kotlin.math.min

/** Which rung of the source ladder plays (iOS: `AetherSceneEngine.SourceKind`). */
enum class SourceKind { Original, HlsTranscode, Mp4Transcode; val isTranscode get() = this != Original }

/** A selectable audio or subtitle track for the player's options menu (iOS: `TrackInfo`). */
data class PlayerTrack(val id: String, val label: String, val language: String?, val isExternal: Boolean = false)

/**
 * The scene player — Android replacement for iOS `AetherSceneEngine` (+ AetherEngine).
 *
 * iOS plays the ORIGINAL file of any codec through its own FFmpeg engine. Android uses Media3
 * ExoPlayer on the shared [Net.client] (OkHttpDataSource, so the `ApiKey` header, custom headers
 * and LAN self-signed TLS apply) and plays the original whenever the device can decode it. When it
 * cannot — container not recognised (WMV, AVI …), decoder init failure, no supported video/audio
 * track, or no first frame within 20 s — it walks the same transcode ladder iOS uses as fallback
 * ([fallbackSources]: Stash's `stream.m3u8` HLS transcode first, then the progressive
 * `stream.mp4?start=` transcode) and keeps the playhead. [isUsingTranscodeFallback] drives the
 * "Transcode" tag, [onTranscodeFallback] the toast. Settings › Playback can start a video on the
 * transcode right away, and [switchStream] changes it while it plays.
 *
 * All state is Compose state, so surfaces just read it. Reusable outside the scene detail
 * (Feeds): construct with [Role.Preview] for a muted looping player without audio focus or media
 * session (a Main player takes focus lazily, see [AudioFocusCoordinator]), set [loops] / [isMuted], [load] and put a [VideoSurface] on screen.
 */
class StashPlayer(context: Context, val role: Role = Role.Main) {
    enum class Role { Main, Preview }

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    val exo: ExoPlayer = ExoPlayer.Builder(appContext)
        .setRenderersFactory(StashRenderersFactory(appContext).setEnableDecoderFallback(true))
        .setMediaSourceFactory(DefaultMediaSourceFactory(DefaultDataSource.Factory(appContext, OkHttpDataSource.Factory(Net.client))))
        // No focus at build time: [audioFocus] takes it only once playback is audible.
        .setAudioAttributes(AudioFocusCoordinator.MEDIA_ATTRIBUTES, false)
        .setHandleAudioBecomingNoisy(role == Role.Main)
        .build()

    /** Lazy audio focus: muted / paused / preview playback never pauses other apps' audio. */
    private val audioFocus = AudioFocusCoordinator(exo, allowed = role == Role.Main)

    /** Screen stays on while a Main player plays; muted card previews never hold it. */
    private val screenAwake = if (role == Role.Main) ScreenAwakeCoordinator(exo) else null

    // MARK: Published state

    var currentTime by mutableDoubleStateOf(0.0); private set
    var duration by mutableDoubleStateOf(0.0); private set
    var isPlaying by mutableStateOf(false); private set
    var isBuffering by mutableStateOf(false); private set
    var hasFirstFrame by mutableStateOf(false); private set
    /** Latched once any frame of this title was shown; survives fallback reloads (iOS `hasPresentedFrame`). */
    var hasPresentedFrame by mutableStateOf(false); private set
    var didEnd by mutableStateOf(false); private set
    var errorMessage by mutableStateOf<String?>(null); private set
    /** Display size of the picture (pixel aspect applied), null until known. */
    var videoSize by mutableStateOf<Pair<Int, Int>?>(null); private set
    /** Where the picture lies in the decoded frame; [VideoSurface] cuts off what is not picture. */
    internal var picture by mutableStateOf<VideoPicture?>(null); private set
    var sourceKind by mutableStateOf(SourceKind.Original); private set
    val isUsingTranscodeFallback: Boolean get() = sourceKind.isTranscode
    /** Size of the transcode rungs of this title: the setting, or what [switchStream] picked. */
    private var quality by mutableStateOf(StreamQuality.Original)
    /** Whether the title has server transcodes to switch to (not for downloads, previews, clips). */
    var canSwitchStream by mutableStateOf(false); private set
    /** What plays now, as the player menu lists it. */
    val streamChoice: StreamChoice get() = StreamChoice.of(sourceKind.isTranscode, quality)
    var audioTracks by mutableStateOf<List<PlayerTrack>>(emptyList()); private set
    var activeAudioTrackId by mutableStateOf<String?>(null); private set
    var subtitleTracks by mutableStateOf<List<PlayerTrack>>(emptyList()); private set
    var activeSubtitleTrackId by mutableStateOf<String?>(null); private set
    /** The cue covering the playhead (embedded text track or a server caption). */
    var currentSubtitleText by mutableStateOf<String?>(null); private set
    /**
     * Picture-based cues (PGS, VobSub, DVB) of the selected embedded track — Media3 hands them
     * over as [Cue]s with a bitmap and a position in the video frame. Drawn by
     * [BitmapSubtitleLayer] inside the picture rect, not by the text overlay.
     */
    var currentBitmapCues by mutableStateOf<List<Cue>>(emptyList()); private set
    var currentURL: String? = null; private set

    var isMuted: Boolean = false
        set(value) { field = value; exo.volume = if (value) 0f else 1f; mutedState = value }
    var mutedState by mutableStateOf(false); private set
    var rate: Float
        get() = rateState
        set(value) { rateState = value; exo.setPlaybackSpeed(value) }
    var rateState by mutableFloatStateOf(1f); private set
    var loops: Boolean = false
        set(value) { field = value; exo.repeatMode = if (value) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF }

    // MARK: Host knobs / callbacks

    /** Transcodes to fall back to, in order (iOS `Scene.transcodeFallbackURLs`). Empty disables the ladder. */
    var fallbackSources: List<String> = emptyList()
    /** Duration of the item for the progressive transcode rung (its origin cannot be measured). */
    var fallbackDeclaredDuration: Double? = null
    /**
     * Stasharr: the title is only this stretch of its file ([de.letzgo.stashy.data.filePart]).
     * Set before [load]; every time the player takes or reports counts from the start of the part.
     */
    var part: ScenePart? = null
    /** Pick the preferred subtitle track (Settings › Subtitles) once tracks are known. */
    var autoSelectsPreferredSubtitleTrack = false
    var onTime: ((Double, Double) -> Unit)? = null
    var onPlayingChanged: ((Boolean) -> Unit)? = null
    var onFirstFrame: (() -> Unit)? = null
    var onReachedEnd: (() -> Unit)? = null
    var onTranscodeFallback: ((SourceKind) -> Unit)? = null

    /** Set by [VideoSurface]; used for frame capture. */
    internal var textureView: TextureView? = null
    /** Whether the picture has somewhere to go already. */
    internal val hasSurface: Boolean get() = textureView?.isAvailable == true

    /** The original of the loaded title. */
    private var originalURL: String? = null
    /** [fallbackSources] at the current [quality]. */
    private var ladder: List<String> = emptyList()
    private var rung = -1
    private var switching = false
    private var sourceTimeOffset = 0.0
    /** Where the clip starts in the delivered stream: frame timestamps count from the stream's start. */
    @Volatile private var clipStart = 0.0
    private var lastAutoplay = true
    private var watchdog: Job? = null
    private var ticker: Job? = null
    private var externalCaptions = listOf<ExternalCaption>()
    private var externalCues: List<SubtitleCue> = emptyList()
    private var embeddedCueText: String? = null
    private var embeddedBitmapCues: List<Cue> = emptyList()
    private var didAutoSelectSubtitle = false
    private var released = false
    private var session: MediaSession? = null

    private data class ExternalCaption(val track: PlayerTrack, val url: String)

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(playing: Boolean) {
            isPlaying = playing
            onPlayingChanged?.invoke(playing)
            // Only players that opted into background audio (phone) start the service; TV never does.
            if (playing && role == Role.Main && session != null) PlaybackService.ensureStarted(appContext)
        }

        override fun onPlaybackStateChanged(state: Int) {
            isBuffering = state == Player.STATE_BUFFERING
            if (state == Player.STATE_READY) { errorMessage = null; refreshDuration() }
            if (state == Player.STATE_ENDED) { didEnd = true; onReachedEnd?.invoke() }
        }

        override fun onRenderedFirstFrame() {
            watchdog?.cancel()
            // The picture size can lag behind the first frame when a handed-over player moves to a
            // title with another aspect ratio: take it from ExoPlayer now so the surface matches.
            applyVideoSize(exo.videoSize)
            if (!hasFirstFrame) { hasFirstFrame = true; hasPresentedFrame = true; onFirstFrame?.invoke() }
        }

        override fun onVideoSizeChanged(size: VideoSize) {
            applyVideoSize(size)
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            // A user / controller pause (notification, remote, media keys) ends the autoplay
            // intent too, so a later source fallback doesn't resume on its own. Audio-focus
            // pauses keep it: ExoPlayer resumes those itself.
            if (!playWhenReady && reason != Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS) lastAutoplay = false
            if (playWhenReady) lastAutoplay = true
        }

        override fun onPlayerError(error: PlaybackException) {
            if (!escalate("player error: ${error.errorCodeName}")) {
                errorMessage = playbackErrorReason(error)
            }
        }

        override fun onTracksChanged(tracks: Tracks) {
            if (tracks.groups.isEmpty()) return
            // Like the iOS ladder's "audio dropped, no pipeline": a type the file carries but the
            // device can't decode means the original can't play properly here.
            for (type in listOf(C.TRACK_TYPE_VIDEO, C.TRACK_TYPE_AUDIO)) {
                val groups = tracks.groups.filter { it.type == type }
                if (groups.isNotEmpty() && groups.none { it.isSupported(true) }) {
                    if (escalate("no supported ${if (type == C.TRACK_TYPE_VIDEO) "video" else "audio"} track")) return
                }
            }
            publishTracks(tracks)
        }

        override fun onCues(cueGroup: CueGroup) {
            embeddedCueText = cueGroup.cues.mapNotNull { it.text?.toString() }.joinToString("\n").trim().takeIf { it.isNotEmpty() }
            embeddedBitmapCues = cueGroup.cues.filter { it.bitmap != null }
            updateSubtitleText()
        }
    }

    init {
        exo.addListener(listener)
        if (role == Role.Preview) { isMuted = true }
        ticker = scope.launch {
            while (isActive) {
                tick()
                delay(if (role == Role.Main) 200 else 500)
            }
        }
    }

    private fun applyVideoSize(size: VideoSize) {
        if (size.width <= 0 || size.height <= 0) return
        val coded = VideoPicture.codedSize(exo.videoFormat)
        val p = VideoPicture.of(size.width, size.height, size.pixelWidthHeightRatio, coded?.first, coded?.second)
        picture = p
        videoSize = p.width to p.height
    }

    // MARK: Loading

    /**
     * Loads the title whose original is [url]; Settings › Playback decides whether it starts there
     * or on the server's transcode. Resets the ladder; [startAt] in seconds.
     * [prefersOriginal]: starts on the original whatever the settings say (only it is frame exact).
     */
    fun load(url: String, startAt: Double? = null, autoplay: Boolean = true, prefersOriginal: Boolean = false) {
        switching = false
        hasPresentedFrame = false
        originalURL = url
        resetTracks()
        planLadder(TabManager.playerSourceMode, TabManager.streamQuality)
        if (prefersOriginal) rung = -1
        performLoad(ladder.getOrNull(rung) ?: url, startAt, autoplay, kindOf(rung))
    }

    private fun planLadder(mode: StreamSourceMode, size: StreamQuality) {
        quality = size
        ladder = fallbackSources.map { StreamSourcePlan.withQuality(it, size) }
        rung = StreamSourcePlan.startRung(mode, size, ladder)
        canSwitchStream = ladder.any(StreamSourcePlan::isHls)
    }

    private fun kindOf(rung: Int): SourceKind = when {
        rung < 0 -> SourceKind.Original
        StreamSourcePlan.isHls(ladder[rung]) -> SourceKind.HlsTranscode
        else -> SourceKind.Mp4Transcode
    }

    /**
     * Player menu › "Stream Source": the running title goes on at the same position, playing or
     * paused as before. For this title only; the next [load] follows the settings again.
     */
    fun switchStream(choice: StreamChoice) {
        val original = originalURL ?: return
        if (!canSwitchStream || (choice == streamChoice && errorMessage == null)) return
        val position = currentTime
        val autoplay = exo.playWhenReady
        watchdog?.cancel()
        switching = false
        planLadder(choice.mode, choice.quality)
        performLoad(ladder.getOrNull(rung) ?: original, position.takeIf { it > 0.25 }, autoplay, kindOf(rung))
    }

    /**
     * Another title in the same player (Up Next, previous / next, a pooled Feeds player) starts
     * without the tracks, captions and track choices of the one before. Hosts add their server
     * captions after [load]; the transcode rungs go through [performLoad] and keep them.
     */
    private fun resetTracks() {
        externalCaptions = emptyList()
        externalCues = emptyList()
        embeddedCueText = null
        embeddedBitmapCues = emptyList()
        currentSubtitleText = null
        currentBitmapCues = emptyList()
        subtitleTracks = emptyList()
        activeSubtitleTrackId = null
        audioTracks = emptyList()
        activeAudioTrackId = null
        didAutoSelectSubtitle = false
        exo.trackSelectionParameters = exo.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .build()
    }

    private fun performLoad(url: String, startAt: Double?, autoplay: Boolean, kind: SourceKind) {
        currentURL = url
        lastAutoplay = autoplay
        hasFirstFrame = false
        didEnd = false
        errorMessage = null
        sourceKind = kind
        sourceTimeOffset = if (kind == SourceKind.Mp4Transcode) startAt?.takeIf { it > 0.25 } ?: 0.0 else 0.0
        val clip = FileClip.of(part, sourceTimeOffset, kind == SourceKind.Mp4Transcode)
        clipStart = clip.clipStart
        val target = if (clip.urlStart <= 0) url
        else Uri.parse(url).buildUpon().appendQueryParameter("start", String.format(java.util.Locale.US, "%.3f", clip.urlStart)).build().toString()
        // Every (re)load — original, transcode rungs, `?start=` re-seeks — carries the scene metadata.
        val item = MediaItem.Builder().setUri(target).setMediaMetadata(currentMediaMetadata()).apply {
            if (kind == SourceKind.HlsTranscode || url.substringBefore('?').endsWith(".m3u8")) setMimeType(MimeTypes.APPLICATION_M3U8)
            // Position 0, the duration, looping and the end are the part's own then.
            clip.clipEnd?.let { end ->
                setClippingConfiguration(
                    MediaItem.ClippingConfiguration.Builder().setStartPositionMs((clip.clipStart * 1000).toLong()).setEndPositionMs((end * 1000).toLong()).build(),
                )
            }
        }.build()
        exo.setMediaItem(item, if (kind != SourceKind.Mp4Transcode && startAt != null && startAt > 0) (startAt * 1000).toLong() else 0L)
        exo.prepare()
        exo.playWhenReady = autoplay
        armWatchdog(url)
    }

    /** iOS: `escalateToFallback` — next rung once, keeping playhead and transport intent. */
    private fun escalate(reason: String): Boolean {
        if (switching) return true
        val next = rung + 1
        if (next >= ladder.size) return false
        val url = ladder[next]
        val kind = kindOf(next)
        val leavesOriginal = rung < 0
        val position = currentTime
        val autoplay = exo.playWhenReady || lastAutoplay
        switching = true
        watchdog?.cancel()
        android.util.Log.w("StashPlayer", "fallback → $kind: $reason")
        scope.launch {
            rung = next
            performLoad(url, position.takeIf { it > 0.25 }, autoplay, kind)
            switching = false
            // "The original could not be played" is only true when it was tried.
            if (leavesOriginal) onTranscodeFallback?.invoke(kind)
        }
        return true
    }

    private fun armWatchdog(url: String) {
        watchdog?.cancel()
        if (url.startsWith("file:") || rung + 1 >= ladder.size || role != Role.Main) return
        watchdog = scope.launch {
            delay(FIRST_FRAME_WATCHDOG_MS)
            if (!hasFirstFrame && exo.playbackState != Player.STATE_ENDED) escalate("no first frame within 20s")
        }
    }

    // MARK: Transport

    fun play() { lastAutoplay = true; if (exo.playbackState == Player.STATE_ENDED) seek(0.0); exo.play() }
    /**
     * Also clears the remembered autoplay intent: a source fallback after a pause (e.g. another
     * app — YouTube on Android TV — took the hardware decoder while we sat paused in the
     * background) must reload paused, not start the sound again.
     */
    fun pause() { lastAutoplay = false; exo.pause() }
    fun togglePlayPause() = if (exo.playWhenReady && exo.playbackState != Player.STATE_ENDED) pause() else play()
    val playWhenReady: Boolean get() = exo.playWhenReady

    fun seek(seconds: Double) {
        val target = maxOf(0.0, seconds)
        currentTime = target
        if (sourceKind == SourceKind.Mp4Transcode) {
            // A progressive transcode can't seek: Stash serves a shifted one via `?start=`.
            performLoad(ladder.getOrNull(rung) ?: return, target, exo.playWhenReady, SourceKind.Mp4Transcode)
        } else {
            exo.seekTo((target * 1000).toLong())
        }
    }

    fun stop() {
        exo.stop()
        exo.clearMediaItems()
        currentURL = null
        isPlaying = false
        hasFirstFrame = false
    }

    fun release() {
        if (released) return
        released = true
        watchdog?.cancel(); ticker?.cancel()
        scope.coroutineContext[Job]?.cancel()
        session?.let { PlaybackService.detach(it); it.release() }
        session = null
        exo.removeListener(listener)
        audioFocus.release()
        screenAwake?.release()
        exo.release()
        textureView = null
    }

    // MARK: Media session (lock screen, notification, headset buttons, PiP controls)

    /** Exposes this player through a `MediaSession` + [PlaybackService] (background audio like iOS). */
    fun enableMediaSession() {
        if (session != null || role != Role.Main) return
        val s = MediaSession.Builder(appContext, exo)
            .setId("stashy-" + UUID.randomUUID())
            // Artwork through Coil (ApiKey, LAN TLS, image cache, download posters).
            .setBitmapLoader(StashArtworkBitmapLoader(appContext))
            .build()
        session = s
        PlaybackService.attach(s)
    }

    /**
     * Title / performers / studio / artwork for the media notification, lock screen and Bluetooth.
     * Applied to every [load] and fallback reload; setting it while an item is loaded updates that
     * item in place (no re-buffer), e.g. after the scene details were refreshed or edited.
     */
    var nowPlaying: SceneNowPlaying? = null
        set(value) {
            if (field == value) return
            field = value
            applyNowPlayingToCurrentItem()
        }

    private fun currentMediaMetadata(): androidx.media3.common.MediaMetadata =
        nowPlaying?.toMediaMetadata() ?: androidx.media3.common.MediaMetadata.EMPTY

    private fun applyNowPlayingToCurrentItem() {
        if (released) return
        val current = exo.currentMediaItem ?: return
        val metadata = currentMediaMetadata()
        if (current.mediaMetadata == metadata) return
        runCatching { exo.replaceMediaItem(exo.currentMediaItemIndex, current.buildUpon().setMediaMetadata(metadata).build()) }
    }

    // MARK: Tracks

    private fun publishTracks(tracks: Tracks) {
        val audio = mutableListOf<PlayerTrack>()
        var activeAudio: String? = null
        val embeddedText = mutableListOf<PlayerTrack>()
        var activeText: String? = null
        tracks.groups.forEachIndexed { g, group ->
            for (i in 0 until group.length) {
                if (!group.isTrackSupported(i, true)) continue
                val f = group.getTrackFormat(i)
                val id = "$g:$i"
                when (group.type) {
                    C.TRACK_TYPE_AUDIO -> {
                        val parts = listOfNotNull(f.label ?: f.language?.uppercase(), f.sampleMimeType?.substringAfter('/')?.uppercase(), f.channelCount.takeIf { it > 0 }?.let { "${it}ch" })
                        audio += PlayerTrack(id, parts.joinToString(" · ").ifEmpty { tr(R.string.audio) }, f.language)
                        if (group.isTrackSelected(i)) activeAudio = id
                    }
                    C.TRACK_TYPE_TEXT -> {
                        var name = f.label ?: f.language?.uppercase() ?: tr(R.string.subtitles)
                        if (f.selectionFlags and C.SELECTION_FLAG_FORCED != 0) name += tr(R.string.forced)
                        embeddedText += PlayerTrack(id, name, f.language)
                        if (group.isTrackSelected(i)) activeText = id
                    }
                }
            }
        }
        audioTracks = audio
        activeAudioTrackId = activeAudio
        subtitleTracks = embeddedText + externalCaptions.map { it.track }
        if (activeSubtitleTrackId?.startsWith("ext:") != true) activeSubtitleTrackId = activeText
        autoSelectSubtitleIfNeeded()
    }

    fun selectAudioTrack(id: String) {
        val (g, i) = id.split(":").map { it.toInt() }
        val group = exo.currentTracks.groups.getOrNull(g) ?: return
        exo.trackSelectionParameters = exo.trackSelectionParameters.buildUpon()
            .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, i)).build()
        activeAudioTrackId = id
    }

    /** null = Off. Embedded tracks go through ExoPlayer, `ext:` tracks are fetched and drawn by us. */
    fun selectSubtitleTrack(id: String?) {
        activeSubtitleTrackId = id
        externalCues = emptyList()
        if (id == null || id.startsWith("ext:")) {
            exo.trackSelectionParameters = exo.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
            embeddedCueText = null
            embeddedBitmapCues = emptyList()
            id?.let { loadExternal(it) }
        } else {
            val (g, i) = id.split(":").map { it.toInt() }
            val group = exo.currentTracks.groups.getOrNull(g) ?: return
            exo.trackSelectionParameters = exo.trackSelectionParameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, i)).build()
        }
        updateSubtitleText()
    }

    fun clearSubtitle() = selectSubtitleTrack(null)

    /** iOS: `addExternalSubtitleTrack` — a server caption (Stash `paths.caption?lang=&type=`). */
    fun addExternalSubtitleTrack(url: String, name: String, language: String?) {
        val track = PlayerTrack("ext:${externalCaptions.size}", tr(R.string.arg_external, name), language, isExternal = true)
        externalCaptions = externalCaptions + ExternalCaption(track, url)
        subtitleTracks = subtitleTracks.filterNot { it.isExternal } + externalCaptions.map { it.track }
        autoSelectSubtitleIfNeeded()
    }

    private fun autoSelectSubtitleIfNeeded() {
        if (!autoSelectsPreferredSubtitleTrack || didAutoSelectSubtitle || activeSubtitleTrackId != null || isLiveCaptionsActive) return
        if (!PlayerSettings.subtitlesAutoEnabled || subtitleTracks.isEmpty()) return
        val preferred = PlayerSettings.subtitlePreferredLanguage
        val pick = if (preferred == "any") subtitleTracks.first()
        else subtitleTracks.firstOrNull { it.language?.lowercase()?.startsWith(preferred) == true } ?: return
        didAutoSelectSubtitle = true
        selectSubtitleTrack(pick.id)
    }

    private fun loadExternal(id: String) {
        val caption = externalCaptions.firstOrNull { it.track.id == id } ?: return
        scope.launch {
            val text = withContext(Dispatchers.IO) {
                runCatching { Net.client.newCall(Request.Builder().url(caption.url).build()).await().use { if (it.isSuccessful) it.body?.string() else null } }.getOrNull()
            }
            // The id alone is not enough: the next title's first caption is "ext:0" again.
            if (activeSubtitleTrackId != id || externalCaptions.none { it === caption }) return@launch
            externalCues = WebVtt.parseCues(text.orEmpty())
            updateSubtitleText()
        }
    }

    private fun updateSubtitleText() {
        val id = activeSubtitleTrackId
        currentSubtitleText = when {
            id == null -> null
            id.startsWith("ext:") -> WebVtt.cueText(externalCues, currentTime + (part?.start ?: 0.0)) // the caption file belongs to the whole file
            else -> embeddedCueText
        }
        val bitmaps = if (id == null || id.startsWith("ext:")) emptyList() else embeddedBitmapCues
        if (bitmaps != currentBitmapCues) currentBitmapCues = bitmaps
    }

    // MARK: AI captions (iOS: the live channel of `SubtitleController`)

    /** On-device captions own the subtitle overlay — one subtitle at a time. */
    var isLiveCaptionsActive by mutableStateOf(false); private set
    var liveCaptionText by mutableStateOf<String?>(null); private set

    /** What the subtitle overlay draws: the AI line while live captions run, else the track's cue. */
    val displayedSubtitleText: String? get() = if (isLiveCaptionsActive) liveCaptionText else currentSubtitleText
    /** Picture cues the surface draws (none while the AI line owns the overlay). */
    val displayedBitmapCues: List<Cue> get() = if (isLiveCaptionsActive) emptyList() else currentBitmapCues

    /** iOS: `beginLiveCaptions` + `engine.clearSubtitle()`. */
    fun beginLiveCaptions() {
        if (activeSubtitleTrackId != null) clearSubtitle()
        isLiveCaptionsActive = true
        liveCaptionText = null
    }

    /** iOS: `pushLiveCaption` (timeline-synced: "" clears). */
    fun pushLiveCaption(text: String) {
        if (!isLiveCaptionsActive) return
        liveCaptionText = text.replace('\n', ' ').trim().ifEmpty { null }
    }

    fun endLiveCaptions() {
        isLiveCaptionsActive = false
        liveCaptionText = null
    }

    // MARK: Clock

    private fun refreshDuration() {
        val declared = fallbackDeclaredDuration
        duration = if (sourceKind == SourceKind.Mp4Transcode && declared != null && declared > 0) declared
        else exo.duration.takeIf { it != C.TIME_UNSET && it > 0 }?.let { it / 1000.0 + sourceTimeOffset } ?: declared ?: 0.0
    }

    private fun tick() {
        if (released || currentURL == null) return
        val pos = exo.currentPosition / 1000.0 + sourceTimeOffset
        if (exo.playbackState != Player.STATE_IDLE) currentTime = pos
        refreshDuration()
        if (activeSubtitleTrackId?.startsWith("ext:") == true) updateSubtitleText()
        onTime?.invoke(currentTime, duration)
    }

    // MARK: Frame times

    /** The clock right now; [currentTime] follows it five times a second. */
    val positionNow: Double get() = if (released) currentTime else exo.currentPosition / 1000.0 + sourceTimeOffset

    /**
     * Reports the time of every frame about to be shown, in seconds of the title and on the main
     * thread — the exact picture on screen, where [currentTime] is only the clock.
     */
    fun observeFrameTimes(onFrame: (Double) -> Unit) {
        exo.setVideoFrameMetadataListener { presentationTimeUs, _, _, _ ->
            scope.launch(Dispatchers.Main) { if (!released) onFrame(presentationTimeUs / 1_000_000.0 - clipStart + sourceTimeOffset) }
        }
    }

    // MARK: Frame capture

    /** iOS: `captureFrame(at:maxSize:)` — the frame on screen, scaled into [maxSize]². */
    fun captureFrame(maxSize: Int = 1920): Bitmap? {
        val view = textureView ?: return null
        if (!view.isAvailable) return null
        val (w, h) = videoSize ?: (view.width to view.height)
        if (w <= 0 || h <= 0) return null
        val scale = min(1.0, maxSize.toDouble() / maxOf(w, h))
        val outW = (w * scale).toInt().coerceAtLeast(1)
        val outH = (h * scale).toInt().coerceAtLeast(1)
        val p = picture?.takeIf { !it.fillsFrame }
        return runCatching {
            if (p == null) view.getBitmap(outW, outH)
            else view.getBitmap((outW / p.shareX).toInt(), (outH / p.shareY).toInt())?.let { Bitmap.createBitmap(it, 0, 0, outW, outH) }
        }.getOrNull()
    }

    companion object {
        /** The picture in [view] at the video's own aspect ratio, scaled into [maxSize]²; null without one. */
        fun captureFrame(view: TextureView, videoSize: Pair<Int, Int>?, maxSize: Int): Bitmap? {
            if (!view.isAvailable) return null
            val (w, h) = videoSize ?: (view.width to view.height)
            if (w <= 0 || h <= 0) return null
            val scale = min(1.0, maxSize.toDouble() / maxOf(w, h))
            return runCatching { view.getBitmap((w * scale).toInt().coerceAtLeast(1), (h * scale).toInt().coerceAtLeast(1)) }.getOrNull()
        }

        private const val FIRST_FRAME_WATCHDOG_MS = 20_000L

        /**
         * A readable reason for a fatal [PlaybackException] (iOS shows the engine's
         * `localizedDescription`): Media3's own message plus what caused it — the HTTP status of
         * a refused request, the decoder that failed, the parser's complaint.
         */
        fun playbackErrorReason(error: PlaybackException): String {
            val http = generateSequence<Throwable>(error) { it.cause }
                .filterIsInstance<androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException>().firstOrNull()
            val detail = when {
                http != null -> tr(R.string.server_answered_http_arg_arg, http.responseCode, http.responseMessage?.takeIf { it.isNotBlank() }?.let { " ($it)" } ?: "")
                else -> generateSequence(error.cause) { it.cause }.mapNotNull { it.localizedMessage?.takeIf { m -> m.isNotBlank() } }.firstOrNull()
            }
            return playbackErrorText(error.errorCode, error.localizedMessage, detail)
        }

        /** Pure part of [playbackErrorReason] (unit-tested). */
        fun playbackErrorText(code: Int, message: String?, detail: String?): String {
            val headline = when (code) {
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT -> tr(R.string.error_reach_server)
                PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS -> tr(R.string.server_refused_video)
                PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND -> tr(R.string.hint_video_file_was_not_found)
                PlaybackException.ERROR_CODE_IO_NO_PERMISSION -> tr(R.string.empty_permission_to_read_video)
                PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
                PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED -> tr(R.string.hint_files_container_cant_be_read)
                PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
                PlaybackException.ERROR_CODE_DECODER_QUERY_FAILED,
                PlaybackException.ERROR_CODE_DECODING_FAILED,
                PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
                PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED -> tr(R.string.hint_this_device_cant_decode_video)
                PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED,
                PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED -> tr(R.string.error_audio_output)
                else -> message?.takeIf { it.isNotBlank() } ?: tr(R.string.error_playback)
            }
            val extra = detail?.trim()?.takeIf { it.isNotEmpty() && it != headline && it != message }
            return if (extra != null) "$headline\n$extra" else headline
        }
    }
}
