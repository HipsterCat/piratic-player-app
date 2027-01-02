# Service pages

A service (Кинопаб, soap4.me, MyAnimeList, Shikimori, Иви, Trakt) is a place of its own in the menu,
and its page shows that service's shelves only (Sasha, 2026-12-25). Code: `ServicePage`,
`HomeCatalog(service:)`, `SidebarPlace.Group.services`.

## Menu

- Mac: Главная, Библиотека (Подписки, Недосмотрено, the bookmark folders, Загружено,
  История), Каталог (Сериалы, Фильмы, ТВ first; «Весь каталог» is off from the start), Сервисы. No «Коллекции»
  section, and no «New Folder» in Библиотека's header: it is in a title's bookmark menu (Sasha, 2027-01-01). Rows carry the service's own mark.
- iPad with one bookmark folder: «Закладки» is that folder under its name, and «Коллекции» does not repeat it.
- iPad's sidebar draws a line in place of each group's name: Поиск, Главная, Подписки, Закладки; Сериалы,
  Фильмы, ТВ (and Весь каталог, Подборки when ticked); the services; the genres; Недосмотрено, Загружено,
  История; the folders. Edit still ticks and drags inside each group, and the closed top bar still prints
  the group's name. «Коллекции» keeps its name: its header holds the folders' sort menu
  (Sasha, 2026-12-25).
- Mac's sidebar has Edit / Done in a section's header under the pointer: every row of the section gets a
  tick, those that cannot be hidden (the bookmarks) a dimmed one, so they all move aside alike (Sasha, 2026-12-26,
  2026-12-30). Ticks are in the viewer's system accent, not the app's monochrome tint (Sasha, 2027-01-01). Settings › Боковое меню has the same ticks. The services are dragged into order right in the
  sidebar, in Edit or out of it.
- On iPad which services show and in what order is set in the sidebar's own Edit: a tick and a drag. iPhone has no sidebar, so Settings ›
  Tabs has the list and the «Главная ⌄» menu shows the ticked ones; Apple TV has it in Settings
  and shows the pages in the sidebar layout only.
- On from the start: all but Trakt. Кинопаб is there only while it is connected (iPhone's
  menu keeps it and its page offers to connect); the others need no account.
- Apple TV's sidebar is one list without section headers: Поиск, Главная, Моё, Сериалы, Фильмы, ТВ,
  Весь каталог and Подборки when ticked, Настройки, a divider, the services, a divider, the genres (Аниме first). Подписки, История,
  Закладки and the folders are sections inside Моё (Sasha, 2026-12-25).
- Inside Моё on Apple TV there are as many rows of bookmarks as folders, each with the bookmark symbol
  and the folder's name, and no «Все закладки» beside them; without a folder the one row is «Закладки»
  (Sasha, 2026-12-26). A bookmarked title Кинопаб lacks is in
  «Закладки» with the rest; «Не на Кинопабе» is no place of its own
  (Sasha, 2026-12-26: «это одна папка»). «Дата добавления» is one order over both, newest first
  (Sasha, 2027-01-01). Кинопаб sends no dates, only its order: `BookmarkDateOrder` says how they are told.
  The list lines up with the collapsed menu above it: symbols centred on the screen's side inset, titles
  under the menu's title, as in the TV app's Library (Sasha, 2026-12-26).
- Catalogue order: Сериалы, Фильмы, ТВ, then the rest. Library: Загружено stands above История.

## Page

- Banner from the first shelf, which is what is new or current, never an all-time chart. No service
  name over the banner: the menu already says which page is open. The exception is iPad with its
  sidebar closed, where the top bar says only «Сервисы».
- Opened from Home's card on iPhone and iPad, the page has its name in the bar with the service's mark before it,
  white over the banner, whose top is shaded under it, the system's colour once the banner is scrolled away
  (Sasha, 2027-01-01). The iPhone's section menu button carries the mark too.
- Shelf titles do not repeat the service's name.
- Кинопаб's shelves on one page do not open with the same titles (Sasha, 2027-01-02: «Пацаны» led three in
  a row): a title stays on the first shelf that shows it, the next ones go on to others and ask for further pages
  before the page is drawn. The list behind «›» is whole. Also on Фильмы, Сериалы and the kinds' pages.
  Code: `HomeCatalog.fillRowsShortOfTheirOwn`.
