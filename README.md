<p align="center"><img src="docs/icon.png" width="128" alt="AudioFocus icon"></p>

# AudioFocus — iOS-style audio focus for macOS

**AudioFocus makes sound on your Mac behave like on an iPhone.** When a new sound starts, the music
pauses. When it ends, the music comes back on its own.

Here is what that looks like in practice:

1. Spotify is playing and you open a YouTube video, a TikTok or a Telegram voice message.
2. Spotify **pauses automatically**.
3. When the video ends, or you pause it or close the tab, Spotify **resumes automatically**.

No more two sounds playing over each other, and no more switching windows to pause and unpause music.

It is a tiny native menu-bar app for macOS that uses almost no resources: **about 16 MB of memory and
practically 0 % CPU**. It reacts to system events instead of polling, so it never wakes your Mac for
nothing and doesn't cost battery.

<p align="center"><img src="docs/menu.png" width="300" alt="AudioFocus menu-bar panel"></p>

## Features

- **Auto-pause.** When something new starts playing, everything else pauses. The new sound can be:
  - a video in the browser;
  - a voice message;
  - a podcast;
  - Apple Music, Spotify or any other app that shows up in macOS *Now Playing*.
- **Auto-resume.** When the interrupting sound ends, is closed or is paused, the music you were
  listening to resumes. There is a short grace period, so the next voice message in a row doesn't let
  the music slip in between.
- **Smart about long interruptions.** If the interruption is long, AudioFocus assumes you moved on and
  leaves the music paused. Using a 2-hour movie as an example:
  - by default, interruptions up to **5 minutes** resume the music;
  - the limit is set with a slider, from **1 to 60 minutes** or **No limit**.
- **Pause counts as done (optional).** Pausing the new sound can either count as finished or not. When
  it doesn't count, the music resumes only once the video ends or its tab is closed.
- **Play both when you want to.** Two ways to let two sounds play together:
  - hold **⌥ Option** while starting playback;
  - resume the paused music yourself — AudioFocus respects that.
- **Media keys that do the right thing.** The play/pause, next and previous keys on the keyboard
  control what you are actually listening to, not just the app macOS happened to pick. *Pause* means
  silence: nothing auto-resumes after it.
- **Per-tab browser control.** The optional extension for **Zen Browser and Firefox** lets AudioFocus
  pause and resume individual tabs, so it works with:
  - YouTube, TikTok and Instagram;
  - Twitch, SoundCloud and other sites.

  The extension's toolbar switch turns it off for the browser.
- **Telegram voice messages.** These are handled as short messages: when you stop listening, your music
  comes back.
- **Starts at login** and lives quietly in the menu bar. One switch turns everything off.

## Requirements

- macOS 14 Sonoma or newer, Apple silicon (M1 or later)
- Optional: Zen Browser, or a Firefox build that allows unsigned add-ons, for per-tab control

## Install

1. Download **AudioFocus.zip** from [Releases](../../releases/latest) and unzip it.
2. Move **AudioFocus.app** to the Applications folder and open it.
3. The app is not notarized, so the first time macOS will block it. To allow it, do one of the
   following:
   - **right-click the app → Open → Open**;
   - go to System Settings → Privacy & Security → **Open Anyway**.
4. Allow **Accessibility** access when asked. It is needed for the media keys.
5. The first time AudioFocus controls Spotify or Music, macOS asks to allow **Automation**. Allow it.

An icon with two dancers appears in the menu bar. Click it for the settings.

### Browser extension (Zen / Firefox)

Without the extension, a browser counts as one player. With it, every tab that plays audio is
controlled on its own.

1. Download **AudioFocus.xpi** from [Releases](../../releases/latest).
2. Open `about:config` and set `xpinstall.signatures.required` to `false`. The extension is not signed
   by Mozilla.

   This setting works in:
   - Zen;
   - Firefox Developer Edition and Nightly;
   - most Firefox forks.

   In regular Firefox, load the extension temporarily via `about:debugging` instead.
3. Open `about:addons` → ⚙ → **Install Add-on From File…** → choose `AudioFocus.xpi`.

The extension talks only to the AudioFocus app on your own Mac, over `127.0.0.1`. It sends nothing
anywhere else and collects no data.

## How it works

- **Seeing what plays.** AudioFocus listens to the system *Now Playing* information (MediaRemote).
  This works for Spotify, Music, podcasts, Telegram, browsers and most other apps.
- **Pausing and resuming:**
  - Spotify and Music are controlled through AppleScript;
  - browser tabs through the extension;
  - everything else through the system media commands.
- **Media keys.** The keyboard media keys are intercepted with an event tap, so they go to the right
  player.
- **Privacy.** No network access except the local connection to the browser extension. No analytics
  and no telemetry.

Troubleshooting log: `~/Library/Logs/AudioFocus.log`.

## Limitations

- macOS delivers system media commands only to the app it currently treats as *now playing*. Apps
  other than Spotify, Music and browser tabs (with the extension) can always be *detected*, but are
  *paused* reliably only while they are that app.
- Headphone and AirPods buttons go straight to macOS and are not intercepted.

## Build from source

You need the Xcode command-line tools (Swift 5.10+).

```bash
git clone https://github.com/n8dle/audiofocus-mac.git
cd audiofocus-mac
./build.sh --install   # builds build/AudioFocus.app + build/AudioFocus.xpi and installs the app
```

## License

[Apache License 2.0](LICENSE). Unofficial. Not affiliated with Apple, Spotify, Telegram or Mozilla.
