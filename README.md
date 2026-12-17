# FastPull Meme

[简体中文](README.zh-CN.md)

Press **⌃⌥M** from any Mac app, type `what is bro cooking`, and hit **Return** to put the first Google Images result on screen. Or drag a result straight into a chat.

<img src="docs/search.png" width="640" alt="FastPull Meme’s black-and-white search bar with the editable meme suffix">

## Download for Mac

**[Download FastPull Meme 1.9.2](https://github.com/Whyyyn/fastpullmeme/releases/download/v1.9.2/FastPull-Meme-1.9.2-macOS-universal.zip)** · [Release notes and SHA-256](https://github.com/Whyyyn/fastpullmeme/releases/tag/v1.9.2)

Requires macOS 14 or later on Apple silicon or Intel. No Xcode, command line tools or API key required.

1. Unzip the download, drag **FastPull Meme** to **Applications**, and open it.
2. This build is ad hoc signed and has no Apple notarization. If macOS cannot verify the developer, only proceed if you trust the download. After trying to open the app, go to **System Settings → Privacy & Security → Open Anyway** and confirm. See [Apple’s first-launch guidance](https://support.apple.com/en-us/102445).
3. Press **⌃⌥M** to search. Open **Settings…** from the menu bar icon to choose Classic Paint or Wojak.

## Build from source

You need macOS 14 or later, a recent Xcode or Apple Command Line Tools installation, and network access to Google Images. FastPull uses SwiftUI, AppKit and WebKit. Google Images and GIPHY web search work without an API key.

```sh
git clone https://github.com/Whyyyn/fastpullmeme.git
cd fastpullmeme
./build.sh
open "dist/FastPull Meme.app"
```

The script builds and signs the app locally for your Mac. Run `./build.sh --release` to create the universal ZIP and SHA-256 file in `dist/`. For everyday use, move the app to Applications and choose **Open at Login** from its menu bar icon.

## Controls

| Action | Shortcut or gesture |
| --- | --- |
| Open or dismiss the picker | Control + Option + M |
| Choose Classic Paint or Wojak | Open **Settings…** from the menu bar or press **⌘,** in the picker |
| Move the picker or Space preview | Drag the title bar or Wojak’s forehead |
| Switch between Google Images and GIPHY | Command + 1 or Command + 2 |
| Replace the whole query, including the prefilled ` meme` suffix | Command + A, then type |
| Select a result | Hover, ↑ or ↓ |
| Preview a result and drag from it | Hover and press Space. Press Space or Esc to go back |
| Open a result full screen | Click or press Return |
| Enlarge to fit, keeping the original proportions | Press Return again |
| Check the current resolution | Hover over a result |
| Copy an image into another app | Drag a result out of the picker |
| Dismiss and return to work | Escape |

Classic Paint is the default. In [Wojak mode](docs/wojak.png), the jaw bounces open around results and the Space preview. Drag anywhere above the search field to move the face. FastPull remembers your choice.

In Wojak mode, opening a meme full screen zooms into his mouth as the image flies out from its tile or Space preview. Classic Paint uses a centered zoom. Turning on **Reduce motion** in macOS Accessibility settings skips the zoom and the jaw bounce.

Full screen keeps the image inside the display edges and leaves space for the controls. You can press Return twice while results are still loading. The first image will open enlarged as soon as it arrives. Dragging a Google result exports a **static PNG** at the best resolution available when you start the drag.

## GIPHY

Press **⌘2** in the picker to search for GIFs. FastPull removes the trailing ` meme` when switching to GIPHY. **⌘1** switches back, and closing the picker restores Google as the default.

- **Web mode** works immediately. Search inside the picker and click a GIF to open GIPHY’s player full screen. Press Escape to close. The website controls the results and its own drag behavior.
- **Native mode** uses the [GIPHY API](https://developers.giphy.com/docs/api/). Get an API key from the [GIPHY dashboard](https://developers.giphy.com/dashboard/) and choose **GIPHY API Key…** from the menu bar icon to save it in macOS Keychain. You can remove it there too. Developers can supply `GIPHY_API_KEY` in the app process environment, which takes precedence over Keychain.

Native mode shows up to six animated results. Click or press Return to open, then press Return again to enlarge. Dragging offers the loaded GIF bytes and the original media URL. Some receiving apps accept only a link. Run `./Tests/run.sh` for offline tests with simulated responses.

## Search and privacy

As you pause typing, FastPull sends the query to the selected provider. GIPHY web search and its embedded player use nonpersistent WebKit storage. Native GIFs are requested directly from GIPHY and kept only for the active search. FastPull does not write GIPHY images to disk.

In Google mode, FastPull preserves Google's result order and looks for larger versions of the first two results and images you select or hover over. A “Loading…” label beside the pixel dimensions in the grid or Space preview means a larger copy may still arrive.

For progressive JPEGs, FastPull can display up to two full-frame previews as the file downloads. Other formats can benefit from a smaller version loading alongside the original. FastPull checks direct and alternate images from Google and the publisher against the thumbnail. It also checks public Reddit embeds and Instagram media links. When you select a result, FastPull can reuse an image already displayed in its own Google Images view. It reads the inline image or captures just the image area, verifies the match and keeps it in memory while a larger original loads. These requests can contact third-party image hosts and publisher pages before you click. Direct downloads use a separate session without cookies or stored credentials.

Recent Google query results stay in memory for up to an hour while the app runs. The embedded Google view uses WebKit's persistent website storage. Dragging a Google image creates a temporary PNG, which the app schedules for removal after an hour.

Google may show a consent page or a verification challenge inside the picker. Changes to Google's page layout can affect results. If a source blocks downloads or no matching original is found, the thumbnail may be the best available image.

## License

[MIT](LICENSE). The license covers the app's source code. Images returned by search belong to their respective owners. The [Powered by GIPHY artwork](https://media.giphy.com/giphy-attribution-marks.zip) belongs to GIPHY and is used for attribution under the [GIPHY API terms](https://support.giphy.com/hc/en-us/articles/360028134111-GIPHY-API-Terms-of-Service). FastPull is independent of GIPHY.
