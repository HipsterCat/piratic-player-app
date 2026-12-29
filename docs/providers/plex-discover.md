# Plex Discover metadata

Plex Discover is the account-backed cloud catalogue. For playback, watch state and
media in the viewer's own Plex library, see [Media Servers](media-servers.md).

The app uses the Plex account token in the `X-Plex-Token` request header. The
response envelope is `MediaContainer.Metadata[]`. The endpoints are used by Plex
clients, but Plex does not publish a Discover API contract. The mapping below
uses the fields in [Plex's provider metadata schema](https://developer.plex.tv/pms/#section/Creating-a-Metadata-Provider),
the original Interstellar match fixture in `PlexSourceTests`, and
[Python PlexAPI's review schema](https://python-plexapi.readthedocs.io/en/latest/modules/media.html#plexapi.media.Review).

| Request | Fields and use |
| --- | --- |
| `metadata.provider.plex.tv/library/metadata/matches?type=1\|2&guid=…` | Exact IMDb match, or TMDB when IMDb is absent. `ratingKey` identifies the Discover item. |
| `discover.provider.plex.tv/library/metadata/{ratingKey}` | Title details with `includeGuids=1` and `includeReviews=1`. Fields missing here can be filled from the match response. |
| `metadata.provider.plex.tv/library/metadata/{ratingKey}/commonsensemedia` | Plex Pass endpoint. `CommonSenseMedia` can be on the container or the first metadata item. |

| Field | Use |
| --- | --- |
| `ratingKey`, `Guid[].id`, `publicPagesURL` | Plex ID, IMDb/TMDB/TVDB identity claims, Watch Plex link |
| `title`, `originalTitle`, `summary`, `tagline` | Name, original name, synopsis, tagline |
| `type`, `year`, `originallyAvailableAt`, `duration`, `contentRating` | Film/show context from the match, premiere with day or year precision, milliseconds converted to minutes for the title overlay, age rating |
| `Genre[].tag`, `Country[].tag` | Shared genre vocabulary and ISO country codes |
| `Role`, `Director`, `Writer`, `Producer` | `tag` name, `role` character or credit, `thumb` headshot, `order` credit order |
| `studio`, `Studio[].tag`, `Network[].tag` | Studios and TV networks |
| `Image`, `OriginalImage` | `type` selects the logo, cover poster and backdrop. `url` is the asset URL and `alt` is optional text. `Image` takes precedence over `OriginalImage`. The scalar `clearLogo`, `thumb` and `art` are fallbacks. |
| `UltraBlurColors` | Four hex values (`topLeft`, `topRight`, `bottomLeft`, `bottomRight`). Plex documents the array shape. Some PMS clients also encounter an object. Used when present with an image, a credit portrait or the default title art. |
| `Rating[]`, `imdbRatingCount` | `image` identifies the service, `type` the critic or audience score, and `value` is on a 0–10 scale. `rating`/`ratingImage` and `audienceRating`/`audienceRatingImage` can carry the same scores. |
| `Review[]` | `tag` is the critic, `text` the excerpt, `source` the publication, `link` the article, and `image` can indicate the verdict. |
| `CommonSenseMedia[]` | `oneLiner`, `parentsNeedToKnow`, `anyGood`, `AgeRating[]` (age, rating, type), `ParentalAdvisoryTopic[]` (label, positive, rating, tag), `TalkingPoint[].tag` |
| `key`, `guid`, `titleSort`, `isAdult` | Provider routing, sort and classification attributes. The app uses its own catalogue and presentation rules. |
| `theme`, `Image` entries of type `backgroundSquare` or `snapshot`, `Similar`, `Children`, `SeasonType` | Available in the provider schema. The title details request does not add episode reads or import theme audio, square art, or recommendations. |

Artwork goes through the shared image pipeline using public HTTPS URLs. Provider
paths that require credentials are not persisted as image URLs. Plex title facts
fill gaps in the existing source order. On the classic hero artwork route a Plex
image is a fallback after a confirmed worker image miss.


[Plex UltraBlur](https://developer.plex.tv/pms/#tag/Ultra-Blur) can also measure
an image through a media server. Discover's published metadata examples do not
guarantee an inline palette. The client uses any complete palettes in the
existing title response and keeps its normal color and artwork fallbacks where
Plex supplies none. There are no palette requests per person or per image.
