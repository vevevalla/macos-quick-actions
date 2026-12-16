ObjC.import("Cocoa");
ObjC.import("Quartz");
ObjC.import("Vision");

function getFileSize(fm, path) {
  try { return ObjC.unwrap(fm.attributesOfItemAtPathError(path, null).objectForKey("NSFileSize")) || 0; } catch (e) { return 0; }
}

function readLinesIfExists(fm, path) {
  try {
    if (!fm.fileExistsAtPath(path)) return [];
    const raw = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null)) || "";
    return raw.split(/\r?\n/).map(l => l.trim()).filter(Boolean);
  } catch (e) {
    return [];
  }
}

function restoreOriginalFilename(fname) {
  let clean = fname.replace(/__orig_([a-zA-Z0-9]+)_(?:opt|conv)\.jpg$/i, ".$1");
  clean = clean.replace(/_(?:opt|conv)\.jpg$/i, ".jpg");
  return clean;
}

function renderToRGBBitmap(nsImage, maxDim) {
  const srcW = nsImage.size.width;
  const srcH = nsImage.size.height;
  if (srcW <= 0 || srcH <= 0) return null;
  const scale = maxDim ? Math.min(1.0, maxDim / Math.max(srcW, srcH)) : 1.0;
  const w = Math.max(1, Math.round(srcW * scale));
  const h = Math.max(1, Math.round(srcH * scale));
  const rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
    null, w, h, 8, 4, true, false, $.NSCalibratedRGBColorSpace, 0, 0
  );
  $.NSGraphicsContext.saveGraphicsState;
  const ctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep);
  $.NSGraphicsContext.setCurrentContext(ctx);
  $.NSColor.whiteColor.setFill;
  $.NSRectFill($.NSMakeRect(0, 0, w, h));
  nsImage.drawInRectFromRectOperationFraction($.NSMakeRect(0, 0, w, h), $.NSZeroRect, $.NSCompositingOperationSourceOver, 1.0);
  $.NSGraphicsContext.restoreGraphicsState;
  return rep;
}

function analyzeVisualContent(nsImage) {
  try {
    const rep = renderToRGBBitmap(nsImage, 60);
    if (!rep) return { ratio: 0, isBlank: true };
    const w = rep.pixelsWide;
    const h = rep.pixelsHigh;
    let totalSamples = 0;
    let nonWhiteSamples = 0;

    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const c = rep.colorAtXY(x, y);
        totalSamples++;
        if (c && (c.redComponent < 0.92 || c.greenComponent < 0.92 || c.blueComponent < 0.92)) {
          nonWhiteSamples++;
        }
      }
    }
    const ratio = totalSamples > 0 ? (nonWhiteSamples / totalSamples) : 0;
    return { ratio: ratio, isBlank: ratio < 0.008 };
  } catch (e) {
    return { ratio: 0.05, isBlank: false };
  }
}

function runVisionOCR(handler) {
  const req = $.VNRecognizeTextRequest.alloc.init;
  req.setRecognitionLevel($.VNRequestTextRecognitionLevelAccurate);
  req.setUsesLanguageCorrection(true);
  req.setRecognitionLanguages($(["pt-BR", "en-US"]));
  const err = Ref();
  const ok = handler.performRequestsError($([req]), err);
  if (!ok) return "";
  const results = req.results;
  if (!results) return "";
  const count = results.count;
  let lines = [];
  for (let i = 0; i < count; i++) {
    const obs = results.objectAtIndex(i);
    const top = obs.topCandidates(1);
    if (top && top.count > 0) {
      lines.push(ObjC.unwrap(top.objectAtIndex(0).string));
    }
  }
  return lines.join("\n");
}

function ocrFileURL(fpath) {
  try {
    const url = $.NSURL.fileURLWithPath(fpath);
    const handler = $.VNImageRequestHandler.alloc.initWithURLOptions(url, $({}));
    return runVisionOCR(handler);
  } catch (e) {
    return "";
  }
}

function ocrNSImage(nsImage) {
  try {
    const rep = renderToRGBBitmap(nsImage, 2400);
    if (!rep) return "";
    const cgImg = rep.CGImage;
    const handler = $.VNImageRequestHandler.alloc.initWithCGImageOptions(cgImg, $({}));
    return runVisionOCR(handler);
  } catch (e) {
    return "";
  }
}

