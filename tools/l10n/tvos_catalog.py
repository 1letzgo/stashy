#!/usr/bin/env python3
"""Write stashyTV/Localizable.xcstrings: the keys of stashy/Localizable.xcstrings that tvOS code can reach.

The Apple TV app shows English only (`AppLanguage.stored` is "en" on tvOS), so it ships its own
catalog with English alone and only the keys its code can reach, instead of the shared catalog with
every text of every platform. The shared catalog stays the single source (`sync_en.py`, Tolgee);
this script derives the tvOS one from it and runs at the end of `sync_en.py` and `tolgee.sh pull`.

What counts as tvOS code: every .swift file under stashyTV/ (a filesystem-synchronized group) plus
the shared files in the stashyTV target's Sources phase of stashy.xcodeproj/project.pbxproj. Their
`#if` regions are evaluated for a tvOS Release build: `os(tvOS)` is true, any other `os(...)` false,
`DEBUG` false, `canImport` of a module the target links true, of AppKit false; anything else
(targetEnvironment, …) counts as possibly true, so its region is kept. `#Preview` blocks and
`PreviewProvider` bodies are developer-only and do not count either.

A key is kept when, in that code (comments ignored):
  * a string literal equals it (`tr("play_count")`, `titleKey: "play_count"`, `Text("play_count")`),
  * a string literal with interpolation matches it (`tr("sort_\\(field)")` keeps every `sort_…` key),
  * it names an enum case (`case play_count` read through `tr(rawValue)`).
When unsure, a key is kept: a key missing at runtime shows the raw key on screen.

Fails (exit 1)
  * when a `tr("…")` literal in tvOS code is not a key of the shared catalog (it would show as the
    raw key), and
  * when any Swift code of the app (stashy/, stashyTV/, stashyMac/, every platform) calls `tr()` inside
    `#if DEBUG` or a preview: developer-only texts are plain English literals there, so no shipped
    catalog carries a text that only a debug build can show.
Lists `tr(...)` calls whose argument is not a literal (`--verbose`) so they can be checked by hand.

Usage: python3 -I tools/l10n/tvos_catalog.py [--check] [--verbose]
  --check   do not write; fail when stashyTV/Localizable.xcstrings is not up to date
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PBXPROJ = ROOT / "stashy.xcodeproj/project.pbxproj"
SHARED = ROOT / "stashy/Localizable.xcstrings"
TV_DIR = ROOT / "stashyTV"
OUT = TV_DIR / "Localizable.xcstrings"
TV_TARGET = "stashyTV"

# Modules stashyTV links or the tvOS SDK has: `canImport(X)` is true for these.
TV_MODULES = {
    "UIKit", "SwiftUI", "Foundation", "Combine", "AVKit", "AVFoundation", "AetherEngine",
    "RevenueCat", "SwiftDraw", "StoreKit", "UniformTypeIdentifiers", "CoreImage", "ImageIO",
    "Network", "Security", "CryptoKit", "TVUIKit", "MediaPlayer", "os",
}
NOT_TV_MODULES = {"AppKit", "WatchKit", "Cocoa"}


# --------------------------------------------------------------------------- project

def tv_source_files() -> list[Path]:
    text = PBXPROJ.read_text(encoding="utf-8")
    objects: dict[str, str] = {}
    for m in re.finditer(r"^\t\t([0-9A-Za-z]+) (?:/\*.*?\*/ )?= (\{[^\n]*\}(?=;\n)|\{\n.*?^\t\t\});", text, re.S | re.M):
        objects[m.group(1)] = m.group(2)

    def field(body: str, name: str) -> str | None:
        m = re.search(rf"\b{name} = (\"(?:[^\"\\]|\\.)*\"|[^;]+);", body)
        return re.sub(r"\s*/\*.*?\*/", "", m.group(1)).strip().strip('"') if m else None

    def ids(body: str, name: str) -> list[str]:
        m = re.search(rf"\b{name} = \((.*?)\);", body, re.S)
        return re.findall(r"([0-9A-Za-z]+)(?: /\*.*?\*/)?,", m.group(1)) if m else []

    parent: dict[str, str] = {}
    for oid, body in objects.items():
        if "isa = PBXGroup;" in body or "isa = PBXVariantGroup;" in body:
            for child in ids(body, "children"):
                parent[child] = oid

    def path_of(oid: str) -> Path:
        parts = []
        cur: str | None = oid
        while cur:
            body = objects.get(cur, "")
            tree = field(body, "sourceTree")
            p = field(body, "path")
            if p:
                parts.append(p)
            if tree == "SOURCE_ROOT":
                break
            cur = parent.get(cur)
        return ROOT.joinpath(*reversed(parts))

    target = next(b for b in objects.values()
                  if "isa = PBXNativeTarget;" in b and field(b, "name") == TV_TARGET)
    files: list[Path] = []
    for phase in ids(target, "buildPhases"):
        body = objects[phase]
        if "isa = PBXSourcesBuildPhase;" not in body:
            continue
        for build_file in ids(body, "files"):
            ref = field(objects[build_file], "fileRef")
            if not ref:
                continue
            path = path_of(ref)
            if not path.is_file():
                sys.exit(f"tvos_catalog: cannot resolve source {path} of the stashyTV target")
            files.append(path)
    files += sorted(TV_DIR.rglob("*.swift"))
    return files


# --------------------------------------------------------------------------- #if evaluation

MAYBE = None  # three-valued: True / False / None (unknown)


def eval_condition(expr: str, platform: str | None = "tvOS", debug: bool | None = False) -> bool | None:
    """`platform` None: any platform (every os() unknown). `debug` None: Debug or Release."""
    tokens = re.findall(r"&&|\|\||!|\(|\)|[A-Za-z_][A-Za-z0-9_]*\s*\([^()]*\)|[A-Za-z_][A-Za-z0-9_]*", expr)
    pos = 0

    def atom(tok: str) -> bool | None:
        m = re.fullmatch(r"(\w+)\s*\(\s*([^()]*?)\s*\)", tok)
        if m:
            fn, arg = m.groups()
            if fn == "os":
                return MAYBE if platform is None else arg == platform
            if fn == "canImport" and platform == "tvOS":
                arg = arg.split(".")[0]
                if arg in TV_MODULES:
                    return True
                if arg in NOT_TV_MODULES:
                    return False
            return MAYBE
        if tok == "true":
            return True
        if tok == "false":
            return False
        if tok == "DEBUG":
            return debug
        return MAYBE

    def unary() -> bool | None:
        nonlocal pos
        tok = tokens[pos]
        pos += 1
        if tok == "!":
            v = unary()
            return None if v is None else not v
        if tok == "(":
            v = disj()
            pos += 1  # ")"
            return v
        return atom(tok)

    def conj() -> bool | None:
        nonlocal pos
        v = unary()
        while pos < len(tokens) and tokens[pos] == "&&":
            pos += 1
            w = unary()
            v = False if (v is False or w is False) else (True if (v and w) else None)
        return v

    def disj() -> bool | None:
        nonlocal pos
        v = conj()
        while pos < len(tokens) and tokens[pos] == "||":
            pos += 1
            w = conj()
            v = True if (v is True or w is True) else (False if (v is False and w is False) else None)
        return v

    return disj()


# --------------------------------------------------------------------------- Swift lexer

DIRECTIVE = re.compile(r"#(if|elseif|else|endif)\b([^\n]*)")
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
BACKTICK = re.compile(r"`([A-Za-z_][A-Za-z0-9_]*)`")


class Lexer:
    """Yields (kind, value, line, dev_only) for code that `platform` compiles in some configuration:
    ('str', parts, …) / ('ident', name, …) / ('punct', ch, …). `parts` is a list of text segments
    with None for each interpolation. `dev_only` is true for code a Release build leaves out
    (`#if DEBUG`) and for preview code (`#Preview { … }`, `PreviewProvider` bodies)."""

    def __init__(self, src: str, name: str, platform: str | None = "tvOS"):
        self.platform = platform
        self.s = src
        self.i = 0
        self.n = len(src)
        self.name = name
        self.newlines = [m.start() for m in re.finditer("\n", src)]
        self.tokens: list[tuple] = []
        # Stack of #if frames, each {mode: [region_active, a_branch_definitely_taken]} for the modes
        # "any" (Debug or Release) and "release" (DEBUG false).
        self.stack: list[dict] = []

    @property
    def active(self) -> bool:
        return all(f["any"][0] for f in self.stack)

    @property
    def release(self) -> bool:
        return all(f["release"][0] for f in self.stack)

    def line(self) -> int:
        import bisect
        return bisect.bisect_right(self.newlines, self.i) + 1

    def at_line_start(self) -> bool:
        j = self.i - 1
        while j >= 0 and self.s[j] in " \t":
            j -= 1
        return j < 0 or self.s[j] == "\n"

    def directive(self) -> bool:
        m = DIRECTIVE.match(self.s, self.i)
        if not m:
            return False
        kind, rest = m.group(1), re.sub(r"//.*", "", m.group(2)).strip()
        modes = {"any": None, "release": False}
        if kind == "if":
            frame = {}
            for mode, debug in modes.items():
                v = eval_condition(rest, self.platform, debug)
                frame[mode] = [v is not False, v is True]
            self.stack.append(frame)
        elif kind == "elseif":
            for mode, debug in modes.items():
                f = self.stack[-1][mode]
                v = eval_condition(rest, self.platform, debug)
                f[0] = (not f[1]) and v is not False
                f[1] = f[1] or v is True
        elif kind == "else":
            for mode in modes:
                f = self.stack[-1][mode]
                f[0] = not f[1]
                f[1] = True
        else:
            self.stack.pop()
        self.i = m.end()
        return True

    def emit(self, kind, value, line):
        if self.active:
            self.tokens.append((kind, value, line, not self.release))

    def run(self) -> list[tuple]:
        self.code(until=None)
        return mark_previews(self.tokens)

    def code(self, until: str | None) -> None:
        """Lex code; returns at the `)` that closes an interpolation when `until` is ')'."""
        depth = 0
        s = self.s
        while self.i < self.n:
            c = s[self.i]
            if c == "#" and until is None and self.at_line_start() and self.directive():
                continue
            if s.startswith("//", self.i):
                j = s.find("\n", self.i)
                self.i = self.n if j < 0 else j
                continue
            if s.startswith("/*", self.i):
                self.block_comment()
                continue
            m = re.match(r'(#*)"', s[self.i:self.i + 12]) if c in '#"' else None
            if m:
                self.string(len(m.group(1)))
                continue
            if c.isalpha() or c == "_":
                m = IDENT.match(s, self.i)
                self.emit("ident", m.group(0), self.line())
                self.i = m.end()
                continue
            if c == "`":
                m = BACKTICK.match(s, self.i)
                if m:
                    self.emit("ident", m.group(1), self.line())
                    self.i = m.end()
                    continue
            if until == ")":
                if c == "(":
                    depth += 1
                elif c == ")":
                    if depth == 0:
                        self.i += 1
                        return
                    depth -= 1
            if not c.isspace():
                self.emit("punct", c, self.line())
            self.i += 1

    def block_comment(self) -> None:
        depth = 0
        while self.i < self.n:
            if self.s.startswith("/*", self.i):
                depth += 1
                self.i += 2
            elif self.s.startswith("*/", self.i):
                depth -= 1
                self.i += 2
                if depth == 0:
                    return
            else:
                self.i += 1

    def string(self, hashes: int) -> None:
        s = self.s
        start_line = self.line()
        self.i += hashes
        multiline = s.startswith('"""', self.i)
        self.i += 3 if multiline else 1
        close = ('"""' if multiline else '"') + "#" * hashes
        escape = "\\" + "#" * hashes
        parts: list[str | None] = []
        # Emitted before its interpolations, so `tr(` is followed by the literal itself.
        self.emit("str", parts, start_line)
        buf = ""
        while self.i < self.n:
            if s.startswith(close, self.i):
                self.i += len(close)
                break
            if s.startswith(escape, self.i):
                j = self.i + len(escape)
                if j < self.n and s[j] == "(":
                    parts.append(buf)
                    buf = ""
                    parts.append(None)
                    self.i = j + 1
                    self.code(until=")")  # literals inside interpolations count as well
                    continue
                if j < self.n:
                    esc = s[j]
                    buf += {"n": "\n", "t": "\t", "0": "\0", "r": "\r"}.get(esc, esc)
                    self.i = j + 1
                    continue
            buf += s[self.i]
            self.i += 1
        parts.append(buf)


