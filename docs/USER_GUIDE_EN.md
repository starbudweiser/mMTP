# mMTP user guide

Version 1.0.2 · DESKTOP MAC TOOLKIT · macOS 14 or later (Apple Silicon)

## 1. Overview

mMTP mounts the storage of Android tablets and phones connected over USB as volumes in Finder. It needs no kernel extension, no macFUSE, no USB debugging (ADB) and no app on the device.

## 2. First connection

1. Download the archive from [the releases page](https://github.com/starbudweiser/mMTP/releases), unzip it, drag mMTP to Applications and open it.
2. Connect the tablet or phone with a USB cable that carries data.
3. Unlock the Android screen and open the USB notification.
4. Choose **File Transfer (MTP)**.
5. The device appears in the left column. With auto-mount on, its volumes open in Finder.

If the device stays in charging-only mode, mMTP shows the **MTP authorization required** banner with a **Retry** button.

## 3. Main window

![Main window](img/main-en.png)

- Top bar: local bridge address (`127.0.0.1:<port>`), **Refresh USB** and settings.
- USB devices: number of volumes and state (Mounted, Available, Authorization required, Error).
- Quick actions: **Mount all**, **Eject all**, **Open Finder** (first mounted volume). The **Logs** button does not open anything yet; recent activity is in the card on the right.
- MTP ↔ WebDAV bridge: **Restart** and **Stop** eject the volumes first.
- Volumes: used and free space, mount, open, eject.
- Behavior, set for each device: auto-mount, open Finder on mount, hidden files (names starting with a dot).
- Activity: recent operations and speed.

## 4. Menu bar

The green Android icon shows the number of mounted volumes. Its menu opens the window, opens, mounts or ejects each volume, ejects all, refreshes USB devices and leads to Settings, About and Quit.

## 5. Working in Finder

The volume is named after the device, in lowercase with hyphens, followed by a number when there are several storages. You copy, create folders, rename, move and delete as on a drive.

- Deleting is final: the device has no Trash.
- When you replace a file, the old one is deleted only once the new one is written, so the device needs room for both. After an interruption, files starting with `mmtp-new-` or `mmtp-old-` may remain on the device: check their content before deleting them.
- Above about 4 GB the copy is refused or fails.
- Each file passes through the Mac's memory.
- A folder listing is kept for 30 seconds: a file created on the tablet may take that long to show.
- macOS housekeeping files (`.DS_Store`, `._*`) are not written to the device.
- Eject before unplugging, and do not quit mMTP during a copy.

## 6. Settings

- **General**: theme (Light, a sand color, Dark, Auto), presence (Dock, menu bar or both), language (System, Français, English, Español, Italiano), launch at login. In Dock-only mode, closing the window quits the app.
- **Mounting**: auto-mount, open Finder, eject when quitting. All three are on by default; the first two apply to devices you have not set individually.
- **WebDAV**: automatic or fixed local port (1024 or above), applied after **Restart**.
- **Updates**: daily check on GitHub, Developer ID signature verification, installation once copies are done.

## 7. Troubleshooting

| Problem | What to do |
| --- | --- |
| USB interface busy | Close Image Capture or any other MTP software, then **Retry**. |
| No volume | Unlock the device and check File Transfer mode. |
| Device missing | Try another cable or port, then **Refresh USB**. |
| Volume not responding | Eject it or restart the bridge. |
| Cable pulled | mMTP unmounts the volume. A file being copied is incomplete. |

## 8. Privacy, license and support

The bridge only listens on `127.0.0.1`, with a password drawn at random on each launch. mMTP has no account and no usage statistics; its only Internet connection is for updates. Settings are stored in `~/Library/Application Support/mMTP`.

MIT license, as is and without warranty. ♥ Support is optional: [GitHub Sponsors](https://github.com/sponsors/starbudweiser).