function imageToJpegPDFPage(nsImage, quality) {
  const rep = renderToRGBBitmap(nsImage, null);
  const props = $.NSDictionary.dictionaryWithObjectForKey($(quality), $.NSImageCompressionFactor);
  const jpgData = rep.representationUsingTypeProperties($.NSBitmapImageFileTypeJPEG, props);
  const bytes = jpgData ? Number(jpgData.length) : 85000;
  const jpgImg = $.NSImage.alloc.initWithData(jpgData);
  return { page: $.PDFPage.alloc.initWithImage(jpgImg), bytes: bytes };
}

function renderPageWithHeader(img, headerText, fontSize, quality, maxWidth) {
  const srcW = img.size.width;
  const srcH = img.size.height;
  const targetW = Math.min(srcW, maxWidth);
  const scale = targetW / Math.max(srcW, 1);
  const targetH = Math.round(srcH * scale);
  const isLong = headerText.length > 90;
  const pad = isLong ? Math.round(fontSize * 3.4) : Math.round(fontSize * 2.2);
  const canvasW = targetW;
  const canvasH = targetH + pad;
  const canvas = $.NSImage.alloc.initWithSize($.NSMakeSize(canvasW, canvasH));
  canvas.lockFocus;
  $.NSColor.whiteColor.setFill;
  $.NSRectFill($.NSMakeRect(0, 0, canvasW, canvasH));
  const font = $.NSFont.boldSystemFontOfSize(fontSize);
  const attrs = $.NSDictionary.dictionaryWithObjectForKey(font, $.NSFontAttributeName);
  const textRect = $.NSMakeRect(14, targetH + 3, canvasW - 28, pad - 6);
  $(headerText).drawInRectWithAttributes(textRect, attrs);
  img.drawInRectFromRectOperationFraction($.NSMakeRect(0, 0, targetW, targetH), $.NSZeroRect, $.NSCompositingOperationSourceOver, 1.0);
  canvas.unlockFocus;
  return imageToJpegPDFPage(canvas, quality);
}

function pdfPageToImage(origPage, maxDim) {
  const bounds = origPage.boundsForBox($.kPDFDisplayBoxMediaBox);
  const w = bounds.size.width;
  const h = bounds.size.height;
  if (w <= 0 || h <= 0) return null;
  const scale = maxDim / Math.max(w, h);
  const targetSize = $.NSMakeSize(Math.round(w * scale), Math.round(h * scale));
  return origPage.thumbnailOfSizeForBox(targetSize, $.kPDFDisplayBoxMediaBox);
}

function countWords(str) {
  if (!str) return 0;
  const ws = str.trim().match(/\S+/g);
  const tok = str.match(/[A-Za-zÀ-ÖØ-öø-ÿ0-9]+/g);
  return Math.max(ws ? ws.length : 0, tok ? tok.length : 0);
}

function splitOversizedText(text, maxWords) {
  if (countWords(text) <= maxWords) return [text];
  const lines = text.split(/\r?\n/);
  let pieces = [];
  let cur = [];
  let curW = 0;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const lw = countWords(line);
    if (lw > maxWords) {
      if (cur.length > 0) {
        pieces.push(cur.join("\n"));
        cur = [];
        curW = 0;
      }
      const words = line.split(/\s+/);
      let wBuf = [];
      let wCount = 0;
      for (let k = 0; k < words.length; k++) {
        const ww = countWords(words[k]) || 1;
        if (wBuf.length > 0 && (wCount + ww) > maxWords) {
          pieces.push(wBuf.join(" "));
          wBuf = [];
          wCount = 0;
        }
        wBuf.push(words[k]);
        wCount += ww;
      }
      if (wBuf.length > 0) pieces.push(wBuf.join(" "));
      continue;
    }
    if (cur.length > 0 && (curW + lw) > maxWords) {
      pieces.push(cur.join("\n"));
      cur = [];
      curW = 0;
    }
    cur.push(line);
    curW += lw;
  }
  if (cur.length > 0) pieces.push(cur.join("\n"));
  return pieces;
}

