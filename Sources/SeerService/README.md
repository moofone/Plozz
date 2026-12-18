# Seerr connections

`SeerService` owns the active profile's saved connections, selected browsing
server, request destination, and credential lifecycle. Both app shells use the
same `SeerConnectionsView` and authentication implementation.

## Sign-in

- Existing authorized Jellyfin accounts can approve Seerr Quick Connect.
  Existing authorized Plex identities can exchange their Plex account token.
  Seerr 3.5.2 rejects Plex managed Home users without an email address; these
  identities must use another supported sign-in method. Never substitute the
  household owner's token to get around that server limitation.
  `AppRuntime.SeerProfileAuthentication` checks profile membership, credential
  revision, and the returned media-user identity.
  Jellyfin requests use the current `Authorization` header, including discovery
  and Quick Connect approval. If an older Seerr lacks Quick Connect, setup asks
  for the selected Jellyfin user's password instead of repeating a broken login.
- Manual Plex linking, Jellyfin/Emby username and password, and local Seerr
  email and password are offered according to the server's public capabilities.
  Media-server password fields allow an empty value for passwordless accounts;
  the server still validates the submitted credentials.
  Silo and other providers can use a supported Seerr login or an API key.
- `SeerSetupDiscovery`, owned by `SeerService`, prepares public server capabilities
  during the preceding first-run/new-profile onboarding steps on both platforms.
  The flow-level `prepareSeerrSetup` adapter observes approved account routes and
  profile identity, not a particular page transition. A five-minute in-memory
  successful result is reused on Seerr page entry; failed/empty preparation is
  retried, and explicit rescanning bypasses the cache. Reordering unchanged
  approved routes does not restart preparation.
  Known routes and the compatible Jellyfin plugin are checked concurrently.
  The first compatible ready response is usable immediately and cancels remaining
  discovery. A slow plugin or unfinished subnet scan does not block Continue.
  If no suitable known endpoint responds, discovery uses a bounded local sweep.
  Plugin lookups import only the URL, never an administrator key.
  Checks retain HTTPS, custom ports and base paths on known URLs, also trying
  their origin (including the standard web port) and the conventional `/seerr`,
  `/jellyseerr` and `/overseerr` paths.
  The conventional co-hosted port is 5055; local hosts can use HTTP on that
  separate endpoint, while public HTTPS hosts keep HTTPS. No arbitrary remote
  port scan or sibling-domain guessing occurs. Unknown custom addresses still
  need manual entry or a plugin-supplied URL. Discovery sends no media credentials
  to candidate servers, does not follow cross-origin redirects, and does not
  downgrade an HTTPS request. Only the existing Jellyfin plugin lookup uses
  that account's credentials against its own authorized media-server origin.
  Status and capabilities are checked within each concurrent probe. Discovery
  requests have a three-second resource budget, separate from interactive login.
  Jellyfin setup also checks the read-only Quick Connect status route without a
  secret. Its validation response confirms support without creating a login
  challenge or contacting Jellyfin; a missing route identifies password-only
  setup. This is shared by discovered, remembered, plugin-provided and manually
  entered addresses, including servers with backported support. Other HTTP or
  transport failures remain errors, not an inferred older-server capability.
  The shared `ServerDiscoveryRow` and bundled Seerr logo present the detected
  server in both suggested and manual setup, without a navigation chevron.
  Discovery labels use **Detected server** for one displayed result and
  **Detected servers** for several. Restored address summaries remain **Server**;
  an empty search remains **Servers**. Editable fields use **Seerr server address**.
  Scan progress uses the standard section-header indicator, not a second
  account panel or button spinner. The stable setup offers
  **Continue as [name]** for one matching profile account, and otherwise names
  the supported sign-in method. **Set up manually** and **Not now** remain available.
  Background discovery never opens forms. Manual scans retain all discovered
  choices; multiple matching accounts still require an explicit account action.
  Late results cannot replace user input or cross profile/account-route scopes.
  Leaving onboarding cancels unfinished work; cached data never grants sign-in.
  Generated local probes normalize Plex's IPv4 certificate hostname to its
  embedded address before deduplicating against the subnet sweep, so that one
  host appears once. Other hostnames and configured server URLs are unchanged.
  Discovery uses the shared named server row, with its address as secondary
  text and scan status in the section header. Manual address entry is separate.
  Selecting Seerr updates the current form, so its rows have no navigation
  chevron. An unfinished setup remembers its selected address per profile on
  this device and rechecks that server on relaunch instead of rediscovering a
  different one. This draft contains no sign-in session, does not configure
  requests, is excluded from pairing transfers, and clears after connection.
  Authorized Plex account choices refresh when the profile's resolved identity
  changes; pending authorization never substitutes the owner's credential.
  Continuing with a named, authorized Plex/Jellyfin account verifies that
  identity and saves it without a second confirmation in onboarding and Settings,
  including accounts explicitly selected from the existing-account chooser.
  Successful saves close the Settings account editor. Emby has no equivalent
  session exchange: a single profile-scoped Emby username can be suggested,
  but Continue opens an editable Emby username/password form. Local Seerr
  credentials are separate and never inherit the Emby username.
  Explicit Plex browser sign-in opens directly on iPhone/iPad, with a button to
  reopen it if needed. Only Apple TV shows a QR code and asks the user to scan
  with another device.
