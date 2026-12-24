package de.letzgo.stashy.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Icon
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import de.letzgo.stashy.R
import de.letzgo.stashy.data.Performer
import de.letzgo.stashy.data.tools.MatchBracket
import de.letzgo.stashy.data.tools.MatchDuelMode
import de.letzgo.stashy.data.tools.MatchElo
import de.letzgo.stashy.data.tools.MatchRepository
import de.letzgo.stashy.data.tools.MatchVoteSide
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.tools.match.MatchViewModel

/**
 * iOS: `TVMatchView` — performer duels with every phone mode (1 vs. 1, 32:1, Rise, Legend), the
 * charts and the gender pool (stashy+, under Discover). All game logic is the phone's
 * [MatchViewModel]. It is never cancelled when the page closes: a vote writes two performers.
 */
class TvMatchRoute : TvRoute {
    override val key = "match.${System.nanoTime()}"
    override val focus = TvFocusMemory()
    private val model = MatchViewModel()
    private val chartsState = LazyGridState()

    @Composable
    override fun Content() = TvPlusGate {
        LaunchedEffect(Unit) { model.onAppear() }
        val requester = remember { FocusRequester() }
        var headerHasFocus by remember { mutableStateOf(false) }
        val stage = TvMatchStage.of(
            isBattle = model.section == MatchViewModel.Section.Battle,
            hasVictor = model.climbVictory != null,
            needsStarter = model.needsPlacementStarterSelection,
            hasStarters = model.placementStarters.isNotEmpty(),
            bracketFinished = model.duelMode == MatchDuelMode.Bracket && model.bracket?.isFinished == true,
            bracketSaved = model.bracketIsApplied,
            hasPair = model.left != null && model.right != null,
            isLoading = model.isLoadingPair || model.isLoadingPlacementStarters || model.isLoadingBracketResults || model.isApplyingBracket,
        )
        TvStageFocus(focus, requester, stage.takeIf { it != TvMatchStage.Loading }) { headerHasFocus }
        Column(Modifier.fillMaxSize().background(TvColors.background).padding(top = pt(40)), verticalArrangement = Arrangement.spacedBy(pt(24))) {
            Header(Modifier.onFocusChanged { headerHasFocus = it.hasFocus }, requester.takeIf { stage == TvMatchStage.Other })
            model.errorMessage?.let { Text(it, Modifier.padding(horizontal = pt(60)), style = TvType.callout, color = TvColors.red, maxLines = 3) }
            when (model.section) {
                MatchViewModel.Section.Battle -> Column(
                    Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = pt(60), end = pt(60), top = pt(8), bottom = pt(60)),
                ) { Battle(requester, stage) }
                MatchViewModel.Section.Leaderboard -> Charts()
                MatchViewModel.Section.Settings -> Pool()
            }
        }
    }

    // MARK: Header

    @Composable
    private fun Header(modifier: Modifier, requester: FocusRequester?) {
        Row(modifier.fillMaxWidth().padding(horizontal = pt(60)), Arrangement.spacedBy(pt(24)), Alignment.CenterVertically) {
            Text(tr(R.string.match), style = TvType.largeTitle, color = Color.White)
            Text(
                statusLine().orEmpty(), Modifier.weight(1f), style = TvType.headline, color = TvColors.secondary,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            if (model.section == MatchViewModel.Section.Battle) TvPickerButton(
                tr(R.string.mode), TvIcons.flame, MatchDuelMode.entries.map { TvOption(it, it.label) }, model.duelMode, model::selectDuelMode,
                Modifier.tvFocusMemory(focus, "mode"),
            )
            TvPickerButton(
                tr(R.string.section), TvIcons.gridGroup, MatchViewModel.Section.entries.map { TvOption(it, it.title) }, model.section, model::selectSection,
                Modifier.tvFocusMemory(focus, "section").then(if (requester != null) Modifier.focusRequester(requester) else Modifier),
            )
        }
    }

    /** Pool size and the running ladder, next to the title. */
    private fun statusLine(): String? = when (model.section) {
        MatchViewModel.Section.Leaderboard -> model.leaderboardTotalCount.takeIf { it > 0 }?.let { tr(R.string.arg_count_performers, it) }
        MatchViewModel.Section.Settings -> null
        MatchViewModel.Section.Battle -> buildList {
            add(model.duelMode.label)
            if (model.duelMode == MatchDuelMode.Bracket) model.bracketStatusLine?.let(::add)
            else {
                if (model.poolCount > 0) add(tr(R.string.arg_in_pool, model.poolCount))
                if (model.duelMode != MatchDuelMode.HeadToHead && (model.climbChampion != null || model.climbFalling)) {
                    add(if (model.climbFalling) tr(R.string.falling) else tr(R.string.arg_wins, model.climbWins))
                }
            }
        }.joinToString(" · ")
    }

    // MARK: Game

    @Composable
    private fun Battle(requester: FocusRequester, stage: TvMatchStage) {
        val l = model.left
        val r = model.right
        val victor = model.climbVictory
        when {
            victor != null -> Victory(victor, requester)
            model.needsPlacementStarterSelection -> Starters(requester)
            model.duelMode == MatchDuelMode.Bracket && model.bracket?.isFinished == true -> BracketResults(requester, stage)
            l != null && r != null -> Column(verticalArrangement = Arrangement.spacedBy(pt(32))) {
                Row(horizontalArrangement = Arrangement.spacedBy(pt(48))) {
                    Side(l, model.rankLeft, model.duelFeedback?.left, true, Modifier.weight(1f), requester)
                    Side(r, model.rankRight, model.duelFeedback?.right, false, Modifier.weight(1f), null)
                }
                DuelActions()
            }
            model.isLoadingPair -> TvLoading(tr(R.string.loading_pair))
        }
    }

    @Composable
    private fun Side(performer: Performer, rank: Int?, feedback: MatchVoteSide?, isLeft: Boolean, modifier: Modifier, requester: FocusRequester?) {
        val side = if (isLeft) "left" else "right"
        Column(modifier, verticalArrangement = Arrangement.spacedBy(pt(20))) {
            // Never disabled while a vote is written: a disabled button drops the focus.
            TvCardButton(
                { if (!model.isSubmitting && !model.isLoadingPair) model.chooseAsync(isLeft) },
                Modifier.fillMaxWidth().height(pt(520)).tvFocusMemory(focus, side).then(if (requester != null) Modifier.focusRequester(requester) else Modifier),
                radius = pt(16), focusedScale = 1.03f,
            ) { BattleCard(performer, rank, feedback) }
            TvToolButton(TvIcons.person, tr(R.string.profile), Modifier.tvFocusMemory(focus, "profile.$side")) { openPerformer(performer.id, performer.name) }
        }
    }

    private fun openPerformer(id: String, name: String) = TvNav.push(TvPerformerDetailRoute(id, name))

    /** The same set per mode as on the phone (32:1: Undo). */
    @Composable
    private fun DuelActions() {
        Row(horizontalArrangement = Arrangement.spacedBy(pt(24))) {
            when (model.duelMode) {
                MatchDuelMode.Bracket -> Action(TvIcons.undo, R.string.action_undo, "undo") { model.undoBracketPick() }
                MatchDuelMode.Champion -> {
                    Action(TvIcons.stop, R.string.action_stop, "stop") { model.startNewClimbRun() }
                    Action(TvIcons.shuffle, R.string.new_pair, "newPair") { if (!model.isLoadingPair) model.newPair() }
                }
                MatchDuelMode.HeadToHead -> {
                    Action(TvIcons.draw, R.string.draw, "draw") { model.skipDrawAsync() }
                    Action(TvIcons.shuffle, R.string.new_pair, "newPair") { if (!model.isLoadingPair) model.newPair() }
                }
                MatchDuelMode.Placement -> {
                    Action(TvIcons.draw, R.string.draw, "draw") { model.skipDrawAsync() }
                    Action(TvIcons.stop, R.string.action_stop, "stop") { model.startNewClimbRun() }
                }
            }
        }
    }

    @Composable
    private fun Action(icon: androidx.compose.ui.graphics.vector.ImageVector, title: Int, id: String, requester: FocusRequester? = null, action: () -> Unit) {
        TvToolButton(icon, tr(title), Modifier.tvFocusMemory(focus, id).then(if (requester != null) Modifier.focusRequester(requester) else Modifier)) {
            if (!model.isSubmitting) action()
        }
    }

    @Composable
    private fun Victory(victor: Performer, requester: FocusRequester) {
        Row(horizontalArrangement = Arrangement.spacedBy(pt(48)), verticalAlignment = Alignment.CenterVertically) {
            MatchPhoto(victor, null, Modifier.size(pt(300), pt(400)).clip(RoundedCornerShape(pt(16))))
            Column(verticalArrangement = Arrangement.spacedBy(pt(20))) {
                Text(tr(R.string.legend_2), style = TvType.largeTitle, color = Color.White)
                Text(victor.name, style = TvType.title2, color = Color.White)
                Text(tr(R.string.hint_arg_wins_cleared_ladder, model.climbWins), style = TvType.headline, color = TvColors.secondary)
                Action(TvIcons.retry, R.string.new_run, "newRun", requester) { model.startNewClimbRun() }
            }
        }
    }

    @Composable
    private fun Starters(requester: FocusRequester) {
        val starters = model.placementStarters
        when {
            starters.isEmpty() && model.isLoadingPlacementStarters -> TvLoading(tr(R.string.loading_starters))
            starters.isEmpty() -> TvEmpty(TvIcons.person, tr(R.string.empty_starters), onRetry = null)
            else -> Column(verticalArrangement = Arrangement.spacedBy(pt(28))) {
                Text(tr(R.string.hint_pick_performer_to_start_rise), style = TvType.headline, color = TvColors.secondary)
                Row(horizontalArrangement = Arrangement.spacedBy(pt(32))) {
                    starters.forEachIndexed { index, p ->
                        Column(Modifier.weight(1f, fill = false).widthIn(max = pt(240)), verticalArrangement = Arrangement.spacedBy(pt(14))) {
                            TvCardButton(
                                { model.pickPlacementStarter(p) },
                                Modifier.fillMaxWidth().height(pt(320)).tvFocusMemory(focus, "starter.${p.id}")
                                    .then(if (index == 0) Modifier.focusRequester(requester) else Modifier),
                            ) { MatchPhoto(p, null, Modifier.fillMaxSize()) }
                            Text(p.name, style = TvType.headline, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(tr(R.string.rating_arg, MatchElo.rating(p)), style = TvType.caption, color = TvColors.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: 32:1 results

    @Composable
    private fun BracketResults(requester: FocusRequester, stage: TvMatchStage) {
        var confirmEnd by remember { mutableStateOf(false) }
        Column(verticalArrangement = Arrangement.spacedBy(pt(28))) {
            val champion = model.bracket?.let { b -> b.championId?.let(b::entrant) }
            if (champion != null) Row(horizontalArrangement = Arrangement.spacedBy(pt(40)), verticalAlignment = Alignment.CenterVertically) {
                MatchPhoto(champion, null, Modifier.size(pt(240), pt(320)).clip(RoundedCornerShape(pt(16))))
                Column(verticalArrangement = Arrangement.spacedBy(pt(12))) {
                    Text(tr(R.string.champion), style = TvType.headline, color = TvColors.secondary)
                    Text(champion.name, style = TvType.largeTitle, color = Color.White)
                }
            }
            when (stage) {
                TvMatchStage.Saved -> Action(TvIcons.retry, R.string.new_tournament, "newTournament", requester) { model.newBracket() }
                TvMatchStage.SaveFailed -> {
                    Row(horizontalArrangement = Arrangement.spacedBy(pt(24))) {
                        Action(TvIcons.retry, R.string.action_retry, "retry", requester) { model.retryBracketSave() }
                        Action(TvIcons.stop, R.string.end, "end") { confirmEnd = true }
                    }
                    Text(tr(R.string.hint_ratings_that_were_not_saved), style = TvType.callout, color = TvColors.secondary)
                }
                else -> if (model.bracketProposals.isNotEmpty()) Text(
                    tr(R.string.saving_ratings_arg_arg, model.bracketAppliedCount, model.bracketProposals.size), style = TvType.headline, color = TvColors.secondary,
                )
            }
            if (model.isLoadingBracketResults && model.bracketProposals.isEmpty()) TvLoading(tr(R.string.calculating_ratings_menu))
            // Focusable rows, unlike on Apple TV: without them the remote could not scroll the list.
            model.bracketProposals.chunked(PROPOSAL_COLUMNS).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(pt(32))) {
                    row.forEach { p ->
                        TvCardButton({ openPerformer(p.id, p.name) }, Modifier.weight(1f).tvFocusMemory(focus, "proposal.${p.id}"), focusedScale = 1.04f) { ProposalRow(p) }
                    }
                    repeat(PROPOSAL_COLUMNS - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
        if (confirmEnd) TvConfirmDialog(tr(R.string.confirm_end_tournament), tr(R.string.end_tournament), { model.newBracket() }) { confirmEnd = false }
    }

    @Composable
    private fun ProposalRow(p: MatchBracket.Proposal) {
        Row(Modifier.fillMaxWidth().background(CARD).padding(pt(16)), Arrangement.spacedBy(pt(16)), Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(p.name, style = TvType.headline, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(p.tier.label, style = TvType.caption, color = TvColors.secondary, maxLines = 1)
            }
            Text("${p.oldRating} → ${p.newRating}", style = TvType.body, color = TvColors.secondary)
            Text(TvFormat.signed(p.delta), style = TvType.body.copy(fontWeight = FontWeight.Bold), color = deltaColor(p.delta))
        }
    }

    // MARK: Charts

    @Composable
    private fun Charts() {
        val list = model.leaderboard
        when {
            list.isEmpty() && model.isLoadingBoard -> TvLoading(tr(R.string.loading_charts))
            list.isEmpty() -> TvEmpty(TvIcons.person, tr(R.string.empty_performers), onRetry = null)
            else -> LazyVerticalGrid(
                GridCells.Adaptive(pt(520)), Modifier.fillMaxSize(), chartsState,
                contentPadding = PaddingValues(start = pt(60), end = pt(60), top = pt(12), bottom = pt(60)),
                horizontalArrangement = Arrangement.spacedBy(pt(40)), verticalArrangement = Arrangement.spacedBy(pt(32)),
            ) {
                itemsIndexed(list, key = { _, p -> p.id }) { index, p ->
                    if (index >= list.size - 6) LaunchedEffect(list.size) { model.loadMoreLeaderboardAsync() }
                    TvCardButton({ openPerformer(p.id, p.name) }, Modifier.fillMaxWidth().height(pt(200)).tvFocusMemory(focus, "chart.${p.id}"), focusedScale = 1.04f) {
                        ChartRow(p, index + 1)
                    }
                }
            }
        }
    }

    @Composable
    private fun ChartRow(p: Performer, place: Int) {
        val s = remember(p) { MatchElo.stats(p) }
        Row(Modifier.fillMaxSize().background(CARD)) {
            MatchPhoto(p, place, Modifier.width(pt(150)).fillMaxHeight())
            Column(Modifier.weight(1f).padding(pt(20)), verticalArrangement = Arrangement.spacedBy(pt(10))) {
                Text(p.name, style = TvType.headline, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                    listOf(
                        tr(R.string.rating) to MatchElo.rating(p), tr(R.string.duels) to s.totalMatches,
                        "W" to s.wins, "L" to s.losses, "D" to s.draws,
                    ).forEach { (label, value) ->
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(label.uppercase(), style = TvType.caption2, color = TvColors.secondary, maxLines = 1)
                            Text("$value", style = TvType.title3.copy(fontWeight = FontWeight.Bold), color = Color.White, maxLines = 1)
                        }
                    }
                }
                val streaks = listOfNotNull(
                    s.currentStreak.takeIf { it != 0 }?.let { tr(R.string.current_arg_arg, if (it > 0) "+" else "", it) },
                    s.bestStreak.takeIf { it > 0 }?.let { tr(R.string.best_plus_arg, it) },
                    s.worstStreak.takeIf { it < 0 }?.let { tr(R.string.worst_arg, it) },
                )
                if (streaks.isNotEmpty()) Text(streaks.joinToString(" · "), style = TvType.caption, color = TvColors.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }

    // MARK: Settings

    @Composable
    private fun Pool() {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = pt(60), end = pt(60), bottom = pt(60))) {
            TvSectionHeader(tr(R.string.genders_in_pool))
            Column(Modifier.widthIn(max = pt(900)), verticalArrangement = Arrangement.spacedBy(pt(12))) {
                MatchRepository.genderRows.forEach { (code, label) ->
                    TvToggleRow(label, code in model.selectedGenders, { model.toggleGender(code) }, Modifier.tvFocusMemory(focus, "gender.$code"))
                }
            }
            TvSectionFooter(tr(R.string.hint_at_least_one_gender_stays))
        }
    }
}

private const val PROPOSAL_COLUMNS = 3
private val CARD = Color.White.copy(alpha = 0.08f)

private fun deltaColor(delta: Int) = if (delta > 0) TvColors.green else if (delta < 0) TvColors.red else TvColors.secondary

/** iOS: `TVMatchBattleCard` — photo beside the phone card's 3×2 facts; the vote result lies on top. */
@Composable
private fun BattleCard(performer: Performer, rank: Int?, feedback: MatchVoteSide?) {
    Box(Modifier.fillMaxSize().background(CARD)) {
        Row(Modifier.fillMaxSize()) {
            MatchPhoto(performer, rank, Modifier.width(pt(390)).fillMaxHeight())
            Column(Modifier.weight(1f).padding(pt(28)), verticalArrangement = Arrangement.spacedBy(pt(24))) {
                Text(performer.name, style = TvType.title3.copy(fontWeight = FontWeight.Bold), color = Color.White, maxLines = 3, overflow = TextOverflow.Ellipsis)
                remember(performer) { MatchElo.battleInfoRows(performer) }.chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(pt(16))) {
                        pair.forEach { (label, value) ->
                            Column(Modifier.weight(1f)) {
                                Text(label, style = TvType.caption2, color = TvColors.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(value, style = TvType.body.copy(fontWeight = FontWeight.SemiBold), color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        }
        if (feedback != null) {
            val tint = if (feedback.delta100 == 0) Color.Gray.copy(alpha = 0.6f) else deltaColor(feedback.delta100).copy(alpha = 0.6f)
            Column(Modifier.fillMaxSize().background(tint), Arrangement.Center, Alignment.CenterHorizontally) {
                Text(TvFormat.signed(feedback.delta100), style = TvType.largeTitle.copy(fontSize = 48.sp, fontWeight = FontWeight.ExtraBold), color = Color.White)
                Text(tr(R.string.score).uppercase(), style = TvType.caption.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
                Text("${feedback.rating100After}", style = TvType.largeTitle, color = Color.White)
            }
        }
    }
}

/** iOS: `TVMatchPhoto` — cropped from the top, where the faces are, with the `#rank` pill. */
@Composable
private fun MatchPhoto(performer: Performer, rank: Int?, modifier: Modifier) {
    val url = remember(performer.id, performer.imagePath) { MatchRepository.thumbnailURL(performer) }
    Box(modifier.background(TvColors.placeholder)) {
        var failed by remember(url) { mutableStateOf(url == null) }
        if (failed) Icon(TvIcons.person, null, Modifier.align(Alignment.Center).size(pt(80)), tint = TvColors.secondary)
        else AsyncImage(url, null, Modifier.fillMaxSize(), alignment = Alignment.TopCenter, contentScale = ContentScale.Crop, onError = { failed = true })
        if (rank != null) Text(
            "#$rank",
            Modifier.padding(pt(12)).background(Color.Black.copy(alpha = 0.6f), CircleShape).padding(horizontal = pt(14), vertical = pt(6)),
            style = TvType.caption.copy(fontWeight = FontWeight.Bold), color = Color.White,
        )
    }
}
