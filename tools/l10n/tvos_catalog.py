#!/usr/bin/env python3
"""Write stashyTV/Localizable.xcstrings: the keys of stashy/Localizable.xcstrings that tvOS code can reach.

The Apple TV app shows English only (`AppLanguage.stored` is "en" on tvOS), so it ships its own
catalog with English alone and only the keys its code can reach, instead of the shared catalog with
every text of every platform. The shared catalog stays the single source (`sync_en.py`, Tolgee);
this script derives the tvOS one from it and runs at the end of `sync_en.py` and `tolgee.sh pull`.

What counts as tvOS code: every .swift file under stashyTV/ (a filesystem-synchronized group) plus
the shared files in the stashyTV target's Sources phase of stashy.xcodeproj/project.pbxproj. Their
`#if` regions are evaluated for tvOS: `os(tvOS)` is true, any other `os(...)` false, `canImport` of
a module the target links true, of AppKit false; anything else (DEBUG, targetEnvironment, …) counts
as possibly true, so its region is kept.

A key is kept when, in that code (comments ignored):
  * a string literal equals it (`tr("play_count")`, `titleKey: "play_count"`, `Text("play_count")`),
  * a string literal with interpolation matches it (`tr("sort_\\(field)")` keeps every `sort_…` key),
  * an identifier equals it (`case play_count` read through `tr(rawValue)`).
When unsure, a key is kept: a key missing at runtime shows the raw key on screen.

Fails (exit 1) when a `tr("…")` literal in tvOS code is not a key of the shared catalog, and lists
`tr(...)` calls whose argument is not a literal (`--verbose`) so they can be checked by hand.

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


def eval_condition(expr: str) -> bool | None:
    tokens = re.findall(r"&&|\|\||!|\(|\)|[A-Za-z_][A-Za-z0-9_]*\s*\([^()]*\)|[A-Za-z_][A-Za-z0-9_]*", expr)
    pos = 0

    def atom(tok: str) -> bool | None:
        m = re.fullmatch(r"(\w+)\s*\(\s*([^()]*?)\s*\)", tok)
        if m:
            fn, arg = m.groups()
            if fn == "os":
                return arg == "tvOS"
            if fn == "canImport":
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

class Lexer:
    """Yields ('str', parts, line) / ('ident', name, line) / ('punct', ch, line) for code that tvOS
    compiles. `parts` is a list of text segments with None for each interpolation."""

    def __init__(self, src: str, name: str):
        self.s = src
        self.i = 0
        self.n = len(src)
        self.name = name
        self.tokens: list[tuple] = []
        # Stack of #if frames: [region_active, any_branch_definitely_taken, parent_active]
        self.stack: list[list] = []

    @property
    def active(self) -> bool:
        return all(f[0] for f in self.stack)

    def line(self, i: int | None = None) -> int:
        return self.s.count("\n", 0, self.i if i is None else i) + 1

    def at_line_start(self) -> bool:
        j = self.i - 1
        while j >= 0 and self.s[j] in " \t":
            j -= 1
        return j < 0 or self.s[j] == "\n"

    def directive(self) -> bool:
        m = re.match(r"#(if|elseif|else|endif)\b([^\n]*)", self.s[self.i:])
        if not m:
            return False
        kind, rest = m.group(1), re.sub(r"//.*", "", m.group(2)).strip()
        if kind == "if":
            v = eval_condition(rest)
            self.stack.append([v is not False, v is True])
        elif kind == "elseif":
            frame = self.stack[-1]
            v = eval_condition(rest)
            frame[0] = (not frame[1]) and v is not False
            frame[1] = frame[1] or v is True
        elif kind == "else":
            frame = self.stack[-1]
            frame[0] = not frame[1]
            frame[1] = True
        else:
            self.stack.pop()
        self.i += m.end()
        return True

    def emit(self, *tok):
        if self.active:
            self.tokens.append(tok)

    def run(self) -> list[tuple]:
        self.code(until=None)
        return self.tokens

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
                m = re.match(r"[A-Za-z_][A-Za-z0-9_]*", s[self.i:])
                self.emit("ident", m.group(0), self.line())
                self.i += m.end()
                continue
            if c == "`":
                m = re.match(r"`([A-Za-z_][A-Za-z0-9_]*)`", s[self.i:])
                if m:
                    self.emit("ident", m.group(1), self.line())
                    self.i += m.end()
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
        for idx, tok in enumerate(tokens):
            kind, value, line = tok
            if kind == "ident":
                if value in keys:
                    keep.add(value)
                if value == "tr" and idx + 2 < len(tokens) and tokens[idx + 1][:2] == ("punct", "("):
                    prev = tokens[idx - 1][:2] if idx else None
                    if prev in (("punct", "."), ("ident", "func")):
                        continue
                    # The first argument: every plain literal in it (`tr(one ? "a" : "b", n)`) must be a key.
                    literals, depth, j = [], 0, idx + 2
                    while j < len(tokens):
                        k, v, _ = tokens[j]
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

    if missing:
        print("tvos_catalog: tr() keys in tvOS code that are not in stashy/Localizable.xcstrings:", file=sys.stderr)
        for m in missing:
            print("  " + m, file=sys.stderr)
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