def mark_previews(tokens: list[tuple]) -> list[tuple]:
    """Flags the tokens of `#Preview(…) { … }` and of a `PreviewProvider`'s body as dev_only."""
    def block_end(j: int) -> int:
        """Index after the brace block starting at the first `{` from j (or j when none)."""
        while j < len(tokens) and tokens[j][:2] != ("punct", "{"):
            if tokens[j][:2] == ("punct", "}"):
                return j
            j += 1
        depth = 0
        while j < len(tokens):
            if tokens[j][:2] == ("punct", "{"):
                depth += 1
            elif tokens[j][:2] == ("punct", "}"):
                depth -= 1
                if depth == 0:
                    return j + 1
            j += 1
        return j

    out = list(tokens)
    for idx, tok in enumerate(tokens):
        start = None
        if tok[:2] == ("ident", "Preview") and idx and tokens[idx - 1][:2] == ("punct", "#"):
            start = idx - 1
        elif tok[:2] == ("ident", "PreviewProvider"):
            start = idx
        if start is None:
            continue
        for j in range(start, block_end(idx + 1)):
            out[j] = out[j][:3] + (True,)
    return out


def is_tr_call(tokens: list[tuple], idx: int) -> bool:
    if tokens[idx][:2] != ("ident", "tr") or idx + 1 >= len(tokens) or tokens[idx + 1][:2] != ("punct", "("):
        return False
    prev = tokens[idx - 1][:2] if idx else None
    return prev not in (("punct", "."), ("ident", "func"))