- Кинопаб: banner, its own Продолжить (titles from other sources are left out), one row of light
  capsules («Все» opens the whole catalogue with filters, then genres), its shelves, Подборки last.
- The rest: the worker's lists of that service; one with no answer in 8 s is left out,
  but while none has answered the page goes on waiting. No Continue Watching.

- MyAnimeList and Shikimori: cards, the banner and the list a shelf opens show that site's own score
  in place of IMDb and Kinopoisk (Sasha, 2026-12-25); a title it has not scored, or on Shikimori has
  under 1000 votes for, keeps the usual ones. The score comes in the list's own answer
  (`ratings.mal`, `ratings.shikimori`), never by a request per card. The same lists on «Аниме» and
  Главная keep the usual scores. Code: `ServicePage.score(of:)`, `MediaScores.service`.

## Главная

Common to all services, with or without Кинопаб. Code: `HomeMix`, `HomeCatalog.isHome`.

- Banner, Продолжить (every source), «Новые серии», «Новинки», «Трейлеры и тизеры». Without
  Кинопаб TMDB's charts stay around them.
- «Новые серии» and «Новинки» are one row each out of the services ticked in the menu, taken in
  turns in the menu's order, every title once, with no service named. Shikimori and Trakt have
  no list by date and add nothing. «Новинки» leaves out titles older than last year.
- Кинопаб's shelves are on its own page, whose banner is Кинопаб's latest 4K, not Home's chart.
  Apple TV with the tabs on top has no service pages, so there Home keeps them under the common rows.
- «Новые серии» and «Новинки» have «›»: the whole row as a grid, every ticked service's list paged on
  in the same turns (`HomePlaceView`).

### The feed

Under those rows Home goes on for as long as it is scrolled (Sasha, 2026-12-25: «она должна
суммаризировать по всем разделам и быть бесконечной лентой»). The same for a guest. Code: `HomeFeed`
(what is loaded), `HomeFeedEntry` (what there is and in what order), `HomeFeedShelf` / `HomeFeedTV`.

