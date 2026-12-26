# Windows-Medienkomponenten

- PDFium 161.0.8218.0 stammt aus den nativen Windows-Archiven ohne V8 von
  [pdfium-binaries](https://github.com/bblanchon/pdfium-binaries/releases/tag/chromium%2F8218).
  Die mitgelieferten PDFium- und Fremdkomponentenlizenzen stehen unter `PDFium/`.
- [qpdf 12.4.4](https://github.com/qpdf/qpdf/releases/tag/v12.4.4) stammt aus den
  offiziellen MSVC-Archiven. Die vorbereiteten Dateien enthalten die von diesen
  Archiven mitgelieferten, benötigten MSVC-Laufzeit-DLLs. Die qpdf-Lizenz
  (Apache-2.0) und die Lizenzhinweise der qpdf-Dokumentation stehen unter `qpdf/`.
  Für die Microsoft-Laufzeit gelten die
  [Bedingungen für die Weitergabe von Visual C++-Dateien](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files/).
- [Tesseract 5.5.6](https://github.com/tesseract-ocr/tesseract) stammt aus
  [MSYS2](https://www.msys2.org/docs/package-management/). Für x64 wird UCRT64
  verwendet, für Windows ARM64 CLANGARM64. Die Auswahl enthält die DLLs aus der
  Importkette des Tesseract-Kommandozeilenprogramms. Enthaltene Lizenzdateien der
  MSYS2-Pakete stehen unter `MSYS2/`. Lizenztexte direkt aus den
  Upstream-Archiven von GIFLIB 6.1.3 und GNU Libidn2 2.3.8 liegen unter
  `MSYS2-Upstream/`.
- Deutsch, Englisch sowie die Orientierungs- und Schrifterkennung stammen aus
  [tessdata_fast 4.1.0](https://github.com/tesseract-ocr/tessdata_fast/releases/tag/4.1.0)
  und verwenden Apache-2.0. Die Lizenz steht unter `Tessdata/`.

`media-dependencies.json` nennt die exakten binären Archive, ihre SHA-256-Werte,
die übernommenen Dateien und die zugehörigen Quellarchive. Für unter GPL oder
LGPL weitergegebene MSYS2-Dateien gehören die zugehörigen Lizenzhinweise und der
entsprechende Quellcode zur Distribution. Die verlinkten MSYS2-Quellarchive
enthalten die Bauanweisungen und Upstream-Quellen oder deren Referenzen.
MSYS2 entfernt alte Paketversionen nach seiner
[Aufbewahrungsfrist](https://www.msys2.org/docs/faq/#how-long-are-old-packages-kept-on-repomsys2org).
Die zu einem Release verwendeten Binär- und Quellarchive entsprechend sichern.
