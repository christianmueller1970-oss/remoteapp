# RemoteApp

*English · [Deutsch](README.de.md)*

Lightweight remote control from Mac to Mac over [Tailscale](https://tailscale.com): see the screen, use mouse and keyboard. A single menu bar app covers both roles – as **host** it shares its own screen, as **viewer** it controls another Mac.

> **Personal project, no warranty and no support.** The app was built for personal use and is published as is. It shares the screen and input of a Mac – read the "Security" section before you use it.

## What it does

- Video in HEVC at up to 30 frames per second (ScreenCaptureKit, VideoToolbox), mouse and keyboard in the other direction
- Zoom in the viewer with a visible area that follows the pointer, remembered per peer
- Several peers, each with its own key and its own permissions
- Optional confirmation prompt on the host before a peer may take control
- Start at login, automatic updates (Sparkle)
- The viewer reconnects on its own after a network outage: the last picture stays dimmed, it retries for one minute, then the window offers "Reconnect". An outage is only detected if the controlled Mac knows this feature too
- The controlled Mac adapts bit rate and frame rate to the connection on its own, so the picture does not lag behind over tethering or weak Wi-Fi. In addition, the viewer window offers an upper limit for the data rate: "Unlimited" (up to 10 Mbit/s), "Economical" (up to 3 Mbit/s) or "Minimal" (up to 1 Mbit/s), remembered per peer. The values are averages; single seconds can exceed them. The controlled Mac adapts most precisely when both Macs run this version
- Shortcuts your own Mac would intercept (switch app, Spotlight, Mission Control, switch desktop) can be sent to the controlled Mac via "Send keys" in the viewer window
- Clear hints in the viewer and in the connect window when something is missing (confirmation on the host, Tailscale not connected)
- The host waits for Tailscale and starts on its own, for example after the Mac restarts
- If you want, the controlled Mac stays awake: with "Keep this Mac awake on power adapter" in the menu it does not go to sleep while "Host active" is on and the power adapter is connected. The display may still turn off and turns on as soon as a viewer connects. Off by default. A MacBook with its lid closed and no external display still goes to sleep, and so does a Mac you put to sleep by hand
- Interface in English and German, following the system language of the Mac
- Send files to the controlled Mac by dragging them onto the viewer window – only if that Mac has allowed it for this peer
- Shared clipboard for plain text in both directions while the viewer window is active – only if both Macs have turned it on for each other

## What it does not do

- No connection without Tailscale, no relay server, nothing over the open internet
- Only one viewer per host at a time
- No access to the login or lock screen
- A sleeping Mac cannot be woken remotely
- No file transfer from the controlled Mac back, no folders, no audio; the shared clipboard carries plain text only, no images or formatting
- An interrupted file transfer is not resumed after reconnecting; it has to be started again
- macOS only, no other systems

## Requirements

- macOS 26 or later on both Macs
- Tailscale on both Macs, signed in to the same tailnet and connected
- On the host, the "Screen Recording" and "Accessibility" permissions (the app offers both in its menu)

## Download the app

The finished app is available as a ZIP in the release repository: <https://github.com/christianmueller1970-oss/remote-app-releases/releases/latest>

From version 0.4.3 on it is signed with a Developer ID and notarized by Apple. Unpack the ZIP, move `RemoteApp.app` to the Applications folder and start it. After that the app keeps itself up to date; you can also check for updates by hand from the menu.

## Building

Building requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
swift test                      # tests of the core logic
xcodegen generate               # creates RemoteApp.xcodeproj
xcodebuild -project RemoteApp.xcodeproj -scheme RemoteApp -configuration Release build
```

Without further settings the app is only ad hoc signed. That is enough for trying it out, but macOS then forgets the granted permissions with every rebuild. For a stable signature, copy `App/Signing.local.xcconfig.example` to `App/Signing.local.xcconfig` and enter your own team ID; the file is excluded from Git.

**Important for your own builds:** `project.yml` contains the `UPDATE_FEED_URL` and `UPDATE_PUBLIC_KEY` of the original project. If you build and distribute the app yourself, point both to your own appcast and your own Sparkle key – otherwise the app looks for updates from the original. `scripts/release.sh` and `scripts/promote.sh` show the process used here.

## Setup

1. Start RemoteApp on both Macs. It only appears in the menu bar.
2. On one Mac, open "Pairing …", enter a name for the peer and choose "Generate new key", then "Copy key".
3. On the other Mac, enter a name under "Pairing …", paste the key and choose "Import".
4. On the Mac that is to be controlled: turn on "May control this Mac" for the peer, and "Connection must be confirmed on this Mac" if you want that. "May send files to this Mac" is a separate permission and off by default. "Share the clipboard with this peer" must be turned on on both Macs. Then turn on "Host active" in the menu and grant the two permissions.
5. On the controlling Mac, choose "Connect to …". The other Macs of the tailnet are listed, showing whether they are online; a click fills the address field. Typing still works: the Tailscale address or Tailscale device name of the host, for example `100.64.0.2` or `mac-studio`.

The host listens only on the Tailscale address of the Mac; the default port is 7444.

## Command line

Besides the app there are two command line programs for tests and measurements. They use a single key from the keychain. Their output is in English only.

```sh
swift run RemoteHost pair new                 # create a key
swift run RemoteHost pair show                # show the key; on the other Mac: RemoteViewer pair import
swift run RemoteHost 7444 --listen tailscale  # or loopback (default) or an IPv4 address
swift run RemoteViewer 100.64.0.2 7444
swift run RemoteViewer 100.64.0.2 7444 --stats 10   # no window, measurements only
```

## Security

- The connection runs over TCP with TLS 1.2 and a pre-shared key (TLS-PSK, `TLS_PSK_WITH_AES_128_GCM_SHA256`). Without the same key, the handshake already fails.
- This cipher suite offers no forward secrecy. The layer below provides it: Tailscale (WireGuard). The app is therefore deliberately limited to Tailscale.
- The keys are stored only in the macOS keychain.
- The app runs without a sandbox, because system-wide screen capture and input injection are not compatible with it.
- Receiving files is a separate permission per peer, off by default. Files only go to the Downloads folder, never replace an existing file, are marked like a download (quarantine) and are never opened. There is no size limit except that 1 GB must remain free on the volume: a peer with this permission can fill most of the disk.
- The shared clipboard is off by default and must be turned on on both Macs. While it is on, text copied on either Mac during a session reaches the other one. Entries that the copying app marks as confidential (as password managers do) are not sent; a password copied by hand cannot be recognized and is sent like any other text.
- If a peer connects again while the host still considers its earlier session active, the new connection replaces the old one. To do so it must prove with its key that it is the same peer; a different peer gets "busy" and cannot end a running session. If the same key is used on two Macs, they can replace each other.
- The code has not undergone an independent security review.

## Structure

| Part | Contents |
|---|---|
| `Sources/RemoteCore` | Protocol, pairing, addresses, viewport logic – no user interface, with tests |
| `Sources/RemoteHostKit` | Capture, encoding, sending, input injection |
| `Sources/RemoteViewerKit` | Receiving, window, input capture |
| `Sources/RemoteHost`, `Sources/RemoteViewer` | Command line programs |
| `App` | Menu bar app with pairing, connect window and updates |
| `scripts` | Release process |

## License

[MIT](LICENSE). The app uses [Sparkle](https://github.com/sparkle-project/Sparkle) for updates (also MIT).
