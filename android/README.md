# stashy for Android

Kotlin/Compose port of the iOS app (same recipe as stede: a parallel native app that mirrors
the iOS code file by file, no KMP). The Stash server is the shared backend; the `.graphql`
documents in `../graphql` are shared 1:1 (wired in as an assets source dir and loaded at
runtime with their fragments, like `GraphQLQueries` on iOS).

**Goal: behave and look as close to the iOS app as possible.** Same tabs, same order, same
labels (the same localization keys as iOS, `tr(R.string.…)`), same defaults, same UserDefaults key strings (`Prefs`), same
layouts and spacing (`Tokens` = iOS `DesignTokens`, `IosTypography` = Dynamic Type sizes).
When porting a screen, read the Swift view first and mirror its structure; name the iOS
counterpart in the KDoc (`/** iOS: SceneCardView … */`).

## Build

```bash
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
./gradlew assembleSideloadDebug   # APK under ~/Library/Caches/stashy-android/<hash>/app/outputs/apk/sideload/debug/
./gradlew testSideloadDebugUnitTest
./gradlew testSideloadDebugUnitTest --tests 'de.letzgo.stashy.data.FiltersTest'   # one test class
```

Every task names a flavor (`sideload` or `play`, see "Distribution flavors" below): the plain
`assembleDebug` builds both, and `testDebugUnitTest` does not exist.

Build output lives outside iCloud (`~/Library/Caches/stashy-android/<checkout hash>`), one
directory per checkout so git worktrees don't collide.

Debug server for the emulator: put into `android/local.properties` (never committed)

```
stashy.debug.server=https://stashytest.gole.tz
stashy.debug.apiKey=…
```

The debug build then starts connected (`ServerConfigManager.seedDebugServer`).

## Layout (`app/src/main/java/de/letzgo/stashy/`)

