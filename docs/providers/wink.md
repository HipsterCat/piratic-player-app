# Wink (wink.ru)

Rostelecom's streaming service. Read through the worker (`workers/tmdb-proxy/src/wink.js` in
piratic-watch), `GET /v1/wink?kp=&ru=&year=&series=1`.

- wink.ru answers only Russian addresses (abroad: 301 → block.wink.ru); the worker reads it through
  its Russian exit. Pictures (`images.restream-media.net/images/{file}`) answer abroad.
- Pages are server-rendered; `window.__REACT_QUERY_STATE__` holds the API answers:
  `["search_grouped", q]`, `["media_item", id]`, `["seasons", seriesId]`, `["episodes", seasonId]`.
- Score: `ratings.wink` out of 10, no vote count, no written reviews. `ratings.average` mixes in
  Kinopoisk/IMDb and is not used.
- Episodes: `order_number`, `duration` (s), `screenshots` (the episode's still). `short_description`
  is often the series' SEO text repeated on every episode («Смотреть … на Wink»): dropped.
- No external ids: Kinopoisk's own Wink link (poiskkino watchability) first, else Wink's search by
  the Russian name with the same year ±1 and kind.

App: `WinkSource` (PiraticMetadata/Wink), `ExternalRating.Kind.wink` under «Зрители», Settings ›
Integrations › Wink (`winkMetadataEnabled`). Episode stills for Russian/CIS series come through
the worker's episode-still fill (`src/ruepisodes.js`: KION, then Wink), not from the app.
