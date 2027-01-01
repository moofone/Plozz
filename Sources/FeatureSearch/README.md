# FeatureSearch

The federated search view: one search box that queries every active
provider (including Jellyfin, Plex, and Silo) in parallel, deduplicates results, and
ranks them with a shared policy.

## Responsibility

- `SearchView` + `SearchViewModel` — focusable tvOS search UI with
  debounced input, per-section results, and `LoadState`-driven
  loading/empty/failure rendering.
- `SearchSection` — mixed Top Results plus type filters for movies, shows,
  episodes, cast and crew, music, and other supported items. Searching a studio
  such as Pixar returns its credited movies directly in Top Results and Movies,
  even when the studio name isn't in the title. Credits come from the viewer's
  enabled libraries, not from discovery. Studio matches use the same per-account
  result limit as movie-name searches.
  Requestable discovery titles retain their own availability and detail route.
  Outside Apple TV Search, unowned titles without Seerr show “Not in your
  library”, and “More Seasons” is a separate cue for partially available shows.
  Apple TV Search marks posters as described under Apple TV results.
- Search automatically includes enabled music libraries on Apple TV and in
  iPhone/iPad builds with [Music](../FeatureMusic/README.md) enabled.
  Music ranks exact names and titles first, including an album or song title
  with its artist in either order, then prefixes, whole phrases, substrings,
  and related results such as songs from a matching album.
  In mixed Top Results, Music gets its own row. It leads when its best title
  match is stronger than the best video match; otherwise it follows the first
  video row. Single-column layouts preview up to three music hits. The Music
  filter follows Movies and TV Shows and shows all returned music matches.
  Music-only results show the full list directly. Songs start
  the audio player; artists, albums and playlists open on the Search stack.
  Plex, Jellyfin and Emby support audio playlist search; Subsonic/Navidrome
  `search3` returns artists, albums and songs only.
- `SearchDeduplicator` — collapses items that appear on multiple servers
  / accounts (same title + year + content type → one card with merged
  ids) so the federated view never shows obvious duplicates.
- `LibrarySearchQuery` — ranks literal titles before normalized and original
  titles, leading and weaker word matches. For broad searches, movie and series
  word matches precede episode hits. An exact multiword episode title can still
  lead partial title matches; equally strong movie or series matches win the tie.
  A trailing year also searches the
  title stem without discarding the literal query (such as *Blade Runner 2049*).
  For a single word like `Avatar`, library movies and shows matching the whole
  title or the complete first word precede request-only namesakes. A partial
  word or later mention gets no such preference. Multiword and year-specific
  queries keep exact matches first. Library ties keep provider order.
  Seerr can use the popularity already returned with
  a result to break a tie between two equally matching movies or two equally
  matching series. It cannot move a weaker match ahead of a stronger match,
  displace an unscored slot, or turn a trending title into a search hit.
  No LLM, extra popularity lookup, or personal play-count signal is involved.

For display, `spiderman` matches *Spider-Man* as a whole title, *Spider-Man 2*
as a leading phrase, and *Japanese Spiderman* as a later word. Searching the
full show name still puts it first even when it's only available to request.
Internal hyphens, slashes and middle dots between letters can be omitted.
A single compact word can also match complete leading words (*Iron Man*, not
*Iron Mankind*). These comparisons do not change voice actions or merge identity.

Dictated Search shows results rather than starting playback. On Apple TV,
"Play [title] on/in Plozz" (both `PlayPlozzVideoIntent` and the 27.3
`PlayPlozzSelection` action) opens Search at Top Results with focus on the top
hit so the viewer always sees the Top Hits and confirms before playback starts.
On iPhone/iPad, play actions ask for Siri confirmation before starting
playback. Separate foreground App Intents play a trailer or add/remove a title
from the active viewer's **Plozz** watchlist (not the Apple TV app's watchlist).
Remakes and distinct source copies prompt for a choice; a partial title alone
never starts playback or changes membership. These actions do not request
missing media or expose write actions through public links.

