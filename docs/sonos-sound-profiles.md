# Sonos sound profiles

Opt-in, tvOS only. When Plozz starts playing something, it can put a Sonos
home-theater speaker into a sound profile chosen for that kind of content, and
put the speaker back when playback stops. Plozz changes only the speaker's own
settings over the local network. It never alters Plozz's demux, decoding, or
audio output, so what reaches the speaker over HDMI/eARC is unchanged.

## Controls

All are local UPnP `RenderingControl` actions on the speaker (port 1400).
"Observed" values were read from the owner's Arc Ultra (firmware 27.3).
Ranges come from the SoCo project unless marked otherwise.

| Control | Sonos app name | Protocol | Range | Observed |
|---|---|---|---|---|
| Volume | Volume | `GetVolume` / `SetRelativeVolume` | 0–100 | 12 |
| Mute | Mute | `GetMute` / `SetMute` | on/off | off |
| Bass | EQ › Bass | `GetBass` / `SetBass` | −10…10 | 0 |
| Treble | EQ › Treble | `GetTreble` / `SetTreble` | −10…10 | 0 |
| Loudness | EQ › Loudness | `GetLoudness` / `SetLoudness` (Master) | on/off | on |
| Night sound | Night Sound | EQ `NightMode` | on/off | off |
| Speech enhancement | Speech Enhancement | EQ `SpeechEnhanceEnabled` | on/off | on |
| Speech enhancement level | Speech Enhancement level | EQ `DialogLevel` | 1 Low, 2 Medium, 3 High, 4 Max | 2 |
| Surrounds | Surrounds | EQ `SurroundEnable` | on/off | on |
| Surround level, TV | Surround Audio › TV level | EQ `SurroundLevel` | −15…15 | 0 |
| Surround level, music | Surround Audio › Music level | EQ `MusicSurroundLevel` | −15…15 | 0 |
| Music surround playback | Music Playback (Ambient/Full) | EQ `SurroundMode` | 0 Ambient, 1 Full | 1 (Full) |
| Height level | Height Audio | EQ `HeightChannelLevel` | −10…10 (Sonos app; to verify) | 2 |
| Sub | Sub | EQ `SubEnable` | on/off | on |
| Sub level | Sub level | EQ `SubGain` | −15…15 | 2 |
| TV Dialog Sync | TV Dialog Sync (formerly Audio Delay / Lip Sync) | EQ `AudioDelay` | 0 (off)…5 | 0 |

The Speech enhancement level mapping was verified on the owner's Arc Ultra:
setting Low read back 1, and Medium read back 2. High = 3 and Max = 4 are
inferred.

The following are deliberately excluded:

- **Absolute `SetVolume`.** Volume moves only by relative steps (see Volume rules).
- **`SubCrossover` (50–110).** It exists only with Sonos Amp.
- **Fixed output, Trueplay calibration, status LED and button lock.** These are
  not sound-per-content settings. On this speaker, fixed output is unsupported
  and calibration is not available.
- **Playback, grouping and queue actions.** These are never available.

Plozz probes each control once when a speaker is chosen. Controls that fail to
read (for example, height on a Beam, or sub without a sub) are hidden for that
speaker.

## Profiles

A **profile** is a set of overrides. Each control is either **Don't change**
(the default) or a target value. Only overridden controls are ever written.

Content profiles:

| Profile | Applies to |
|---|---|
| Movies | `MediaItemKind.movie` |
| TV shows | `.episode` (and series playback) |
| Live TV | Live channel playback (not yet reported; hidden) |
| Music | Plozz music playback (not yet reported; hidden) |
| Other video | Everything else Plozz plays (home videos, files) |

Live TV and Music start playback through other paths. Their profiles stay
hidden until those paths report playback start and stop.

**Night** is a modifier rather than a content profile. It has a time window,
such as 22:00–07:00, and its own overrides. Inside the window it is layered on
top of the content profile, and its value wins for any control both define. A
typical setup is Night sound on, Speech enhancement Medium and Volume limit 20.

Each profile can be enabled or disabled independently. A disabled or empty
profile changes nothing.

## Volume rules

- **Start volume** (optional): when a profile is applied, Plozz moves toward
  this level.
  - Lowering happens immediately.
  - Raising happens in steps of at most 5, about 3 per second.
  - It never goes above the profile's limit or the global maximum (default 40).
- **Volume limit** (optional): if the speaker's reported volume rises above the
  limit while the profile is active, Plozz lowers it back to the limit. This
  applies whatever caused the rise: the remote over CEC, the Sonos app, or
  anything else. The overlay shows "Limited to 25". This is the only rule that
  acts during playback, and only downward.
