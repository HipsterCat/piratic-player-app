#!/usr/bin/env python3
"""Fast checks that need no Mac: CI runs them on Linux before any macOS minute.

Each one is a mistake that used to cost a full Xcode run (1–2 h) to find:

1. A new .swift file that was never added to Piratic.xcodeproj (files are added by
   hand; the project has no synchronized folders) — compiles locally in nothing, fails
   nowhere, and the feature silently does not exist.
2. A String Catalog (.xcstrings) that is not valid JSON or repeats a key — a merge of
   Localizable.xcstrings (Xcode re-sorts the whole file) does this.
3. A test that never runs: `func testX()` declared inside another function (a helper,
   a closure, a test) compiles and reads like a test, but XCTest only finds methods of
   the case class (Plozz's test-hygiene guard found three such dead tests there).
4. A What's New entry the app or AppChangelogTests reject: no `kind`, a hand-written
   `version`, ru/en line counts that differ, a note over AppChangelog.maxNoteLength,
   the brand written «kino.pub» or the word «тайтл».
5. A page size typed by hand. A grid asks for what its window shows (`GridScreenful`), a
   Home rail for one short page (`HomeCatalog.shelfPageSize`); «50 everywhere, on every
   launch» is what this turned into before (Sasha, 2026-12-27). The few fixed sizes with a
   reason are listed in PAGE_SIZES.

Run locally: `python3 tools/ci-guards.py` (exit 1 and one line per problem).
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "Piratic.xcodeproj" / "project.pbxproj"
TARGET_DIRS = ["Piratic", "PiraticTests", "PiraticUITests", "PiraticTopShelf",
               "PiraticNotificationContent", "PiraticWidgets"]
ENTRIES = ROOT / "Piratic" / "Resources" / "WhatsNew" / "entries"
CHANGELOG_SWIFT = ROOT / "Piratic" / "Services" / "WhatsNew" / "AppChangelog.swift"
KINDS = {"new", "improved", "fixed"}
PLATFORMS = {"iphone", "ipad", "mac", "tv", "vision"}
# Versions come from date + versions.json since this day (PR #423).
VERSION_FROM_DATE_SINCE = "2026-12-10"

# Every fixed page size of the app, by file: the numbers allowed there and why. A new one
# needs a reason as good as these; a bigger one needs Sasha.
PAGE_SIZES = {
    "Piratic/Views/Main/HomeCatalog.swift": {8, 12},  # one rail (tvOS, others); hero pool
    "Piratic/Views/Search/LibraryCatalog.swift": {20},  # search, merged with TMDB's pages of 20
    "Piratic/Views/Search/TitleSearch.swift": {20},  # the same page, seen from the merge
    "Piratic/Views/Library/LibrarySectionCatalog.swift": {20, 50},  # history: a row per play
    "Piratic/Views/Bookmarks/List/PersonalLibraryCatalog.swift": {20},  # history, launch path
    "Piratic/Views/Collections/CollectionsModel.swift": {100},  # ~600 in all, grouping needs all
    "Piratic/Services/Bookmarks/BookmarkMembershipStore.swift": {50},  # background walk
    "Piratic/Services/Bookmarks/KinoPubKeptLibrary.swift": {20, 50},  # background, 120 s after launch
    "Piratic/Services/VideoContent/VideoContentService.swift": {20},
    "Piratic/Services/VideoContent/VideoContentServiceImpl.swift": {20},
    "Piratic/Services/VideoContent/VideoContentServiceMock.swift": {20},
    "Piratic/Views/Root/DetailFixture.swift": {20, 24},  # fixtures, no server
    "Piratic/Services/SystemIntegration/TitleEntity.swift": {10},  # Siri's list
    "Piratic/Views/Settings/Panes/NetworkLogPane.swift": {300},  # the log on disk, no server
    # The viewer's own server, walked whole:
    "Piratic/Services/MediaServers/PlexLibrary.swift": {500},
    "Piratic/Services/MediaServers/JellyfinLibrary.swift": {500},
}
# `perPage: 50`, `perPage = 50`, `static let shelfPageSize = 12`, `perPage: Int = 20`.
PAGE_SIZE = re.compile(r"\b\w*(?:per_?page|pagesize)\w*\s*(?::\s*Int\??\s*)?(?:=(?!=)|:)[^,)\n{]*?\b(\d+)\b", re.I)
# `static var shelfPageSize: Int { … 8 … 12 … }`
PAGE_SIZE_BODY = re.compile(r"\bvar\s+\w*(?:perpage|pagesize)\w*\s*:\s*Int\s*\{([^}]*)\}", re.I)

problems: list[str] = []


def problem(path: Path, message: str) -> None:
    problems.append(f"{path.relative_to(ROOT)}: {message}")


def check_swift_files_in_project() -> None:
    text = PROJECT.read_text(encoding="utf-8")
    known = set(re.findall(r"(?:path|name) = \"?([^\";]+\.swift)\"?;", text))
    for folder in TARGET_DIRS:
        for file in (ROOT / folder).rglob("*.swift"):
            if file.name not in known:
                problem(file, "not in Piratic.xcodeproj — add it to its target in Xcode")


DECL = re.compile(r"\b(class|struct|enum|extension|actor|protocol|func|init|var|let)\b")


def strip_code(text: str) -> str:
    """Comments and string literals blanked (one pass, so `//` in a URL string is not a
    comment), keeping line breaks; braces and keywords in them don't count."""
    out, i, n = [], 0, len(text)
    while i < n:
        if text.startswith('"""', i):
            j = text.find('"""', i + 3)
            j = n if j < 0 else j + 3
            out.append("\n" * text.count("\n", i, j)); i = j
        elif text[i] == '"':
            j = i + 1
            while j < n and text[j] not in '"\n':
                j += 2 if text[j] == "\\" else 1
            out.append('""'); i = j + 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append("\n" * text.count("\n", i, j)); i = j
        else:
            out.append(text[i]); i += 1
    return "".join(out)