With the 27.3 SDK the app also declares Apple's video actions for movie and
show entities. Each entity identifies a particular viewer, server user, and
library copy. Name lookup and playback both recheck current provider access;
saved entities don't authorize playback or watchlist writes after a profile
switch. The watchlist confirmation names Plozz's list. Plozz doesn't donate
the household catalog or signed artwork URLs to Spotlight.

On iPhone/iPad, closing a Siri-launched player returns to the title’s detail
page without replaying the request. Closing that page returns to the previous tab.
**Review Missing Seasons** takes the show name as text, resolves exact series
matches after profile admission, and opens the existing season picker.
It never submits a Seerr request on its own.
Natural-language custom tools are subject to Apple's Siri AI Developer
Preview availability. tvOS does not expose that preview API.

**Video requests:** `PlozzVideoSearchQuery` takes the words of Siri's `VideoSearch` to
`SiriVideoCatalog.find`. An exact title in the viewer's library wins; otherwise
`MediaSearchPhrase` and `OwnedMediaSearch` answer as the search page would, with owned
titles only. A partial title or an episode finds nothing so Siri does not guess the wrong
title. On Apple TV this reads whole requests, and selecting `.play` routes through
`SiriVideoCatalog.searchQueryForPlayConfirmation` to Search Top Results rather than
auto-playing; iPhone and iPad pass no search catalog, so they find exact titles only and
ask for confirmation before starting playback. "Search Plozz" always sends the words to
the search page.
It is the Apple TV app's only `ShowInAppSearchResultsIntent`; Live TV has its own phrase, "Search
Live TV in Plozz". The app's name is dropped from the front of the words first.
Apple has no setting for a default video app, and doesn't say how Siri picks one when none
is named, so never promise it. Needs the final 27.3 SDK; beta 2 cannot compile it.

## Apple TV results

Both result grids draw one `SearchResultList`: sections and order from
`SearchSection.resultGroups`, repeated results removed, and captions formatted as
results arrive (kind and year or episode detail, “More Seasons”, “Watched”).
While focus is in the results, `SearchFocusOrder` keeps known titles in place and
appends new ones.

- With the System focus style, `SearchResultsGrid` is a UIKit collection view of
  `NativeTVLibraryCell`s that also owns the scrolling header (filter row, notes,
  tags, states). Updates are diffable differences, never reloads. The header owns
  its `FocusState`, because it lives in its own hosting view. While browsing, two whole
  rows show under the filters at the default density. A dimmed slice of the next row at
  the foot of the screen, and one of the row before (`SearchRowAbove`) under the
  filters, say that there is more. Scrolling moves both and draws neither.
- Highlight and Outline are drawn only by SwiftUI, so they keep `SearchCards`.

A search poster wears at most one badge, `SearchPosterBadge`: a plus when the
title is not in the library, a clock once requested, nothing when it is owned. Owned
titles wear the Library's watch marks, following the same settings. The native grid
bakes it into the poster bitmap off the main thread; the SwiftUI grid draws a flat disc.
VoiceOver reads the caption, then what the badge means.

The filter row is plain words with a faint chevron until a button has focus; Ask AI
keeps its glass.

### Titles like another

While `filters.similarTo` is set ("movies like Snatch"), the compared title is not
a filter button. `SearchComparedTitle` gives it the left of the screen: one focus
stop holding the name and a year, length and score line, which opens the title
picker (namesakes first). Its menu adds the title's page. The results take the
right, five across with leading captions (`PosterCaptionStyle.leading`).

`SearchScenePicture` is UIKit so it can follow the keyboard by observing the
results' scroll view, without SwiftUI scroll state. `SearchComparedPicture` picks
the picture once: a textless backdrop, then the title's own backdrop, then its
poster art (top-aligned, with an earlier fade). The library artwork preference
skips the lookups. Focus can enter the title from the results but not on the way
down from the keyboard, and Right returns to where it came from.

## Ask AI (Apple TV)

