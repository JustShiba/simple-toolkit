# Data and permissions

Simple Toolkit processes files and text locally. It has no application server, analytics, advertising SDK or sync service. You can enable individual tools in Services.

| macOS permission | What uses it |
| --- | --- |
| Accessibility | Text replacement, pasting history into other apps, scrolling and window control |
| Screen recording | A still screen capture for the ruler and thumbnails for window previews |
| Paste from other apps | Clipboard history when enabled on macOS versions that request this permission |
| Automation → Finder | Reading selected file paths when you invoke the editor shortcut with Finder in front |

The editor also accepts drag and drop, Open and Paste. You can use those without enabling clipboard history or Finder automation.

**Check Access** verifies Accessibility, permission to post input events and Screen Recording. If Screen Recording is already allowed, it asks ScreenCaptureKit whether it can list displays. This check does not capture an image, send input or read clipboard content. Requesting Screen Recording can also ask ScreenCaptureKit for the list of displays to trigger the system prompt. Only macOS can grant access.

## Clipboard

The database is stored at `~/Library/Application Support/Simple Toolkit/Clipboard/history.sqlite3`. There is no separate database encryption. History can contain copied text, images, file references, dates and source app names. The default limit is 50 MiB. Older entries are removed first. Files are references to the originals.

Exclude sensitive apps. Some programs mark confidential clipboard data, but these markers are not universal. Turning off history stops collection and keeps earlier entries. Use Clear in the history menu to remove saved entries. Ordinary paste and the original files remain available.

## Network

A manual update check, or an optional automatic check once a day, requests [the latest release](https://api.github.com/repos/JustShiba/simple-toolkit/releases/latest) from GitHub. GitHub receives the connection IP address and normal HTTP request metadata. The request contains no clipboard items, image files, app usage statistics or device identifier. No updates are installed automatically.
