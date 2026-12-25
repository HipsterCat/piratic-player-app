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
