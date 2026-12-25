# Кино Mail (kino.mail.ru)

Viewers' score out of 10 with its vote count; read for Russian TV shows, which often have a score
nowhere else («Бедняков +1»: 8.0 from 102). Read through the worker
(`workers/tmdb-proxy/src/kinomail.js`), `GET /v1/ratings/kinomail?ru=&title=&year=&series=1&imdb=`,
and as the `kinomail` key of `/v1/ratings/all`.

- No public API. Pages are server-rendered with their data as JSON: `/search/?q=`
  `window.__PRELOADED_STATE__SEARCH`, a title's page `window.__PRELOADED_STATE__EVENT_MOVIE`
  (`page_data.event_info`).
- `main_rubric_id`: 1 film, 11 series, 13 TV show. Addresses: `cinema/movies/{id}_{slug}`,
  `series_{id}_{slug}`, `tvshow_{id}_{slug}`. The slug can be an old working title.
- `rate.value` is empty while a title has few votes, though `count` is given: no score then. The
  microdata on the same page rounds the value down and is not read.
- `imdb_url` is filled for foreign titles, mostly empty for Russian ones. There is no Kinopoisk id.
- Match: the Title IDs `kinomail` key set by hand, else the site's search on the same name, kind and
  year ±1; a different IMDb id on the page rejects it.
- robots.txt keeps crawlers out of `/search/`: it is asked only for a title a viewer opens, the
  match kept 30 days (a miss 7), the score a day. Do not walk the catalogue.
- A page set by hand in Title IDs also gives its stills (textless backdrops) and poster to Change Images.