def check_nested_tests() -> None:
    for folder in ("PiraticTests", "PiraticUITests"):
        for file in (ROOT / folder).rglob("*.swift"):
            code = strip_code(file.read_text(encoding="utf-8"))
            stack: list[str] = []     # kind of each open brace: "type" or "body"
            pending = "body"
            for line_no, line in enumerate(code.split("\n"), 1):
                if re.search(r"\bfunc\s+test\w*\s*\(", line) and "body" in stack:
                    problem(file, f"line {line_no}: test declared inside a function never runs")
                for token in re.finditer(r"[{}]|" + DECL.pattern, line):
                    word = token.group(0)
                    if word in ("class", "struct", "enum", "extension", "actor", "protocol"):
                        pending = "type"
                    elif word in ("func", "init", "var", "let"):
                        pending = "body"
                    elif word == "{":
                        stack.append(pending)
                        pending = "body"
                    elif word == "}" and stack:
                        stack.pop()


def no_duplicates(pairs):
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError(f"duplicate key {key!r}")
        seen[key] = value
    return seen


def check_string_catalogs() -> None:
    for catalog in ROOT.rglob("*.xcstrings"):
        if ".build" in catalog.parts or "DerivedData" in catalog.parts:
            continue
        try:
            data = json.loads(catalog.read_text(encoding="utf-8"), object_pairs_hook=no_duplicates)
        except ValueError as error:
            problem(catalog, f"not a valid catalog: {error}")
            continue
        for key, entry in data.get("strings", {}).items():
            for language, unit in (entry.get("localizations") or {}).items():
                value = ((unit.get("stringUnit") or {}).get("value") or "")
                if "тайтл" in value.lower():
                    problem(catalog, f"{key!r} ({language}) says «тайтл»")


def max_note_length() -> int:
    match = re.search(r"maxNoteLength\s*=\s*(\d+)", CHANGELOG_SWIFT.read_text(encoding="utf-8"))
    return int(match.group(1)) if match else 100


def check_whats_new() -> None:
    limit = max_note_length()
    for file in sorted(ENTRIES.glob("*.json")):
        try:
            entry = json.loads(file.read_text(encoding="utf-8"), object_pairs_hook=no_duplicates)
        except ValueError as error:
            problem(file, f"invalid JSON: {error}")
            continue
        # Old entries may pin one (their date sits on the wrong side of a bump); new never.
        if "version" in entry and str(entry.get("date", "")) >= VERSION_FROM_DATE_SINCE:
            problem(file, "no \"version\" in new entries: it comes from date + versions.json")
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(entry.get("date", ""))):
            problem(file, "\"date\" must be YYYY-MM-DD")
        ru, en = entry.get("ru") or [], entry.get("en") or []
        if not ru or not en:
            problem(file, "ru and en lines are both required")
        if len(ru) != len(en):
            problem(file, f"{len(ru)} ru line(s) but {len(en)} en line(s)")
        for platform in entry.get("platforms") or []:
            if platform not in PLATFORMS:
                problem(file, f"unknown platform {platform!r}")
        for note in ru + en:
            text = note.get("text", "") if isinstance(note, dict) else str(note)
            kind = note.get("kind", entry.get("kind")) if isinstance(note, dict) else entry.get("kind")
            if kind not in KINDS:
                problem(file, f"\"kind\" must be new, improved or fixed: {text[:40]!r}")
            if len(text) > limit:
                problem(file, f"{len(text)} > {limit} characters: {text[:40]!r}…")
            if "kino.pub" in text.lower():
                problem(file, f"brand is «Кинопаб»/«Kinopub», never kino.pub: {text[:40]!r}")
            if "тайтл" in text.lower():
                problem(file, f"«тайтл»: {text[:40]!r}")


