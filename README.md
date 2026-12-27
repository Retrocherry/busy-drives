<p align="center">
  <img src="docs/images/icon-taped.webp" width="128" alt="">
</p>

<h1 align="center">Busy Drives</h1>

<p align="center">
  See what's stopping your Mac from ejecting a drive, and fix it.<br>
  <a href="https://github.com/Retrocherry/busy-drives/releases/latest/download/Busy-Drives.zip"><strong>Download for Mac</strong></a>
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
- **Stays out of the way.** With its window closed it sits in the menu bar and just listens for ejects.

It has no account and no tracking, and it never uses the internet.

## Install

Needs macOS 14 Sonoma or later, on Apple silicon or Intel.

1. [Download Busy Drives](https://github.com/Retrocherry/busy-drives/releases/latest/download/Busy-Drives.zip) and open the zip.
2. Drag **Busy Drives** into your **Applications** folder and open it.
3. To have it always watching, click its menu bar icon and choose **Start at Login**.

The download is signed and notarized by Apple.

## Good to know

- **macOS services need your password.** Without it, an app can only see your own programs. **Check macOS Services…** asks for it in a standard macOS window, and Busy Drives never sees what you type.
- **Quit is a normal quit.** Force Quit only appears after you've tried Quit or Stop, and it warns you first.
- **Drives that share one physical disk eject together.** Busy Drives lists them and asks before it does that.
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
| `Scanner.swift` | Lists drives, and reads open files with macOS's own `lsof` |
| `ProcessInfoLookup.swift` | Works out which app a background process belongs to |
| `BlockerBuilder.swift` | Turns processes into names and advice |
| `EjectWatcher.swift` | Notices eject attempts made anywhere on the Mac, using Disk Arbitration |
| `DriveStore.swift` | Keeps the current state, and does the ejecting and quitting |
| `MainView.swift`, `main.swift` | The window and the menu bar icon |

If Busy Drives shows an unhelpful name for something, [open an issue](https://github.com/Retrocherry/busy-drives/issues) with the name it showed. Most of those are a one-line addition to `BlockerBuilder.swift`.

## License

[MIT](LICENSE). Made by [Gabe Silverstein](https://gabesilverstein.com).
