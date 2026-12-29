# ATPresets

A stand alone native macOS app  for managing Auto-Tune presets in UAD Console. It sends MIDI CC through an IAC Driver bus to UAD Console, which passes it on to Antares Auto-Tune (Realtime Advanced) in the UAD Console.

## Download

Get the DMG from [Releases](https://github.com/AdriaanArends/ATPresets/releases). It needs macOS 14 or newer (Apple Silicon or Intel); `READ ME FIRST.txt` in the DMG explains the installation and the MIDI setup.

## Build & run

```sh
./build.sh                       # release build -> build/ATPresets.app
open build/ATPresets.app
build/ATPresets.app/Contents/MacOS/ATPresets --selftest   # mapping + IAC loopback test
```

Building needs only the Xcode Command Line Tools. Copy `build/ATPresets.app` to /Applications if you want it there.

## One-time routing setup

1. **IAC bus**: in Audio MIDI Setup › Window › Show MIDI Studio › IAC Driver, tick *Device is online*. Add a bus for ATPresets (e.g. "UAD CONSOLE"). The app picks the first IAC bus automatically; you can change it under Connections › Output.
2. **UAD Console**: go to Settings › MIDI › Device and select that IAC bus.
3. **Auto-Tune** (the plugin's Preferences):
   - set *MIDI Input Channel* to 1 (or Omni);
   - under *MIDI Control Assignments*, enter the CC numbers listed in the app's **CC Map** tab.

   The defaults are:

   | Parameter | CC | Parameter | CC |
   |---|---|---|---|
   | Retune Speed | 1 | Vibrato Shape | 2 |
   | Key | 3 | Vibrato Rate | 4 |
   | Scale | 5 | Variation | 6 |
   | Flex-Tune | 7 | Onset Delay | 8 |
   | Humanize | 9 | Onset Rate | 10 |
   | Natural Vibrato | 11 | Pitch Amount | 12 |
   | | | Amplitude Amount | 14 |
   | | | Formant Amount | 15 |

   You can change any CC or the channel in the app. A CC map you already have is kept when you update; *Reset CC map* switches it to these numbers.

## Using it

- **All Presets and setlists**: the sidebar has two tabs in PRESET mode.
  - *All Presets* (⇧⌘L) is every preset, grouped by artist and searchable (by name, artist or key, e.g. `Am`). `+` creates, the duplicate button copies, and `−` deletes. Deleting also removes the preset from every setlist, after asking. *Add to Setlist* puts the selection after the current song.
  - **Artists**: each preset has an optional *Artist* (in the editor, under its name). The menu above the list filters by artist and can rename or export the one shown. To set the artist of several presets, select them with ⇧-click, ⌘-click or ⌘A and fill in *Artist* (or right-click › *Set Artist*). The same song for two artists is two presets. New presets get the artist of the filter, or of the setlist when all its songs share one.
  - *Setlist* (⌘L) is the songs of the current show, in order; drag to reorder. `−` removes a song from the setlist only.
  - **Add** (⇧⌘A) opens a search sheet: type, Return, type, Return. ↑/↓ choose a row. A name that doesn't exist becomes a new preset. Songs go after the current song, in the order picked. It also works in SHOW mode and never changes or sends the current song.
  - A preset is stored once, so editing it changes it in every setlist (the editor shows which setlists use it).
  - The setlist menu above the list switches setlists and has New (⌘N), Rename, Duplicate and Delete. Setlists save automatically.
  - Up/down chevrons, or ⌘[ / ⌘], go to the previous/next song. In SHOW mode, selecting a song sends all its enabled CCs. ⌘R resends the current one.
  - Entering SHOW mode or opening another setlist sends nothing by itself. If Auto-Tune doesn't have the song on screen yet, an orange **NOT SENT** banner appears: click it (or the song in the list), or press ⌘R. *Go to first preset* on that song sends it too. "Sent" means the app sent it; MIDI gives no confirmation from Auto-Tune, so changes made in the plug-in itself aren't noticed.
  - If the MIDI output is missing (e.g. the IAC bus is offline), SHOW mode shows a red **NO MIDI OUTPUT** banner.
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

**File › Import… (⇧⌘I)**, or drag a file onto the window. Reads text, CSV, RTF, Word,
PDF and photos/screenshots/scans (via macOS text recognition). Each line becomes a preset named after the
song, with Key and Scale set from the key next to it — `Halo - Am`, `Royals (D)`, `1. Song   F# minor`,
`Am | Song`, `Song, key: Bb`, tables, or a column of names followed by a column of keys.

A review sheet opens first: untick headings, fix names or keys, and choose where the songs go: the current
setlist, a *new setlist* named after the file, or *All Presets only*. You can also copy the other Auto-Tune
settings from the selected preset. *Artist* is set on every new preset; it starts as an artist named in the file name, or the setlist's. A song you already have a preset for (same name, artist and key) uses that preset
instead of creating a duplicate. Songs already in the current setlist start unticked. Importing never sends
MIDI and never changes the current song.

## Export and back up

An export is one `.atpresets` file. Import it on any Mac with **File › Import… (⇧⌘I)** or by dropping it on the window.

- **File › Export All Presets and Setlists… (⇧⌘E)**: everything.
- **File › Export Setlist…**: the current setlist with its presets.
- One artist: filter All Presets by that artist, then *Export Presets of …* in the same menu. Any selection: right-click › *Export…*.

Importing only adds what you don't have yet; importing the same file twice adds nothing. If a preset or setlist is here in another version, the app asks: *Keep Both*, or *Replace Mine* (after a copy to `Backups/Before import <date>/`). It never sends MIDI. The CC map, MIDI output and remote mapping belong to the Mac and are not in the file.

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
- `presets.json` holds All Presets (format 3), each with its artist. A new install starts empty.
- `Setlists/<name>.json` holds one setlist: the ids of its presets in order, plus its current song.
- `config.json` holds the CC map, the output, the remote mappings and the current setlist.

If `presets.json` or `config.json` can't be read, the app copies all files to `Backups/Before recovery <date>/`, starts without them and says so.

Upgrading from 1.2 or earlier, where each setlist file held its own copies of the presets, happens on the first launch:
- Every preset moves into All Presets. A preset that appears unchanged in several places is stored once. If the copies differ, each version is kept, so no setlist changes what it recalls.
- The old working list stays the current setlist. It becomes "My Setlist" if it was untitled, or "<name> (unsaved changes)" if it differed from its saved file.
- The old files are copied to `Backups/Before All Presets upgrade <date>/` first.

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