With an AI service saved in Settings, **Ask AI** leads the filter row, and sits
beside Add Filter on a title search. It is absent for an empty search box and on
kids profiles. The search field takes the sentence, a button under the stage sends
it (the tvOS keyboard has no key that does), and Back cancels without changes.
`SearchViewModel.followUp` applies the reply, so the new search loads behind the
stage while it shows the answer: applied or can't-do close by themselves or on any
press, and failures wait for Back or Select. `MediaSearchFollowUpNote` decides that
screen, the one line under the row, the Undo button and which filters light up.
Its icon and animation are `CoreUI.PlozzHalo`, a port of the design's Halo. The
keyboard's dictation isn't reported, so the halo stays ready until words are sent.

## Invariants

- Searching a person's name shows credited titles first, then people with round
  portraits. **Cast & Crew** shows just the people and opens the existing person
  page. A library person needs a matching credit in an enabled library; matching
  a character's name alone does not count. Results depend on the provider's credit
  metadata. For a complete multiword name, playable results stay first. Seerr can
  append titles the person is known for, but requestable titles that only mention
  the name stay in the media filters rather than displacing the filmography or
  portrait. **Cast & Crew** sits next to **Top Results** for a full-name match.
  Matching the final word of a multiword name (`Chalamet`, not `Chalam`)
  puts playable credits before catalog credits and incidental title mentions.
  An exact movie or series title still comes first. Given-name matches alone
  retain normal title ranking. Shares use stored credits without starting a scan.
  Search uses Seerr only when already permitted and does not contact a separate
  online people directory.
- A full-name search prefers the first matching library in account order, not
  the fastest response. Refreshes retain the visible person's route when possible.
  Confirmed person IDs (including
  Plex role aliases) join across responses. Without a shared person ID, an exact
  name plus two distinct, matching TMDb film or series credits can link sources.
  Credits from enabled libraries still count when their titles fall outside the
  displayed result limit. A name-only Plex credit stays on the title rather than
  producing a second person row without a working filmography.
  Conflicting person IDs and ambiguous matches stay separate; namesakes show a
  credited title when available. Search-opened pages query matched native handles
  and identified external credits, never a popularity-ranked lookup by name.
- In **Cast & Crew**, exact names come first. Among partial matches, Search uses
  the order from the already-authorized discovery response when available, then
  the number of distinct identified credits, keeping provider order for ties.
  On iPhone and iPad, people appear in a single list with round portraits,
  initials for missing artwork, and separators aligned to the names. The iPad
  movie and show results keep their grid.
- iPhone/iPad mix requestable titles into Top Results, Movies and TV Shows;
  they do not show a separate Not in Your Library filter. Posters stay in full
  color. Requestable titles have a filled plus inset 2 pt from the poster's top
  and trailing edges at standard density. VoiceOver announces “Available to request.” Compact
  posters are 56 × 84 pt at standard density, with a 14 pt circular corner
  (half the 24 pt badge diameter plus its 2 pt inset). The whole row still opens detail.
  An existing request replaces the plus with a clock in the same slot. Both
  use the standard poster card's symbols and artwork gradient. Neither icon is repeated
  beside the type/year; VoiceOver announces “Requested” for the clock.
  The compact unwatched flag is 24 pt at standard density.
  Series and season posters use the standard top-trailing unwatched-count badge
  instead of a watch mark when counts are enabled and positive. It follows the
  profile's attached/floating style; VoiceOver reads the count on the row.
  Individual episodes keep their season/episode code in the metadata. Progress
  stays at the bottom of the poster.
- Apple TV keeps the native search field and keyboard above Discover when the
  query is empty. Typing replaces the feed with results; clearing restores it
  without replacing the search field. Result types share one horizontal row of
  tags above the cards. The row scrolls with focus and fades overflow at its
  leading edge, inside the results pane rather than behind the keyboard.
  Entering the row from the keyboard or a result card lands on the active filter.
  Left and Right then change filters; leaving the row keeps the selection.
  A short press of the Siri Remote's Siri button invokes tvOS in-app dictation
  where supported. Submitting a title opens this same Search page at Top
  Results and leaves video playback; canceling dictation does neither. tvOS
  handles the microphone and supplies text, not audio. The app waits for an
  authorized profile and respects the available navigation destinations.
  Episode cards label the series and show the season/episode code and episode
  title, respecting spoiler settings.
