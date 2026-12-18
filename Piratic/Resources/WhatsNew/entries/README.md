# What's New entries

Add **one JSON file per visible change**. Do not edit
`../../whats-new.json` — that file is a frozen legacy archive.

## Filename

`YYYY-MM-DD-short-slug.json` — date plus a unique slug so parallel PRs never
collide. Example: `2026-11-26-actor-search.json`.

## Schema

```json
{
  "date": "2026-12-17",
  "kind": "fixed",
  "platforms": ["iphone"],
  "ru": ["Если держать iPhone горизонтально, страница фильма умещается на экране"],
  "en": ["Holding the iPhone sideways, the title page fits the screen"]
}
```

- **One plain sentence per note**, middle length: clear to someone on that device without
  context, no extra detail, at most `AppChangelog.maxNoteLength` (100) characters, no
  «Mac:» / «iPhone:» prefix (Sasha 2026-12-17/18: paragraphs nobody reads, but «Текст на
  странице фильма как на iPhone» is too short to understand on an iPad). Good: «Теперь в
  настройках можно войти в Filmix и подключить свой сервер Lampac». A test fails on longer ones.
- `kind` — required: `new` (Новое), `improved` (Улучшено) or `fixed` (Исправлено). The
  popup and history group notes under these headings.
- `platforms` — which devices the note is about: `iphone`, `ipad`, `mac`, `tv`, `vision`.
  Leave it out when it is about every device. A device lists only its own notes; nothing
  shows the platform on screen. Notes of different kinds or devices go in separate files.
- **No `version`.** The marketing version comes from `date` and
  `../versions.json` (the first day of each version). Hand-written versions went stale
  after the 1.0 → 1.0.1 bump. An explicit `version` is only for an old entry whose date
  sits on the wrong side of a bump; never add one to a new entry.
- `date` — ISO date of the day the change lands; picks the version and sorts (newest first).
- `ru` / `en` — arrays, the same number of lines in each.
- Optional `id` — defaults to the filename stem when omitted.

## Rewording a shipped bullet

A changed bullet counts as new and pops up again. To fix wording without that, add
`["<sha256(new)[:16]>", "<sha256(old)[:16]>"]` (hex of the UTF-8 text) to
`../reworded.json`; the popup treats the new text as seen where the old one was.

## Bumping MARKETING_VERSION

Nothing to do by hand. When the bump reaches `main`,
`.github/workflows/whats-new-versions.yml` runs `.github/scripts/whats-new-versions.py`,
which adds `{"version": "<new>", "since": "<day of the bump commit>"}` to
`../versions.json` and commits it. The script can also be run locally.

The `WhatsNew` folder is an Xcode **folder reference**: new files under `entries/`
are bundled automatically — no `project.pbxproj` edit.
