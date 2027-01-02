# Media actions — labels and order

Where to look: this file (`docs/product/media-actions.md`), and the live mold
`#Preview("Action chrome")` in `MediaActionButtonStyle.swift`.

White / elevated fill is **focus**, not a permanent Play tint.

## Episode & time format (prd)

| Locale | Episode (with progress bar) | Fresh unwatched Play | Remaining time |
| --- | --- | --- | --- |
| **ru** | `1 сезон, 2 серия` | `1 сезон, 1 серия` | `Ещё 53 мин` · `Ещё 1ч 24 мин` |
| **en** | `S1, E2` | `Play S1, E1` | `53 min left` · `1h 24 min left` |

Episode and time wording come from [media-text.md](media-text.md) (short episode, medium time).

- Compact `S1, E2` / bare episode phrase is **only** when the progress bar is on the capsule.
- Unwatched series EN is `Play S1, E1` — not bare `S1, E1`.
- Series in progress: progress bar + episode label only (no time on the capsule).
- Film in progress: progress bar + remaining time only (`Ещё …` / `… left`).

## Fresh Play title by kind (prd)

| Kind | EN | RU |
| --- | --- | --- |
| Fiction / animation / documentary film | Play | Смотреть (not «Смотреть фильм»: it wrapped the iPad hero row, Sasha 2026-12-13) |
| Concert / stand-up | Watch Now | Смотреть |
| Series / show / docuseries (unwatched) | `Play S1, E1` | `1 сезон, 1 серия` |
| Series watched (replay) | `Replay S1, E1` | `↻ 1 сезон, 1 серия` |
| Film watched | Play Again | Пересмотреть |

## Row order by scenario

Legend: `[pill]` · `(circle)` · `…` = More (tvOS)

### Movie · unwatched
`[Смотреть]` · `[Трейлер]` · `(bookmark)` · `(✓)` · `(download)` · `(…)`

### Movie · in progress
`[▶ ▬ Ещё 53 мин]` · `[Просмотрено]` · `[Трейлер]` · `(bookmark)` · `(download)` · `(…)`

### Movie · watched
`[↻ Пересмотреть]` · `[Трейлер]` · `(bookmark)` · `(download*)` · `(…)`  
\* download only while not yet on disk — see Download below.

### Movie · several versions (`subtype: multi`)
`[Смотреть]` · `[Трейлер]` · `(bookmark)` · `(✓)` · `(…)`

One Play — `Смотреть` / Play Again. Not the first edition's
remaining time; that time belongs to its row in the sheet.
Select opens an Apple TV-style **Choose a Version** sheet: first row focused by
default; each row is a small poster, the version name, and one line (`Звук: …` /
`Audio: …`). The card hugs that content over the hero — the tvOS corner, a stroke
and a shadow — with no navigation bar and no plate behind the artwork.
The Versions rail under the hero stays for browsing. (Sasha, 2026-11-16; the row
was a joined runtime / quality / audio / subs list, 2026-11-14. Was one pill per
version, 2026-10-03.)

### Concert / multi-part · several videos (`videos` > 1, not `subtype: multi`)
`[▶ Концерт]` · `[▶ Don't Look Down]` · `[Трейлер]` · `«+ ещё N»` · …

Still one play pill per offered choice (main / next parts), Trailer between main
and extras, «+ ещё N» into the Videos rail. Not the film version sheet.

### Series · unwatched
`[1 сезон, 1 серия]` / `[Play S1, E1]` · `[Трейлер]` · `(bookmark)` · `(bell)` · `(✓)` · `(…)`  
Shuffle (icon before `…`) only when seasons > 5 and not subscribed — see below.

When a card in Following reports unwatched episodes, the title page opens with Play as
its main action and the known follow state. The episode name fills in when its details arrive.

### Series · in progress
`[▶ ▬ 1 сезон, 2 серия]` · `[Просмотрено]` · `[Трейлер]` · `(bookmark)` · `(bell)` · `(…)`