def all_swift_files() -> list[Path]:
    return sorted(p for d in ("stashy", "stashyTV", "stashyMac") for p in (ROOT / d).rglob("*.swift"))


def dev_only_tr_calls() -> list[str]:
    """`tr()` calls in `#if DEBUG` or preview code of any platform."""
    found = []
    for path in all_swift_files():
        rel = path.relative_to(ROOT)
        tokens = Lexer(path.read_text(encoding="utf-8"), str(rel), platform=None).run()
        for idx, tok in enumerate(tokens):
            if tok[3] and is_tr_call(tokens, idx):
                found.append(f"{rel}:{tok[2]}")
    return found


# --------------------------------------------------------------------------- analysis

def main() -> int:
    check = "--check" in sys.argv
    verbose = "--verbose" in sys.argv
    shared = json.loads(SHARED.read_text(encoding="utf-8"))
    strings: dict = shared["strings"]
    keys = set(strings)

    keep: set[str] = set()
    missing: list[str] = []
    dynamic: list[str] = []
    patterns: dict[str, set[str]] = {}
    files = tv_source_files()
    for path in files:
        rel = path.relative_to(ROOT)
        lexer = Lexer(path.read_text(encoding="utf-8"), str(rel))
        tokens = lexer.run()
        if lexer.stack:
            sys.exit(f"tvos_catalog: unbalanced #if in {rel}")
        # Lines that declare enum cases (`case a, b`): their names may be read as keys via rawValue.
        first_on_line: dict[int, tuple] = {}
        for tok in tokens:
            first_on_line.setdefault(tok[2], tok)
        tokens = [t for t in tokens if not t[3]]  # Release code only
        for idx, tok in enumerate(tokens):
            kind, value, line, _ = tok
            if kind == "ident":
                if value in keys and first_on_line[line][:2] == ("ident", "case"):
                    keep.add(value)
                if is_tr_call(tokens, idx) and idx + 2 < len(tokens):
                    # The first argument: every plain literal in it (`tr(one ? "a" : "b", n)`) must be a key.
                    literals, depth, j = [], 0, idx + 2
                    while j < len(tokens):
                        k, v = tokens[j][:2]
                        if k == "punct" and v in "([{":
                            depth += 1
                        elif k == "punct" and v in ")]}":
                            if depth == 0:
                                break
                            depth -= 1
                        elif k == "punct" and v == "," and depth == 0:
                            break
                        elif k == "str" and depth == 0:
                            literals.append(tokens[j])
                        j += 1
                    for lit in literals:
                        if len(lit[1]) == 1 and lit[1][0] not in keys:
                            missing.append(f"{rel}:{lit[2]}: tr(\"{lit[1][0]}\")")
                    if not any(len(lit[1]) == 1 for lit in literals):
                        dynamic.append(f"{rel}:{line}")
            elif kind == "str":
                if len(value) == 1:
                    if value[0] in keys:
                        keep.add(value[0])
                    continue
                literal = "".join(p for p in value if p)
                # An interpolation without a word of key text around it ("\(a) \(b)") says nothing.
                if not re.search(r"[a-z0-9]_|_[a-z0-9]", literal):
                    continue
                rx = re.compile("".join(".+" if p is None else re.escape(p) for p in value) + r"\Z")
                hits = {k for k in keys if rx.match(k)}
                if hits:
                    label = "".join("…" if p is None else p for p in value)
                    patterns.setdefault(f"{rel}:{line} \"{label}\"", set()).update(hits)
                    keep.update(hits)

    failed = False
    if missing:
        print("tvos_catalog: tr() keys in tvOS code that are not in stashy/Localizable.xcstrings:", file=sys.stderr)
        for m in missing:
            print("  " + m, file=sys.stderr)
        failed = True
    dev_only = dev_only_tr_calls()
    if dev_only:
        print("tvos_catalog: tr() in #if DEBUG or preview code; write a plain English literal there, so no "
              "shipped catalog holds a text only a debug build shows:", file=sys.stderr)
        for d in dev_only:
            print("  " + d, file=sys.stderr)
        failed = True
    if failed:
        return 1

    out_strings = {}
    for key in sorted(keep):
        entry = dict(strings[key])
        en = entry.get("localizations", {}).get("en")
        entry["localizations"] = {"en": en} if en else {}
        out_strings[key] = entry
    catalog = {"sourceLanguage": "en", "version": shared.get("version", "1.0"), "strings": out_strings}
    data = json.dumps(catalog, ensure_ascii=False, separators=(",", ":"))

    if verbose:
        for label, hits in sorted(patterns.items()):
            print(f"pattern {label}: {len(hits)} keys")
        for d in dynamic:
            print(f"tr(non-literal) {d}")
    print(f"tvOS catalog: {len(out_strings)} of {len(keys)} keys, English only "
          f"({len(files)} source files, {len(dynamic)} tr() calls with a non-literal key)")

    if check:
        current = OUT.read_text(encoding="utf-8") if OUT.exists() else ""
        if current != data:
            print("tvos_catalog: stashyTV/Localizable.xcstrings is out of date; run tools/l10n/tvos_catalog.py",
                  file=sys.stderr)
            return 1
        return 0
    OUT.write_text(data, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
