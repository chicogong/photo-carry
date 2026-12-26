<p align="center"><a href="App/Artwork/Logo.png"><img src="App/Brand.png" alt="PhotoCarry app icon" width="112" height="112"></a></p>

# PhotoCarry · A photo gallery for your drive

[简体中文](README.md) · **English**

[![Mac and iPhone build and tests](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml/badge.svg?branch=main)](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml)
[![Latest release](https://img.shields.io/github/v/release/chicogong/photo-carry?label=release&color=176451)](https://github.com/chicogong/photo-carry/releases/latest)
[![Source license MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-36564c)](LICENSE)

Plug an external drive into your Mac, iPhone, or iPad to browse photos and videos in their original folders. Favorites, review marks, and your place in an album travel with the drive. On iPhone and iPad, you can also open a folder from iCloud Drive.

**[Product site and gallery preview](https://realtime-ai.chat/photo-carry/)** · [Download 0.6.1 for Mac](https://github.com/chicogong/photo-carry/releases/download/v0.6.1/PhotoCarry-0.6.1-macOS-arm64.zip) · [Install on iPhone or iPad](#install-on-iphone-or-ipad) · [All releases](https://github.com/chicogong/photo-carry/releases) · [Build and test](#build-and-test)

![The native Mac gallery showing the bundled sample library](Docs/图库预览.jpg)

## Choose a library

| Device and source | How to open it | Where review records live |
| --- | --- | --- |
| Apple silicon Mac, macOS 27.2 or later | Drag in a folder or click 打开图库 (Open Library). You can also keep the app at the root of an indexed drive. | The drive's hidden `.photocarry/` folder |
| iPhone or iPad, external drive, iOS or iPadOS 27.2 or later | Connect the drive, choose 打开硬盘或本机文件夹 (Open a Drive or Local Folder), and select the same library folder in Files. | The same index and marks used by the Mac. Read-only volumes support browsing. |
| iPhone or iPad, iCloud Drive | Choose 打开 iCloud 云盘文件夹 (Open an iCloud Drive Folder). PhotoCarry lists files and requests an original when you open it. | An index on that device |

The app interface is in Simplified Chinese. To try it without connecting a drive, choose 浏览示例 (Browse Samples). On first opening a library, PhotoCarry displays items as it indexes them. Returning to a library reuses the index, checks for folders added or updated offline, and presents **快捷合集与相簿** (Shortcut Collections & Albums) as an expandable hierarchy for directory aliases, symlink mirror folders, and Apple albums. Clicking an already-selected folder in the Mac sidebar toggles its expansion, folders display item counts, right-clicking lets you open any folder/collection in an isolated read-only comparison window or ignore non-photo folders from the index, the toolbar supports direct vs nested filtering, sorting by capture date/name/file size, search across paths/albums/mirrors/companions, month filters, and pruning stale missing-original index rows, and the grid supports `⌘`/`Shift` multi-selection for batch flagging. See [Relationship & Shortcut Design](Docs/关系与快捷方式设计.md) for architecture details. Drag a thumbnail to Finder to copy its original.

The system player can autoplay videos and remember the playback position on each device. Both preferences are under 设置 → 播放 (Settings → Playback). File size appears first, followed by duration and resolution as the video track loads. Image formats such as HEIF and RAW, and video codecs, depend on the decoders available on your device. [Mac video preview](Docs/视频预览.jpg)

<p align="center"><img src="Docs/iPhone图库.jpg" alt="The two-column photo grid on iPhone" width="245">&nbsp;&nbsp;<img src="Docs/iPhone视频.jpg" alt="Video player and media details on iPhone" width="245"></p>

## Install on Mac

Download the Apple silicon ZIP, unzip it, and move `PhotoCarry.app` into Applications. The app requires macOS 27.2 or later. The package is signed ad hoc and has no Apple notarization, so Gatekeeper may block the first launch. Download `SHA256SUMS` into the same folder and run `shasum -a 256 -c SHA256SUMS --ignore-missing` to verify your file. Apple’s Privacy & Security instructions explain how to approve the first launch. [Release downloads and checksums](https://github.com/chicogong/photo-carry/releases/tag/v0.6.1) · [Apple's first-launch instructions](https://support.apple.com/en-us/102445)

If the app is stored at the root of an indexed drive called T7, open it in read-only mode with `open -n "/Volumes/T7/PhotoCarry.app" --args --read-only`.

## Install on iPhone or iPad

Use a Mac with Xcode 27.2 or later and a device running iOS or iPadOS 27.2 or later.

1. Clone this repository or download and unzip the [0.6.1 source package](https://github.com/chicogong/photo-carry/releases/download/v0.6.1/PhotoCarry-0.6.1-source.zip).
2. Open `PhotoCarry.xcodeproj` in Xcode. Select the **PhotoCarry** scheme and choose your team in **Signing & Capabilities**. If the bundle identifier is already in use, enter your own.
3. Connect and trust your device, enable Developer Mode when prompted, select it as the run destination, and press **⌘R**. A paired device can also be reached over the same Wi-Fi network.

For an existing signing setup, the release also provides an [unsigned IPA](https://github.com/chicogong/photo-carry/releases/download/v0.6.1/PhotoCarry-0.6.1-iPhone-unsigned.ipa). Sign it with your own credentials before installing. On a Mac already configured for development signing, you can run `Scripts/install-iphone.sh TEAM_ID [DEVICE_UDID]`. An external drive must appear in Files under Browse → Locations and use a data-capable cable. [Apple's device setup guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) · [External storage on iPhone](https://support.apple.com/en-us/guide/iphone/iph95baac91f/27/ios/27)

## Browse and review

| Action | Mac | iPhone or iPad |
| --- | --- | --- |
| Open an item | Click a thumbnail, or select it with the arrow keys and press Return or Space | Tap a thumbnail |
| Previous or next | Left/right arrow keys or a two-finger horizontal swipe | Swipe horizontally |
| Back to the grid | Esc or a two-finger downward swipe | Tap Back |
| Flag for deletion or keep | Press D / Delete to flag or K to keep in either the grid or viewer; right-click menu also works in the grid | Turn on 整理 (Review). Swipe up to flag or down to keep, then release when prompted. |
| Favorite or undo | F or ⌘Z | Tap the heart or Undo |
| Inspect the original | Press I in the grid or viewer to see dimensions, companions, clickable album/shortcut chips, and reveal in Finder | Open the info panel to see its path or share the original |
| Play or pause a video | Space or the system player controls | System player controls |

On a phone, a slow short drag returns the photo to its starting position. Zoom in and drag to inspect details. After marking, the app shows the filename. Undo takes you back to that item, even after the last item has returned you to the grid. In 整理 → 待删除 (Review → Pending Deletion), swipe up or tap 恢复标记 to remove a flag.

On Mac, open the shortcuts folder from Favorites or Pending Deletion to create relative links under `PhotoCarry 整理/收藏/` and `PhotoCarry 整理/待删除/` on a writable drive. Marks and undo update those links. If the destination name is already in use, PhotoCarry chooses a separate directory. Removing a shortcut leaves the original in its folder.

To act on the originals, flagging an item from any mirror or shortcut collection always flags its underlying original. Open 待删除 → 核对待删除原件 (Pending Deletion → Review Originals) to inspect filenames, paired resources, and active shortcut references per source folder, then reveal the selection in Finder. Review the Finder selection before pressing **⌘Delete** to move files to the Trash. Deleting only a symlink in Finder keeps the original; deleting the original leaves dangling links in other shortcut directories until removed. Subsequent scans show moved originals in Missing Originals. [Finder review screen](Docs/待删除核对.jpg)

PhotoCarry remembers up to 20 review operations across sessions. Restoring all flags counts as one operation. Finder manages its own undo history. Each folder and shelf remembers its browsing position. To change playback or click-to-flag behavior, use **⌘,** on Mac or 整理 → 设置 (Review → Settings) on iPhone. Double-tap still zooms a photo.

## Transfer between a drive and Apple Photos

Open **Apple 相册迁移** (Apple Photos Transfer) in the gallery options. The preview shows candidate items, existing mappings, flagged items to skip, and sample paths. Confirming a copy requests Photos access. Transfers use a writable library and full Photos access.

- **Drive to Photos.** Import a library or a folder into a chosen destination. Disk folders become Photos folders. Files directly inside a folder go into its 本层照片 album. The copy uses original resources and preserves recognized pairs, favorites, capture dates, and available GPS data.
- **Photos to drive.** Export a user album or folder under `Apple 相册/` in the drive library. An item in several albums is stored once with multiple relationships. Filename collisions get a new name and an original-name record. Enable iCloud original downloads explicitly when needed.
- **Repeat or resume.** PhotoCarry compares originals, device identifiers, and available cloud identifiers. Reports record changed content, conflicting collection names, missing mappings, and unreadable resources. Stop a transfer and inspect completed items before retrying.
- **Format coverage.** Live Photos use embedded pairing identifiers. The manifest can include RAW/JPEG pairs and XMP sidecars. PhotoKit validates the combinations supported by Photos. XMP stays with the disk originals. People, smart-album rules, and complete edit histories are outside the current transfer scope.

Apple may sync imported items when iCloud Photos is enabled in the system library. [PhotoKit resource creation](https://developer.apple.com/documentation/photos/phassetcreationrequest) · [Original resource access](https://developer.apple.com/documentation/photos/phassetresourcemanager)

## Catalog, manifests, and backups

| Path | Contents |
| --- | --- |
| `.photocarry/library.json` | Library identifier and format version |
| `.photocarry/catalog.sqlite` | Relative paths, stable asset IDs, review records, browsing positions, indexing progress, and transfer mappings |
| `.photocarry/thumbnails/` | On-demand thumbnails, sharded by asset ID |
| `.photocarry/backups/` | Consistent SQLite backups created on request |
| `.photocarry/exports/manifest.json` | Folders, albums, assets, sidecars, original names, capture metadata, and Apple identifiers |
| `.photocarry/exports/pending.json` | An exported list of flagged items |
| `.photocarry/exports/migration-report.json` | Counts, completion state, and item-level issues from the latest transfer |

Refresh the index to pick up changes on disk. Rereading media metadata preserves review records and transfer mappings. Existing indexed read-only drives remain browsable. A read-only folder without an index uses a temporary in-memory catalog.

Starting with 0.6.1, a replacement file with the same name receives its own entry. The old entry and marks remain in Missing Originals. The index upgrades to format 2 the first time it needs to store both entries. Update both devices before reopening a shared drive with an upgraded index. Opening an iCloud Drive photo updates its capture month from the original.

To recover a damaged catalog, close every instance using that library. Copy the entire current `.photocarry` folder to another location, then restore `catalog.sqlite` from a backup of **that same library**, retaining its matching `library.json`. Reopen, refresh, and run the CLI check. Back up source photos and videos separately from the catalog.

## macOS CLI

The CLI ships in the Mac application's `Contents/Helpers/photocarry`. These examples assume the app is installed in Applications.

```sh
tool="/Applications/PhotoCarry.app/Contents/Helpers/photocarry"
"$tool" albums list --library "/Volumes/T7"
"$tool" pending list --library "/Volumes/T7"
"$tool" photos import --library "/Volumes/T7" --source "2026/Japan" --target "T7/Travel" --dry-run
"$tool" manifest export --library "/Volumes/T7"
"$tool" check --library "/Volumes/T7"
```

Queries and transfer previews use read-only connections and output JSON. A preview includes complete counts and up to 24 sample paths. Export the manifest for the full relationship data. Confirm actual Photos transfers in the app.

## Build and test

Use an Apple silicon Mac with full Xcode 27.2 or later. The iPhone tests need the iOS 27.2 Simulator runtime. The Mac app builds into `dist/PhotoCarry.app`.

| Task | Command |
| --- | --- |
| Build the Mac app | `Scripts/build-mac.sh` |
| Test the shared catalog | `Scripts/test-mac.sh` |
| Exercise native Mac browsing, review and undo | `Scripts/check-ui.sh` |
| Benchmark a million indexed items | `PHOTOCARRY_BENCHMARK=1 Scripts/test-mac.sh -c release --filter catalogScale` |
| Compare browsing queries against a baseline | `Scripts/benchmark-browsing.sh v0.6.0` |
| Build the unsigned device package | `Scripts/build-iphone.sh` |
| Test the iPhone gallery in a fresh simulator | `Scripts/test-iphone.sh` |

When reporting an issue, include your OS, PhotoCarry build number, library source, and steps to reproduce with the sample library or a temporary folder. Changes that touch originals must verify file paths and hashes. [GitHub CI](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml) · [Test results and performance measurements (Chinese)](Docs/验证.md) · [Contribution guide](CONTRIBUTING.md#contributing-in-english) · [Website development](CONTRIBUTING.md#project-website)

## License

Source code, scripts, tests, and build configurations use the **Mozilla Public License 2.0**. Documentation and demonstration media use **CC BY 4.0** to the extent of the project's rights. The PhotoCarry name and icons have separate brand terms, including permission to redistribute the original branding with the project. [Source license](LICENSE) · [English notices](NOTICE) · [Asset credits and brand terms (Chinese)](Docs/视觉素材.md)