- When account reuse is supported, sign-in offers **Continue as [name]** for one authorized media account or
  **Choose existing account** for several, never an arbitrary first account.
  The native chooser shows usernames with their media-server names and addresses
  and resolves the selected ID against the current profile's available accounts.
  Media sign-in buttons use the shared provider logo before their action label,
  without a second line or standalone heading beside the Seerr address.
  The provider name remains available to VoiceOver.
  Local-account and API-key actions do not carry media-provider branding. Jellyfin's secondary
  action is **Enter username and password**; Plex retains its separate browser flow.
  Older Seerr instances without Jellyfin Quick Connect instead offer **Sign in
  with Jellyfin** and explain that a password is needed until Seerr is updated.
  A single authorized Jellyfin username is still prefilled in the password form;
  multiple accounts never select an arbitrary username. A missing Quick Connect
  route during explicit account reuse also switches to this explained password
  flow. Released Seerr versions before 3.4.0 do not support that exchange.
  Supported alternatives, including API-key entry, appear directly as full-width
  secondary buttons rather than in a menu. Password forms name the account type.
  On iPhone/iPad, credential rows use the shared sign-in field style: native
  placeholders, persistent accessible names, and no duplicate small top labels.
  The server address remains a native editable URL field, without a Change button.
  Editing cancels discovery and discards old capabilities, credentials and account
  choices. It never probes or authenticates until an explicit submit; password
  sign-in returns to checking the new server, while API-key entry clears its key.
  Finding a server never authenticates or saves an account. Password, API-key,
  and explicit Plex browser sign-ins
  show the authenticated identity for confirmation before saving.
- First-run and new-profile setup use a focused, optional onboarding page, not
  the saved-account Settings page. Saving the confirmed account advances setup;
  existing connections keep their request identity and show a simple Continue.
  Account lists and request-choice preferences remain in Settings.
- Every login uses isolated cookies, same-origin redirects, and an authenticated
  `/auth/me` check. Passwords are discarded. Sessions are stored in the device's
  secure store; expiration requires sign-in, never fallback to an administrator key.
  Uninitialized servers must be configured in Seerr itself.

## Display language

`SeerClient` sends BCP 47 language tags without formatting overrides for
Trending, Upcoming, search, requested titles, and seasons. Popular movies and
TV omit `language` because Seerr treats it as an original-language filter.

## Season episode lists

Season episode lists use the metadata source selected in Seerr. Its TVDB adapter
can put the episode count in the season header; Plozz recognizes that response
only when the episode rows corroborate the requested series and season. TVDB
episode IDs match TVDB IDs from the library, not TMDb IDs. A conflicting roster
does not replace the server's own episodes or establish missing-episode counts.

When a season is deleted or no longer tracked, a completed Seerr request does
not prevent requesting it again. Current season availability and other requests
for the same season and quality still apply. Re-requesting does not remove history.

## Defaults and authorization

The secure ledger is keyed by Plozz profile ID. Legacy API-key settings migrate
once for profiles that already exist, preserving their server-bound request user.
Later profiles do not inherit the household key. An unverified old user mapping
remains blocked until explicitly relinked, including after replacing its API key.

