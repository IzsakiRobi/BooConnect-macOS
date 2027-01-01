<p align="center">
<img width="412" height="462" align="center" alt="Teaser" src="https://github.com/IzsakiRobi/BooConnect-macOS/blob/main/Screenshots/Teaser.png?raw=true" />
</p>

# BooConnect for macOS

**BooConnect** is a small menu bar GUI for OpenConnect / Cisco AnyConnect VPN connections on macOS.

The app is distributed as a DMG, the `.app` bundle is portable, with OpenConnect and its required libraries inside the bundle resources.

## Download

Build the portable app locally with `./build.sh`, or download a packaged release from GitHub Releases.

BooConnect is signed with an Apple Developer ID and notarized by Apple. Open the DMG, drag BooConnect to Applications and open it.

On first run, open Preferences and set:

```text
Host
User
PIN
Mac Pass
```

`Mac Pass` is used for the local `sudo` prompt because OpenConnect needs elevated privileges. The PIN and the Mac password are stored in your macOS Keychain, the other settings are in `~/Library/Application Support/BooConnect/Settings.plist`.

## Custom vpnc-script

The app does not require a bundled custom script by default.

If you need custom routing or split-DNS behavior, open Preferences and pick your own script with `Script` > `Choose...`. The file can have any name. When you save, BooConnect copies it to its script folder, makes it executable and uses it for the next connection. With `Default` OpenConnect uses its own default script.

The gear menu has an `Open Script Folder` item, the scripts stay there when you update the app:

```text
~/Library/Application Support/BooConnect/
```

The folder also has a `vpnc-script.example` for start, copy it and edit it for your own network. The included example is intentionally generic and contains no company-specific hosts, routes, domains, or DNS data.

The script runs as root, so BooConnect uses it only if it is executable, owned by you or root, and not writable by other users.

## Build

The source lives in:

```text
Source/main.swift
```

To build the GUI wrapper:

```sh
./build.sh
```

The build script creates `BooConnect.app` from the Swift source and resources. It does not build OpenConnect itself.

To prepare a release DMG:

```sh
./release.sh
```

To publish a GitHub release for the version in `Packaging/Info.plist`:

```sh
./release.sh --publish --notes-file RELEASE_NOTES.md
```

## Source Layout

```text
Source/main.swift             Swift/AppKit menu bar app
Resources/                    App icons, status icons, alert sound, script example
Resources/AppIcon.icon        Layered app icon for Icon Composer, compiling it needs Xcode 26 or newer
Packaging/Info.plist          macOS app bundle metadata
Packaging/DmgBackground.tiff  Background image of the DMG window
Screenshots/                  App screenshots
```

## Notes

- BooConnect keeps OpenConnect attached so it can detect prompts and send PIN/token responses.
- The menu bar icon reflects disconnected, waiting, and connected states.
- The included `vpnc-script.example` is only a starting point for advanced users.

## License

MIT
