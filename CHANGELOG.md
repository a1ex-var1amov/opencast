# Changelog

Roughly [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are
git tags and match `Cargo.toml` plus `macos/Info.plist`. History before the
first tag is in `git log`.

## Unreleased

### Fixed
- Switching to a window on a second display no longer stops with "the current space is not where we thought it was". The switcher no longer swipes between Spaces; every window it lists is already in view or minimized. **Switch Space** and the move-to-Space commands now use the display you are working on instead of always the first one.
- The front app's windows (Option-`) move on when you press ` again. Only Tab did, so pressing ` twice stayed on the same window. Shift moves back.
- The switcher lists windows most recent first. It used a window list macOS gives in no promised order, so the highlight could start on the wrong window.
- Dialogs and other non-standard windows come forward when picked, instead of whichever window the app used last.
- When the front app has no window in the list, the highlight starts on the first window instead of skipping it.
- Windows in view on another display are not marked "Space", and Control-Option-Tab finds the windows of a second display.
- Click Text draws its highlights on the words again when another display reaches higher than the main one. They were drawn too high, often off the screen, with the dashed line running past the top edge.

### Changed
- Click Text starts on the closest match: the exact label first, then labels that start with what you typed, then a word inside a label, then the rest. It used to start on whichever came first on the screen, such as the address bar.
- A quick tap switches back without the overlay flashing up. It appears after a tenth of a second.

## 0.2.26

### Removed
- The screenshot history and its **Search Screenshots** command. OpenCast listed your screenshots at every launch, drew a thumbnail and recognized the text for up to 30 of them, and on macOS 27.2.1 Settings and other windows then often stayed off screen. Pinned screenshots stay in the clipboard history as files, your screenshot files are not touched, and **Paste Latest Screenshot** now looks for the newest one when you run it.

### Fixed
- Results follow each keystroke. Typing used to wait a fixed 50 ms, then search on the thread that draws the panel.
- Changing a setting no longer freezes the window. Each change used to scan the Mac for apps; it now uses the saved list, and **Reload Commands** looks for new apps.
- The window switcher answers key presses on its own thread, so typing in other apps does not wait when OpenCast is busy.
- Window outlines and reading the selected text for AI commands no longer hold up the panel when the app you are in is slow to answer.
- The menu bar menu opens without reading the Keychain.
- The panel opens without waiting for the app you are in. It used to ask that app for its window title first, up to a second per question when the app was busy. The title now arrives after the panel is up.
- Notes, Compare Models and Debug open the way Settings does. They used to hand focus back to the previous app at the same moment, and could stay behind it or not appear. A Dock icon shows while one is open.
- The Dock icon goes away again after Settings closes. The menu bar item used to count as an open window.
- Doctor, Keys and Welcome in the menu bar menu open while another command is running. Running a second command from the panel says the first is still running instead of doing nothing.
- The launcher, Click Text overlay, and window HUD stay visible on displays that hide windows marked `sharingType = .none`, including remote Mac sessions. Those windows are capturable again.

### Changed
- The panel takes the keyboard without activating OpenCast. The app you were in stays active, so closing the panel or pasting has no focus to give back.
- CI no longer compiles the Intel slice. `./release.command` still builds a universal dmg.
- Pull requests run CI once. A second push run for the same commit could leave a cancelled macOS job on the pull request.

## 0.2.25

### Added
- **Window switcher**: hold Option-Tab for every window on this screen, Option-` for the front app, Control-Option-Tab for this Space, and Control-Option-` for the screen under the pointer. Tab moves, release focuses, Escape cancels. While it is open, W closes, M minimizes, and Q quits. Command-Tab still switches apps. Settings → General chooses Hold or Search, and Thumbnails, Icons, or Titles. The list keeps titled windows that are on screen, plus minimized ones.
- **Lid Closed**: Stay Awake can keep a session running with the lid shut. Settings → Stay Awake asks once for an administrator password, then runs only `pmset disablesleep`. Sleep in the Apple menu does nothing while it is on. Quitting OpenCast turns it off. A force-quit leaves it on until the next launch.
- **Stay Awake sessions and triggers**: type `awake 45m`, `awake until 18:30`
  or `awake while Zoom` for a custom end. A session now survives a restart of
  OpenCast. Keep Display On holds the screen as well as the Mac, Appear Active
  nudges the pointer after two minutes without input, and `battery_floor`
  stops everything on a low battery. Triggers in the new Settings → Stay Awake
  pane start it by themselves: an app running, the power adapter, an external
  display, a Wi-Fi network (asks for Location, which macOS requires for the
  network name), a schedule, a battery level. Choosing Off while a trigger
  holds keeps it off until the trigger's conditions reset.

### Fixed
- Settings opens again on macOS 27, including after a click on the Dock or taskbar icon. The window is shown first and the settings form is attached on the next turn, so the window server can composite it. Opening Settings no longer hides the app out from under that window.

## Unreleased

### Changed
- **Click Text** reads on-screen Accessibility labels (same permission as the
  hyper key), highlights whole controls, and presses them with `AXPress`. No
  screenshot and no Screen Recording. Caps Lock tap advances the next match
  while the overlay is up. Screen Recording in Settings is only for attaching
  screen text to chats.

### Added
- **Hotkey conflicts**: a hotkey that macOS also uses for one of its own
  shortcuts (Spotlight, input sources, screenshots) is reported with a toast at
  launch and a line under the hotkey in Settings, which clears when you turn
  the macOS shortcut off. Two running copies of OpenCast are reported the same
  way. Shortcuts on arrow and F-keys are not compared: macOS reports its
  Globe-key ones in a form that cannot be told from plain ones. macOS also does
  not report another app holding the same key, so Settings has a **Test**
  button: press the hotkey and it says whether the press reached OpenCast.
- **Debug** opens a window of local timings and recent log lines, and can export
  them. Logs stay in `~/Library/Logs/OpenCast`. The diagnostic logging toggle
  raises that file log to debug. Nothing is sent off this Mac.
- **Diagnostic logging** (Settings → About, off by default, this Mac only):
  Click Text logs each step (accessibility hits, timing, any failure) to the
  system log under `dev.opencast.launcher`; the pane shows the `log stream`
  command to read it.
- **Integrations, detachable as a unit**: `integrations = "auto"` (the default)
  registers an app bridge only when its app is installed, `"off"` drops its
  commands, its app-row actions and its hotkeys together, and a list forces one
  in or out (`"spotify"`, `"auto, -spotify"`). A name that does not exist warns
  instead of quietly doing nothing, and Doctor lists what is live.
- **Spotify Search**: name an artist, track, album or playlist and it opens in
  Spotify's own search. The app has no search command over Apple Events, so this
  travels by its deep link — no API credentials, no scraping.
- **An integration puts its verbs on the app row**: ⌘K on the **Spotify** app row
  offers Player Controls…, Play / Pause, Previous Track, Next Track, Now Playing
  and Search in Spotify…, so you do not need to know the command names. The engine
  attaches them, which is what makes switching the integration off take them away
  too.
- **Spotify, driven directly.** The media-key commands follow whatever owns Now
  Playing — a browser tab counts — and read nothing back, so *Next Track* could
  skip a video and *what is playing?* had no answer. **Spotify** opens a live list:
  the current track and where you are in it, Play/Pause, Next, Previous, Seek
  ±10s, Volume Up/Down, Now Playing (Return copies the track line) and Open
  Spotify; the list re-reads after each press, so Next twice is two presses.
  **Spotify Play / Pause**, **Spotify Next Track**, **Spotify Previous Track** and
  **Spotify Now Playing** are commands too, ready for a hotkey. No Shuffle or
  Repeat row: this Spotify takes `set shuffling` and ignores it, and its own menu
  has no such item to press, so the launcher does not pretend. Spotify starts when
  it was not up, and the first use asks the usual automation question.
- **Keyboard Shortcuts drills down**: the command lists the running apps (the
  one you were in first), Return opens that app's shortcut list with the key
  equivalent in the hotkey column, and Return there activates the app and
  presses the menu item. Typing filters at every level, Esc steps back a level,
  and **Keyboard Shortcuts** is also an action on any running app's row. The
  separate floating sheet is gone: the launcher list does the same job and can
  run what it shows.
- **Spaces** (Mission Control desktops): **Switch Space** lists every desktop
  with the apps that live on it — Return moves the view there, and each desktop
  also gets a **Move Window to Space N** row that takes the window along. **Next
  Space**, **Previous Space**, **Move Window to Next/Previous Space** are
  commands too, and `window_hotkeys` presets now combine with a comma:
  `"rectangle, spaces"` adds ⌃⌥⇧ + arrows. The `spectacle` set claims those two
  for make-smaller / make-larger, so the preset written first keeps them and the
  launcher reports the command left keyless. A full-screen window owns a space of
  its own: the list shows it, and moving a window skips past those. Switching
  posts the Dock swipe the system expects (with the IOHID payload macOS 27
  demands); moving uses SkyLight's own operation. Neither needs Accessibility.
- **Rectangle's window hotkeys, in one line**: `window_hotkeys = "rectangle"` in
  `[general]` installs ⌃⌥ + arrows for the halves, U I J K for the quarters, D E
  F T G for the thirds, ⌃⌥⌅ maximize, ⌃⌥⌫ put it back, ⌃⌥= / ⌃⌥- bigger and
  smaller, ⌃⌥⌘ + arrows for displays. `"spectacle"` gives the ⌥⌘ set Rectangle
  registers out of the box; `"off"` (the code default, and what configs written
  before this keep) binds nothing, as before. Keys you bind yourself — in
  `[[hotkeys]]` or by recording one in the Window tab — replace just that preset
  entry. New installs get the Rectangle set from the example config.
- **Full Screen** and **Exit Full Screen** window commands next to **Toggle
  Fullscreen**. Bind them to different hotkeys (⌃⌘F in, and whatever gets you
  out), and pressing one when it does not apply says so — “that window is
  already full screen” — instead of quietly doing the opposite.
- MCP servers contribute more than tools. A server that advertises **resources**
  gets one command per document (Return reads it into the panel; the URI and MIME
  type show in the preview); one that advertises **prompt templates** gets a
  command per template — fill its arguments and the server's own wording opens in
  a chat, unsent, ready to edit or attach something to. Listed once by **Refresh
  MCP Tools** and cached in `mcp-extras.json`, so searching never connects.
  Servers without those capabilities are unaffected.
- Image attachments reach vision models as pixels. Screenshots, clipboard images
  and image files are downscaled and sent to `gpt-4o`, `claude…`, `gemini…`,
  `…-vl`, `pixtral…` and friends; every other model keeps getting on-device OCR
  text, so attachments work with a local llama too. Guessed from the model name,
  forced with `vision = true|false` per provider.
- `opencast://search?q=…` and `opencast://run/<command-id>` deep links, plus
  opening `.alfredworkflow` / `.alfredsnippets` files from Finder (documented
  in README).
- Unknown keys and section names in `config.toml` are reported as warnings
  (`OpenCast Doctor`, and the launcher after a config reload) instead of being
  silently ignored. Suggestions included: `scipt_timeout_secs` → “did you mean
  `script_timeout_secs`?”.
- OpenCast refuses to start a second time: a lock file in the config folder, and
  an alert explaining why the new copy quit.
- The Homebrew cask is printed ready to paste (version, sha256 and owner/repo
  from your git remote) instead of a template full of `OWNER` placeholders.
- Panel logic has tests: `./test-swift.command` compiles the pure panel files
  with an assert-style runner (no Xcode project, no XCTest) and CI runs it.
  30 checks cover deep links, meeting-link detection and snippet matching —
  logic now extracted into `DeepLink.swift`, `MeetingLinks.swift` and
  `SnippetMatch.swift`.

### Changed
- Settings → Permissions → **Re-check** registers this build. When macOS still
  has the previous binary, it clears OpenCast's Accessibility, Screen Recording,
  Calendars, Microphone, and Speech Recognition entries and asks again for the
  two that do not re-prompt on their own.
- The launcher appears on its final frame. The first hotkey no longer slides
  in from off screen for 160 ms.
- While the engine is still starting, the empty state says Loading.
- **One menu-bar icon.** Stay Awake and Focus no longer add their own status
  items. The OpenCast star fills in while Stay Awake is on (durations live in
  a submenu of the OpenCast menu), and a running Focus session shows its
  countdown beside the star with Pause / Resume and Stop in the same menu.
- Settings opens as a normal window (the launcher island is ordered out
  instead), and status-menu actions hop onto the main queue so they work on
  macOS 26 and 27.
- An empty launcher shows a mix of kinds instead of one wall of window commands:
  at most 12 window and 16 built-in rows, with apps and Recents kept. Anything
  you pinned, boosted or actually use is exempt from the cap.
- AI requests are dropped after 120 s without a single byte (a wedged local
  server or tunnel no longer holds the panel open forever). Long answers that
  keep streaming are unaffected.
- The app is built universal: `./release.command` now produces one dmg that runs
  on Intel and Apple Silicon Macs (`OC_ARCH=arm64` for a single slice),
  `OC_ARCH=universal ./build-app.command` does the same locally, and CI compiles
  the Intel slice so it cannot rot unnoticed. The two build scripts now share
  `packaging/build-arch.zsh`.
- CI runs `cargo fmt --all -- --check`, and the Swift type check now passes the
  engine header (`macos/opencast.h`), so `opencast_call` is actually checked.
- Typing inside a panel-side list (menu items, spaces, schedule, Script Filters)
  is fuzzy rather than a substring test: `nbrw` finds **New Browser Window**, the
  best match moves to the top, and a list the author already ranked (spaces,
  Recents) keeps its order when nothing is typed.

### Fixed
- The launcher hotkey sometimes did nothing on the first press and opened the
  panel on the second. The engine kept its own record of whether the panel was
  up, and that record went stale whenever the panel closed without reporting
  back. The hotkey now asks the panel, as the Caps Lock tap already did. With
  diagnostic logging on, each press, open and close is logged.
- Click Text (0.2.22) offered text from every open app, including windows
  buried under the one in front, plus whole windows and panes as targets, and
  took seconds to appear. It now reads only windows you can see, front to back,
  only what is scrolled into view, and only single labels and controls.
- Click Text: Esc during a slow scan no longer lets the overlay reappear later,
  Esc returns to search again, a press that opens a sheet or menu is not
  followed by a second click, and the launcher hotkey no longer needs two
  presses after a click. Highlights are see-through so the label stays readable.
- Click Text no longer starts a second text-recognition pass while the first
  one is still running. That pile-up timed out both passes and the toast
  blamed a missing OCR model. One fast pass runs instead, and a busy
  recognizer says to try again in a moment.
- `config.toml` and `layouts.json` are replaced by a finished file. A crash
  mid-write can no longer leave a truncated one, and a corrupt layouts file is
  moved aside as `layouts.json.bad` instead of being overwritten by the next save.
- One panicked command no longer makes every later command fail.
- A hung window or a long command no longer freezes the launcher. A snap that
  Stage Manager will not apply says so, and losing Accessibility permission is
  a toast. Toasts are announced to VoiceOver.
- **Click Text could hang silently.** The screen capture waited forever when
  macOS wanted Screen Recording re-approved, and Vision text recognition can
  block when its service is wedged. Both are bounded now. Recognition runs on
  a downscaled frame (a retina capture is far more pixels than the text needs)
  and the fast retry waits until the first attempt has actually stopped, so a
  slow first pass no longer makes the second look missing too.
- **MCP resources and prompts never reached the panel.** Core serialized their
  kinds as `mcpresource` and `mcpprompt`, and the panel's kind enum could not
  decode either one, so those rows were dropped before display: the engine had
  them, the launcher showed none. Both kinds decode now, share the MCP glyph, and
  get their own actions (Read Resource, Open in Chat).
- **The launcher sometimes never appeared**: the clipboard history indexes the
  screenshot folders, and Desktop is behind a permission prompt that an accessory
  app may never get to answer. Listing and opening those folders happened on the
  main thread, which is also where hotkey registration waits — so the app started,
  showed nothing and answered nothing. The folder work moved off the main thread,
  and the wait for it now has a timeout instead of lasting forever.
- **Hotkeys went dead after a reload**: Carbon refuses a second event handler on a
  target while the previous one is alive, and the manager was built before the old
  one was torn down. Every re-registration after the first — **Reload Commands**, a
  recorded hotkey, a config edit — left the keys doing nothing. The old manager is
  retired first now, and the panel re-registers once more a few seconds after
  launch, so a key that another app had at startup gets picked up when it lets go.
- **A crash on the way up**: the clipboard history asked for the config directory
  before the engine existed, which panicked on some machines.
- **Bookmarks that did nothing**: Chrome, Brave, Edge and Safari keep their
  bookmark stores behind Full Disk Access. The refresh skipped them, the cache
  stayed empty and the launcher showed a search with no results and no reason.
  The **Bookmarks** command now says which stores exist and that Full Disk Access
  is missing, Doctor reports it as a warning, and the refresh logs the blocked
  store names at startup.
- `cargo test -p opencast-ffi --lib` failed on any machine with more built-in
  commands than the 60-row search limit.
- Typing a snippet keyword could expand a *shorter* keyword that matched its
  tail: with `;a` and `;ia` defined, `;ia` sometimes expanded `;a` and left an
  `i` behind, because a dictionary decided which one won. The longest match wins
  now.
