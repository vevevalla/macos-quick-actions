# macOS Quick Actions — Document Processing & AI Pipeline

A native macOS automation suite built with **Automator Quick Actions**, **Shell (Zsh/Bash)**, **Ruby**, **JXA (JavaScript for Automation)**, and **AppleScript** to eliminate repetitive manual work when collecting, auditing, compressing, OCR-extracting, and organizing large volumes of business documents (PDFs, emails, WhatsApp chats, spreadsheets, and images) for AI-assisted analysis (such as **NotebookLM** and **TurboScribe**).

---

## What Problem Does It Solve?

Managing real-world administrative, accounting, and legal documentation across scattered folders, Apple Mail accounts, WhatsApp exports, ZIP archives, and scanned PDFs is slow and error-prone. This suite turns complex multi-step data preparation pipelines into **one-click Finder Quick Actions** while preserving original files untouched.

---

## Included Quick Actions

| # | Quick Action | Main Script & Helpers | What It Does |
|---|---|---|---|
| **1** | **Preparar para TurboScribe** | `scripts/1_preparar_turboscribe.sh` | Unzips WhatsApp export packages and isolates audio/video files (`.opus`, `.m4a`, `.mp3`, `.mp4`, `.mov`, `.aac`, `.ogg`) into a dedicated folder ready for batch transcription. |
| **2** | **Preparar para NotebookLM** | `scripts/2_preparar_notebooklm.sh`<br>`scripts/parse_emails.rb`<br>`scripts/merge_whatsapp.js`<br>`scripts/nb_helper.js` | End-to-end ingestion & OCR pipeline optimized for NotebookLM limits (max 300 sources, conservative 400k-word Markdown chunks, 60 MB visual PDF batches): recursively unpacks ZIPs, parses MIME `.eml`/`.emlx`/`.mbox` emails with SHA-256 attachment deduplication, merges WhatsApp audio transcriptions inline, extracts `.xlsx`/`.ods`/`.docx`/`.csv`/`.xml`/`.ofx`, runs native **Apple Vision OCR** + native text extraction on every PDF page and image, flags low-text graphic pages (signatures, stamps, scans), and generates an audit report. |
| **3** | **Comprimir PDFs** | `scripts/3_comprimir_pdfs.sh` | Hybrid PDF compressor using macOS native **Quartz Filters** first, with automatic page-by-page JPEG fallback when needed—keeping the compressed version only if it is strictly smaller than the original. |
| **4** | **Exportar E-mails do Mail** | `scripts/exportar_emails_mail.sh` | Exports selected messages from **Apple Mail** (including multi-account Smart Mailboxes) to `.eml` files using AppleScriptObjC with per-message timeouts, automatic `Message-ID` deduplication (resumable), fallback rendering, and an export log. |
| **5** | **Organizar por Relatório** | `scripts/5_organizar_por_relatorio.sh`<br>`scripts/organizar_por_relatorio.rb`<br>`scripts/eml_to_pdf.rb`<br>`scripts/whatsapp_to_pdf.rb` | Reads chronological reports/tables (PDF, Markdown, DOCX, CSV, TXT—with PDF table layout reconstruction + Vision OCR fallback), matches each row against source `.eml` emails, ZIP archives, loose files, and WhatsApp chats, copies matching evidence into structured folders (never modifying originals), renders `.eml` and WhatsApp `.txt` excerpts to searchable A4 PDFs via headless Chrome / `cupsfilter`, and builds a Markdown master index (`00_Indice_Mestre_*.md`). |

---

## Tech Stack (Zero External Runtime Dependencies)

All scripts rely exclusively on native macOS tools and pre-installed runtimes:

- **Shell:** `zsh` & `bash` (`ditto`, `sips`, `textutil`, `chflags`, `osascript`)
- **macOS Native Frameworks (via JXA / AppleScriptObjC):** `Vision` (OCR), `Quartz` / `QuartzFilters` (PDF processing), `Cocoa` / `AppKit` / `Foundation`
- **Ruby (macOS system Ruby):** custom MIME/RFC-2047/RFC-2231 email parser, SHA-256 deduplication, XLSX/ODS XML parser, report-to-evidence matcher, HTML-to-PDF rendering
- **PDF Rendering:** Google Chrome headless (`--print-to-pdf`) with automatic fallback to macOS `cupsfilter`

---

## Repository Structure

```text
macos-quick-actions/
├── scripts/
│   ├── 1_preparar_turboscribe.sh
│   ├── 2_preparar_notebooklm.sh
│   ├── 3_comprimir_pdfs.sh
│   ├── 5_organizar_por_relatorio.sh
│   ├── exportar_emails_mail.sh
│   ├── parse_emails.rb
│   ├── merge_whatsapp.js
│   ├── nb_helper.js
│   ├── organizar_por_relatorio.rb
│   ├── eml_to_pdf.rb
│   └── whatsapp_to_pdf.rb
├── workflows/
│   ├── 1. Preparar para TurboScribe.workflow
│   ├── 2. Preparar para NotebookLM.workflow
│   ├── 3. Comprimir PDFs.workflow
│   ├── 4. Exportar E-mails do Mail.workflow
│   └── 5. Organizar por Relatório.workflow
├── config.example.json
├── .gitignore
└── README.md
```

---

## Installation (macOS)

1. **Clone the repository:**
   ```bash
   git clone git@github.com:vevevalla/macos-quick-actions.git
   cd macos-quick-actions
   ```

2. **Install scripts into your Home directory:**
   ```bash
   cp scripts/* ~/
   chmod +x ~/*.sh ~/*.rb
   ```

3. **Install the Automator Quick Actions:**
   ```bash
   cp -R workflows/*.workflow ~/Library/Services/
   ```

4. **Optional configuration (for Quick Actions 2 & 5):**
   - Copy `config.example.json` to `~/.quick_actions_organizer.json` (or set `QA_ORGANIZER_CONFIG=/path/to/config.json`) to customize company folder rules, owner email patterns, and WhatsApp channel mappings.
   - Set `WA_OWNER_REGEX` (environment variable) to highlight your own messages on the right side in `whatsapp_to_pdf.rb`.
   - Set `NB_PREFIX_SPLIT` (optional environment variable) if you want `2_preparar_notebooklm.sh` to extract a custom suffix from `*historico*.pdf` filenames.

5. **macOS Permissions:**
   - Right-click any folder or file in **Finder** -> **Quick Actions** to run.
   - For Quick Action 4 (Apple Mail export), grant **Finder** / **Automator** permission to automate **Mail** under **System Settings > Privacy & Security > Automation**.

---

## Design Principles

- **Non-destructive by default:** Pipeline outputs and organized document bundles work on copies and archive previous runs into `00-Superados/` to prevent data loss.
- **Auditability:** Generates reading/extraction logs (`00_Relatorio_Auditoria_*.txt`, `00_Log_Extracao_OCR*.txt`, `00_Alertas_Conferencia_Visual*.md`, and `00_Indice_Mestre_*.md`) so no skipped page, blank scan, or unmatched item goes unnoticed.
- **Privacy-first configuration:** Domain-specific names, emails, and identifiers are externalized via `config.json` (ignored by Git).
