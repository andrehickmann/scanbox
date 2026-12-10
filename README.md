# Scanbox

A macOS app for scanning letters double-sided with a scanner whose document feeder only scans one side. Scanbox feeds the stack twice — fronts, then the turned-over stack for the backs — and merges both passes into one PDF in the right order.

It talks to the scanner over eSCL (AirScan), the driverless protocol most network scanners and multifunction printers speak. Developed and tested with a Brother MFC-L2800DW.

Everything runs locally: no account, no cloud, no telemetry.

![Library and page editor](docs/screenshots/editor.png)

| Guided duplex scan | Scan settings |
| --- | --- |
| ![Guided duplex scan](docs/screenshots/scan.png) | ![Scan settings](docs/screenshots/settings.png) |

*Screenshots show fictional sample letters.*

## Features

**Scanning**
- Guided duplex scan in two passes, with live thumbnails and a page-count check between passes
- Simplex scan, flatbed (platen) scan, and adding scanned pages to an open document
- Scanner found automatically via Bonjour, or entered by host/IP
- Blank backs are detected and hidden, never deleted
- Paper jams and aborted passes keep the pages already received; interrupted sessions can be restored after a crash or quit

**Page processing**
- Automatic deskew of pages pulled in slightly crooked by the feeder
- Automatic upright rotation for pages fed sideways or upside down
- Text recognition (German and English via Vision) written as an invisible text layer, so PDFs are searchable in Spotlight, Preview and Scanbox
- Title suggestion from the first page (subject line or most prominent heading)

**Editor**
- Rotate, hide, delete and reorder pages with undo/redo
- Several letters scanned in one stack are detected (address field, page numbers) and saved as one PDF each; boundaries can be set or removed by hand
- Merge PDFs by dropping them onto the page grid
- Large page view with zoom and arrow-key navigation

**Library**
- Mirrors a folder of your choice, including subfolders; create, rename and move folders and files
- Search by file name and document text
- Shrink existing PDFs (re-rendered at 200 dpi or 150 dpi grayscale, before/after size shown)
- Title and letter date suggested by Apple's on-device model (macOS 26 with Apple Intelligence), applied with one click
- File names from a pattern such as `{briefdatum}_{titel}` → `2026-11-26_Tax office.pdf`; `{briefdatum}` is the date written in the letter, falling back to the scan date

**Optional: Fintara hand-off** — sends saved PDFs to a self-hosted Fintara instance (a private document and finance app) using a device token (stored in the keychain).

The user interface is in German.

## Requirements

- macOS 15 or later
- Xcode 16 or later (Swift 6)
- A network scanner with eSCL/AirScan support

## Build and install

```bash
xcodebuild -project Scanbox.xcodeproj -scheme Scanbox -configuration Release -derivedDataPath .build/xcode build
ditto .build/xcode/Build/Products/Release/Scanbox.app /Applications/Scanbox.app
```

The app is signed to run locally (ad-hoc). After each rebuild macOS asks once more before Scanbox may read its keychain item.

### iPhone app

`ScanboxPhone` (iOS 18 or later) scans with the camera or drives the same printer over Wi-Fi, then detects letters, suggests titles and saves one PDF per letter to "On My iPhone › Scanbox" or a folder chosen in the Files app.

```bash
xcodebuild -project Scanbox.xcodeproj -scheme ScanboxPhone -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=<team id> -allowProvisioningUpdates build
```

The simulator has no camera; in Debug builds a PDF placed at `tmp/demo.pdf` in the app container is opened like camera pages.

## Command-line tool

`ScanboxKit` also builds `scanbox-cli`, useful for testing a scanner without the app:

```bash
cd ScanboxKit
swift run scanbox-cli --host 192.168.1.20 status
swift run scanbox-cli --host 192.168.1.20 scan --duplex -o letter.pdf
```

`--host` defaults to `$SCANBOX_HOST`. Run it without arguments for all options.

## Project layout

| Path | Contents |
| --- | --- |
| `ScanboxKit/` | Swift package: eSCL client, duplex merge, blank-page detection, deskew, orientation, text recognition, PDF building, library store, session recovery |
| `ScanboxKit/Sources/scanbox-cli/` | Command-line tool |
| `App/` | SwiftUI app for macOS (sandboxed) |
| `iPhone/` | SwiftUI app for iPhone |
| `Support/` | Info.plist, entitlements, icon generator |

## Tests

```bash
cd ScanboxKit && swift test
```

The tests use a mock scanner, synthetic pages and anonymised device responses; no scanner is needed.

## Device notes (Brother MFC-L2800DW)

- The `ScanSettings` XML must not contain whitespace between elements, otherwise the device accepts the job and silently scans with its defaults.
- With `image/jpeg` the feeder delivers one page per `NextDocument`; with `application/pdf` the whole pass arrives as one document at the end.
- Requests for the next page need about one second between them, and a pass should only start once the feeder has reported paper for a few seconds — starting earlier caused jams.
- A jam ends the job with `404`; the scanner status then reads `Stopped` with `ScannerAdfJam`.
- The platen height is limited to 3507 at 300 dpi (A4 is 3508).