### Series · watched / rewatch
`[↻ 1 сезон, 1 серия]` · `[Трейлер]` · `(bookmark)` · `(bell)` · `(…)`

### The checkmark on Apple TV (Sasha, 2026-12-27)
- A press marks the film or the episode Play opens. A long press on a series asks «Отметить
  просмотр?» over short rows without glyphs: «14 серия» · «1–14 серии» · «Весь 1 сезон» · «Все серии (30)».
- One season is never named; two rows that would mark the same episodes are one
  (`MediaItem.watchedMarks`). The range starts at the first unwatched episode of the season.
- Nothing left to mark: the checkmark leaves the row, and «…» has «Убрать просмотр» (a series
  loses the mark on every episode). Focus goes with it to «…», never to Play.

### «Отметить просмотр ›» in «…» and card menus (Sasha, 2027-01-01)
- No row that would mark the same episodes as another (`MediaItem.widerWatchedMarks`): an only season
  has no row, «Все серии до» is there only with unwatched episodes before this one. Nine episodes of one
  season, opened on the first: «Только эта серия» · «Весь сериал». With one thing to mark there is no
  submenu. A card knows only its number of seasons, so it drops the only season's row.
- «…» on a page just opened lists everything known by then. «Оценить» of a series and «Отметить
  просмотр» need the details and stand grey in their places until those come.

### Series · awaiting next episode (promote Follow)
When the series is **ongoing**, **everything watched**, and the **next episode of the
last season on kino.pub has a date** on TMDB — ahead (any distance) or already aired and
not uploaded yet. The next episode opening another season does not count. (Sasha,
2026-10-03; was "airs within ~2 weeks".)

`[🔔 Подписаться]` · `[Трейлер]` · `[↻ Пересмотреть]` · `(bookmark)` · `(…)`

Follow is the labelled primary; Play is demoted to Replay beside Trailer.

**Focus:** the page opens on the row's main control (Follow here, else Play — Replay
included) and comes back to it from the player, even when the row changed meanwhile
(the last episode watched turns Play into Follow + Replay).

### Concert / documentary (non-episodic)
Same shape as movie, with the kind-specific Play title. No follow. No shuffle.

### Loading
On the Home banner and the title page, a compact spinner replaces the Play glyph.
The label and button size stay in place. Home keeps the current banner while Play is
preparing. Automatic loading stays on the button for up to five seconds from the press,
including any playback lookup. The player then opens and continues the same work.

Home may warm links for the visible, settled banner when it already knows the video ID.
It requests at most one warm-up per visit and fetches only that video's links.

## Download (prd)

Available on **any** title (when downloads are enabled on the platform) — not a series-only control.

| Phase | Button | More (`…`) |
| --- | --- | --- |
| Not downloaded | `(download)` circle | — |
| Downloading | same slot: **circular progress + pause** | — |
| Downloaded | **gone** from the row | **Delete download** |

iPhone keeps Download in the bar beside «…». Over a **poster** hero with no Trailer it stands in the
row instead: `(download)` · `[Смотреть]` · `(bookmark)`; there a downloaded film keeps its circle
(filled disc), which asks before deleting (Sasha, 2026-12-24).

Tap idle download = start current title/episode.  
**Long-press** on series download: whole season · all unwatched in season · all episodes.

**In menus** (cards, episodes, seasons, the row in «Загружено») «Скачать» goes while the very thing it
would download is queued, on its way, paused or on the device (Sasha, 2027-01-01). One that failed
keeps it, except in «Загружено», where «Повторить загрузку» stands for it. A series' card that names
no episode always has it: it opens the list of all episodes.

## Interactions (prd)

