#!/usr/bin/env python3
"""Fast checks that need no Mac: CI runs them on Linux before any macOS minute.

Each one is a mistake that used to cost a full Xcode run (1–2 h) to find:

1. A new .swift file that was never added to Piratic.xcodeproj (files are added by
   hand; the project has no synchronized folders) — compiles locally in nothing, fails
   nowhere, and the feature silently does not exist.
2. A String Catalog (.xcstrings) that is not valid JSON or repeats a key — a merge of
   Localizable.xcstrings (Xcode re-sorts the whole file) does this.
3. A What's New entry the app or AppChangelogTests reject: no `kind`, a hand-written
   `version`, ru/en line counts that differ, a note over AppChangelog.maxNoteLength,
   the brand written «kino.pub» or the word «тайтл».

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
               "PiraticNotificationContent"]
ENTRIES = ROOT / "Piratic" / "Resources" / "WhatsNew" / "entries"
CHANGELOG_SWIFT = ROOT / "Piratic" / "Services" / "WhatsNew" / "AppChangelog.swift"
KINDS = {"new", "improved", "fixed"}
PLATFORMS = {"iphone", "ipad", "mac", "tv", "vision"}
# Versions come from date + versions.json since this day (PR #423).
VERSION_FROM_DATE_SINCE = "2026-12-10"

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


def main() -> int:
    check_swift_files_in_project()
    check_string_catalogs()
    check_whats_new()
    for line in problems:
        print(f"::error::{line}" if "GITHUB_ACTIONS" in __import__("os").environ else line)
    print(f"ci-guards: {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
