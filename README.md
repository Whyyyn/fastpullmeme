# FastPull Meme

[简体中文](README.zh-CN.md)

Press **⌃⌥M** from any Mac app, type `what is bro cooking`, and hit **Return** to put the first Google Images result on screen. Or drag a result straight into a chat.

<img src="docs/search.png" width="640" alt="FastPull Meme’s black-and-white search bar with the editable meme suffix">

## Build and run

You need macOS 14 or later, a recent Xcode or Apple Command Line Tools installation, and network access to Google Images. FastPull uses SwiftUI, AppKit and WebKit. There are no third-party dependencies or API keys.

```sh
git clone https://github.com/Whyyyn/fastpullmeme.git
cd fastpullmeme
./build.sh
open "dist/FastPull Meme.app"
```

The script builds and signs the app locally for your Mac. For everyday use, move the app to Applications and choose **Open at Login** from its menu bar icon.

## Controls

| Action | Shortcut or gesture |
| --- | --- |
| Open or dismiss the picker | Control + Option + M |
| Replace the whole query, including the prefilled ` meme` suffix | Command + A, then type |
| Select a result | ↑ or ↓ |
| Open a result full screen | Click or press Return |
| Enlarge to fit, keeping the original proportions | Press Return again |
| Check the current resolution | Hover over a result |
| Copy an image into another app | Drag a result out of the picker |
| Dismiss and return to work | Escape |

You can press Return twice while results are still loading. The first image will open enlarged as soon as it arrives. Dragging exports a **static PNG** at the best resolution available when you start the drag.

## Search and privacy

FastPull sends searches to Google Images as you pause typing. It preserves Google's result order and starts looking for larger versions of selected and hovered images. Those requests can contact third-party image hosts and publisher pages before you click. Direct downloads use a separate session without cookies or stored credentials.

Recent query results stay in memory for up to an hour while the app runs. The embedded Google view uses WebKit's persistent website storage. Dragging creates a temporary PNG, which the app schedules for removal after an hour.

Google may show a consent page or a verification challenge inside the picker. Changes to Google's page layout can affect results. If a source blocks downloads or no matching original is found, the thumbnail may be the best available image.

## License

[MIT](LICENSE). The license covers the app's source code. Images returned by search belong to their respective owners.