- Plozz never raises volume because content stopped. Undo restores volume only
  downward, if the original was lower, and only if nobody has touched it since
  (see below).

## Lifecycle

Plozz keeps a snapshot of the speaker's values before it changed anything.
The snapshot is persisted before the first write, as `SonosSoundRestoreRecord`,
generalized to a map of control → {original, applied}.

| Event | Action |
|---|---|
| Playback starts | Read the controls the active profile overrides. Persist originals, then write the targets. |
| Content changes without stopping (next episode, Up Next into a movie) | Compute the new profile. Write only the differences. Keep the first originals. Restore controls the new profile no longer overrides. |
| Night window begins or ends during playback | Same as a content change. |
| Playback stops (player dismissed or ended, music stops) | Restore. |
| App moves to background (Apple TV sleep, Home button, another app) | Restore inside a background-task assertion. Playback is still considered active. |
| App returns to the foreground | If playback is still on screen, re-apply. Otherwise finish any pending restore. |
| App launch (no content playing) | Finish any pending restore. This is the safety net for crashes and power loss. |
| User turns profiles off, or changes speaker | Restore immediately. |

### Restore rules

- Restoring works **per control**. A control is put back only if the speaker
  still reports exactly the value Plozz applied.
- If the user changed it during playback, from the Sonos app or the remote,
  their choice is kept and that entry is dropped.
- The record is cleared once every entry has been restored or dropped. A failed
  request keeps its entry for the next trigger. Plozz never retries in a tight
  loop.

### Ordering

- All speaker calls run on one serial queue, off the playback path. Playback
  start and stop only enqueue work and return.
- Before writing, each step re-checks that the triggering state still holds.
  Fast start/stop/start sequences therefore converge on the latest state.
- Write order for speech enhancement is level, then switch. Other controls are
  independent.

## Configuration page

The page is at Settings › Playback › Sonos. Its rows appear in this order:

1. **Show Sonos volume** (existing master switch).
2. **Speaker** (existing picker).
3. **Audio format** (existing: Show when it changes, or Always show).
4. **Sound profiles** › opens the profiles page.

The profiles page shows:

- A short explanation: "Plozz changes these speaker settings when playback
  starts and puts them back when it stops."
- One row per profile, in this order: Movies, TV shows, Live TV, Music, Other
  video, and Night (with its hours). Each row shows a summary of its overrides,
  such as "Speech Medium · Night sound · Sub −3", or "Off".
- **Status:** the active profile, when it was last applied or restored, and
  whether a restore is pending, for example "Restore pending: speaker
  unreachable".
- **Restore speaker now:** runs a restore immediately.

A profile's detail page shows:

- An **Enabled** toggle (Night also has From/To times).
- **Use current speaker settings:** reads the speaker and fills every visible
  control with its current value. The user then sets the controls they don't
  care about back to Don't change.