function writeChunkedMarkdown(items, basePath, maxWords) {
  if (!items || items.length === 0) return [];
  let chunks = [];
  let curBlocks = [];
  let curWords = 0;

  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    const contHeader = (typeof item === "object" && item !== null && item.contHeader) ? item.contHeader : "";
    const rawText = (typeof item === "object" && item !== null) ? item.text : String(item);
    const pieces = splitOversizedText(rawText, Math.max(1000, maxWords - countWords(contHeader) - 20));

    for (let p = 0; p < pieces.length; p++) {
      let text = pieces[p];
      let w = countWords(text);
      if (curBlocks.length > 0 && (curWords + w) > maxWords) {
        chunks.push({ text: curBlocks.join("\n\n"), words: curWords });
        curBlocks = [];
        curWords = 0;
        if (contHeader && !text.startsWith("## FICHEIRO:")) {
          text = `${contHeader}\n\n${text}`;
          w = countWords(text);
        }
      }
      curBlocks.push(text);
      curWords += w;
    }
  }
  if (curBlocks.length > 0) chunks.push({ text: curBlocks.join("\n\n"), words: curWords });

  let summary = [];
  for (let c = 0; c < chunks.length; c++) {
    const partNum = ("00" + (c + 1)).slice(-2);
    const outPath = `${basePath}_Parte_${partNum}.md`;
    $(chunks[c].text + "\n").writeToFileAtomicallyEncodingError(outPath, true, $.NSUTF8StringEncoding, null);
    summary.push({ path: outPath.split("/").pop(), words: chunks[c].words });
  }
  return summary;
}

function parseEmailFile(fpath, fname) {
  try {
    const raw = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(fpath, $.NSUTF8StringEncoding, null)) ||
                ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(fpath, $.NSISOLatin1StringEncoding, null)) || "";
    if (!raw) return "";
    const parts = raw.split(/\r?\n\r?\n/);
    const headerLines = parts[0].split(/\r?\n/);
    let meta = [];
    for (let i = 0; i < headerLines.length; i++) {
      if (/^(From|To|Cc|Subject|Date):/i.test(headerLines[i])) {
        meta.push(headerLines[i].trim());
      }
    }
    let body = parts.slice(1).join("\n\n").replace(/<[^>]+>/g, " ").replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim();
    if (body.length > 300000) body = body.slice(0, 300000) + "\n...[Conteúdo truncado acima de 300k chars]";
    return `## FICHEIRO: ${fname}\n### METADADOS DO E-MAIL\n${meta.join("\n")}\n\n### CORPO DA MENSAGEM\n${body}`;
  } catch (e) {
    return "";
  }
}