- First every part of the app once, each a way into its own page: the week's loudest, themes,
  the calendar of what is followed, series of the week, services to look into (all of them, ticked or
  not; Кинопаб's card offers to connect it), what is on TV now and what is coming, critics' and all-time lists,
  streaming services, anime, reality, people, stand-up, cartoons, studios, documentaries, genres…
- Each service has a row of its own among them (Sasha, 2026-12-26): its mark as a disc, its name, «›» to its
  page (`MediaRow.mark`, `ServiceMark`). What is popular there now; Кинопаб's is its novelties, and only with an account.
- Among them stands what is new and what is on where (`HomeFeedLists`; Sasha, 2026-12-26, after TMDB's own
  shelves): in cinemas, new episodes today, series back with a new season this week (the worker's
  `/v1/lists/week/returning`), premieres of the month, out on digital, new on streaming, coming films and
  series, hidden gems, Oscar winners, and the charts of Netflix, HBO Max, Disney+, Apple TV, Prime Video,
  Кинопоиск. «Digital releases only» leaves out those in cinemas and those to come. Not there: «for rent» and
  «free», which TMDB knows for the US and few other countries only.
- Then ready collections (`/v1/lists`, only those named in the viewer's language) in turns with rows of
  a genre by decade, a theme, a country, a studio, a year, an actor and every streaming service, and now and then a line of tags. The order is
  dealt once a day, so it does not change under someone who comes back to it.
  The first line of tags is «Кино по темам», those further down are «Другие темы» (Sasha, 2026-12-27: «Идеи на
  вечер» with «Ремейк» and «По вебтуну» under it said nothing). The lines hold only themes that are clear by
  themselves (`HomeFeedEntry.plainThemes`). Capsules stand in two lines that scroll as one, in three on the Mac when
  there are many (Sasha, 2026-12-27: one line of such small things goes unnoticed), Apple TV keeps one; «›» opens every tag by genre. A theme one of the genres' colour
  drawings fits wears it (`themePictures`), the others their emoji.
- Four rows at a time, eight once there are two dozen, asked for before the page's end is seen, and none waits more than 8 s: a late
  row is asked for again further down, three times at most. A list with fewer than five titles is left out; when
  nothing answers, the same rows are asked for again.
- Apple TV: «Без концертов» and «Настроить» stand above the feed, nothing under it, so Down never ends on
  a button.
- No page of shelves has a button for more, Apple TV's included (Sasha, 2026-12-26: each press added rows
  above the button, which kept the focus, and the page ran away). Rows are asked for seven ahead
  (`TVPageCollectionViewController.sectionsNearBottom`) and only ever added at the end: a page that does end
  gets «Настроить» after its last shelf.
- Movies and Series go on in the same way under their own shelves, with films or series alone and the
  streaming services (`HomeFeedEntry.feed(of:)`; Sasha, 2026-12-26). A list named as a shelf above is left out.
- «Новые серии» and «Новинки» go on along the row as the others do. The «Показать все» card at a row's
  end is switched off (`HomeFeedTV.showsAllAtRowEnd`; Sasha, 2026-12-26).
- A row's page shows what the row shows, in the same form (Sasha, 2026-12-26): «Трейлеры и тизеры» opens
  the trailers on wide stills that play (`TrailersListView`, on every platform), never posters.
- Apple TV has no navigation title, so every page a row or a genre opens is a `TVPage` with the row's name on
  top (`TVPageMasthead`) and `.ignoresSafeArea(.container, edges: [.horizontal, .bottom])` (Sasha, 2026-12-26).
  A bare grid is laid out inside the safe area: no name, and narrower than the row it came from. To look at
  Кинопаб's pages signed out: `-PIRATICLibraryFixture YES -PIRATICFixturePage shelf|genre|continue|catalog|collections`.
- Apple TV: a row's title is a button (`TVPageSection.opensWhole`; Sasha, 2026-12-26). Down passes it by.
  Once focus is in the row a chevron on a soft filled disc (no outline, as Apple's) shows by the title, and Up leads there, with the
  system's round plate; Down goes back to the same card. The row's height never changes. The calendar has
  no page on Apple TV, so its title stays text.
- TV is events, not channels (Sasha, 2026-12-26: the list of channel logos was dull). «Спорт в эфире» is what
  is on: live first, then by how notable it is; «Скоро в эфире» is live broadcasts of the next day by their
  start. Each has a picture: the guide's, or the two teams' crests on their colours. News, studio talk,
  reviews and round-the-clock repeats stay out, and a match on several channels is one card. The worker
  picks (`events` of `/v1/epg/kinopub`), `TVBroadcasts` sorts by the clock. A coming one opens what it is
  and when, not the player. The channels themselves are on «ТВ». Their cards are Continue Watching's in size and
  build on every platform (Sasha, 2026-12-26: a video is never smaller there): `ShelfMetrics.landscapeShelf`; on
  Apple TV four across, the name in one line with focus.
- Every row's header has «›» (Sasha, 2026-12-26). Tags, genres, countries, decades, services, streaming
  services, studios, people and broadcasts open whole on a page of their own (`HomeSectionView`): the tags by genre,
  the others with more than the row holds. A row of studios alone does
  not say «Студия» under each.
- The capsules' shadow is one for the whole line, wide and faint (`capsuleShadow`).
- A service's card is its large mark in the middle of its own colour, as the streaming services'
  cards are, and nothing else (`BrandPlate`; Sasha, 2026-12-26: covers or one main film would look
  the same on all of them). Muted in dark. Under the
  pointer both kinds of card darken as posters and stills do (`CardHoverShade`).
- **Streaming service pages** have a Follow button, as company pages do (Sasha, 2027-01-02).
  A service can have a compact banner with a solid edge, as Disney+ does. On pages with a toolbar,
  the title and Follow button are in that bar. Over the banner the bar is bare and the title is white.
  On iPhone the title first appears when the banner scrolls out of view. The bar returns to its usual
  appearance at that point. Follows use the same library and new-release notifications as other follows.
- No year in a row's name unless the row filters by it: Rotten Tomatoes' «Best of 2026» goes by US
  releases, so a fifth of it is dated 2025 on our cards. That row is «Критики в восторге».
- iOS 26 draws all rows of a page at once, so there the feed stops at 60.