Only explicitly saved connections are choices, not users returned by Seerr's
directory. One connection requests directly. With multiple connections, **Account**
starts at **Ask each time** until the user explicitly picks an account. An older
browsing default is not an automatic request destination. Removing or replacing
the chosen identity restores the prompt if multiple accounts remain. A failed
request never switches to another account.

The first request with a real server, tier or quality choice asks once per
Plozz profile for movies and separately for TV. The question names the server,
quality, or both. Standard versus 4K alone is a quality choice. When named
servers share a tier, first use checks their profile lists until it finds a
quality choice; an unavailable alternative need not block the other servers.
If initial discovery fails, an explicit one-time default request leaves the
preference unanswered. A sign-in or permission failure still blocks submission.
**Ask every time** prompts for available choices, **Use Seerr default** keeps Seerr's rules, and
**Choose a default** remembers the selected options. The answer applies across
accounts, but fixed server and quality IDs belong only to the connection that
supplied them. Another connection can choose its own defaults without repeating
the introduction. Existing per-connection preferences take precedence.
Dismissal before completing the choices neither saves nor submits a request.

Movie and TV server and quality overrides belong to each saved connection.
When asking for the account, configure its preferences from that account's
detail page. **Seerr default** preserves one-tap requests without profile discovery.
**Ask each time** prompts only at the chosen steps with multiple eligible options.
Settings and requests preserve Seerr's order. Outside that first-use check,
only the resolved server's profiles are fetched. A fixed quality is scoped to its server and tier, so changing
servers clears it. When asking for the server, quality can follow that server's
default or prompt after selection. A missing saved choice blocks submission
rather than silently switching. Plozz never changes Seerr's configuration.

Opening Settings prepares request options for the selected connection only, not
for Kids profiles or accounts set to Ask each time. The Seerr page joins any
in-flight lookup and can immediately display complete results for 60 seconds.
These in-memory results are discarded on profile, connection or preference
changes. Failed or partial lookups are not reused. Submission never relies on
the Settings cache for authorization or server selection.

On mobile, the picker keeps one presentation identity while Seerr checks the
selected server. Each step has its own selection ID. Dismissing the picker
while the next step is loading cancels the request before submission.

Standard and 4K are separate Seerr request types. Only users with advanced or
manage-request rights can choose a specific Radarr (movie) or Sonarr (series)
server and quality profile.

Ordinary users never send server or profile overrides. Choosing a server alone
leaves Seerr's quality rules intact for sessions and mapped users. A single option
retains the user's defaults; an unmapped API key seeds the chosen service's defaults.
Cancelling any picker sends nothing. A 4K receipt does not mark the standard
copy or its seasons as requested. Quality selection applies to existing Request
actions, not to upgrades of titles already in the library.

Ordinary sessions always act as their authenticated user. Only explicitly
authorized API-key connections expose **Request as**. Kids restrictions and
live identity are rechecked before a request is sent. Profile or credential
changes invalidate pending authentication, selection, and request results.
Results from another destination must not become availability overrides for
the server currently being browsed.