- **Mark Watched:** tap = mark current episode/film. **Long-press** (series): see «Отметить просмотр ›» above.
- **Bookmark:** multi-select folders, names alone with a checkmark, then a divider and **New Folder** (plus in a
  circle); no heading, no folder symbols; on Apple TV the menu stays open. In «…» and card menus the row is
  **Save to Folder… / Сохранить в папку…** with the bookmark symbol. One list everywhere: `BookmarkFolderMenu`
  (Sasha, 2026-12-27).
  On the Apple TV Home banner (Sasha, 2026-12-27) the press adds or removes; the long-press menu is there
  only with several folders: no heading, New Folder on top, a divider, the folders under it, next to the button.
  On Apple TV the card after an add with that button says to hold it for another folder, only when
  there are several (Sasha, 2026-12-27).
- **Home banner's Play on Apple TV** says «Смотреть» on every title, a started one too: «Продолжить» is wider
  and moved the buttons after it at each turn (Sasha, 2026-12-27).
- **Shuffle:** interim — icon circle immediately before More, only when the series has
  **more than 5 seasons** and is **not** on the watchlist. Never a labelled pill (that
  taller focus plate lifted the whole hero). Finer unwatched-count rules deferred.
- **Follow:** circle by default; **labelled primary** in the awaiting-next-episode case above.

## Rate («Оценить», 2026-12-23)

One sheet (`RatingSheet`) for a film, a series, a season and an episode: ten stars, when it was
watched, and the button on its own under them. Once rated, every entry reads «Ваша оценка: 8».

- **Where:** first in the title page's «…» (on tvOS the hero's); first tile of the ratings row
  (not tvOS); the menu of an episode and of a season; the season's Info, and the «…» of the episode's
  (Sasha, 2026-12-26; not tvOS). Not for what is not out.
- **Просмотрено:** «Сейчас» by default for a film or episode not watched yet. A whole season or
  series, and anything already watched, stays unmarked unless asked. tvOS has no date picker, so no
  «Выбрать дату».
- The rating is ours (`UserRatingStore`, iCloud); it never becomes Кинопаб's thumb. What the
  services take: [viewer-ratings.md](../providers/viewer-ratings.md).

## Card menu (prd)

One order on every card, on Кинопаб or not (Sasha, 2026-12-22), a divider between groups, an
empty group skipped (`MediaCardContextMenus.entries`):

1. iPhone/iPad only: the row of small buttons (Скачать/Найти · Сохранить · Трейлер).
   A title already in bookmarks shows a filled bookmark and «Убрать»: one press takes it out of
   every folder (Sasha, 2026-12-24).
   No Подписаться there: the word does not fit and broke in two.
2. Смотреть.
3. Keep and mark: Скачать · В закладки · folder submenu · Подписаться · Отметить просмотр. What the
   row on top already has is not repeated.
4. Go and share: Перейти к деталям · Открыть в новом окне (Mac) · Поделиться.
5. Убрать из «Продолжить просмотр».
6. Admin: Сменить изображения, picture links.

On iPhone and iPad a tap on the enlarged preview opens the card: the title's page, an episode's Инфо, the collection (Sasha, 2026-12-30).

**On Apple TV and the Mac a menu has only what a press on that card does not do** (Sasha,
2026-12-27). A still that plays has no «Смотреть», a poster has no «Перейти к …». A banner, a
trailer and a joined History card keep both: their press does neither (`MediaCardContextMenus.press`).

**«Продолжить» on Apple TV is one short list without dividers** (Sasha, 2026-12-27), in this order:
Перейти к сериалу / фильму · Отметить просмотр (episode, season, series; a bare checkmark) · Убрать из
очереди (a minus in a circle) · Подписаться · Сохранить. No folders there; the title page has them. Other Apple TV cards
keep the groups above and use the same words.

A video's card has «Открыть в YouTube» under the video's full name when it has a YouTube page:
on the title page with Play and the link, on Home («Трейлеры и тизеры») on top of the groups above.
It works while ours is still loading and stops that (Sasha, 2026-12-24).