def check_page_sizes() -> None:
    for file in (ROOT / "Piratic").rglob("*.swift"):
        code = strip_code(file.read_text(encoding="utf-8"))
        found = [(m.start(), int(m.group(1))) for m in PAGE_SIZE.finditer(code)]
        for body in PAGE_SIZE_BODY.finditer(code):
            found += [(body.start(), int(n)) for n in re.findall(r"\b\d+\b", body.group(1))]
        allowed = PAGE_SIZES.get(file.relative_to(ROOT).as_posix(), set())
        for start, size in found:
            if size > 1 and size not in allowed:
                line = code.count("\n", 0, start) + 1
                problem(file, f"line {line}: a page of {size} typed by hand. A grid asks for what the "
                              "window shows (GridViewport.shared.pageSize()), a rail for "
                              "HomeCatalog.shelfPageSize; see PAGE_SIZES in tools/ci-guards.py")


# A page's spinner or message with no scroll view round it: on the iPhone the large title then
# stands still over the page underneath while its own page slides in.
PAGE_STATE = re.compile(r"(?<![\w.])(?:LoadingIndicatorView|(?:Content)?UnavailableView)\b(?:\.search)?\s*(?=[({])")
# Not pages pushed with a large title: Settings (the system's own), sheets, the player, labs, and
# Search (a tab's root, under its search field). Pages whose own root is a scroll view with the
# state inside or laid over it, and the title page (inline title over a picture).
PAGE_STATE_EXEMPT = (
    "Piratic/Views/Settings/", "Piratic/Views/Profile/", "Piratic/Views/Auth/", "Piratic/Views/UILab/",
    "Piratic/Views/Player/", "Piratic/Views/Sources/", "Piratic/Views/Search/", "Piratic/Views/TV/",
    "Piratic/Views/MediaItem/",
    "Piratic/Views/Bookmarks/List/LibraryView.swift",
    "Piratic/Views/Catalog/Hub/CatalogHubView.swift",
)


def after_brackets(code: str, start: int) -> int:
    depth = 0
    for i in range(start, len(code)):
        if code[i] in "([{":
            depth += 1
        elif code[i] in ")]}":
            depth -= 1
            if depth == 0:
                return i + 1
    return len(code)


def expression_end(code: str, start: int) -> int:
    """Past a view's arguments, trailing closures and modifiers; `start` is at its bracket."""
    end = after_brackets(code, start)
    while True:
        if closure := re.compile(r"\s*(?:\w+:\s*)?\{").match(code, end):
            end = after_brackets(code, closure.end() - 1)
        elif modifier := re.compile(r"\s*\.\w+(\()?").match(code, end):
            end = after_brackets(code, modifier.end() - 1) if modifier.group(1) else modifier.end()
        else:
            return end


def bare_page_states(text: str) -> list[int]:
    """Lines of the page states that lack `pageStateScrollRoot()`."""
    code = strip_code(text)
    return [code.count("\n", 0, m.start()) + 1 for m in PAGE_STATE.finditer(code)
            if "pageStateScrollRoot" not in code[m.start():expression_end(code, m.end())]]


def check_page_states() -> None:
    for file in (ROOT / "Piratic/Views").rglob("*.swift"):
        if file.relative_to(ROOT).as_posix().startswith(PAGE_STATE_EXEMPT):
            continue
        for line in bare_page_states(file.read_text(encoding="utf-8")):
            problem(file, f"line {line}: a page's spinner or message needs .pageStateScrollRoot(), or its "
                          "large title hangs over the page underneath on a push. Already inside a "
                          "scroll view? Add the file to PAGE_STATE_EXEMPT in tools/ci-guards.py")


def main() -> int:
    check_swift_files_in_project()
    check_string_catalogs()
    check_nested_tests()
    check_whats_new()
    check_page_sizes()
    check_page_states()
    for line in problems:
        print(f"::error::{line}" if "GITHUB_ACTIONS" in __import__("os").environ else line)
    print(f"ci-guards: {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
