<div align="center">

<img src="docs/images/icon.png" width="128" alt="GOG UNPACKER icon">

# GOG UNPACKER

**Turn GOG installers into games, without running the installer.**<br>
Drop your `.pkg` and `.exe` files, click Extract, and play.

![macOS 10.6 or later](https://img.shields.io/badge/macOS-10.6%20or%20later-000000?logo=apple&logoColor=white)
![Universal: Apple silicon and Intel](https://img.shields.io/badge/universal-Apple%20silicon%20%2B%20Intel-0A84FF)
![Mac and Windows installers](https://img.shields.io/badge/installers-.pkg%20%2B%20.exe-A855F7)
![Works offline](https://img.shields.io/badge/works-offline-34C759)
![Size: 2.5 MB](https://img.shields.io/badge/size-2.5%20MB-FF9F0A)
![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-8E8E93)

<img src="docs/images/main.png" width="700" alt="The main window: two games are ready, a third is at 64 percent and a DLC is waiting">

</div>

> [!NOTE]
> **Bring your own games.** This app opens the offline installers you download from your GOG library. It contains no games and downloads nothing.

## What it can open

| Installer | What you get | Needs |
|:--|:--|:--|
| **Mac** `.pkg` | The game as an app, ready to open | macOS 10.6 (Intel) or 11 (Apple silicon) |
| **Windows** `setup_….exe`, with its `.bin` files | The game's folder | macOS 10.7 (Intel) or 11 (Apple silicon) |
| **DLC**, for both | Added to its game | The game, in the same list or already unpacked |
| `patch_….exe` | ❌ Not supported | Windows or CrossOver |
| Older installers with RAR `.bin` files | ❌ Not supported | Windows or CrossOver |

Windows games are unpacked, not converted: to **play** them on a Mac you still need something like CrossOver.

## Features

### 📥 Drop everything at once

<img src="docs/images/drop.png" width="460" align="right" alt="The drop area lit up in pink while files are dragged over it">

- One file, a dozen, or **a whole folder** to search
- Drop them **anywhere on the window**
- Mac and Windows installers can be mixed
- One damaged download doesn't stop the others

<br clear="all">

### 🎮 See your games, not file names

<img src="docs/images/ready.png" width="400" align="right" alt="Four games with their icons, ready to be extracted">

- **Each game's own icon** appears as soon as you add it, read straight from the installer
- **Nothing starts until you click Extract**, so there's time to remove one or choose another folder
- Unpack next to the installer, to Applications, or wherever you like

<br clear="all">

### 🧩 DLCs find their game

Add a game and its DLCs in any order. The app reads which game each DLC belongs to, waits for it, then adds the DLC to it. A DLC without its game is refused rather than left half installed.

### 🛟 Your old copy is safe

When a game is already there, you choose whether to **replace** or **skip** it. The old copy goes to the **Trash**, and only once the new one is complete. If something fails, or you press Stop, it goes back in place.

### And also

- **Checks everything**: a damaged or incomplete download is reported, never installed as if it were fine
- **Your language**: when a Windows game offers several, yours is chosen
- **Keeps the Mac awake** during long batches
- **Liquid Glass** on macOS 26 and later, and a matching look on older versions
- **Command line** for scripts

## Install

1. Download **GOG-UNPACKER-1.0.zip** from the [latest release](https://github.com/avalon-biskup/gog-unpacker/releases/latest) and open it.
2. Move **GOG UNPACKER** to your Applications folder and open it.
3. macOS will refuse the first time, because the app isn't notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. On macOS 14 and earlier, you can right-click the app and choose **Open** instead.

### Or build it yourself

You need a Mac with **Xcode**. In the folder of this project, run:

```bash
./build.sh
```

Then move `build/GOG UNPACKER.app` wherever you keep your apps.

## Use it

1. Download the **offline backup installers** from your GOG library.
2. Drop them on the window, or click **Add Files…**
3. Choose where they go under **Unpack to**.
4. Click **Extract**.
5. Click **Show in Finder** when a game is ready.

macOS may ask once whether the app can use your Downloads folder.

## Security

- **Mac packages must be signed by GOG.** They contain a setup script that has to run, so the app checks GOG's signature and the checksum of the files first. Anything else needs your explicit permission.
- **Nothing inside a Windows installer is run.** It's unpacked by a tool that can't use the network, start other programs, or write outside its temporary folder.
- **Downloaded stays downloaded.** Files from a Windows installer keep macOS's download mark, so Gatekeeper still checks them.
- **No administrator password** is asked for, and nothing goes online.

> [!TIP]
> Windows installers aren't checked for a GOG signature, so only use ones you downloaded yourself.

## Under the hood

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/how-it-works-dark.svg">
  <img src="docs/images/how-it-works.svg" width="100%" alt="A Mac installer is checked for GOG's signature and checksum, set up by GOG's script in your folder, and becomes a Mac app. A Windows installer is unpacked in a sandbox without network, every file is checked, and it becomes a game folder">
</picture>

<details>
<summary><b>Project layout</b></summary>
<br>

Plain Objective-C, without dependencies beyond macOS and the bundled innoextract.

| Path | What it is |
|:--|:--|
| `Sources/AppController` | The window, the list and the questions |
| `Sources/Look` | The purple glass: Apple's where available, drawn elsewhere |
| `Sources/GameIcon` | Finds a game's icon inside its installer |
| `Sources/Unpacker` | Mac packages: signature, checksum, setup, putting the old copy back |
| `Sources/UnpackerExe` | Windows installers: sandbox, languages, DLCs, checking files |
| `Sources/XarScripts` | Finds the game inside a `.pkg` |
| `Sources/Batch` | Searches folders and puts games before their DLCs |
| `vendor/innoextract` | The tool that opens Windows installers, ready built for both processors |
| `build-innoextract.sh` | Builds that tool again from the official sources, with their checksums |
| `tests/run.sh` | The tests |

</details>

<details>
<summary><b>How a Mac package is unpacked</b></summary>
<br>

GOG puts the whole game in the package's `Scripts` archive, next to the `postinstall` script that installs it.

1. `pkgutil` must accept the signature, it must be issued by Apple, and it must belong to GOG's team.
2. The archive is unpacked into a hidden `.pkg2app-…` folder in the destination, and checked against the checksum in the signed table of contents on the way.
3. GOG's script is pointed at the folder you chose, then run. If it can't be redirected, it isn't run.
4. Files GOG leaves beside `Contents` are moved inside, where macOS expects them.

The hidden folder is removed at the end. One left behind by a crash is removed after a week.

</details>

<details>
<summary><b>How a Windows installer is unpacked</b></summary>
<br>

- innoextract runs under `sandbox-exec` and compares each file with the checksum in the installer. Then the app makes sure none is missing.
- A DLC names its game in GOG's own metadata (`rootGameId`). Files it replaces in the game go to the Trash.
- The icon is `goggame-….ico` or, failing that, the one in the game's main program. A setup file's own icon is always GOG's generic one.

</details>

<details>
<summary><b>Command line</b></summary>
<br>

```bash
"GOG UNPACKER.app/Contents/MacOS/gog-unpacker" --unpack --to ~/Games ~/Downloads/installers
```

| Option | What it does |
|:--|:--|
| `--to FOLDER` | Where to unpack. Without it: next to each installer |
| `--replace` | Replace a game that's already there |
| `--merge` | Add to it instead, where that's possible |
| `--trust` | Accept packages that GOG hasn't signed |

Ctrl-C stops cleanly and puts an old copy back.

</details>

<details>
<summary><b>Tests, logs and older Macs</b></summary>
<br>

```bash
tests/run.sh
```

The tests make their own packages. Add a real Windows game and its DLC to test those too: `tests/run.sh GAME.exe DLC.exe`. With `ARCH=x86_64` they test the Intel half.

Each installer leaves a log in `~/Library/Logs/GOG UNPACKER`.

The build refuses system calls newer than the oldest macOS listed above, but **the app has only been tried on macOS 27**, its Intel half through Rosetta. Reports from older Macs are welcome.

</details>

## Credits and license

- [innoextract](https://constexpr.org/innoextract/) by Daniel Scharrer opens the Windows installers. It's built with [Boost](https://www.boost.org) and [XZ Utils](https://tukaani.org/xz/); their licenses are in `vendor/innoextract/licenses`.
- Inspired by **pkg2app** 1.0.5, a small app that is no longer online.

Licensed under [GPL-3.0-or-later](LICENSE).

GOG is a trademark of GOG sp. z o.o. This project is not affiliated with GOG, CD PROJEKT, Apple or CodeWeavers.

<sub>The games in the screenshots are made up.</sub>
