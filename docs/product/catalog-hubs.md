# Pages of companies and tags, and following them

Asked for by Sasha on 2026-12-23, after another app's pages. iPhone, iPad and Mac;
Apple TV since 2026-12-25, opened from «Компании» on a title page: the logo, name and place, the order,
the titles. No filters and no «Подписаться» there.
Code: `Piratic/Views/Catalog/Hub/`, `TopicFollowStore.swift`.

- **prd** — A studio and a TV network open with their logo, name and «Подписаться»; a genre, a theme
  and a country open with the first title's picture and the narrower tags.
- **prd** — A company that is a network and a studio at once is one: one logo in «Компании», counted
  once, one page with what it showed and what it made (Sasha, 2026-12-26). TMDB numbers the two apart, so
  the name ties them, whatever its case («iQiyi», «iQIYI»); namesakes of two countries stay two unless
  they share the logo. `TitleCompany`.
- **idea** — Following it on that page and on its studio's page is one follow.
- **prd** — «Скоро» stands under the filters and follows them, as on a person's page; the titles that are
  out are then under «Вышедшие» with their own number. A studio with nothing out yet has all its titles in
  the one grid (Sasha, 2027-01-02). A studio's is open from the start, a tag's folded.
- **prd** — A studio's titles to come go by day, then the announced ones with no day yet, with or without a
  poster (Sasha, 2027-01-02); a genre's are the 40 most awaited, posters only. TMDB has no way to ask for the
  undated alone: they are picked out of the titles without a vote (`CatalogHub.unvoted`).
- **prd** — Posters / list is in the filter row, as on a person's page, not in the bar; «Перейти в» has the
  studio's own site beside TMDB (Sasha, 2027-01-02).
- **prd** — The titles are narrowed by the app's own filter sheet. No picture quality there: the list
  is TMDB's, and the rating is TMDB's too.
- **idea** — Rating order and rating limits leave out titles under 20 votes; year order does so for
  tags only. The number is Claude's.
- **idea** — The number beside «Фильмы и сериалы» is hidden when TMDB would count a title twice: a
  picked genre, or a network that is a studio too.
- **prd** — «Подписаться» on people and companies has a plus, then a quiet checkmark: the bell is a
  series' own.
- **prd** — A studio's plate fills the top of the screen, under the bar and the clock. Its name stands
  there until the logo comes, or instead of it.
- **prd** — A collection opens with the same header as these pages, a picture on top (Sasha, 2027-01-02):
  Кинопаб's collections and the lists of TMDB, Trakt and Иви somebody put together, not charts or a
  service's whole catalogue (`CollectionSource`). Under the name: what it is, how many titles, its
  subscribers and views. `PagePictureHeader` draws it for tags, collections and companies.
- **idea** — Its picture: TMDB's own for a franchise, else the first title's in the curator's order; it
  does not change with the sort. On Apple TV it stands behind the header's right side.
- **prd** — A company with no logo is named once, on the plate: no big name under it. «Подписаться»
  stands under the name on a narrow page; a wide one keeps it at the name's side, which is Claude's
  choice (Sasha, 2026-12-30).
- **prd** — With the admin token, «…» on a studio's or a network's page has «Картинки»: its logo and a wide
  picture for the top of the page, picked from TMDB's logos and the stills of its best known titles, from
  Photos, a file or a link (Sasha, 2027-01-02). The choice is kept by the worker (`/v1/page-art`), so every
  device shows it: the logo everywhere the company is drawn, the picture on its page. A choice taken back
  shows TMDB's logo again and no picture. `PageArtStore`, `PageArtEditor`.
- **idea** — With a picture the logo on it is white. Apple TV shows the choices and does not change them. A
  network that is a studio too has one choice for both.
- **prd** — A bar menu that only leads elsewhere («Перейти в») is an arrow; with anything to do in it,
  it is «…».
- **prd** — A person's titles have no common heading: the filters over them carry the numbers (Sasha,
  2026-12-25). They narrow by part and by films or series, each choice with its number: what is left
  once it is picked. The row, from the left: the filter menu («Где» with Кинопаб connected, «Скрыть»),
  on an iPhone the button to the other layout, the part, films or series, the order. All but the first
  two have their words and a ⌄, and the row scrolls on; with more room the layout is a switch at its end
  (Sasha, 2026-12-26).
- **prd** — The page opens on «Известные работы», the first of the parts, to see at once who it is; «Все
  роли» is the next one. Nothing that is not out yet is among them, so «Скоро» stands only under the other parts. It only picks titles out: their order is the order button's, newest first
  (Sasha, 2026-12-26).