- Sections:
  - **Volume:** Start volume, Volume limit.
  - **Dialogue:** Speech enhancement (Don't change / Off / Low / Medium / High
    / Max), Night sound (Don't change / On / Off).
  - **EQ:** Bass, Treble, Loudness.
  - **Surround:** Surrounds, TV level, Music level, Music playback.
  - **Height:** Height level.
  - **Sub:** Sub, Sub level.
  - **Sync:** TV Dialog Sync (Don't change / Off / 1…5). Useful per content
    when, for example, live TV and files are offset differently.
- The tvOS Settings app has no Slider or Stepper. Each numeric control is a
  menu picker with "Don't change" plus its range, such as −10…+10. The current
  speaker value is marked in the menu ("+2 · current") so the user sees the
  baseline.
- **Preview:** applies the profile now and restores it when the user leaves the
  page. This uses the same lifecycle as playback, with the Preview as the
  trigger.

The overlay shows applied changes once, for example "Movie profile · Speech
Medium · Night sound". Restores are silent unless something could not be
restored.

## Storage and scope

Profiles are stored in the same device-local `SonosVolumeSettings` storage,
under the key `com.plozz.sonosVolume`. They are kept **per speaker**, keyed by
its Sonos UUID (`deviceProfiles`), because the available controls differ by
model. Each speaker has a `profiles` map from content to overrides, `night`
with its window, and the set of controls it answered when probed.

## Per-model controls

The page shows a control only if the model has it *and* the speaker answered a
read for it. Some speakers answer reads for hardware they lack; a Play:5, for
example, reports a height level. On the owner's network:

| Model | Controls offered |
|---|---|
| Arc Ultra | Everything in the table above |
| Arc, Beam, Ray | Speech enhancement on/off (`DialogLevel` 0/1, no levels), plus Night sound, surround, sub, EQ and TV Dialog Sync; height only on Arc |
| Play:5 and other music speakers | Bass, Treble, Loudness, Sub and Sub level (when paired) |

## Speaker illustrations

Each discovered device is drawn by model using original Plozz SVG
illustrations (`SonosSpeakerArtwork`). They are not Sonos artwork:

| Illustration | Models |
|---|---|
| Oval tube | Arc, Arc Ultra |
| Wide oval face, pinched waist | Era 300 |
| Rounded cube with a vertical opening | Sub (Gen 1–4) |
| Cylinder with a horizontal slot | Sub Mini |
| Landscape box | Play:5 / Five |
| Generic compact speaker | Every other model, rather than a wrong silhouette | They are not per-profile Plozz users
and are never synced. The speaker belongs to this Apple TV.

The restore record is stored separately, under `com.plozz.sonosSoundRestore`,
so a corrupt settings file can't block a restore.

## Safety invariants

- Writes only come from the closed action and control allowlists
  (`SonosAction`, `SonosEQSetting`). Every value is range-checked before
  sending.
- Volume moves only by relative steps, and never above the effective limit.
- Nothing is written unless the user enabled profiles and the matching profile
  has an override for that control.
- Restore never overwrites a value the user changed after Plozz applied its
  own.
- Speaker calls never block or delay playback start, stop, or seeking.
- Plozz's audio path is untouched.

## Verification

- **Unit tests** cover each lifecycle event, per-control restore and
  user-override detection, content-change diffs, Night layering, volume
  ramp/limit, the persisted-record safety net, and allowlist and range
  rejection. They use the fake speaker and a fake clock.
- **Hosted tvOS checks** cover the profiles page focus order, menu pickers,
  and the overlay summary.
- **Hardware (owner-authorized):**
  - Apply and restore each control once on the Arc Ultra at a low volume,
    reading back after each step.
  - Verify the height range and the High/Max level mapping.
  - Suspend during playback and confirm the restore.

## What the player is sending

The Sonos volume panel adds one line while a Plozz video plays: whether Plozz
sends the audio unchanged, re-encodes it, decodes it to PCM, leaves it to the
system player, or sends none. The value is the engine's existing delivery
report (`EngineLiveTelemetry.audioDelivery`), read by the app shell once a
second and handed to `SonosVolumeService.playbackAudioChanged`. It describes
what Plozz does, not the codec; the speaker's own input format stays the
evidence for what arrives. SonosControl still has no dependency on the player
or the engine, and nothing is changed in either.

## Doubled-up settings

Two player options do the same job as a speaker setting:

| Player option | Speaker setting |
|---|---|
| Audio Delay | TV Dialog Sync |
| Dialogue Enhancement | Speech enhancement |

When the player option is on and the active profile set the matching speaker
setting, the panel appears with a warning. Only values Plozz applied count; a
setting the user left on at the speaker is not flagged. Plozz changes neither
side. The profile editor carries a standing note under both settings.

Apple TV's **Reduce Loud Sounds** does the same job as Night Sound. While Plozz
is using a speaker that has Night Sound, the player's Audio menu leaves that row
out, for video and Live TV. Two limits keep this honest:

- If Reduce Loud Sounds is already on, the row stays so it can be turned off.
  Plozz never changes the Apple TV setting itself.
- A speaker without Night Sound (a Play:5, an Era 300 on its own) keeps the row.

The app shell passes the one fact across (`speakerHasNightSound` to
`PlayerSystemAudio.speakerHasNightMode`); the player knows nothing about Sonos.

## On-screen feedback

Sonos feedback is drawn as the app's own transient status, not a design of its
own:

- Surface, corner radius, border and shadow come from
  `transientStatusSurface(palette:)` with the app's resolved theme, which
  `RootView` hands to the overlay window through `sonosOverlayPalette`.
- Type is 22 pt semibold with a 22 pt symbol and 10 pt spacing, as in
  `TransientStatusView`. The detail line under the volume is smaller and uses
  the palette's secondary text.
- It sits bottom-centre at `TransientStatusLayout.bottomPadding`, fades with
  the presenter's 0.2 s in and 0.3 s out, and stays for the presenter's default
  1.6 s after the last change. Warnings stay 5 s, as the player's notices do.
- The volume symbol (`speaker.wave.2.fill`) and the capsule level track follow
  the player's volume meter.
- The toast is hidden from VoiceOver and spoken instead, as other transient
  statuses are.
- The standing format label ("Always show") keeps the same surface and type but
  stays top-right, clear of the toasts, subtitles and transport.
