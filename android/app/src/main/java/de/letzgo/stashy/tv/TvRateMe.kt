package de.letzgo.stashy.tv

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.tv.material3.Icon
import androidx.tv.material3.Text
import de.letzgo.stashy.R
import de.letzgo.stashy.data.tools.RateMeImageMediaKind
import de.letzgo.stashy.data.tools.RateMeItem
import de.letzgo.stashy.data.tools.RateMeMode
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.tools.rateme.RateMePreviewVideo
import de.letzgo.stashy.ui.tools.rateme.RateMeViewModel
import kotlinx.coroutines.delay

/**
 * iOS: `TVRateMeView` — unrated scenes or images one at a time (stashy+, under Discover). The
 * queue, the themes and the rating come from the phone's [RateMeViewModel]; as on Apple TV only the
 * fixed themes are offered, and there is no delete.
 */
class TvRateMeRoute : TvRoute {
    override val key = "rateMe.${System.nanoTime()}"
    override val focus = TvFocusMemory()
    private val model = RateMeViewModel()

    @Composable
    override fun Content() = TvPlusGate {
        LaunchedEffect(Unit) { model.onAppear() }
        val requester = remember { FocusRequester() }
        var headerHasFocus by remember { mutableStateOf(false) }
        val item = model.item
        val stage = when {
            item != null -> "item"
            model.isLoading -> null
            else -> "empty"
        }
        TvStageFocus(focus, requester, stage) { headerHasFocus }
        Column(
            Modifier.fillMaxSize().background(TvColors.background).padding(start = pt(60), end = pt(60), top = pt(40)),
            verticalArrangement = Arrangement.spacedBy(pt(40)),
        ) {
            Header(Modifier.onFocusChanged { headerHasFocus = it.hasFocus }, if (stage == "empty") requester else null)
            when {
                item != null -> Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(pt(60))) {
                    TvRateMeMedia(item, Modifier.weight(0.62f).aspectRatio(16f / 9f).clip(RoundedCornerShape(pt(16))).alpha(if (model.isSubmitting) 0.85f else 1f))
                    SidePanel(item, requester, Modifier.weight(0.38f))
                }
                model.isLoading -> TvLoading(tr(R.string.loading))
                else -> Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                    TvEmpty(model.mode.tvIcon, tr(R.string.nothing_to_rate), onRetry = null)
                    Text(
                        model.errorMessage
                            ?: tr(if (model.mode == RateMeMode.Scenes) R.string.hint_all_scenes_already_have_rating else R.string.hint_all_images_already_have_rating),
                        style = TvType.body, color = TvColors.secondary, textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }

    @Composable
    private fun Header(modifier: Modifier, requester: FocusRequester?) {
        Row(modifier.fillMaxWidth(), Arrangement.spacedBy(pt(24)), Alignment.CenterVertically) {
            Text("RateMe", style = TvType.largeTitle, color = Color.White)
            model.remainingHint?.takeIf { model.item != null }?.let {
                Text(tr(R.string.arg_unrated, it), style = TvType.headline, color = TvColors.secondary, maxLines = 1)
            }
            Spacer(Modifier.weight(1f))
            val modes = model.availableModes
            val first = if (requester != null) Modifier.focusRequester(requester) else Modifier
            if (modes.size > 1) TvPickerButton(
                tr(R.string.action_rate), model.mode.tvIcon, modes.map { TvOption(it, it.label) }, model.mode, model::selectMode,
                Modifier.tvFocusMemory(focus, "mode").then(first),
            )
            if (model.mode == RateMeMode.Images) TvPickerButton(
                tr(R.string.media), TvIcons.photoStack, RateMeImageMediaKind.entries.map { TvOption(it, it.tvLabel) },
                model.imageMediaKind, model::selectImageMediaKind, Modifier.tvFocusMemory(focus, "media"),
            )
            TvPickerButton(
                tr(R.string.theme), TvIcons.filter, model.availableFixedThemes.map { TvOption(it, it.label) }, model.theme, model::selectThemeAsync,
                Modifier.tvFocusMemory(focus, "theme").then(if (modes.size > 1) Modifier else first),
            )
        }
    }

    @Composable
    private fun SidePanel(item: RateMeItem, requester: FocusRequester, modifier: Modifier) {
        Column(modifier.verticalScroll(rememberScrollState()).padding(pt(12)), verticalArrangement = Arrangement.spacedBy(pt(28))) {
            Column(verticalArrangement = Arrangement.spacedBy(pt(8))) {
                Text(item.title, style = TvType.title2, color = Color.White, maxLines = 3, overflow = TextOverflow.Ellipsis)
                item.performerNames?.let { Text(it, style = TvType.headline, color = TvColors.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis) }
            }
            model.errorMessage?.let { Text(it, style = TvType.callout, color = TvColors.red) }
            Stars(requester)
            Column(verticalArrangement = Arrangement.spacedBy(pt(20))) {
                TvToolButton(TvIcons.heartCircle, "${item.oCounter}", Modifier.tvFocusMemory(focus, "o")) {
                    if (!model.isIncrementingO) model.incrementOCounterAsync()
                }
                TvToolButton(TvIcons.forwardEnd, tr(R.string.action_skip), Modifier.tvFocusMemory(focus, "skip")) { if (!isBusy) model.skipAsync() }
                val image = item.openableImage
                when {
                    item.mode == RateMeMode.Scenes -> TvToolButton(TvIcons.play, tr(R.string.watch), Modifier.tvFocusMemory(focus, "open")) {
                        TvNav.push(TvSceneDetailRoute(item.id))
                    }
                    // The TV image viewer shows stills only.
                    image != null && !item.isVideo -> TvToolButton(TvIcons.photo, tr(R.string.action_open), Modifier.tvFocusMemory(focus, "open")) {
                        TvNav.push(TvImageViewerRoute(image.id, item.title, { listOf(image) }, {}, { false }))
                    }
                }
            }
        }
    }

    /** Never disabled while a rating is written: a disabled button drops the focus. */
    private val isBusy get() = model.isSubmitting || model.isLoading

    /** Five stars: focus previews the rating, Select writes it. */
    @Composable
    private fun Stars(requester: FocusRequester) {
        var focusedStar by remember { mutableStateOf<Int?>(null) }
        Column(verticalArrangement = Arrangement.spacedBy(pt(12))) {
            Text(tr(R.string.rating).uppercase(), style = TvType.caption, color = TvColors.secondary)
            Row(horizontalArrangement = Arrangement.spacedBy(pt(16))) {
                (1..5).forEach { star ->
                    val filled = TvRateMe.isStarFilled(star, model.draftRating100, focusedStar)
                    TvCardButton(
                        { if (!isBusy) model.submitRatingAsync(star * 20) },
                        Modifier.weight(1f).aspectRatio(1f)
                            .onFocusChanged { if (it.isFocused) focusedStar = star else if (focusedStar == star) focusedStar = null }
                            .tvFocusMemory(focus, "star.$star")
                            .then(if (star == 3) Modifier.focusRequester(requester) else Modifier),
                    ) {
                        Box(Modifier.fillMaxSize().background(Color.White.copy(alpha = 0.08f)), contentAlignment = Alignment.Center) {
                            Icon(
                                if (filled) TvIcons.star else TvIcons.starOutline, TvFormat.ratingLabel(star * 20),
                                Modifier.size(pt(52)), tint = if (filled) TvColors.tint else TvColors.secondary,
                            )
                        }
                    }
                }
            }
        }
    }
}

private val RateMeMode.tvIcon get() = if (this == RateMeMode.Scenes) TvIcons.stackFilm else TvIcons.photoStack

private val RateMeImageMediaKind.tvLabel
    get() = tr(
        when (this) {
            RateMeImageMediaKind.All -> R.string.any_media
            RateMeImageMediaKind.StillImage -> R.string.images
            RateMeImageMediaKind.Video -> R.string.videos
        },
    )

/** iOS: `TVRateMeMedia` — large still with the muted preview (scenes, image videos) faded in on top. */
@Composable
private fun TvRateMeMedia(item: RateMeItem, modifier: Modifier) {
    Box(modifier.background(Color.Black)) {
        val still = if (item.mode == RateMeMode.Images && !item.isVideo) item.openableImage?.imageURL ?: item.thumbnailURL else item.thumbnailURL
        TvImage(still, Modifier.fillMaxSize(), item.mode.tvIcon, placeholderColor = Color.Black, contentScale = ContentScale.Fit, iconSize = pt(96))
        val url = item.playbackURL
        if (url != null) key(item.id) {
            var started by remember { mutableStateOf(false) }
            var hasFrame by remember { mutableStateOf(false) }
            LaunchedEffect(Unit) { delay(350); started = true }
            val alpha by animateFloatAsState(if (hasFrame) 1f else 0f, label = "preview")
            if (started) RateMePreviewVideo(url, Modifier.fillMaxSize().alpha(alpha)) { hasFrame = true }
        }
    }
}
