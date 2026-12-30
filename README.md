<p align="center">
  <img src="docs/images/app-icon.webp" width="128" alt="">
</p>

<h1 align="center">Busy Drives</h1>

<p align="center">
  See what's stopping your Mac from ejecting a drive, and fix it.<br>
  <a href="https://github.com/Retrocherry/busy-drives/releases/latest/download/Busy-Drives.dmg"><strong>Download for Mac</strong></a>
  · <a href="https://retrocherry.github.io/busy-drives/">Website</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.webp">
    <img src="docs/images/window-light.webp" width="820" alt="Busy Drives showing that QuickTime Player has two files open on a drive called Travel SSD">
  </picture>
</p>

When macOS won't eject an SSD, hard drive or memory card because something is using it, Busy Drives tells you what that something is.

- **Opens when you need it.** If an eject fails, even one you started in Finder, the window comes up on that drive.
- **Names the app and the files.** Helper programs are listed under the app they belong to, and macOS services such as Spotlight are explained in plain English.
- **Lets you fix it there.** Quit the app normally so it can offer to save, then eject.
- **Ejects everything at once.** **Eject All** is in the window and in the menu bar. If a drive won't leave, it shows you which one and why. You can pick drives it should leave connected, such as a Time Machine disk.
- **Ejects when a copy is done.** **Eject When Finished** waits until nothing has used the drive for 15 seconds, ejects it, and tells you.
- **Shows which drives are shared.** If other computers can open a drive over your network, it says so, and you can stop sharing and eject in one step.
- **Stays out of the way.** With its window closed it sits in the menu bar and just listens for ejects.

It has no account and no tracking. It only goes online to look on GitHub for a newer version, once a day, and you can turn that off in **Preferences**.

## Install

Needs macOS 14 Sonoma or later, on Apple silicon or Intel.

1. [Download Busy Drives](https://github.com/Retrocherry/busy-drives/releases/latest/download/Busy-Drives.dmg) and open it.
2. In the window that comes up, drag **Busy Drives** into **Applications**, then open it from there.
3. To have it always watching, click its menu bar icon, choose **Preferences…** and turn on **Start at login**.

The download is signed and notarized by Apple.

### Optional extras

Both are off until you turn them on in **Preferences**.

- **Eject drives before sleep** disconnects drives before your Mac sleeps, so you can unplug them while it's closed. Drives that are still plugged in come back when it wakes. A drive that's in use stays connected.
- **Eject All with ⌃⌥⌘E** adds a keyboard shortcut that works in any app.

## Good to know

- **macOS services need your password.** Without it, an app can only see your own programs. **Check macOS Services…** asks for it in a standard macOS window, and Busy Drives never sees what you type.
- **Quit is a normal quit.** Force Quit only appears after you've tried Quit or Stop, and it warns you first.
- **Drives that share one physical disk eject together.** Busy Drives lists them and asks before it does that.
- **Stopping sharing needs your password.** It's the same as removing the drive from File Sharing in System Settings, so you'd add it again there to share it later. Ejecting on its own doesn't change your sharing settings.
- **Updates are checked before they're installed.** Busy Drives asks first, and only installs a version signed by the same developer as the copy you have. A copy you built yourself doesn't look for updates.
- **Network drives aren't shown.** It covers external drives, memory cards and disk images.

## Build it yourself

You need Xcode or its command line tools.

```bash
git clone https://github.com/Retrocherry/busy-drives.git
cd busy-drives
./build.sh
open "build/Busy Drives.app"
```

To print the results in Terminal instead of opening the app:

```bash
"build/Busy Drives.app/Contents/MacOS/BusyDrives" --scan
```

### How it works

| File | What it does |
| --- | --- |
| `Scanner.swift` | Lists drives, reads open files with macOS's own `lsof`, and reads what File Sharing shares |
| `ProcessInfoLookup.swift` | Works out which app a background process belongs to |
| `BlockerBuilder.swift` | Turns processes into names and advice |
| `EjectWatcher.swift` | Notices eject attempts made anywhere on the Mac, using Disk Arbitration |
| `DriveStore.swift` | Keeps the current state, and does the ejecting and quitting |
| `SleepWatcher.swift` | Holds off sleep for a moment so drives can be ejected first |
| `HotKey.swift` | The Eject All keyboard shortcut |
| `Updater.swift` | Finds newer versions on GitHub, checks who signed them and installs them |
| `Preferences.swift` | The Preferences window and what its switches control |
| `MainView.swift`, `main.swift` | The window and the menu bar icon |

If Busy Drives shows an unhelpful name for something, [open an issue](https://github.com/Retrocherry/busy-drives/issues) with the name it showed. Most of those are a one-line addition to `BlockerBuilder.swift`.

## Protect your files

Any drive can lose data if it's ejected, or an app is closed, while files are still being copied or saved. A few good habits help prevent that. Keep a backup of anything you can't afford to lose, let copies finish first, and use Force Quit only as a last resort.

**Disclaimer:** Busy Drives is free software, provided “as is”, without warranty of any kind. You use it at your own risk. To the extent the law allows, Gabe Silverstein is not responsible for lost or damaged data, drives or files, or for any other loss that comes from using it.

## License

[MIT](LICENSE). Made by [Gabe Silverstein](https://gabesilverstein.com).