| Android | iOS |
|---|---|
| `data/Prefs.kt` (`Prefs`, `Secrets`) | UserDefaults, `KeychainManager` |
| `data/ServerConfig.kt`, `ServerConnection.kt` | `ServerConfig`, `ServerConfigManager`, `StashConnectionProbe`, `LoginAuthHelper` |
| `data/Net.kt` (`Net.client`, `Net.signed`, `LocalHosts`) | `StashSessionFactory`, `StashTrustDelegate`, `signedURL` |
| `data/GraphQL.kt` (`GraphQL`, `GraphQLQueries`) | `GraphQLClient`, `GraphQLQueries` |
| `data/ServerAccess.kt` (`ServerAccess`, `AccountRights`) | `ServerAccess`: role of the account on a Stasharr server (see below) |
| `data/SceneParts.kt` (`ScenePart`, `Scene.filePart`, `FileClip`), `data/SceneDeletion.kt` | `ScenePart`; `deleteSceneWithFiles` |
| `data/Models.kt` | models in `StashDBViewModel.swift` |
| `data/Repositories.kt` (`FindFilter`, `findPage`) | `stashy/Repositories`, `StashDBViewModel` fetches |
| `data/Plus.kt` (`StashyPlus.isUnlocked`) | `StashyPlusManager` |
| `data/Downloads.kt`, `data/tools/DownloadsStore.kt`, `DownloadsEngine.kt`, `DownloadsFetch.kt` | `DownloadManager`: one folder and index per server (older downloads go to the server active at the first start), index written atomically with a backup copy, unfinished files resumed with `Range`; pending jobs never store the API key |
| `ui/Theme.kt` (`Appearance`, `Theme.palette`, `Tokens`, `StashyColors`) | `AppearanceManager`, `Color.app*`, `DesignTokens` |
| `ui/Chrome.kt` (`stashyGlass`, `GlassIconButton`, `GlassCapsule`, `GlassBadge`, `ChromeChip`, `SectionHeader`, `BackPill`) | `SharedChromeComponents`, `StashyTopNavStrip`, chrome |
| `ui/Icons.kt` (`SF.*`) | SF Symbols — add mappings there |
| `ui/Nav.kt` (`Nav`, `Screen`, `MainTab`, `CatalogTab`) | `TabManager`, `NavigationCoordinator` |
| `ui/AppShell.kt` | `MainTabView` (floating glass tab bar + search circle) |
| `data/DeepLink.kt` (parser, tested), `ui/DeepLinkRouter.kt` | `StashyDeepLink`, `StashyDeepLinkRouter` (`StashyDeepLink.swift`) |
| `ui/Paging.kt` (`PagedList`) | infinite-scroll pattern of the list views |
| `ui/catalog/` (`CatalogController`, `CatalogScaffold`, `CatalogTopActions`, `CatalogFilterFab`) | `CatalogsView`, `ScenesView`, `PerformersView` …, `CatalogChrome`, `FloatingCatalogBar` |
| `ui/filter/` (`CatalogFilterSortSheet`, `FilterCriteriaEditor`, `FilterPickerOptionsStore`) | `ListCatalogFilterSortSheets`, `Filters/FilterCriteriaEditorView`, `FilterPickerOptionsStore` |
| `data/FilterMapper.kt`, `FilterFields.kt`, `Filters.kt`, `Sorting.kt` | `FilterMapper`, `FilterFieldCatalog`, `FilterCriteriaDocument`, `*SortOption`, presets |
| `data/CatalogPrefs.kt`, `CatalogRepositories.kt`, `SavedFilters.kt` | catalog facade over `TabManager` (sorts, default filters, card columns), list fetches, `SavedFiltersStore` (iOS `viewModel.savedFilters`, shared by catalogs, dashboard and Settings) |
| `ui/NativeCards.kt` (`NativeCard`, `NativeMediaLabel`), `ui/components/` (`SceneCard`, `EntityCards.kt`) | `SceneCardView`, `PerformerCardView`, `StudioCardView`, `TagCardView`, `GalleryCardView`, `GroupCardView`, `ImageThumbnailCard`, `MarkerCardView` |
| `ui/home/` | `HomeView` (dashboard); the Last Played row has a line under each card (relative time + "···": Mark as Finished, Remove from Last Played). Rows the user built from a saved filter or a sort are `HomeRowType.CustomFilter` (`filterMode` + `filterId` or `sortRaw`, same JSON as iOS), added in `ui/settings/DashboardAddRowSheet.kt`, cached per `HomeRowConfig.storeKey` and loaded by `DashboardStore.loadCustomRowIfNeeded`; retired rows (`isRetired`) go once they are switched off. `HomeHeroPreview.kt` is Hero Autoplay (`dashboardHeroAutoplay`) |
| `data/LastPlayedHidden.kt` | local "Remove from Last Played" hide (`last_played_hidden_<serverID>`, JSON sceneId → epoch seconds, max 500; pure `LastPlayedHiddenLogic`, tested) + `SceneMarkAsFinished` |
| `ui/scene/` | `SceneDetailView`, `SceneDetail/` (`SceneAiSubtitles` = AI half of `ScenePlayerExtrasController`); cover "Mark as Finished" beside "Start from beginning" and the play-count pill menu (Mark as Finished / Remove from Last Played) |
| `ui/player/ai/` | `stashy/Subtitles/` (`LiveTranscriber`, `CaptionTranslator`, `TranscodeAudioSource`, pure `CaptionTimeline`), `SubtitleTargetLanguage`, `SceneTeleprompterMode` |
| `ui/detail/` | Performer/Studio/Tag/Gallery/Group detail; `EditGroupSheet.kt` with `data/GroupEditing.kt` (update input and duration text, tested) = `EditGroupSheet` |
| `data/SubStudios.kt`, `data/StudioCounts.kt`, `ui/filter/SubStudioOptions.kt` | `StudioCountsStore` sub-studio options: two global switches, "Hide sub-studios" (`studios_hide_sub_studios`, Studios list adds `parents IS_NULL` unless searching or `parents` is set; turning it on also turns on the other) and "Include sub-studio content" (`studio_counts_include_sub_studios`: a studio's page, its bulk download and the Feeds handover send `depth: -1`, cards count the sub-studios). The studio page's `LinkedCatalog` reads the depth at query time (`dynamicScope`; tags go through `scenes_filter` since `TagFilterType` has no `studios`) and every sheet there offers the second switch. Old servers get the counts query without `o_counter(depth:)` |
| `data/SubTags.kt`, `ui/filter/SubStudioOptions.kt` (`SubTagOptionsCard`) | Tag hierarchy, the counterpart of the sub-studio options: `TagHierarchyStore` switches `tags_hide_sub_tags` (Tags list adds `parent_count = 0` unless searching or `parents` / `parent_count` is set; turning it on also turns on the other) and `tags_include_sub_tag_content` (tag page, bulk scene download and Feeds handover send `depth: -1`; `findTags` / `findTag` get `…_count_all` aliases via `SubTags.withCountsAll`, cards count them, and the scene count sort fetches the whole Tags list and sorts it in the app). A tag can have several parents: "Part of X +2" on the card, one link per parent on the tag page, a multi-select "Parent Tags" picker in Edit Tag (`LibraryEvent.TagParentsChanged`). The tag page lists its direct sub-tags as the "Sub-Tags" section |
| `ui/player/` (`StashPlayer`, `VideoSurface`, `ScenePlayerSurface`, `TimeBar`, `PreviewPlayer`/`PreviewPlayerPool`, `PlaybackService`, `PlayerWindow`) | `Playback/` (AetherEngine → Media3 ExoPlayer, see below), `SubtitleController`, `SceneScrubSprites` |
| `data/SceneEditing.kt`, `data/SceneEvents.kt` | scene mutations of `StashDBViewModel`, scene `NotificationCenter` posts + `sceneLiveUpdates` (`SceneEvent.applyTo`, collected by `CatalogController` and `DashboardStore`) |
| `ui/feeds/` | `ReelsView` |
| `ui/tools/` | `ToolsView` + tools, stashy+ paywall |
| `data/TabConfigs.kt`, `data/TabManager.kt` | `TabManager` — the one store of tabs (order/visibility → Home chip strip), session/default/detail sorts, default filters, card columns, `HomeRowsConfig`, channels, Feeds modes, playback/subtitle keys; `defaultsVersion` + `lastDefaultsChange` = iOS `DefaultSortChanged` / `DefaultFilterChanged` |
| `data/Security.kt` (`PasscodeVault`, `SecurityManager`) | `SecurityManager`, Keychain PIN (`app_passcode_v1`) |
| `data/Prefs.kt` (`Secrets`, `SecretStorePolicy`, `LockMarkers`) | Keychain. API keys, passcode, TV PIN and licence key; if the Keystore cannot be read nothing is written as plain text, and a set PIN keeps the app locked ("Reset stashy" deletes the local data). Device backup carries only app settings (`res/xml/backup_rules.xml`, `data_extraction_rules.xml`) |
| `data/DashboardRepository.kt` | dashboard/search/server-task fetches of `StashDBViewModel`, `SavedFiltersCache` |
| `ui/settings/`, `ui/setup/`, `ui/search/` | `Settings/`, `ToolsServerView`, `PasscodeEntryView`, setup wizard, `UniversalSearchView` |
| `ui/settings/ServerTasks.kt`, `ui/settings/ServerTaskPages.kt`, `data/ServerTaskOptions.kt` | `ToolsServerView` (Settings › Server overview), `Settings/ServerTaskPages.swift` (folder page: `ServerFolderPickerSheet`), `Settings/ServerTaskOptions.swift` (`ServerTaskScope`: whole library, folders, one scene) |
| `tv/` | `stashyTV` |

## Stasharr

Stasharr is a Stash fork with accounts (`VIEWER`, `EDITOR`, `ADMIN`). stashy works with it like with
Stash 0.32 and offers none of its extras. Plain Stash has no roles and keeps every function.

- Detection: `{ me { role can_download } }`, asked alone (plain Stash refuses the field). The last
  answer is stored per server (`stasharr_rights_<id>`) and read again on a server switch, on return
  to the app and after a `forbidden` answer. An unknown role counts as viewer.
- What the account may not do is not shown: `ServerAccess.canEdit`, `canAdminister`,
  `canDeleteScenes`, `canDownload`, `canListFolders`. New write actions need such a gate.
- `GraphQL` checks every mutation again (`ServerAccess.allows`). A new mutation counts as
  editor; list it there when the server's `internal/api/permissions.go` says otherwise.
- Scene parts: a scene may be a stretch of its file (`Scene.part`, file seconds). `SceneParts.addTo`
  adds the field to every scene query if the server knows it. All other scene times count from the
  start of the part, the streams deliver the whole file: players set `part` and cut with `FileClip`.
  Deleting a part never deletes the file.
- Login with a password works for admins. Other accounts and two-step verification need a personal
  API key.

## Android TV (`tv/`)

Same APK, own entry: `tv/TvActivity` (Leanback launcher; `MainActivity` forwards to it when
`UiModeManager` reports a television). Mirrors `stashyTV` file by file with Compose for TV
(`androidx.tv:tv-material`): `TvMain` = `TVMainTabView` (sidebar Search · Home · Feeds · Library ·
Discover · Settings, one back stack per entry in `TvNav`, Back on a tab root focuses the sidebar), `TvDashboard`,
`TvCatalogs` (`TVCatalogGrid` + the catalogs, `TvMarkers` = `TVMarkersView`; tvOS sort labels in `TvSortLabels`),
`TvDetail` / `TvSceneDetail`, `TvImageViewer`, `TvSearch`, `TvSettings` (two-column pages,
same keys as tvOS incl. `tv_pin_*`), `TvServerSetup`, `TvPlayer` (`TVAetherPlayerView` on the
shared `StashPlayer`: D-pad seek with 10/30/60 s acceleration and sprite scrub, Down = options
panel with audio/subtitles/markers/speed), `TvChannel` (stashy+; a starting point for Feeds, no player of
its own), Feeds = `TvFeeds` (`TVFeedsView`: mode cards Scenes / Markers / Clips / Previews in the
Settings › Feeds order, the Feeds settings below them, same `TabManager` keys as iOS; shown while
`AppTab.Reels` is visible, not gated by stashy+), `TvFeedSession` (`TVFeedSession`: pages from the
phone's `FeedsQuery` / `FeedsRepository`, **one** `StashPlayer` handed from item to item and released
when the pager closes or the full player takes over — no preloading, Fire TV sticks often have one
hardware decoder), `TvFeedPlayer` (`TVFeedPlayerView`: ▲/▼ page, ◀/▶ 10 s, hold ◀/▶ scans, Select =
overlay with Play / Scene Details / O Count / rating / mute / performers / studio / modes /
Reshuffle). Channels push `TvChannelFeedRoute` (Scenes with the channel's filter and sort).
Home pauses every TV player and feed (`TvActivity.onStop`); coming back plays on what that stop
paused (`resumeAll`, like the tvOS engine), not what the user had paused, nothing under the PIN lock.
With Continuous Play the last loaded feed item waits for the next page instead of looping
(`TvFeedLogic.EndAction.AwaitPage`); a hold on ◀/▶ is told from a tap by time, not key repeats.
Home rows are chosen and ordered in Settings › Home Rows (`TvHomeRowsSettings`; the shared
`TabManager` rows with the TV's own starting set, applied once per server; Statistics, For You and
Forgotten Favorites stay stored but are not offered). Performer and studio pages have Favorite and
Rating (`TvEntityRating`). `TvImageSlideshow` starts from Images, a gallery or the image viewer
(Play/Pause key or its menu). Similar Scenes and Up Next (`TvSimilarScenes`, stashy+, its switch in
Settings › stashy+) use the server query like tvOS (`SimilarScenes.findOnServer`), not the phone's
device index. Discover (`TvDiscover`) holds the stashy+ tools Match (`TvMatch`) and RateMe
(`TvRateMe`): only the pages are the TV's, the logic is the phone's `MatchViewModel` and
`RateMeViewModel`; `TvPlusGate` closes an open tool when stashy+ ends, and `TvStageFocus` gives the
focus a new home when a page replaces the button that had it. Not on Android TV: device control and
AI Motion.
Sizes are tvOS points halved (`pt()`: 1920 pt ≙ 960 dp). Pure logic lives in `TvLogic.kt` and
`TvFeedLogic.kt` (tested).

## Conventions

- Catalog deep links (dashboard "›" headers, stats tiles, Search "Show All"): `Nav.openCatalog(tab, sort, search, noDefaultFilter)`;
  the catalog root consumes the request (`CatalogController.applyRequest`).
- External links (`stashy://scene/<id>[?t=<s>]`, `stashy://marker/<id>[?t=<s>]`, optional
  `&server=<name or URL>`; iOS/macOS the same): a VIEW intent filter on `MainActivity`
  (`singleTask`, cold start in `onCreate` whatever the saved state, each intent handled once,
  running app in `onNewIntent`; the TV path forwards no data and reuses a running `TvActivity`).
  The router runs a link once the app is unlocked, the activity resumed and the server has
  answered (`ActiveServerStatus.test()`); a cancelled run keeps the link queued. Debug builds log
  each step under the tag `StashyDeepLink`. `DeepLink.parse` reads the URL, `DeepLinkRouter` holds one waiting link and runs it from
  `AppShell` once the app is unlocked: a `server` naming another configured server switches via
  `connectServer`, then the scene / marker is fetched and `DeepLink.route` decides (tested): the
  scene's page on top (`Nav.top`) stays and only seeks for a start time (`applyLinkStart`);
  otherwise one `SceneDetailScreen(fromLink = true, startAt =)` is pushed on the Home root (own
  screen key; the start wins over a player taken from the mini player and is used once, `OnceStart`). No `t` = page only. Errors are toasts. Not gated by stashy+.
- Navigation: push a `Screen` implementation (`Nav.push(SceneDetailScreen(id))`); each tab has
  its own back stack; `hidesTabBar = true` for full-screen content.
- Pushed screens (Android look, Material 3): `NativeTopBar(title)` instead of the iOS Back pill
  and floating glass buttons; content top padding `nativeTopBarPadding()` (detail pages:
  `detailTopPadding(hasTabs)`, which adds the section `NativeTabStrip`). Actions follow one
  pattern (`ui/NativeActions.kt`): up to three frequent actions as `TopBarAction` icons
  (download state, sort, favorite, share …; active = `Appearance.tint`), sort pickers as
  `TopBarMenuAction` (`DropdownMenu` anchored to the icon), rarer actions (Edit, card columns,
  Delete, Sync newest N, Set as performer image) in the "⋮" `TopBarOverflowMenu`. Detail pages
  build all of it through `DetailTopBar` (sections → tab strip, `ChromeSlot`s → icons or
  overflow via `inOverflow`); no floating bottom slot bars. Media viewers use a transparent
  `NativeTopBar`; their on-image controls (O-counter, rating, mute/play) stay overlay buttons.
- States and messages are shared, never built per screen: `StandardLoading`, `StatusPlaceholder`
  (empty), `ConnectionErrorState(onRetry)` (without a server its button opens Settings),
  `LoadErrorFooter` below a list that already has items (`ui/catalog/CatalogChrome.kt`),
  `showToast` (`ui/tools/ToolsKit.kt`), `NativeConfirmDialog` for anything that deletes or resets.
  A failed load is an error with "Retry", not an empty list.
- Catalog roots (Home tab, Android look): the iOS floating glass slot bar is gone. "Filter &
  sort" is a Material `ExtendedFloatingActionButton` (`CatalogFilterFab`) bottom-end, 16 dp above
  the NavigationBar (collapses to the icon while scrolling down, badge dot = active filter); the
  other slots (columns toggle, quick sort menu, contextual) are app-bar icons in the trailing
  slot of the Home `NativeTabStrip` (`CatalogScaffold` publishes them via `CatalogTopActions`;
  menus are anchored `DropdownMenu`s like `TopBarMenuAction`, active = `Appearance.tint`) — the
  same icon/menu vocabulary as `ui/NativeActions.kt` on pushed screens. With a single visible
  catalog the strip stays when the catalog has such icons. Active search = Material `InputChip`
  (tap clears). Grids: 16 dp margins, 12 dp gutters (`CatalogGridGutter`); bottom padding
  `TabBarClearance + FloatingBarClearance`.
- Cards (Android look, `ui/NativeCards.kt`): every card is a Material `ElevatedCard`
  (`NativeCard`, 12 dp corners, 1 dp elevation on `Theme.palette.secondaryBackground`) and takes
  an `onClick` (ripple) — don't wrap cards in `noRippleClickable`. Labels over images are
  `NativeMediaLabel` (translucent surface container, `labelSmall`/`labelMedium`, 8 dp corners;
  studio logos on a dark scrim); `GlassBadge`/`CardPill`/`CaptionPill` delegate to it. Titles use
  `NativeType` (titleMedium on media, titleSmall under logos). Long-press previews
  (`ScenePreviewOnHold`) observe the pointer inside the card and keep working with the ripple.
- Dashboard: Material section headers (titleLarge + "See all" `TextButton` for rows that open a
  catalog), rows as `LazyRow`s styled like the Material uncontained carousel (16 dp margins, 8 dp
  gaps; the hero row snaps and uses 28 dp `NativeHeroShape` items). Not `material3.carousel`:
  in material3 1.3.1 `CarouselState` exposes no current item (the hero backdrop follows the
  focused card) and carousels take no item keys (live scene updates). Statistics are tonal
  Material cards (stat colour at 14–22 % over the surface, icon in the full colour).
- Content under the chrome: top padding `catalogTopPadding()` on catalog roots,
  bottom padding `TabBarClearance` on every scrolling root.
- Colours only from `Theme.palette`, `Appearance.tint`, `StashyColors` — no ad-hoc colours.
- Network only through `GraphQL` / `Net.client` (auth headers, LAN self-signed TLS); media URLs
  through `Net.signed()` (adds `apikey=` like iOS).
- Playback: iOS plays the original file of any codec with its FFmpeg engine (AetherEngine).
  Android's `StashPlayer` plays the original with Media3 ExoPlayer over `Net.client` and, when
  the device can't (unrecognised container, decoder failure, no supported video/audio track, no
  first frame in 20 s), falls back like the iOS ladder to Stash's `stream.m3u8` HLS transcode,
  then `stream.mp4?start=` — the player shows a "Transcode" tag and a toast.
- Stream source and quality (#28, `data/StreamSource.kt`, pure `StreamSourcePlan`): Settings ›
  Playback "Stream Source" (iOS `player_source_mode`; Automatic also starts on the original here,
  Media3 plays fragmented MP4 itself) and "Streaming Quality" (`player_stream_quality`, Android
  only so far). Anything but Original starts on the HLS transcode with Stash's `resolution=`.
  Both apply to every video with a transcode ladder (player, mini player, Feeds, TV); downloads,
  previews and clips always play their file. The player menu / TV panel "Stream Source" switches
  the running title in place (`StashPlayer.switchStream`), for that title only.
- Player controls (`ScenePlayerSurface`, `TimeBar`): previous marker, play/pause and next marker sit
  in a pill beside the time bar at the bottom, inline and fullscreen, so the middle of the picture
  stays free. Settings › Playback "Auto-rotate fullscreen" (`playerAutoRotateFullscreen`) decides
  whether fullscreen turns a landscape video sideways; the rotate button works either way.
- AI Subtitles (stashy+, `ui/player/ai/`, `ui/scene/SceneAiSubtitles.kt`; iOS `stashy/Subtitles/`,
  `ScenePlayerExtras` AI half). Same menu ("AI Subtitles: …" right after the player's Subtitles,
  Off / English / my language, "Spoken in this scene" picker saved to `custom_fields.language`,
  download rows), same keys (`stashy_ai_cc_preferred_mode`, `stashy_subtitle_target_language`),
  same gating (locked row → paywall). Engine choices:
  - **Speech: Vosk** (`com.alphacephei:vosk-android`, Kaldi, Apache-2.0). Android has no system
    recognizer that takes a PCM stream and returns word timings (`SpeechRecognizer` is mic-only on
    most devices, no timestamps); whisper.cpp would need the NDK (not installed) and is far slower
    on phones. Vosk is a prebuilt AAR, runs several × realtime on the small models, returns word
    times, and has small (~40–50 MB) per-language models — downloaded only after the user taps
    "Download" (like iOS speech assets) into `filesDir/speech-models/` (`SpeechModelCatalog`,
    `SpeechModelStore`). No model for a language → no captions (never another language's model).
  - **Audio: the iOS prefetcher** (`TranscodeAudioSource` + `ChunkPlanner`): Stash's 240p
    `stream.mp4?start=…&resolution=LOW` in byte-budgeted ~45 s chunks via `Net.client`, decoded
    with MediaExtractor/MediaCodec → 16 kHz mono (`PcmResampler`), fed to one continuous
    recognizer up to ~1 min ahead of the playhead (`FeedScheduler`: 2 s pre-roll + 58 s lead,
    restart when 12 s behind or on a seek outside the transcribed range). Playback itself never
    switches source. The iOS tiers "AVAssetReader on the original" and "engine PCM tap" are not
    ported; the transcode tier works for every container/codec.
  - **Cues** (`CaptionTimeline.kt`): Vosk finals are cut into sentences at pauses / 110 chars /
    7 s, timed like iOS (`flushPendingSentence` reading hold, previous cue cut at the next start,
    selection only moves forward) and drawn by the normal `SubtitleOverlay`
    (`StashPlayer.displayedSubtitleText`, live channel `beginLiveCaptions/pushLiveCaption`).
  - **Translation: ML Kit on-device** (`com.google.mlkit:translate`, `CaptionTranslator`), packs
    downloaded only after "Download XX language pack"; ML Kit reports no byte progress, so the
    menu shows "Downloading … language pack…". Like iOS, only AI captions are translated (server
    WebVTT tracks are shown as they are).
  - Size: native libs add ~26 MB installed / ~10 MB download per ABI (arm64: libtranslate_jni
    16 MB, libvosk 10 MB); the universal APK carries all four ABIs (~100 MB more). Ship an AAB
    (or set `abiFilters`) for releases. Settings › stashy+ › "Delete downloaded language packs".
- Not ported: AI Motion and device control (Handy, Intiface, LoveSpouse) — Play policy.

## Distribution flavors & self-update

| Flavor | stashy+ | Updates | Build |
|---|---|---|---|
| `sideload` | offline license key (`LICENSE_KEYS`, `data/LicenseKey.kt`) | self-update from GitHub Releases (`https://github.com/1letzgo/stashy/releases/latest/download/stashy.apk`) (`data/AppUpdate.kt`) | `./gradlew assembleSideloadRelease` |
| `play` | Google Play Billing | Play Store (no install permission, no self-update — Play policy) | `./gradlew bundlePlayRelease` |

**stashy+ license keys (sideload).** The sideload APK unlocks stashy+ only with a signed offline
key (ECDSA P-256), entered in Settings › stashy+ (phone) or Settings › stashy+ (TV). Keys are
issued with `tools/stashy-keygen.py` (`init` once, then `issue --name "…" [--expires YYYY-MM-DD]`);
the private key lives in `~/.stashy-license/` and never in the repo, the app embeds only the
public key (`LicenseKey.PUBLIC_KEY`). Sideload debug builds do not auto-unlock, so the key flow
can be tested as shipped. There is no beta expiry any more.

`versionCode` = number of git commits (`git rev-list --count HEAD`), so every build from a newer
commit is higher. The self-update needs only the APK on the server: a HEAD request compares
`ETag`/`Last-Modified` with the install time; after the download the APK's own `versionCode`
decides whether it is offered for installation. Checked on resume (every 6 h at most) and via
Settings → App → Check for Updates.

**Releases:** Google Play (`play` flavor, `scripts/release-play.sh`) and GitHub Releases
(`sideload` flavor, `scripts/release-sideload.sh` → `stashy.apk`, which the in-app updater
downloads). In the sideload build stashy+ is unlocked with an offline license key made by
`tools/stashy-keygen.py` (private key in `~/.stashy-license/`, never in the repo).
