#!/usr/bin/env bash
# Sync UI strings with Tolgee (https://tolgee.shelf.am, project "stashy").
#
#   tools/l10n/tolgee.sh push   English from Android strings.xml -> Tolgee (new keys, changed English)
#   tools/l10n/tolgee.sh pull   all languages -> stashy/Localizable.xcstrings + android res/values-*/strings.xml
#                               (then sync_en.py drops keys gone from values/strings.xml and
#                               tvos_catalog.py writes stashyTV/Localizable.xcstrings)
#
# Needs TOLGEE_API_KEY (a project API key of "stashy"). Never commit it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CLI=(npx --yes @tolgee/cli@2.21.0 --config "$ROOT/tools/l10n/tolgeerc.json")
RES="$ROOT/android/app/src/main/res"

: "${TOLGEE_API_KEY:?Set TOLGEE_API_KEY to a project API key of the Tolgee project stashy}"
export TOLGEE_API_KEY

# Tolgee language tag -> Android resource folder
android_dir() {
  case "$1" in
    en) echo values ;;
    pt-BR) echo values-pt-rBR ;;
    zh-Hans) echo values-b+zh+Hans ;;
    zh-Hant) echo values-b+zh+Hant ;;
    *) echo "values-$1" ;;
  esac
}

case "${1:-}" in
  push)
    # push.files in tolgeerc.json are relative to that file (tools/l10n)
    "${CLI[@]}" push
    ;;
  pull)
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    "${CLI[@]}" pull --format ANDROID_XML --path "$tmp/android" \
      --file-structure-template "{languageTag}/strings.{extension}"
    for dir in "$tmp"/android/*/; do
      tag="$(basename "$dir")"
      [ "$tag" = en ] && continue   # English stays the hand-maintained source in values/
      mkdir -p "$RES/$(android_dir "$tag")"
      cp "$dir/strings.xml" "$RES/$(android_dir "$tag")/strings.xml"
    done
    # Tolgee writes a value with a leading or trailing space unquoted, and aapt drops that space:
    # " This cannot be undone." would glue onto the sentence before it. Quote such values.
    # A push never deletes keys in Tolgee, so a key removed from values/strings.xml would come back
    # with every pull: drop translations of keys the English source no longer has.
    python3 -I - "$RES" <<'PY'
import re, sys
from pathlib import Path
res = Path(sys.argv[1])
english = set(re.findall(r'<string name="([^"]+)"', (res / "values/strings.xml").read_text(encoding="utf-8")))
def known(m):
    return m.group(0) if m.group(1) in english else ""
for f in res.glob("values-*/strings.xml"):
    s = f.read_text(encoding="utf-8")
    t = re.sub(r'\n[ \t]*<string name="([^"]+)"[^>]*>.*?</string>[ \t]*(?=\n)', known, s, flags=re.S)
    t = re.sub(r'(<string name="[^"]+">)((?: [^<"]*)|(?:[^<"]* ))(</string>)', r'\1"\2"\3', t)
    if t != s:
        f.write_text(t, encoding="utf-8")
PY
    "${CLI[@]}" pull --format APPLE_XCSTRINGS --path "$tmp/apple" \
      --file-structure-template "Localizable.{extension}"
    cp "$tmp/apple/Localizable.xcstrings" "$ROOT/stashy/Localizable.xcstrings"
    # English from values/strings.xml, keys it no longer has removed (see above), then the Apple TV
    # catalog derived from the shared one (English only, tvOS keys only).
    python3 -I "$ROOT/tools/l10n/sync_en.py"
    ;;
  *)
    sed -n '2,8p' "$0"; exit 1 ;;
esac