function formatLocalTS() {
  const d = new Date();
  const p = n => ("0" + n).slice(-2);
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

function run(argv) {
  const cwd = argv[0], outDir = argv[1], frente = argv[2] || "GERAL", suffix = argv[2] ? `_${argv[2]}` : "", fm = $.NSFileManager.defaultManager;
  const statusFile = argv[3] || "";
  const alvoName = argv[4] || frente;
  const startTS = argv[5] || formatLocalTS();
  const myPid = $.NSProcessInfo.processInfo.processIdentifier;
  let lastStatusMs = 0;

  function writeProgress(pct, etapa, detalhe, force) {
    if (!statusFile) return;
    const now = Date.now();
    if (!force && (now - lastStatusMs) < 2000) return;
    lastStatusMs = now;
    try {
      const clamped = Math.max(0, Math.min(99.9, pct)).toFixed(1);
      const txt = [
        `quick_action: 2. Preparar para NotebookLM`,
        `alvo: ${alvoName}`,
        `pid: ${myPid}`,
        `inicio: ${startTS}`,
        `atualizado: ${formatLocalTS()}`,
        `progresso: ${clamped}%`,
        `etapa: ${etapa}`,
        `detalhe: ${detalhe}`
      ].join("\n") + "\n";
      $(txt).writeToFileAtomicallyEncodingError(statusFile, true, $.NSUTF8StringEncoding, null);
    } catch (e) {}
  }

  // Ficheiros de controlo criados pelo 2_preparar_notebooklm.sh e parse_emails.rb
  const standalonePdfs = new Set(readLinesIfExists(fm, `${cwd}/.nb_standalone_pdfs`));
  const shellLogLines = readLinesIfExists(fm, `${cwd}/.nb_shell_log`);
  const zipMapLines = readLinesIfExists(fm, `${cwd}/.nb_zip_map`);
  const emailPartsLines = readLinesIfExists(fm, `${cwd}/.nb_email_parts`);

  // Lista todos os ficheiros visíveis em cwd (NÃO ignora ficheiros do cliente com prefixo 00_..04_)
  const files = ObjC.unwrap(fm.contentsOfDirectoryAtPathError(cwd, null))
    .map(f => f.js)
    .filter(f => !f.startsWith("."))
    .sort();

  // Otimizado para NotebookLM (Google AI Pro: máx. 300 fontes, 500k palavras/fonte, 200 MB/ficheiro)
  // Teto conservador de 400k palavras (contando tokens alfanuméricos) para nunca exceder 500k no NotebookLM
  const maxPagesPerSubLote = 100;
  const maxBatchBytes = 60 * 1024 * 1024;
  const maxWordsPerMd = 400000;
  let mdPartsLog = [];

  let visualAlerts = [];
  let blankPages = [];
  let logLines = [`=== LOG DE EXTRAÇÃO OCR E TEXTO NATIVO (${frente}) ===`, `Data: ${new Date().toISOString()}`, ``];

  // Regista mapa interno de ZIPs (visível diretamente pelo NotebookLM para auditoria de pacotes compactados)
  if (zipMapLines.length > 0) {
    logLines.push(`--- Mapa de Conteúdo Interno de Pacotes ZIP ---`);
    zipMapLines.forEach(l => logLines.push(l));
    logLines.push(``);
  }

  // Regista os ficheiros processados no shell (E-mails MIME, WhatsApp, XML/CSV/TXT/OFX/VCF, Planilhas, Word)
  if (shellLogLines.length > 0) {
    logLines.push(`--- Pré-processamento (E-mails MIME / WhatsApp / Dados / Planilhas / Word) ---`);
    shellLogLines.forEach(l => logLines.push(l));
    logLines.push(``);
  }

  let stats = {
    emailsOk: 0, emailsErr: 0,
    imgsTotal: 0, imgsOk: 0, imgsAlert: 0, imgsBlank: 0, imgsErr: 0,
    pdfsTotal: 0, pdfsOk: 0, pdfsStandalone: 0, pdfsErr: 0,
    pdfPagesTotal: 0, pdfPagesBoth: 0, pdfPagesNativeOnly: 0, pdfPagesOcrOnly: 0,
    pdfPagesAlert: 0, pdfPagesBlank: 0, pdfPagesErr: 0,
    mediaFiles: [], unsupportedFiles: []
  };

  const handledSet = new Set();

  // 1. E-mails
  const emails = files.filter(f => /\.(eml|emlx|mbox)$/i.test(f));
  let emailMdBlocks = [];
  for (let e = 0; e < emails.length; e++) {
    handledSet.add(emails[e]);
    const parsed = parseEmailFile(`${cwd}/${emails[e]}`, emails[e]);
    if (parsed) {
      emailMdBlocks.push(parsed);
      stats.emailsOk++;
      logLines.push(`[EMAIL OK] ${emails[e]} -> ${parsed.length} chars`);
    } else {
      stats.emailsErr++;
      logLines.push(`[EMAIL FALHA] ${emails[e]} -> 0 chars`);
    }
  }
  if (emailMdBlocks.length > 0) {
    mdPartsLog = mdPartsLog.concat(writeChunkedMarkdown(emailMdBlocks, `${outDir}/04_Emails_OCR${suffix}`, maxWordsPerMd));
  }

  // 2. Imagens (OCR em resolução original; compressão apenas no lote visual)
  const imgs = files.filter(f => /\.(jpg|jpeg|png|gif)$/i.test(f));
  const pdfs = files.filter(f => f.toLowerCase().endsWith(".pdf"));
  stats.imgsTotal = imgs.length;
  stats.pdfsTotal = pdfs.length;

  // Pré-contagem rápida de páginas de PDF (metadados apenas, sem renderizar) para porcentagem real exata
  let totalPlannedPdfPages = 0;
  for (let pi = 0; pi < pdfs.length; pi++) {
    try {
      const pdoc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(`${cwd}/${pdfs[pi]}`));
      if (pdoc.js) {
        const pc = Number(pdoc.pageCount) || 0;
        if (pc > 0) totalPlannedPdfPages += pc;
      }
    } catch (e) {}
  }
  const totalWorkUnits = Math.max(1, imgs.length + totalPlannedPdfPages * 2);
  let doneImgs = 0;
  let donePdfPages = 0;
  function currentPct() {
    const frac = (doneImgs + donePdfPages * 2) / totalWorkUnits;
    return 10.0 + frac * 85.0;
  }
  writeProgress(10.0, `Iniciando imagens (0/${imgs.length}) e PDFs (0/${pdfs.length}, ${totalPlannedPdfPages} págs.)`, alvoName, true);

  let imgBatchIndex = 1, imgDoc = $.PDFDocument.alloc.init, imgPageIdx = 0, imgAccBytes = 0;
  let imgMdBlocks = [];

  for (let j = 0; j < imgs.length; j++) {
    const fname = imgs[j], fpath = `${cwd}/${fname}`;
    handledSet.add(fname);
    const cleanName = restoreOriginalFilename(fname);
    doneImgs = j + 1;
    writeProgress(currentPct(), `OCR Imagens (${j + 1}/${imgs.length})`, cleanName, false);
    try {
      const img = $.NSImage.alloc.initWithContentsOfFile(fpath);
      if (!img.js || img.size.width <= 0 || img.size.height <= 0) {
        stats.imgsErr++;
        logLines.push(`[IMAGEM ERRO] ${cleanName} -> Falha ao abrir NSImage`);
        continue;
      }

      const rendered = renderPageWithHeader(img, cleanName, 11, 0.65, 1400);
      if (imgPageIdx > 0 && (imgPageIdx >= maxPagesPerSubLote || (imgAccBytes + rendered.bytes) > maxBatchBytes)) {
        imgDoc.writeToFile(`${outDir}/02_Imagens_Lote_${("00" + imgBatchIndex++).slice(-2)}${suffix}.pdf`);
        imgDoc = $.PDFDocument.alloc.init; imgPageIdx = 0; imgAccBytes = 0;
      }
      const targetImgBatchName = `02_Imagens_Lote_${("00" + imgBatchIndex).slice(-2)}${suffix}.pdf`;

      let ocrText = ocrFileURL(fpath).trim();
      if (!ocrText) ocrText = ocrNSImage(img).trim();
      let note = ocrText;

      if (ocrText.length < 30) {
        const vis = analyzeVisualContent(img);
        if (vis.isBlank) {
          stats.imgsBlank++;
          blankPages.push(`- **Imagem em branco:** \`${cleanName}\` (densidade visual: ${(vis.ratio * 100).toFixed(2)}%)`);
          note = ocrText || "[Página/Imagem em branco detetada automaticamente]";
          logLines.push(`[IMAGEM BRANCO] ${cleanName} -> ${ocrText.length} chars (densidade ${(vis.ratio * 100).toFixed(2)}%)`);
        } else {
          stats.imgsAlert++;
          visualAlerts.push(`- **Elemento gráfico / baixo texto em imagem:** \`${cleanName}\` — apenas ${ocrText.length} caracteres lidos, mas com ${(vis.ratio * 100).toFixed(1)}% de área preenchida (verificar assinatura, carimbo, foto ou planta no sublote \`${targetImgBatchName}\`).`);
          note = (ocrText ? ocrText + "\n\n" : "") + "> **[ALERTA VISUAL]:** Imagem com elemento gráfico (assinatura, carimbo, foto ou planta) e pouco texto. Conferir visualmente.";
          logLines.push(`[IMAGEM ALERTA] ${cleanName} -> ${ocrText.length} chars (densidade ${(vis.ratio * 100).toFixed(1)}%)`);
        }
      } else {
        stats.imgsOk++;
        logLines.push(`[IMAGEM OCR OK] ${cleanName} -> ${ocrText.length} chars`);
      }

      imgMdBlocks.push(`## FICHEIRO: ${cleanName}\n### PÁG 1/1 [OCR] (Frente: ${frente})\n${note}`);

      imgDoc.insertPageAtIndex(rendered.page, imgPageIdx++);
      imgAccBytes += rendered.bytes + 2048;
    } catch (e) {
      stats.imgsErr++;
      logLines.push(`[IMAGEM EXCEÇÃO] ${cleanName} -> ${e}`);
    }
  }
  if (imgDoc.pageCount > 0) imgDoc.writeToFile(`${outDir}/02_Imagens_Lote_${("00" + imgBatchIndex).slice(-2)}${suffix}.pdf`);
  mdPartsLog = mdPartsLog.concat(writeChunkedMarkdown(imgMdBlocks, `${outDir}/04_Imagens_OCR${suffix}`, maxWordsPerMd));

  // 3. Documentos PDF (100% Texto nativo + OCR; PDFs avulsos 00_ não duplicam no lote visual)
  let pdfBatchIndex = 1, finalDoc = $.PDFDocument.alloc.init, pageIndex = 0, pdfAccBytes = 0;
  let pdfMdBlocks = [];

  for (let j = 0; j < pdfs.length; j++) {
    const fname = pdfs[j], fpath = `${cwd}/${fname}`;
    handledSet.add(fname);
    const isStandalone = standalonePdfs.has(fname);
    try {
      const doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(fpath));
      if (!doc.js || doc.pageCount === 0) {
        stats.pdfsErr++;
        logLines.push(`[PDF ERRO] ${fname} -> Documento inválido ou 0 páginas`);
        continue;
      }
      const count = doc.pageCount;
      const fileHeader = `## FICHEIRO: ${fname} (Frente: ${frente} | Total: ${count} págs.${isStandalone ? " | Visual: 00_" + fname : ""})`;
      const contHeader = `## FICHEIRO: ${fname} (continuação | Frente: ${frente} | Total: ${count} págs.${isStandalone ? " | Visual: 00_" + fname : ""})`;
      let totalFileChars = 0;
      let methodsUsed = new Set();
      let isFirstPageOfFile = true;

      for (let p = 0; p < count; p++) {
        stats.pdfPagesTotal++;
        donePdfPages++;
        writeProgress(currentPct(), `OCR PDFs (${j + 1}/${pdfs.length}) — Pág ${p + 1}/${count} (total ${donePdfPages}/${totalPlannedPdfPages})`, fname, false);
        const origPage = doc.pageAtIndex(p);
        const pageImg = pdfPageToImage(origPage, 2000);
        if (!pageImg || !pageImg.js) {
          stats.pdfPagesErr++;
          logLines.push(`[PDF PÁG ERRO] ${fname} Pág ${p + 1}/${count} -> Falha ao renderizar imagem`);
          continue;
        }

        let visualRef = `00_${fname}`;
        if (!isStandalone) {
          const headerLabel = `${fname}  (Pág. ${p + 1}/${count})`;
          const rendered = renderPageWithHeader(pageImg, headerLabel, 10, 0.62, 1300);
          if (pageIndex > 0 && (pageIndex >= maxPagesPerSubLote || (pdfAccBytes + rendered.bytes) > maxBatchBytes)) {
            finalDoc.writeToFile(`${outDir}/03_Documentos_Lote_${("00" + pdfBatchIndex++).slice(-2)}${suffix}.pdf`);
            finalDoc = $.PDFDocument.alloc.init; pageIndex = 0; pdfAccBytes = 0;
          }
          visualRef = `03_Documentos_Lote_${("00" + pdfBatchIndex).slice(-2)}${suffix}.pdf`;
          finalDoc.insertPageAtIndex(rendered.page, pageIndex++);
          pdfAccBytes += rendered.bytes + 2048;
        }

        let nativeText = "";
        try {
          const rawStr = origPage.string;
          if (rawStr && rawStr.js) nativeText = ObjC.unwrap(rawStr).trim();
        } catch (strErr) {
          nativeText = "";
        }

        const ocrText = ocrNSImage(pageImg).trim();
        let extractedText = "";
        let methodTag = "[OCR]";
        if (nativeText && ocrText) {
          extractedText = `${nativeText}\n\n[OCR]:\n${ocrText}`;
          methodTag = "[Texto nativo+OCR]";
          methodsUsed.add("Texto nativo");
          methodsUsed.add("OCR");
          stats.pdfPagesBoth++;
        } else if (nativeText) {
          extractedText = nativeText;
          methodTag = "[Texto nativo]";
          methodsUsed.add("Texto nativo");
          stats.pdfPagesNativeOnly++;
        } else {
          extractedText = ocrText;
          methodTag = "[OCR]";
          methodsUsed.add("OCR");
          stats.pdfPagesOcrOnly++;
        }

        totalFileChars += extractedText.length;
        let pageNote = extractedText;

        if (extractedText.length < 30) {
          const vis = analyzeVisualContent(pageImg);
          if (vis.isBlank) {
            stats.pdfPagesBlank++;
            blankPages.push(`- **Página em branco:** \`${fname}\` — Pág. ${p + 1}/${count} (densidade visual: ${(vis.ratio * 100).toFixed(2)}%)`);
            pageNote = extractedText || "[Página em branco detetada automaticamente]";
          } else {
            stats.pdfPagesAlert++;
            visualAlerts.push(`- **Elemento gráfico / baixo texto em PDF:** \`${fname}\` (Pág. ${p + 1}/${count}) — apenas ${extractedText.length} caracteres lidos, com ${(vis.ratio * 100).toFixed(1)}% de conteúdo gráfico (conferir assinatura, carimbo, recibo ou planta em \`${visualRef}\`).`);
            pageNote = (extractedText ? extractedText + "\n\n" : "") + "> **[ALERTA VISUAL]:** Página com elemento gráfico (assinatura, carimbo, planta ou imagem) e menos de 30 caracteres legíveis. Conferir visualmente.";
          }
        }

        const pageBlock = `### PÁG ${p + 1}/${count} ${methodTag}\n${pageNote}`;
        if (isFirstPageOfFile) {
          pdfMdBlocks.push({ text: `${fileHeader}\n\n${pageBlock}`, contHeader: contHeader });
          isFirstPageOfFile = false;
        } else {
          pdfMdBlocks.push({ text: pageBlock, contHeader: contHeader });
        }
      }

      stats.pdfsOk++;
      if (isStandalone) stats.pdfsStandalone++;
      const tag = isStandalone ? "[PDF OK | AVULSO 00_]" : "[PDF OK]";
      logLines.push(`${tag} ${fname} (${count} págs.) -> ${totalFileChars} chars | Método: ${Array.from(methodsUsed).join("+")}`);
    } catch (e) {
      stats.pdfsErr++;
      logLines.push(`[PDF EXCEÇÃO] ${fname} -> ${e}`);
    }
  }
  if (finalDoc.pageCount > 0) finalDoc.writeToFile(`${outDir}/03_Documentos_Lote_${("00" + pdfBatchIndex).slice(-2)}${suffix}.pdf`);
  writeProgress(95.0, "Gravando arquivos Markdown OCR e logs finais", alvoName, true);
  mdPartsLog = mdPartsLog.concat(writeChunkedMarkdown(pdfMdBlocks, `${outDir}/04_Documentos_OCR${suffix}`, maxWordsPerMd));

  // 4. Verificação de ficheiros não tratados (mídia de áudio/vídeo ou extensões desconhecidas)
  const mediaRe = /\.(mp3|mp4|m4a|wav|opus|ogg|mov|avi|mkv|webm|3gp|aac|flac)$/i;
  for (let i = 0; i < files.length; i++) {
    const f = files[i];
    if (handledSet.has(f)) continue;
    if (mediaRe.test(f)) {
      stats.mediaFiles.push(f);
      logLines.push(`[MÍDIA ÁUDIO/VÍDEO] ${f} -> Não entra em OCR visual (transcrever se relevante)`);
    } else {
      stats.unsupportedFiles.push(f);
      logLines.push(`[NÃO SUPORTADO] ${f} -> Extensão não suportada automaticamente; verificar manualmente`);
    }
  }

  // 5. Relatório de Alertas Visuais
  let alertMd = [
    `# Alertas de Conferência Visual e Páginas em Branco (${frente})`,
    ``,
    `Este relatório identifica automaticamente páginas/imagens com menos de 30 caracteres extraídos por texto nativo/OCR, distinguindo elementos gráficos que exigem inspeção visual (assinaturas, carimbos, cheques, plantas) de páginas realmente em branco.`,
    ``,
    `## 1. Itens com Conteúdo Gráfico / Baixo Texto (${visualAlerts.length})`,
    visualAlerts.length > 0 ? visualAlerts.join("\n") : `- Nenhum item com alerta gráfico detetado nesta frente.`,
    ``,
    `## 2. Páginas / Imagens em Branco Detetadas (${blankPages.length})`,
    blankPages.length > 0 ? blankPages.join("\n") : `- Nenhuma página em branco detetada nesta frente.`
  ].join("\n");

  $(alertMd + "\n").writeToFileAtomicallyEncodingError(`${outDir}/00_Alertas_Conferencia_Visual${suffix}.md`, true, $.NSUTF8StringEncoding, null);

  // Conta fontes geradas em outDir (+1 para o próprio 00_Log_Extracao_OCR)
  const existingOutFiles = ObjC.unwrap(fm.contentsOfDirectoryAtPathError(outDir, null))
    .map(f => f.js)
    .filter(f => !f.startsWith("."));
  const totalOutSources = existingOutFiles.length + 1;

  // 6. Resumo Quantitativo de Auditoria no final do Log
  logLines.push(``);
  logLines.push(`============================================================`);
  logLines.push(`=== RESUMO QUANTITATIVO DE AUDITORIA (${frente}) ===`);
  logLines.push(`============================================================`);
  logLines.push(`PDFs processados: ${stats.pdfsOk}/${stats.pdfsTotal} OK (avulsos 00_ sem duplicação visual: ${stats.pdfsStandalone} | erros: ${stats.pdfsErr})`);
  logLines.push(`Páginas de PDF: ${stats.pdfPagesTotal} total | [Texto nativo+OCR]: ${stats.pdfPagesBoth} | [OCR]: ${stats.pdfPagesOcrOnly} | [Texto nativo]: ${stats.pdfPagesNativeOnly} | alertas visuais: ${stats.pdfPagesAlert} | em branco: ${stats.pdfPagesBlank} | erros: ${stats.pdfPagesErr}`);
  logLines.push(`Imagens processadas: ${stats.imgsOk + stats.imgsAlert + stats.imgsBlank}/${stats.imgsTotal} lidas (OCR OK: ${stats.imgsOk} | alertas visuais: ${stats.imgsAlert} | em branco: ${stats.imgsBlank} | erros: ${stats.imgsErr})`);
  const mimeEmailsOk = shellLogLines.filter(l => l.startsWith("[EMAIL OK]")).length;
  const mimeEmailsErr = shellLogLines.filter(l => l.startsWith("[EMAIL FALHA]")).length;
  const totalEmailsOk = stats.emailsOk + mimeEmailsOk;
  const totalEmailsErr = stats.emailsErr + mimeEmailsErr;
  const totalEmailsAll = emails.length + mimeEmailsOk + mimeEmailsErr;
  logLines.push(`E-mails processados: ${totalEmailsOk}/${totalEmailsAll} OK (erros: ${totalEmailsErr})`);
  logLines.push(`Itens pré-processados (WhatsApp/Dados/Planilhas/Word): ${shellLogLines.length}`);
  logLines.push(`Ficheiros de áudio/vídeo não transcritos: ${stats.mediaFiles.length}`);
  logLines.push(`Ficheiros não suportados / pendentes de revisão: ${stats.unsupportedFiles.length}`);
  logLines.push(`Total de fontes geradas para NotebookLM: ${totalOutSources} / 300`);
  if (emailPartsLines.length > 0 || mdPartsLog.length > 0) {
    logLines.push(`Partes Markdown OCR geradas (teto conservador ${maxWordsPerMd} palavras):`);
    emailPartsLines.forEach(p => logLines.push(`  - ${p}`));
    mdPartsLog.forEach(p => logLines.push(`  - ${p.path}: ~${p.words} palavras`));
  }
  if (totalOutSources > 300) {
    logLines.push(`[AVISO LIMITE NOTEBOOKLM] Total de ${totalOutSources} fontes excede o limite de 300 fontes por caderno!`);
  }

  $(logLines.join("\n") + "\n").writeToFileAtomicallyEncodingError(`${outDir}/00_Log_Extracao_OCR${suffix}.txt`, true, $.NSUTF8StringEncoding, null);
}
