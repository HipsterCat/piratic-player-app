# Media presentation — what type and genre change on screen

Implemented by `MediaPresentationProfile` (KinoPubBackend). Views ask the profile; the profile is
the only place these rules exist.

## Kinds

| Kind | What lands in it |
| --- | --- |
| `fiction` | `movie`, `serial`, `3d` — the default |
| `documentary` | type `documovie` / `docuserial`, or a documentary genre on any type |
| `concert` | type `concert` |
| `standup` | **genre 101** |
| `animation` | anime and cartoons (**genre 23**), any type |
| `show` | type `tvshow` |

**prd — The primary genre** (the one word shown — player, cards): **anime leads**, then
**animation** (*Мультфильм*); a title filed under both is anime first, the cartoon is the lesser
fact (user's call, 2026-10-04). Documentary leads by its type. `GenreVocabulary.primaryFirst`,
applied by the merge.

Type decides first, genre second. Genres are read in our vocabulary (`GenreVocabulary`,
PiraticMedia), which holds kino.pub's whole id list; a name only decides for an id that list lacks.
`tvshow` implies the *TV Show* genre, `documovie`/`docuserial` *Documentary*, `concert` *Concert*.

## Rules

**prd — People.** Directors are a name people know and a face they do not.

- The cast rail is **actors only, and `fiction` only**. Directors are never a portrait *in it*:
  they led that rail before, which spent the opening slot of the one section that exists because of
  faces.
- **prd — tvOS detail page, since 2026-10-06 (Sasha): a fiction title's directors are faces too — a
  group of their own, beside the cast, or a row above it when there are several** (*Cast & Crew:
  Director | Starring*, up to three directors, as search draws a person, with no profession on the
  cards; [detail-sections.md](detail-sections.md)). The old reason is gone: they no longer share the
  cast's rail, so they cannot take its first slot.
- `documentary` / `concert` / `standup` / `animation` / `show`: no faces at all, and no "Starring"
  line in the hero. Their people are text.
- **prd — `concert` line-up (Sasha, 2026-12-06: «отличить музыкальную группу а значит выводить как
  актеров красиво»).** The one exception to the line above: a concert's performers come from
  MusicBrainz (the band, or the solo artist, and the band's members), not from kino.pub's cast, and
  are shown as portraits — «Состав» for a band, «Исполнители» otherwise, with Wikidata photos. kino.pub's
  own concert cast stays text in Credits; the hero still has no "Starring" line.
- Everyone not shown as a face is a **Credits** card in the information table, beside the qualities
  and the languages: an author row always, plus the cast for the kinds that get no faces.

**prd — A TV show has «выпуски» (Sasha, 2027-01-01).** In Russian a `show`'s episode is «выпуск»
everywhere one is named or counted: «Все выпуски», «2 сезон, 10 выпуск», «5 выпусков». Scripted,
anime and documentary series keep «серия»; English says "episode" of both. Кинопаб's `tvshow`
decides; without Кинопаб, TMDB's kind (Reality, Talk Show, News) or those genres, unless a drama, a
cartoon or a documentary is filed there too. A line about many titles at once (new episodes in
«Подписки», Settings) keeps «серии». In code: `EpisodeNoun.of(titleID)`, its `noun:` in the
formatters, and the catalog's `<key>.issue` beside each string. The facts line and Home's banner
name such a title «ТВ-шоу», not «Сериал».

**prd — The hero's people (Sasha, 2026-11-08).** A column on the right of the title page hero,
bottom-aligned with the buttons, one line per role: «В ролях …» (fiction only), then «Режиссёр …» /
«Создатели …» on a new line. One person takes the singular label. `documentary` / `animation` /
`concert` / `standup` / `show` name no director or creator in the hero — nobody picks those by it;
the Credits card has them (cartoons dropped 2026-11-09). The column is there on tvOS, iPad and Mac
and never moves under the synopsis: when the window narrows, the synopsis and the column both get
narrower (2026-11-09). A phone has none.

**prd — The hero's facts line (Sasha, 2026-11-08, 2026-11-09).** No genre that restates the kind
in front of it (`MediaPresentationProfile.kindGenreIDs`: Концерт, Стендап, ТВ-шоу, Развлекательные).
A series airing says «с 2006» / «2006–»; its status follows the season count whatever it is, TMDB's
first (kino.pub's «finished» is not trusted). The status capsule sits above the line for now
(Diagnostics «Status badge inside the facts line» puts it back in it). When the hero speaks of one episode (Mac, iPad, Apple TV), the series' statuses
are silent and the capsule says «Финал сезона» over the season's last episode (Sasha, 2027-01-01).

**prd — Author.** kino.pub files a series' creators in the same `director` field.

- `serial` / `docuserial` / `tvshow` / `documovie` credit **creators**; everything else a
  **director**. The Credits row and the "More by…" shelf both say which.

**prd — The author shelf.**

- It covers the credited directors — **two at most, one request each**: a comma on `director`
  matches nothing (see [related-sections.md](related-sections.md)), so two names is two merged
  requests, and more than two is a crawl.
- Titled by role and count, with no name in it — with several credited people there is none to
  print: *More by This Director* · *More from These Directors* · *More by This Creator* ·
  *More from These Creators*.
- A shelf standing for several people has **no header link** — there is no one person page to open.
- `concert` and `standup` get no author shelf: that director is a TV credit nobody follows.

**prd — The videos rail's title (Sasha, 2026-10-26).** A concert's rail and a film's versions
rail say the count in the title: «4 видео», «2 версии», «5 версий», «21 версия». One item
keeps the bare name, «Видео» or «Версии». The separate number beside the title is off for now.

**prd — Person shelves, generally.** One card per film — the 3D and the flat entry of one title are
one card (`MediaItem.filmIdentity`). Picked by Kinopoisk rating, shown **newest first**, ties by
views: a rating is only as good as the crowd behind it and kino.pub does not guarantee a vote count.

**prd — One label per idea.** Whatever the author is called on a title, everything says the same
word: the hero's credit line, the Credits row and the shelf header. The hero read "Director" over a
page whose shelf said "More by This Creator".

**prd — Captions follow the shape (Sasha, 2026-10-06; rails 2026-12-26).** On tvOS a **rail** of
covers — Watch Now, Movies, Series (the same sections, whichever tab), the shelves under a title —
names **the focused cover only**: its title, one line, no year, like the trailers' row. The line
stands in the gap the row already has, so nothing on the page moves. A **grid** — a catalog, a
collection, a profile's credits, the Library — names every cover, a title and a second line. The
second line is **year then genre** («2024 Драма», «2019–2024 Драма» once a series has ended,
«2026 Драма» while it is ongoing), except in the Library's *Following*, where it is **how many
episodes of the series are still unwatched** («3 серии», «3 episodes»). Search keeps its captions
on its shelves: a result has to be told apart by its name.

**Following's count and order — Sasha, 2026-12-30.** Кинопаб lists only the followed series it
has unwatched episodes of; the others are counted here, «out by the calendar minus watched». An
episode is out from its known minute. One dated by day alone (a streaming drop) is out from
noon UTC of that day, never from the viewer's midnight: until then it is only on the calendar.
All covers stand in one order, Кинопаб's and the device's together: the series whose newest
episode came out last is first; an episode still to come never moves a series up.
An episode played to the end leaves the count when the player closes, whichever source it came
from (Sasha, 2027-01-01): Кинопаб's list is asked again once it was told, an episode Кинопаб does
not carry gets the device's own watched mark (`EpisodeMarkStore`).

**«Подписки» and «Недосмотрено» without an account — Sasha, 2027-01-01** («так а куда подписки
пропадают как исчезает кинопаб»). Кинопаб is one source of playback: both places stay in the menus
on every platform, and so does their content. «Подписки» is the device's own follows. When an
account goes (signed out, refused, or ended by another copy of the app) its followed series join
them, the ones watched to the end too, with the number of episodes it had left, so nothing watched
comes back as new. «Недосмотрено» is what was left unfinished on this device, then Кинопаб's list as
it last stood, then the earlier accounts'. A Кинопаб title opens its page there: nothing plays it
without the account. Settings › Кинопаб's «keep after sign-out» switches still decide what is kept.
Code: `KinoPubKeptLibrary`.

That is the default. **Settings › Appearance › Posters** (Sasha, 2026-12-26, after the Mac's card
settings) puts something else in the same line: the services' scores with their marks, one overall
score behind a star, or nothing; or a badge with either in the poster's top corner, its scores one
under another with the most voted on top. Ratings stand in one place, never in both: choosing one
turns the other off. Each shows on the focused poster only or on every one. The services' marks are in colour, in one colour, or in
one until the poster is focused. One colour is the service's own one-colour mark in the text's ink
(`inkImage`), never its colours drained; a service without such a mark (MyAnimeList) is drawn grey
until it has one. In the badge the marks stand before the numbers or at its right edge. Behind them
is the poster's own blur, a still made once per picture (`TVPosterFrost`), never a live effect. A title without scores says its name, a collection always
does, and a grid keeps its names: scores take the year's place there, never the episode count's.
Two scores at most, IMDb and Kinopoisk, TMDB where one is missing; on a service's own page
(MyAnimeList, Shikimori) that service's. Only what the card already carries: a poster never asks
for a score. Nothing here changes a poster's size or a row's height, and the badge lives in the
image's `overlayContentView`, so the system's focus motion carries it. The choice is `TVPosterLook`.

The two lines are the app's own (`TVPageCaptionView`), not the system lockup's footer: every captioned
cover has both, the second one empty when there is neither a year nor an episode count, and the cover's
art is the same height in every cell however far the grid has been scrolled.

## Not decided

- **Poster (vertical) and playable object (horizontal card).** No kind-specific rule yet; both take
  the fiction default. When one is decided it goes in the profile, not in the cell.
- **idea — the actor shelf still names the person** ("More with Крис Пратт") while the author shelf
  names the role. One of the two should move.
- **idea — voice actors.** `animation` could get its rail (and its cast shelf) back if we ever carry
  voice credits as such; kino.pub's flat `cast` string is not that.

## Verification

Everything above is **prd**: it builds on tvOS and iOS and the rules are unit-tested
(`MediaPresentationTests`), but nothing here has been watched on a device.
