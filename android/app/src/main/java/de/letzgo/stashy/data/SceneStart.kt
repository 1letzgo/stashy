package de.letzgo.stashy.data

/**
 * Where the scene page's player starts (iOS `SceneDetailView.startPlayback` + `PendingStartSeek`).
 * Pure, so the JVM unit tests read it exactly like the app does.
 *
 * An explicit start (a `stashy://` link's time, a tapped marker) is where the scene starts: it
 * wins over the resume point and over the position of a player taken back from the mini player.
 * 0 s is a valid explicit start, not "no start". Before this a marker tapped before the scene
 * played lost its time (`startAt` was ignored for the load), and the marker list, Search and the
 * Feeds marker title handed the marker over as the resume point, which a marker at 0 s, a running
 * mini player of the scene or a refreshed resume point from the server overrode.
 */
object SceneStart {
    /**
     * The start target: [forcedStart] (link / page opened at a marker), then [startAt] (a marker
     * or seek tapped before playback), then the resume point when [resume] is asked and the
     * player was not [adopted] from the mini player (it keeps its own position). Null = keep the
     * player where it is / load from the top. An invalid (NaN, infinite) explicit start counts
     * as absent, a negative one as 0.
     */
    fun target(forcedStart: Double?, startAt: Double?, resume: Boolean, adopted: Boolean, resumeTime: Double?): Double? {
        val explicit = sanitize(forcedStart) ?: sanitize(startAt)
        if (explicit != null) return explicit
        return resumeTime?.takeIf { resume && !adopted && it.isFinite() && it > 0 }
    }

    /** The start a fresh load gets: 0 loads from the top anyway. */
    fun loadStart(target: Double?): Double? = target?.takeIf { it > 0 }

    private fun sanitize(seconds: Double?): Double? = seconds?.takeIf { it.isFinite() }?.let { maxOf(0.0, it) }
}
