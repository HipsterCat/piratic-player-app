# Pages of companies and tags, and following them

Asked for by Sasha on 2026-12-23, after another app's pages. iPhone, iPad and Mac; Apple TV has none.
Code: `Piratic/Views/Catalog/Hub/`, `TopicFollowStore.swift`.

- **prd** — A studio and a TV network open with their logo, name and «Подписаться»; a genre, a theme
  and a country open with the first title's picture and the narrower tags.
- **prd** — «Скоро» is folded by default and says how many titles it holds. A studio's go by day, with
  or without a poster; a genre's are the 40 most awaited, posters only.
- **prd** — The titles are narrowed by the app's own filter sheet. No picture quality there: the list
  is TMDB's, and the rating is TMDB's too.
- **idea** — Rating order and rating limits leave out titles under 20 votes; year order does so for
  tags only. The number is Claude's.
- **idea** — The number beside «Фильмы и сериалы» is hidden when a picked genre makes TMDB count a
  title twice.
- **prd** — People can be followed as well, from their page. Followed people and companies stand under
  the calendar on «Подписки».
- **idea** — A followed person or company is looked at twice a day at most; one notification names
  everything new of theirs, and its tap opens the latest. What was out at the moment of following is
  not news, nor is a part TMDB files as the person themselves.
- **idea** — A guest can follow and is notified, but has no «Подписки» page to see the list on.