The following request presets were adapted from [moofone/Plozz#26](https://github.com/moofone/Plozz/pull/26),
merged as `0864f5ed6b3a5f97b4856db58ec750aeba63edc3` (moofone).

Request options are explicit. `requestDestinations(for:)` lists the non-4K
Radarr or Sonarr servers, their quality profiles and root folders only for an
account whose fresh `/auth/me` permissions include Admin, Manage Requests or
Advanced Requests. `request(_:seasons:identity:options:)` sends the chosen
server, profile and folder instead of the account defaults; the permission is
checked again before sending. Options carry the Seerr server identity they came
from and are refused for any other server; a request never falls back to the
default quality after one was chosen. Quality and language rules, such as
"1080p or better, prefer French", belong in the Radarr/Sonarr profile.
Requests without options keep the behavior above.

Movie requests can ask for one audio format (`MediaRequestAudio`). Each format
maps by name to a quality profile on the default Radarr server (a profile named
for both Atmos and TrueHD counts as Atmos); Best Available sends no profile.
A chosen format without a matching profile fails the request rather than
downloading other audio. The default is stored per Plozz profile and a pick
lasts for one title; explicit options win, and TV requests ignore audio.
`requestAudioState(for:)` reports the open request's format from its
`profileId`. `switchToBestAvailable(_:)` moves that request to the default
profile with `PUT /request/{id}`, which Seerr allows only while the request is
pending: an approved request has already reached Radarr, so Plozz names its
format but offers no switch.

Movie and series requests can also ask for a resolution (`MediaRequestVideo`:
4K, 1080p or 720p), which maps by name to a profile on the default Radarr or
Sonarr server ("4K", "2160p", "UHD" and "Ultra-HD" count as 4K; a name
with two resolutions counts as none); the menu calls them "Up to 4K" and so on,
since such a profile takes the best release up to that resolution.
`MediaRequestQualityCatalog` resolves a resolution and audio pair to one profile
named for both. When the default profile's first word is a family shared by
other profiles ("Plozz Best", "Plozz 4K", "Plozz Best · Atmos"), only that
family counts, so the admin's profiles win over built-ins such as "Ultra-HD";
without a family every profile counts. Best Available sends no profile. Its
resolution is the default profile's, so the menu leaves that resolution out, and
an audio format is a profile at it or one naming no resolution. A missing pair
fails the request instead of downloading another quality. Defaults and
one-title picks work like audio. 4K comes from a profile on the regular server;
Seerr's separate 4K servers (`is4k`) stay unused.

Upcoming uses the selected connection's server-bound request identity for both
loading and cache ownership, including after changing an API-key request user.
It validates the personal request list before fetching title details, then reads
up to four details at a time without changing their order. For up to 128 titles
it keeps a decoded summary and the server's ETag in memory, scoped to the
connection, viewer, and language. Every refresh still checks Seerr: only a
`304 Not Modified` reuses a summary. Changed or untagged titles use the full
response; errors never return stale data. A permission check
or an unchanged conflict does not refresh Upcoming. A successful mutation or an
uncertain result after sending one still triggers a refresh.
It includes pending and approved personal movie and TV requests, deduplicating
season requests by media type and TMDB ID. Title details may omit `mediaType`;
the requested endpoint supplies it, while an explicit conflicting type is rejected.

## Upgrade searches for existing files

Under **Settings → Seerr → Upgrade Searches**, an authorized non-Kids profile
can save a separate Radarr or Sonarr base address and API key. These keys give
that profile direct access to the configured manager. They are per profile,
kept in this device’s Keychain, never transferred or inferred from a Seerr
connection. Use HTTPS, especially outside a trusted LAN. Saving a connection
makes no network request.

On Apple TV, **Request Better Version** sits beside Play/Resume on Home and
movie/episode/series details when an owned file is known to fall short of the
profile’s request-quality preference and no known accessible copy meets it.
It is also available in eligible item menus. Series Play/Resume compares the
actual episode it will play. A generic or unknown Best Available target and
missing file metadata do not imply a mismatch. If Seerr isn’t connected, set a
video comparison preference under **Upgrade Comparison** after saving a manager.

Radarr must match the movie’s TMDB ID; Sonarr must match the parent
series’ TVDB ID and the exact episode’s TVDB ID and season/episode number.
Both paths require one unambiguous existing record with a file. No title or
series-wide search, add, or profile/monitoring change is made. Only the resolved
movie or episode ID goes into the manager’s v3 command, using its existing
upgrade policy, not the comparison preference. A queued search is not a
promise of a replacement. If delivery is uncertain, check the manager rather
than immediately retrying. The client suppresses simultaneous submissions and
repeats within a minute of an accepted or unconfirmed command on that manager. The upgrade
search never creates, retries or updates a Seerr request.

## Device transfer

The additive `SyncSecretsBundle.seerrProfiles` field transfers profile-bound
API-key connections through the existing approved secret-transfer paths.
Imports are restricted to incoming/known profiles and never overwrite a locally
configured profile, including an intentional disconnect. Cookie sessions are
not transferred; sign in separately on another device. Legacy payloads can still
be imported. A legacy iCloud credential arriving after initial setup is imported
into eligible existing profile ledgers before reloading the active service;
configured profiles and intentional disconnects remain untouched.
Older peers cannot read the new profile-bound field and require
manual Seerr setup; exporting a household-wide key would expand authorization.

Core regressions live in `Tests/SeerServiceTests/SeerAccountConnectionsTests.swift`;
mobile layout and presentation coverage lives in
`Tests/iOSPresentationTests/ProfileSeerrSetupPresentationTests.swift`.