- **idea** — Which ones: at most 20 and no more than half, by TMDB's votes, small parts, single episodes
  and work outside their trade counting for less, talk shows and appearances as themselves not at all.
  The rule and the numbers are Claude's (`PersonFilmography.featured`).
- **prd** — What a person has still to come stands under the filters and over the grid, open from the
  start; it is counted with the rest and follows the filters. A wide gap, folded or not, parts it from
  the released titles, which then stand under «Вышедшие» with their own number; with nothing to come
  there is no such heading (Sasha, 2026-12-25).
- **prd** — The bar names a person, a studio or a tag only once the name on the page has scrolled away,
  as on the title page (Sasha, 2026-12-25).
- **prd** — On Apple TV a person's page has the same parts as elsewhere: the portrait, name, roles and
  dates, «Подписаться», the filters with their numbers, «Скоро» and «Вышедшие», the part under each
  poster. The header itself never takes focus, its controls do. The page opens at its top on the order,
  the first of the filters; the portrait is as far from the top as from the side and as tall as the
  text; «Подписаться» is in the top right corner; two lines of the biography fade into «ЕЩЁ», and
  Select on them opens the whole (Sasha, 2026-12-25).
- **prd** — On Apple TV one line under a person's name has the name in the original, the age and the
  birthplace with its flag and short state: «Sylvester Stallone · 80 лет · 🇺🇸 New York City, NY»; then
  the roles, one capital for the line, a little brighter. The birthday is with the whole biography
  (Sasha, 2026-12-26; `Birthplace`).
- **prd** — The birthplace has the flag of today's country on every platform, before the place's own
  words: «🇷🇺 Moscow, Russian SFSR, USSR [now Russia]» (Sasha, 2027-01-02). Born in a state that is no
  more: today's country from the brackets, then the republic, then a well-known city; a place none of
  them settles has no flag (`BirthCountry`).
- **prd** — On Apple TV a company's page and a collection's have the same header: everything from the
  left margin, nothing centred, no focus on it. A company's logo stands over its name. The name is one
  size on all of them and on a person's, the lines under it one style; «Подписаться» is in the top right
  corner (Sasha, 2026-12-25: «надо везде слева тогда», 2026-12-26: «это не основное действие»).
- **prd** — The buttons under it, from the left: the order with its direction («Год ∙ сначала новые»,
  where focus enters, so the page opens at its top), films or series with their number and no icon,
  the look (the grid's icon without a word: «Постеры» and «Список» as on the Mac, and «Обложки»), and
  the search's filter icon with «Скрыть»: «Просмотренные», «Мои закладки», neither checked at first
  (Sasha, 2026-12-26). The last two are one choice for all these pages.
- **prd** — The filters of a person's page there have no icons but the order's. Only «Все роли» has the
  total, or «Известные работы» theirs: the source reads «Везде» alone (Sasha, 2026-12-26), films and series «Фильмы и сериалы».
- **prd** — A row of «Список» never says less than a captioned poster, on any page of titles and whatever
  Settings › Cards hides there: both names, the day, countries, genres, length, age, scores and the plot,
  and for Кинопаб the quality, sound and cast: all the source's list sends, with no request per row
  (Sasha, 2026-12-26). `MediaCardListText`.
- **prd** — At a row's end stand buttons: the bookmark and «…», before them the watched mark and «Где смотреть»
  where the title takes them (Sasha, 2026-12-26: buttons; which and in what order is Claude's choice).
- **idea** — An iPhone's row keeps «…» alone. On Apple TV a row is one stop for the remote: its marks are
  shown, the actions are in the menu under a long press.
- **idea** — A person's page on Apple TV has no choice of the look.
- **idea** — A follow made on Apple TV notifies on the other devices, where iCloud takes it.
- **idea** — On Apple TV a company's titles to come are a «Скоро» row over its titles, as a person's.
- **idea** — To come is a later day on TMDB, or no day and no votes; never a title Кинопаб has. With
  nothing out yet the titles stay in the grid.
- **prd** — People can be followed as well, from their page. Followed people and companies stand under
  the calendar on «Подписки».
- **idea** — A followed person or company is looked at twice a day at most; one notification names
  everything new of theirs, and its tap opens the latest. What was out at the moment of following is
  not news, nor is a part TMDB files as the person themselves.
- **prd** — A guest's follows are on «Подписки», in the menus with or without Кинопаб (Sasha, 2027-01-01).
- Apple TV's list and collection cards (Sasha, 2026-12-26): one gradient plate for all, white into a light
  grey (in dark from grey into nearly black), with the colours of the card's own covers breathed over it.
  Grey covers lend nothing. `TVUIKitCollectionFan.drawPlate`.
