# BriefScan

macOS app for manual duplex scanning of letters with a Brother MFC-L2800DW (simplex ADF) over eSCL/AirScan, with a page editor and a PDF library.

- `BriefScanKit/` – Swift package: eSCL client, duplex interleave, blank page detection, deskew, PDF export, CLI `briefscan-cli`
- `App/` – SwiftUI app (sandboxed)

```bash
cd BriefScanKit && swift test
swift run briefscan-cli --host <scanner> scan --duplex -o letter.pdf
```

## Device notes (MFC-L2800DW)

- `ScanSettings` XML must not contain whitespace between elements, otherwise the device silently scans with its defaults.
- With `image/jpeg` the ADF delivers one page per `NextDocument`; with `application/pdf` the whole pass arrives as one document at the end.
- Platen height is limited to 3507/300 in (A4 is 3508).