- **Browsing belongs to empty Search.** Discover is on by default for eligible
  adult profiles regardless of Seerr configuration or old tab visibility. The
  opt-out lives in **Settings → Screens & Navigation → Search** and syncs with
  the profile's content preferences when settings sync is enabled.
  Eligible profiles retain Discover's
  feeds and filters; Search doesn't open a second top-level page. Clearing the
  query returns to browsing. A nonempty query with no matches never shows
  unrelated recommendations.
  The browse filter sits beside the first feed heading on Apple TV and in the
  top-trailing Search actions on mobile. Focusing the mobile field replaces
  the browse filter with Cancel; clearing text while editing does not restore
  the filter until editing ends. It does not reserve a separate row.
  When Jellyfin is among the active accounts, Trending can show its first four
  verified cards before the rest of page one. Filters and badges use the same
  ownership checks as the full page. **Not in your library** excludes matches
  verified in the viewer's enabled libraries. It replaces **Available now**;
  either choice can be combined with **Hide watched**. Leaving during that lookup does not advance
  pagination. Returning to a mounted Search retains its loaded rails while
  library matches refresh; ownership is not persisted as a shortcut.
- **Publish one ranked list per search on TV and mobile.** Libraries, studio credits and permitted
  discovery run concurrently. Search stays loading until it can rank their
  combined matches; a slow source can delay the first cards, but cannot reorder
  them after they appear. On-device title and studio lookups skip the network
  debounce. Native Mac opts into progressive results, so a completed local
  account can appear while remote libraries or discovery are pending.
  Season availability badges can update in place without moving cards.
  A same-query refresh keeps the previous list unless access is revoked; stale
  responses cannot replace a newer query.
- **Provider-agnostic.** Search calls go through `MediaProvider`; nothing
  here imports a specific provider.
- **Federated across active accounts.** Fans out over the active
  `[ResolvedAccount]` set from `AppState`, the same way `FeatureHome`
  does.
- **No matches are not an error.** When a library search finishes with no
  matches, Apple TV, iPhone and iPad show the same sad mascot and message
  (`CoreUI.PlozzEmptyStateView`). Idle, loading and failure stay distinct.
- **Compiles without UI.** `SearchPolicy` and `SearchDeduplicator` are
  plain Swift, Linux-portable, and unit-tested in
  `Tests/FeatureSearchCoreTests`.

## Candidate retrieval

An access denial from one parallel read can invalidate another successful
read for the same account. Do not publish that account's hits early.
Recheck library visibility and the current query after each lookup.
Recent selections also depend on server users, credential revisions,
hidden libraries, Kids restrictions, offline mode and discovery identity.
The profile ID alone is not a sufficient history key.

Try the literal query before treating a trailing number as a release year.
The number may be part of the title. Keep library exclusions on retries.

Missing spaces and misspellings are different. A joined title can hide
behind weaker hits. A typo retry requires no matching items or people.
In either case the index supplies a spelling, not a result. Confirm the
title through the same account's provider before showing it.

Never send a library-derived spelling to another account or to Seerr.
Discovery may retry a device dictionary correction of the user's input.

## Diagnostic submissions

Enable Share Crash Reports before reproducing and submit before restarting.
The in-memory journal clears on opt-out or restart. It holds up to 32 active
source attempts and the last 32 completed attempts for at most 48 hours.
An empty result, failure and cancellation stay distinct per source even
when another source succeeds.

Use source ordinals and report-local aliases. Exclude queries, titles,
names, account IDs, URLs, credentials and cursor values even with consent.

## Measuring title relevance

With `TMDB_BEARER_TOKEN` set, capture a public reference page set once:

```sh
python3 tools/search-relevance.py capture .build/search-corpus.json
```

Run `SeerServiceTests/SearchRelevanceReferenceTests` on a US-English
simulator with `TEST_RUNNER_PLOZZ_SEARCH_REFERENCE="$PWD/.build/search-corpus.json"`.
Save the build output as `.build/search.log`, then run:

```sh
python3 tools/search-relevance.py report .build/search.log .build/search-corpus.json
```

Separate missing candidates from poorly ranked hits. Reuse the same
snapshot for comparisons. It measures TMDB results, not a private library.
