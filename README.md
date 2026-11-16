# ATPresets

A stand alone native macOS app  for managing Auto-Tune presets in UAD Console. It sends MIDI CC through an IAC Driver bus to UAD Console, which passes it on to Antares Auto-Tune (Realtime Advanced) in the UAD Console.

## Build & run

```sh
./build.sh                       # release build -> build/ATPresets.app
open build/ATPresets.app
build/ATPresets.app/Contents/MacOS/ATPresets --selftest   # mapping + IAC loopback test
```

Building needs only the Xcode Command Line Tools. Copy `build/ATPresets.app` to /Applications if you want it there.

## One-time routing setup

1. **IAC bus**: in Audio MIDI Setup › Window › Show MIDI Studio › IAC Driver, tick *Device is online*. Your bus "UAD CONSOLE" is already set up. The app picks the first IAC bus automatically; you can change it under Connections › Output.
2. **UAD Console**: go to Settings › MIDI › Device and select that IAC bus.
3. **Auto-Tune** (the plugin's Preferences):
   - set *MIDI Input Channel* to 1 (or Omni);
   - under *MIDI Control Assignments*, enter the CC numbers listed in the app's **CC Map** tab.

   The defaults are CC 20–30 for the main controls and CC 85–90 and 102–103 for Create Vibrato. You can change any CC or channel in the app.

## Using it

- **Presets list**:
  - `+` adds a preset, the duplicate button copies one, `−` deletes one, and you can drag to reorder.
  - Up/down chevrons, or ⌘[ / ⌘], go to the previous/next preset.
  - Selecting a preset sends all its enabled CCs. ⌘R resends the current one.
- **Editor**: changing a control sends that CC straight away and saves it into the preset. Each preset has a Notes field and an optional Program Change that is sent before the CCs.
- **Remote**: plugged-in controllers appear automatically, including ones plugged in while the app is running. Click *Learn* next to an action and press a button on the controller:
  - a CC with value > 0, a Note On, or a Program Change all count as a press;
  - the actions are Previous, Next, Resend and First.

  IAC buses are never treated as controllers, so the app's own output can't feed back into it.
- **MIDI Monitor**: shows every outgoing message (`OUT`) with its hex bytes and the parameter it represents. It can also show:
  - controller input (`IN`);
  - *Bus echo* (`BUS`): what actually passes through the IAC buses, a good way to confirm the bus is working.

  *Test send* in Connections fires a raw CC, which helps when calibrating.

## Importing a song list

**File › Import Songs from File… (⇧⌘I)**, or drag a file onto the window. Reads text, CSV, RTF, Word,
PDF and photos/screenshots/scans (via macOS text recognition). Each line becomes a preset named after the
song, with Key and Scale set from the key next to it — `Halo - Am`, `Royals (D)`, `1. Song   F# minor`,
`Am | Song`, `Song, key: Bb`, tables, or a column of names followed by a column of keys.

A review sheet opens first: untick headings, fix names or keys, choose *Current setlist* or *New setlist*,
and optionally copy the other Auto-Tune settings from the selected preset. Songs already in the setlist
start unticked. Importing never sends MIDI, also not in SHOW mode.

## Tests

`swift test` runs the unit tests (Swift Testing; works with the Command Line Tools, no Xcode needed).
App-model tests run offline in a temporary data folder — they never touch MIDI, UAD Console or your presets.

## Auto-Tune Bypass (via UAD Console, not MIDI)

Auto-Tune's in-plugin **Bypass** button has no MIDI CC, and UAD Console has no MIDI Learn. Instead, the app talks directly to Console's mixer engine (the *UA Mixer Helper* process) on `127.0.0.1:4710`. This is the same local text/JSON protocol UA's ConsoleLink app uses. It is undocumented by UA, so a future UAD update could change it.

- At connect, the app runs one query that finds every Auto-Tune instance in the current Console session. Each instance exposes its Bypass button as a parameter named `Bypass`:
  `set /devices/D/inputs/I/effects/E/parameters/19/NormalizedValue/value 1.0` (1.0 = bypassed, 0.0 = active)
- The app subscribes to those parameters, so clicking Bypass inside the plugin updates the app's button too.
- **Targets** are chosen under Connections › *UAD Console · Auto-Tune bypass*. By default the button controls every instance on an online interface, or every instance if no interface is online; tick or untick instances to change that. *Rescan* re-reads the session after you load a different one.
- The big button in the editor toggles bypass. ⌘B does the same, and you can *Learn* a controller button for "Toggle Auto-Tune bypass". If the targets are mixed, the first press bypasses them all.
- The app reconnects automatically every 3 s if Console isn't running. Bypass actions show as `UAC` lines in the monitor.
- `--selftest --bypass` flips the first instance's bypass and restores it.

A documented, MIDI-only alternative also exists: Console's **Plug-In Scenes**, recalled via Program Change on the Plug-In Scenes channel. They also recall every other plug-in's settings, which is why the app doesn't use them for bypass.

## Data

Everything is stored in `~/Library/Application Support/ATPresets/` and saved automatically:
- `presets.json` holds the presets.
- `config.json` holds the CC map, the output, and the remote mappings.

The **Show data folder** button opens it. Option lists, ranges, and `optionValues` (an explicit CC value for each menu option) can be edited in `config.json` while the app is closed.

## Value mapping

| Kind | Mapping |
|---|---|
| Knob | linear from min…max to 0…127 (e.g. Retune 0–400 ms) |
| Menu | option index spread evenly over 0…127 (4 options → 0, 42, 85, 127), unless `optionValues` is set |
| Toggle | Off = 0, On = 127 |

Key and Scale use Auto-Tune's own CC values (`optionValues`) instead of the even spread:

| Key | C | C# | D | Eb | E | F | F# | G | Ab | A | Bb | B |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| CC value | 0 | 13 | 25 | 38 | 50 | 63 | 76 | 88 | 101 | 113 | 126 | 127 |

Scale offers Major (0), Minor (5) and Chromatic (10); Auto-Tune's other scales are left out.

Only parameters in Auto-Tune's own *MIDI Control Assignments* are offered (Input Type, Classic Mode, Detune, Tracking and Targeting Ignores Vibrato can't be controlled over MIDI, so they aren't in the app).
