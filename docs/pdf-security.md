# PDF Worksheet Import Threat Controls (`S01` / `N03`)

All PDF worksheet handling stays **strictly local on the iPad** (`PdfImportPlugin.swift` using `PDFKit` + `UniformTypeIdentifiers`); raw PDF files are never uploaded to the backend server.

## Controls Enforced Before & During Rendering
1. **File size cap:** Rejects files larger than `20 MB` (`20 * 1024 * 1024` bytes) before staging.
2. **Magic-byte header check:** Requires `%PDF-` at offset `0`.
3. **Active & embedded content blocklist:** Scans decoded bytes for delimited `/JavaScript`, `/JS`, `/Launch`, `/RichMedia`, and `/EmbeddedFile` names and refuses any matching document.
4. **Encryption & password gate:** Rejects `doc.isEncrypted || doc.isLocked`.
5. **Page count & dimension bounds:** Enforces `1 <= pageCount <= 50` and aspect ratio `<= 5.0`.
6. **Flat PNG rasterization cap:** Renders the selected/cropped region onto an opaque white bitmap capped at `<= 1536 px` (`PdfThreatPolicy.maxRenderPixels`), discarding all PDF annotations, links, and active objects.
7. **Temporary copy cleanup:** Removes temporary staged PDFs from `NSTemporaryDirectory()` immediately after import or cancel.
