package de.letzgo.stashy.tv

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.detail.detailToast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * iOS: `TVEntityRating` and the header actions of `TVPerformerDetailView` / `TVStudioDetailView`:
 * favourite and rating, set at once and taken back when the server refuses. Shown from the first
 * frame; without a loaded item ([isLoaded]) they do nothing.
 */
class TvEntityActions(
    private val scope: CoroutineScope,
    val isLoaded: () -> Boolean,
    val favorite: () -> Boolean,
    val rating100: () -> Int?,
    private val applyFavorite: (Boolean) -> Unit,
    private val applyRating: (Int?) -> Unit,
    private val saveFavorite: suspend (Boolean) -> Boolean,
    private val saveRating: suspend (Int?) -> Boolean,
) {
    private var isUpdatingFavorite = false
    private var ratingTicket = 0

    fun toggleFavorite() {
        if (!isLoaded() || isUpdatingFavorite) return
        isUpdatingFavorite = true
        val next = !favorite()
        applyFavorite(next)
        scope.launch {
            if (!saveFavorite(next)) { applyFavorite(!next); detailToast(tr(R.string.error_update_favorite)) }
            isUpdatingFavorite = false
        }
    }

    fun setRating(value: Int?) {
        if (!isLoaded()) return
        val previous = rating100()
        val ticket = ++ratingTicket
        applyRating(value)
        scope.launch {
            // Only the latest choice may be taken back.
            if (!saveRating(value) && ticket == ratingTicket) { applyRating(previous); detailToast(tr(R.string.error_update_rating)) }
        }
    }
}

/** The two header buttons; [first] marks the favourite button as the page's focus anchor. */
@Composable
fun TvEntityActionButtons(actions: TvEntityActions, memory: TvFocusMemory, first: Modifier = Modifier) {
    var rating by remember { mutableStateOf(false) }
    val isFavorite = actions.favorite()
    TvChromeButton(
        if (isFavorite) TvIcons.heart else TvIcons.heartOutline, tr(if (isFavorite) R.string.favourite else R.string.action_add_favorite),
        actions::toggleFavorite, first.tvFocusMemory(memory, "favorite"),
    )
    TvChromeButton(
        TvIcons.star, TvFormat.ratingLabel(actions.rating100()),
        { if (actions.isLoaded()) rating = true }, Modifier.tvFocusMemory(memory, "rating"),
    )
    if (rating) TvOptionDialog(tr(R.string.rating), tvRatingOptions(), TvFormat.stars(actions.rating100()), { stars -> actions.setRating((stars * 20).takeIf { it > 0 }) }, { rating = false })
}

/** 5…0 stars; 0 removes the rating. */
fun tvRatingOptions(): List<TvOption<Int>> = (5 downTo 0).map { TvOption(it, if (it == 0) tr(R.string.empty_rating) else "★".repeat(it)) }
