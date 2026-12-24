# Localization

Every UI text of stashy has one **key**, shared by iOS / tvOS / macOS and Android. English is the
source language; translations live in Tolgee, project **stashy** on https://tolgee.shelf.am
(project id 2, languages de, es, fr, it, nl, sv, da, nb, pl, pt-BR, tr, ru, ja, ko, zh-Hans, zh-Hant).

| | Swift | Kotlin |
|---|---|---|
| plain text | `tr("play_count")` | `tr(R.string.play_count)` |
| with values | `tr("arg_scenes", count)` | `tr(R.string.arg_scenes, count)` |
| file | `stashy/Localizable.xcstrings` (Apple TV: `stashyTV/Localizable.xcstrings`, generated) | `android/app/src/main/res/values*/strings.xml` |

`tr` is defined in `stashy/Localization.swift` and `android/.../stashy/Localization.kt`. Values
are always passed as text (`%@`, `%1$s`), in the order of the placeholders `{0}`, `{1}` in Tolgee.

## Apple TV catalog

The Apple TV app is English only and ships its own catalog, `stashyTV/Localizable.xcstrings`,
with English alone and only the keys tvOS code can reach (about 815 of 2,260). Never edit it by
hand: `tvos_catalog.py` derives it from `stashy/Localizable.xcstrings`, and `sync_en.py` and
`tolgee.sh pull` run it at their end. Run it yourself after changing tvOS code that uses a key
(`python3 -I tools/l10n/tvos_catalog.py`; `--check` only verifies, `--verbose` lists the
`tr(...)` calls whose key is not a literal, which need a look by hand).

tvOS code is `stashyTV/` plus the shared files in the stashyTV target's Sources phase, read as a
tvOS Release build: `#if` regions evaluated for tvOS, `#if DEBUG` and previews (`#Preview`,
`PreviewProvider`) left out. A key stays when a string literal there equals it, an interpolated
literal matches it (`"sort_\(field)"`) or an enum case is named like it. The script fails when a
`tr("…")` literal in tvOS code is no key of the shared catalog (on Apple TV that text would show as
its raw key).

## Developer-only texts

Code that only a Debug build or a preview runs (`#if DEBUG`, `#Preview`, Android
`if (BuildConfig.DEBUG)`) uses plain English literals, never a key: every catalog ships in Release,
and a text only a debug build can show would sit there as a hint of hidden behavior (App Review
2.5.19). `tvos_catalog.py` fails on a `tr()` in `#if DEBUG` or preview code of any platform.

A key removed from `values/strings.xml` stays in Tolgee (a push never deletes); `tolgee.sh pull`
drops it again from the pulled files. Delete it in Tolgee too when convenient.

## Key names

snake_case, named after the English text and its role. One key per text: before adding one,
search `values/strings.xml` for the same text (also in other capitalisation). Never build a text
from pieces (`tr("action_edit") + " " + tr("filter")`): word order and word forms differ between
languages, so "Edit Filter" is its own key.

| Prefix | Role | Example |
|---|---|---|
| — | Stash's own terms keep Stash's key | `scenes`, `o_count`, `play_count` |
| — | labels, titles, menu items | `watch_time`, `now_playing`, `settings_menu` (ends with "…") |
| `action_` | buttons and commands | `action_edit_filter`, `action_edit_menu` ("Edit…") |
| `confirm_` | question of a confirmation | `confirm_delete_scene` ("Delete scene?") |
| `error_` | failure messages | `error_delete_image` ("Failed to delete image") |
| `loading_` | progress text | `loading_scenes` ("Loading scenes…") |
| `empty_` | nothing-there states | `empty_scenes_found` ("No scenes found") |
| `placeholder_` | search field prompts | `placeholder_search_tags` ("Search tags…") |
| `hint_` | sentences: footers, explanations | `hint_drag_to_reorder_cards_below` |

Writing: Title Case for labels, buttons, menus and titles; sentence case for messages and
sentences; "…" (never "..."); no full stop after a short message. Symbols (✓, ▲, ⏭) and all-caps
styling belong in code (`"✓ " + tr("off")`, `tr("o_count").uppercased()`), not in the text.

## Adding or changing a text

1. Add the key with its English text to `android/app/src/main/res/values/strings.xml`.
2. Use it on both platforms (`tr(...)`), also on Android when the feature is iOS-first.
3. Translate it into all 16 languages in the same change, in `Localizable.xcstrings`
   (state `needs_review`) and the `values-*/strings.xml` files, same wording on both platforms.
4. `tools/l10n/tolgee.sh push` sends new keys and changed English to Tolgee. Send the new
   translations with `push_language.py <lang> <file.json> --keep` too: a pull replaces both
   platforms' files with what Tolgee has, so anything missing there would be lost.
5. Corrections happen in Tolgee, then `tools/l10n/tolgee.sh pull` writes `Localizable.xcstrings`
   and the `values-*/strings.xml` files. Commit them.

Both commands need `TOLGEE_API_KEY` (a project API key of "stashy", Tolgee › Project › Integrate
or Settings › API keys) in the environment. Never commit it.

## Terms

`localization/glossary.csv` (from `glossary.py`) maps the app's wording to Stash's own UI
(stashapp/stash locales), including Stash's translation of each term per target language. Use
Stash's term when one exists. `localization/keys.csv` lists every key with its English text and
how often each platform uses it.

## Scripts

- `glossary.py` — compares the app's wording with Stash; writes `localization/glossary*.{csv,md}`.
- `migrate_literals.py` — the one-time move of hard-coded literals onto keys (kept for reference
  and for files that still hold literals; run with `--samples 40` to see what it would change).
- `tolgee.sh` — push / pull with Tolgee.
- `sync_en.py` — English from `values/strings.xml` into `stashy/Localizable.xcstrings`.
- `tvos_catalog.py` — writes the Apple TV catalog (above).
