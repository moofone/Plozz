# Mock catalog — Plozz Live TV (glass guide)

One canonical mock per component. Drafts are drawn alone, approved by the owner, then ported into every canonical mock that shows them.

| Mock | Status | Shows | Ports into |
|---|---|---|---|
| `live-tv-remote-nav.html` | canon | Live TV guide: Siri Remote navigation, favourite filters, Watch / Multiview / Favourite / Info, reminders, reminder alert banner, route to the menu | — |
| `live-tv-guide-left-edge.html` | approved (Soft edge, both sides; ported 17:58) | Guide left edge after paging forward: one flush edge for every row + the "more this way" cue (options; Soft edge fades left once paged, right until the guide ends) | `live-tv-remote-nav.html` |
| `live-tv-hidden-rail.html` | draft | App menu hidden in the guide and in playback; slides in only on Left from the heading; clock moves off the menu (options) | `live-tv-remote-nav.html` |
| `live-tv-reminder-alerts.html` | approved (all devices, 24 Nov); tvOS banner ported into canon 25 Nov (`?s=alert`, `alert-switch`, `alert-missed`) | Reminder alerts: Apple TV banner (lower-right, dark glass, guide-row layout, ⏯ / ‹ glass buttons, never takes focus) while Plozz runs (guide, playback), Switch countdown, missed on launch, "from iPhone"; iPhone · iPad · Apple Watch · Mac notifications and actions; Turn On copy change. Assets: `assets/reminders-tv-guide.png` (still of canon `?s=guide`), `assets/plozz-icon.png` | `live-tv-remote-nav.html` (tvOS parts) |
