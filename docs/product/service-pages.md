# Service pages

A service (Кинопаб, soap4.me, MyAnimeList, Shikimori, Иви, Trakt) is a place of its own in the menu,
and its page shows that service's shelves only (Sasha, 2026-12-25). Code: `ServicePage`,
`HomeCatalog(service:)`, `SidebarPlace.Group.services`.

## Menu

- On Mac and iPad «Сервисы» stands between Главная and «Каталог». Rows carry the service's own mark.
- Which services show and in what order is set in the sidebar's own Edit: a tick and a drag
  (Mac, iPad). There is no separate settings window for it. iPhone has no sidebar, so Settings ›
  Tabs has the list and the «Главная ⌄» menu shows the ticked ones; Apple TV has it in Settings
  and shows the pages in the sidebar layout only.
- On from the start: all but Trakt. Кинопаб is there only while it is connected (iPhone's
  menu keeps it and its page offers to connect); the others need no account.
- Apple TV's sidebar is one list without section headers: Поиск, Главная, Моё, Сериалы, Фильмы, ТВ,
  Весь каталог and Подборки when ticked, Настройки, a divider, the services, a divider, the genres (Аниме first). Подписки, История,
  Закладки, the folders and «Не на Кинопабе» are sections inside Моё (Sasha, 2026-12-25).
- Catalogue order: Сериалы, Фильмы, ТВ, then the rest. Library: Загружено stands above История.

## Page

- Banner from the first shelf, which is what is new or current, never an all-time chart. No service
  name over the banner: the menu already says which page is open. The exception is iPad with its
  sidebar closed, where the top bar says only «Сервисы».
- Shelf titles do not repeat the service's name.
- Кинопаб: banner, its own Продолжить (titles from other sources are left out), one row of light
  capsules («Все» opens the whole catalogue with filters, then genres), its shelves, Подборки last.
- The rest: the worker's lists of that service; one with no answer in 8 s is left out,
  but while none has answered the page goes on waiting. No Continue Watching.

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

- First every part of the app once, each a way into its own page: the week's loudest, tags of ideas,
  the calendar of what is followed, series of the week, services to look into (all of them, ticked or
  not; Кинопаб's card offers to connect it), channels with what is on, critics' and all-time lists,
  streaming services, anime, reality, people, stand-up, cartoons, studios, documentaries, genres…
- Then ready collections (`/v1/lists`, only those named in the viewer's language) in turns with rows of
  a genre by decade, a theme, a country and a studio, and now and then a line of tags. The order is
  dealt once a day, so it does not change under someone who comes back to it.
- Four rows at a time, asked for before the page's end is seen. A list with no answer in 8 s or with
  fewer than five titles is left out; when nothing answers, the same rows are asked for again.
- iOS 26 draws all rows of a page at once, so there the feed stops at 60.
