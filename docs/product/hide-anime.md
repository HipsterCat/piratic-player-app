# «Скрыть аниме»

Settings › Sidebar / Tabs & Home, off by default, synced through iCloud (`AnimeVisibility.key`).

The setting is **prd** (Sasha 2027-01-01: as in Кинопаб's own Apple TV app); what exactly it hides
is Claude's reading of it.

**What is anime**: one rule, `AnimeRule` (PiraticMedia): Кинопаб's genre, or animation made in an
Asian language. Our worker applies the same rule (`isAnimeDocument`) and sends `anime` with each row.

**Hidden** from what the app offers by itself: Home's rows and banner, the Movies, Series and
Cartoons pages, the catalogue, other services' lists, studios, collections, «Похожие» and the
collections on a title's page, what is trending in Search. Rows, lists and collections made of anime
are not offered at all.

**Left alone**: search, a person's works, subscriptions, «Продолжить», history, bookmarks,
downloads, the Anime page and the anime sites' pages, a franchise's parts, a filter that asks for
anime. A studio or a collection that is mostly anime (Studio Ghibli) is shown whole; an anime's own
page keeps its like.

Кинопаб cannot leave a genre out, so the app does: `ContentStore` keeps every card and Home filters
what it paints; the grids read on past a page with nothing to show (`AnimeVisibility.firstShown`).
A new place that lists titles must do one of these, or use `HomeCatalog.guestShown`.
