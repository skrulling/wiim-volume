# WiiM Volume

A small macOS menu bar app that makes your keyboard's volume keys control your
WiiM speakers instead of the Mac's own speakers.

Useful when you play music on WiiM speakers (Spotify Connect, AirPlay, the WiiM
app, …) and want the volume keys to do the obvious thing.

- Finds WiiM speakers on your network by itself; nothing to set up.
- Volume up / down / mute keys go to the speaker, with an on-screen indicator.
- Option+Shift + volume keys for fine steps of 1.
- Or set your own keyboard shortcuts for volume up, down and mute.
- Stereo pairs and groups: controls the main speaker, which moves the paired one too.
- Menu bar slider, mute, speaker picker, step size, open at login.
- Turn the keys back over to the Mac at any time (**Use Volume Keys**), or
  automatically whenever the WiiM isn't playing (**Only While WiiM Is Playing**).

Requires macOS 13 (Ventura) or newer, on Apple Silicon or Intel. Tested with
WiiM Sound Lite speakers; other WiiM and LinkPlay-based speakers use the same
API and should work.

## Install

### Download

1. Download `WiiM-Volume-x.y.zip` from the
   [latest release](../../releases/latest) and unzip it.
2. Move **WiiM Volume.app** to your Applications folder and open it.
3. macOS will say it can't verify the developer, because the app isn't
   notarized by Apple. Open **System Settings → Privacy & Security**, scroll
   down and click **Open Anyway** next to WiiM Volume.
4. Allow the two permissions it asks for:
   - **Local Network**, to find and talk to the speakers.
   - **Accessibility**, to catch the volume keys. Turn on WiiM Volume under
     **System Settings → Privacy & Security → Accessibility**.

A speaker icon appears in the menu bar. Press a volume key to try it.

### Build from source

Needs Xcode or the Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/skrulling/wiim-volume.git
cd wiim-volume
./build.sh install
```

This builds the app, copies it to `~/Applications` and opens it. Then allow
Local Network and Accessibility as above.

If you have an Apple Development certificate, `build.sh` signs with it so the
Accessibility permission survives rebuilds. Without one the app is signed ad
hoc, and after each rebuild you need to switch WiiM Volume off and on again in
the Accessibility list.

## Using it

Click the speaker icon in the menu bar:

| Item | What it does |
| --- | --- |
| Slider / Mute | Set the speaker's volume directly. |
| Speaker | Pick which speaker or group to control (shown when there are several). |
| Use Volume Keys | Untick to give the volume keys back to the Mac. The icon greys out. |
| Only While WiiM Is Playing | Keys control the WiiM only while it's playing; otherwise the Mac. |
| Volume Step | How much each key press changes the volume (1–5 out of 100). |
| Keyboard Shortcuts… | Set your own shortcuts for volume up, down and mute. |
| Open at Login | Start automatically when you log in. |

### Custom shortcuts

If you'd rather keep the volume keys for the Mac, untick **Use Volume Keys** and
set your own shortcuts under **Keyboard Shortcuts…**: click a field, press
the combination (for example ⌃⌥↑), and it's saved. Shortcuts need ⌃, ⌥ or ⌘,
except function keys (F1–F20), which work on their own. Press Delete while
recording to clear a shortcut, or Esc to cancel.

Custom shortcuts always control the WiiM, work in any app, and repeat while
held. They don't need the Accessibility permission.

## How it works

- **Discovery:** Bonjour, service type `_linkplay._tcp`. Only speakers that
  lead a group are offered; setting the leader's volume also moves a
  stereo-paired follower.
- **Control:** the WiiM HTTPS API (`https://<ip>/httpapi.asp?command=...`):
  `setPlayerCmd:vol:N`, `setPlayerCmd:mute:N`, `getPlayerStatus` and
  `multiroom:getSlaveList`. The speakers use a self-signed certificate, which
  the app accepts only for speakers it found via Bonjour.
- **Keys:** a `CGEventTap` on system-defined media key events, which is why
  Accessibility is needed. The API only accepts absolute volumes, so the app
  keeps the level locally and always sends the newest value; holding a key
  never builds up a backlog of requests.
- **Custom shortcuts:** Carbon `RegisterEventHotKey`, which works system-wide
  without Accessibility.

## Releasing

```bash
./build.sh release
```

Creates `dist/WiiM-Volume-<version>.zip` (ad hoc signed, universal). Bump
`CFBundleShortVersionString` in `Resources/Info.plist` first, then attach the
zip to a GitHub release.

## Licence

MIT. Not affiliated with WiiM or Linkplay.
