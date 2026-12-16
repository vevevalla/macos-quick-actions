#!/bin/zsh
export LANG="en_US.UTF-8"
export LC_ALL="en_US.UTF-8"
# Organiza cópias dos arquivos fonte (E-mails e WhatsApp) em subpastas com base em qualquer lista/relatório
# (PDF, MD, TXT, CSV, DOCX, RTF) salvo em Listas_Mapas_Relatorios, na pasta mãe ou dentro de 01-Fontes.
# Uso: ~/5_organizar_por_relatorio.sh "<caminho_do_relatorio>" [pasta_saida_opcional]

report="$1"
out_override="$2"

if [[ -z "$report" || ! -f "$report" ]]; then
  echo "Uso: $0 <caminho_do_relatorio>" >&2
  exit 1
fi

QA_STATUS_DIR="/tmp/quickactions_status"
export QA_STATUS_FILE="${QA_STATUS_DIR}/qa5_$$.status"
export QA_ALVO=$(basename "$report")
export QA_START_TS=$(date '+%Y-%m-%d %H:%M:%S')
mkdir -p "$QA_STATUS_DIR"
qa5_update_status() {
  local pct="$1" etapa="$2" detalhe="$3"
  {
    echo "quick_action: 5. Organizar por Relatório"
    echo "alvo: ${QA_ALVO}"
    echo "pid: $$"
    echo "inicio: ${QA_START_TS}"
    echo "atualizado: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "progresso: ${pct}%"
    echo "etapa: ${etapa}"
    echo "detalhe: ${detalhe}"
  } > "${QA_STATUS_FILE}.tmp" 2>/dev/null && mv -f "${QA_STATUS_FILE}.tmp" "$QA_STATUS_FILE" 2>/dev/null || true
}
qa5_cleanup() {
  rm -f "$QA_STATUS_FILE" "${QA_STATUS_FILE}.tmp" 2>/dev/null || true
  rmdir "$QA_STATUS_DIR" 2>/dev/null || true
}
trap qa5_cleanup EXIT INT TERM
qa5_update_status "5.0" "Lendo relatório de entrada" "$QA_ALVO"

parent_dir=$(dirname "$report")
parent_base="${parent_dir:t:l}"
pasta_mae=""
search_dir="$parent_dir"

if [[ "$parent_base" == "listas_mapas_relatorios" ]]; then
  pasta_mae=$(dirname "$parent_dir")
else
  while [[ "$search_dir" != "/" && "$search_dir" != "." && -n "$search_dir" ]]; do
    if [[ -d "$search_dir/01-Fontes" ]]; then
      pasta_mae="$search_dir"
      break
    fi
    if [[ "$(basename "$search_dir")" == "01-Fontes" ]]; then
      pasta_mae=$(dirname "$search_dir")
      break
    fi
    has_child_fontes=0
    for sub in "$search_dir"/*(N/); do
      sub_base="${sub:t:l}"
      [[ "$sub_base" == "listas_mapas_relatorios" || "$sub_base" == "00-superados" || "$sub_base" == 00_* ]] && continue
      if [[ -d "$sub/01-Fontes" ]]; then
        has_child_fontes=1
        break
      fi
    done
    if [[ $has_child_fontes -eq 1 ]]; then
      pasta_mae="$search_dir"
      break
    fi
    next_dir=$(dirname "$search_dir")
    [[ "$next_dir" == "$search_dir" ]] && break
    search_dir="$next_dir"
  done
fi
[[ -z "$pasta_mae" ]] && pasta_mae="$parent_dir"

ext="${report:e:l}"
tmp_txt="/tmp/nb_relatorio_txt_$$.txt"

case "$ext" in
  pdf)
    osascript -l JavaScript - "$report" "$tmp_txt" << 'JXA_PDF'
ObjC.import("Cocoa");
ObjC.import("Quartz");
ObjC.import("Vision");

function cleanInvisible(str) {
  return String(str || "")
    .replace(/[\u200B\u200C\u200D\u2060\uFEFF\u00AD]/g, "")
    .replace(/\.\s+(pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/gi, ".$1")
    .replace(/\.\s*(pd)\s+(f)\b/gi, ".$1$2")
    .replace(/\.\s*(jp)\s+(e?g)\b/gi, ".$1$2")
    .replace(/\.\s*(pn)\s+(g)\b/gi, ".$1$2")
    .replace(/\.\s*(xm)\s+(l)\b/gi, ".$1$2")
    .replace(/\.\s*(cs)\s+(v)\b/gi, ".$1$2")
    .replace(/\.\s*(of)\s+(x)\b/gi, ".$1$2")
    .replace(/\.\s*(zi)\s+(p)\b/gi, ".$1$2")
    .replace(/\.\s*(spe)\s+(d)\b/gi, ".$1$2");
}

function joinCellLines(lines) {
  let out = "";
  for (let i = 0; i < lines.length; i++) {
    const s = cleanInvisible(lines[i]).trim();
    if (!s) continue;
    if (!out) {
      out = s;
    } else if (/(?:[0-9a-f]{4,}-|[0-9]{2}|[-_])$/i.test(out) && /^[0-9a-zA-Z._()-]+\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/i.test(s)) {
      // Quebra de linha no meio de nome de arquivo longo (ex.: "...-20" + "26-01-31.pdf" ou "...67487" + "4.png")
      out += s;
    } else if (/\.$/.test(out) && /^(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/i.test(s)) {
      // Quebra logo após o ponto da extensão (ex.: "...2026-09-16." + "pdf")
      out += s;
    } else if (/\.(?:p|pd|pf|c|cs|o|of|x|xm|do|doc|zi|pn|jp|jpe|sp|spe)$/i.test(out) && /^(?:df|fx|f|sv|v|x|ml|l|cx|ip|ng|g|eg|ed|d)\b/i.test(s)) {
      // Quebra de linha no meio da extensão (ex.: "...2026-09-16.p" + "df")
      out += s;
    } else if (/[0-9a-f]{4,}-$/i.test(out) && /^[0-9a-zA-Z-]+/.test(s)) {
      out += s;
    } else if (/[A-Za-z0-9._-]+-[0-9a-f]{2,}$/i.test(out) && /^[0-9a-f]{2,}-[0-9a-f]{4}-/i.test(s)) {
      // Quebra no meio do bloco hexadecimal/UUID (ex.: "set25.set26-68800" + "547-1e0e-4cce-...")
      out += s;
    } else if (/[A-Za-z0-9_]-$/i.test(out) && /^[A-Za-z0-9_().-]+\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/i.test(s)) {
      out += s;
    } else if (/_[A-Za-z0-9]{1,8}$/i.test(out) && /^[a-z0-9_().-]+\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/i.test(s)) {
      // Quebra no meio de palavra de nome de arquivo com underscore (ex.: "...Contrato_Assin" + "ado_final...pdf")
      out += s;
    } else {
      out += " " + s;
    }
  }
  return cleanInvisible(out).replace(/\s+/g, " ").replace(/\|/g, "/").trim();
}

function extractPageTableOrText(pg) {
  const bounds = pg.boundsForBox($.kPDFDisplayBoxMediaBox);
  const pageH = bounds.size.height;
  const sel = pg.selectionForRect(bounds);
  if (!sel || !sel.js) return "";
  const rawLines = sel.selectionsByLine;
  if (!rawLines || rawLines.count === 0) return "";

  let items = [];
  for (let i = 0; i < rawLines.count; i++) {
    const ls = rawLines.objectAtIndex(i);
    const str = ls.string && ls.string.js ? cleanInvisible(ObjC.unwrap(ls.string).replace(/[\r\n]+/g, " ")).trim() : "";
    if (!str) continue;
    const b = ls.boundsForPage(pg);
    // Ignora cabeçalho/rodapé extremo de página
    if (b.origin.y > pageH - 35 || b.origin.y < 25) continue;
    items.push({ x: Math.round(b.origin.x), y: Math.round(b.origin.y), w: Math.round(b.size.width), text: str });
  }
  if (items.length === 0) return { text: "", hitEnd: false };

  // Identifica marcadores de título de tabela ("Tabela 1A", "Tabela 1B", "Tabela 2", "1. ...") e fim de tabela ("Quadro Final")
  let sectionMarkers = [];
  let stopBelowY = -9999;
  for (let i = 0; i < items.length; i++) {
    const it = items[i];
    if (/^Quadro\s+Final\b|^Quadro\s+(?:de\s+)?Lacunas\b|^3\.\s+Sinaliza[çc][ãa]o\b|^Exce[çc][õo]es,\s+Exclus[õo]es/i.test(it.text)) {
      if (it.y > stopBelowY) stopBelowY = it.y;
    } else if (/^(?:Tabela\s+[0-9]+[A-Za-z]?)\b/i.test(it.text) || /^[1-9]\.\s+(?:Lista\s+Cronol|Contratos\s+de|Marcos\s+Docum|Demonstrativos|Extratos|Notas\s+Fiscais|Comprovantes|Honor[aá]rios|Boletos|Certificados|NFS-?e)/i.test(it.text)) {
      sectionMarkers.push({ y: it.y, text: it.text });
    }
  }
  sectionMarkers.sort((a, b) => b.y - a.y);
  const hitEnd = (stopBelowY > -9999);

  // Remove itens abaixo do Quadro Final e linhas de título/subtítulo de tabela para não sujar as células
  let filteredItems = items.filter(it => {
    if (stopBelowY > -9999 && it.y <= stopBelowY + 4) return false;
    for (let m = 0; m < sectionMarkers.length; m++) {
      const my = sectionMarkers[m].y;
      if (Math.abs(it.y - my) <= 4) return false;
      // Ignora subtítulo imediato logo abaixo do título da tabela (ex.: "Inclui exclusivamente...", "Seleção filtrada...", "Direitos (n = 11)")
      if (it.y < my && (my - it.y) <= 30 && /^(?:Inclui\s+exclusivamente|Envios\s+efetivos\s+com|Sele[çc][ãa]o\s+filtrada|Ordem\s+cronol[óo]gica|Direitos\s*\(n\s*=)/i.test(it.text)) {
        return false;
      }
    }
    return true;
  });
  if (filteredItems.length === 0) return { text: "", hitEnd: hitEnd };

  // Primeiro agrupa fragmentos no mesmo Y para localizar a linha de cabeçalho real da tabela
  let ysDesc = Array.from(new Set(filteredItems.map(it => it.y))).sort((a, b) => b - a);
  let headerY = null;
  let colXs = [];
  for (let yi = 0; yi < ysDesc.length; yi++) {
    const y0 = ysDesc[yi];
    const rowFrags = filteredItems.filter(it => Math.abs(it.y - y0) <= 4).sort((a, b) => a.x - b.x);
    // Dedup fragmentos muito próximos horizontalmente (< 16pt) para obter inícios reais de coluna
    let xs = [];
    for (let k = 0; k < rowFrags.length; k++) {
      if (xs.length === 0 || (rowFrags[k].x - xs[xs.length - 1]) >= 16) {
        xs.push(rowFrags[k].x);
      }
    }
    const rowTxt = rowFrags.map(f => f.text).join(" ");
    if (xs.length >= 4 && xs.length <= 12 && /(?:^|\b)(?:Nº|No\.?|Tipo|Im[óo]vel|Emissor|Tomador|Pagador|Conta|Data|Canal|Nome\s+Exato|Ordem|Documento)/i.test(rowTxt)) {
      headerY = y0;
      colXs = xs;
      break;
    }
  }

  // Fallback: descobre colunas reais por agrupamento de coordenada X (tolerância 12pt)
  if (colXs.length < 3) {
    let xBuckets = [];
    for (let i = 0; i < filteredItems.length; i++) {
      const x = filteredItems[i].x;
      let bucket = xBuckets.find(b => Math.abs(b.x - x) <= 12);
      if (bucket) {
        bucket.count++;
        bucket.x = Math.round((bucket.x * (bucket.count - 1) + x) / bucket.count);
      } else {
        xBuckets.push({ x: x, count: 1 });
      }
    }
    let colBuckets = xBuckets.filter(b => b.count >= 3).sort((a, b) => a.x - b.x);
    let colBuckets2 = xBuckets.filter(b => b.count >= 2).sort((a, b) => a.x - b.x);
    if (colBuckets.length < 5 && colBuckets2.length >= 4 && colBuckets2.length <= 12) {
      colBuckets = colBuckets2;
    }
    if (colBuckets.length >= 3) {
      colXs = colBuckets.map(b => b.x);
    }
  }

  // Se houver >= 3 colunas bem definidas, reconstrói tabela Markdown linha a linha por Y!
  if (colXs.length >= 3) {
    // Mapeia CADA fragmento para a sua coluna pelo intervalo horizontal [colXs[c] - 12, colXs[c+1] - 12) — sem descartar metades direitas de linhas quebradas!
    let tableItems = [];
    for (let i = 0; i < filteredItems.length; i++) {
      const it = filteredItems[i];
      let bestCol = -1;
      for (let c = 0; c < colXs.length; c++) {
        const left = colXs[c] - 12;
        const right = (c + 1 < colXs.length) ? (colXs[c + 1] - 12) : 99999;
        if (it.x >= left && it.x < right) {
          bestCol = c;
          break;
        }
      }
      if (bestCol >= 0) {
        tableItems.push({ col: bestCol, y: it.y, x: it.x, text: it.text });
      }
    }

    // Se headerY não veio pelo texto do cabeçalho, usa a linha mais alta com >= 3 colunas
    if (headerY === null) {
      let allYs = Array.from(new Set(tableItems.map(t => t.y))).sort((a, b) => b - a);
      for (let yi = 0; yi < allYs.length; yi++) {
        const y0 = allYs[yi];
        const colsAtY = new Set(tableItems.filter(t => Math.abs(t.y - y0) <= 4).map(t => t.col));
        if (colsAtY.size >= 3) {
          headerY = y0;
          break;
        }
      }
    }

    if (headerY !== null) {
      // Âncoras de cada linha da tabela: itens da coluna 0 abaixo do cabeçalho (agrupando linhas quebradas dentro da mesma célula da col 0 quando ΔY <= 12pt)
      const col0Below = tableItems
        .filter(t => t.col === 0 && t.y <= headerY + 4)
        .sort((a, b) => (Math.abs(b.y - a.y) > 3) ? (b.y - a.y) : (a.x - b.x));

      let rowAnchors = [];
      for (let i = 0; i < col0Below.length; i++) {
        const cur = col0Below[i];
        const prev = rowAnchors.length > 0 ? rowAnchors[rowAnchors.length - 1] : null;
        const otherColsHere = tableItems.filter(t => t.col > 0 && Math.abs(t.y - cur.y) <= 3).length;
        if (!prev || (prev.lastY - cur.y) > 13 || (otherColsHere >= 2 && (prev.y - cur.y) > 12)) {
          rowAnchors.push({ y: cur.y, lastY: cur.y });
        } else {
          prev.lastY = cur.y;
        }
      }

      let mdRows = [];
      let nextMarkerIdx = 0;
      for (let r = 0; r < rowAnchors.length; r++) {
        while (nextMarkerIdx < sectionMarkers.length && sectionMarkers[nextMarkerIdx].y > rowAnchors[r].y) {
          mdRows.push("### TABLE_SECTION: " + sectionMarkers[nextMarkerIdx].text);
          nextMarkerIdx++;
        }
        const yTop = rowAnchors[r].y + 5;
        let yBot = (r + 1 < rowAnchors.length) ? (rowAnchors[r + 1].y + 5) : (stopBelowY > -9999 ? stopBelowY + 4 : -9999);
        if (nextMarkerIdx < sectionMarkers.length && sectionMarkers[nextMarkerIdx].y > yBot) {
          yBot = sectionMarkers[nextMarkerIdx].y + 4;
        }
        let cells = [];
        for (let c = 0; c < colXs.length; c++) {
          const frags = tableItems
            .filter(t => t.col === c && t.y <= yTop && t.y > yBot)
            .sort((a, b) => (Math.abs(b.y - a.y) > 3) ? (b.y - a.y) : (a.x - b.x));
          // Recompõe fragmentos na mesma linha visual (ΔY <= 3pt) da esquerda para a direita
          let cellLines = [];
          let curLineY = null;
          let curLineTxt = "";
          for (let fi = 0; fi < frags.length; fi++) {
            const f = frags[fi];
            if (curLineY === null || Math.abs(curLineY - f.y) > 3) {
              if (curLineTxt) cellLines.push(curLineTxt);
              curLineY = f.y;
              curLineTxt = f.text;
            } else {
              curLineTxt += " " + f.text;
            }
          }
          if (curLineTxt) cellLines.push(curLineTxt);
          cells.push(joinCellLines(cellLines));
        }
        if (cells.some(c => c.length > 0)) {
          mdRows.push("| " + cells.join(" | ") + " |");
        }
      }
      if (mdRows.length >= 2) {
        return { text: mdRows.join("\n"), hitEnd: hitEnd };
      }
    }
  }

  // Fallback para página sem tabela: ordena por Y decrescente, depois X crescente
  items.sort((a, b) => (Math.abs(b.y - a.y) > 5) ? (b.y - a.y) : (a.x - b.x));
  return { text: items.map(it => it.text).join("\n"), hitEnd: hitEnd };
}

function ocrPage(origPage) {
  try {
    const bounds = origPage.boundsForBox($.kPDFDisplayBoxMediaBox);
    const w = bounds.size.width, h = bounds.size.height;
    if (w <= 0 || h <= 0) return "";
    const scale = 1800 / Math.max(w, h);
    const img = origPage.thumbnailOfSizeForBox($.NSMakeSize(Math.round(w * scale), Math.round(h * scale)), $.kPDFDisplayBoxMediaBox);
    const rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
      null, Math.round(img.size.width), Math.round(img.size.height), 8, 4, true, false, $.NSCalibratedRGBColorSpace, 0, 0
    );
    $.NSGraphicsContext.saveGraphicsState;
    $.NSGraphicsContext.setCurrentContext($.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep));
    $.NSColor.whiteColor.setFill;
    $.NSRectFill($.NSMakeRect(0, 0, img.size.width, img.size.height));
    img.drawInRectFromRectOperationFraction($.NSMakeRect(0, 0, img.size.width, img.size.height), $.NSZeroRect, $.NSCompositingOperationSourceOver, 1.0);
    $.NSGraphicsContext.restoreGraphicsState;
    const handler = $.VNImageRequestHandler.alloc.initWithCGImageOptions(rep.CGImage, $({}));
    const req = $.VNRecognizeTextRequest.alloc.init;
    req.setRecognitionLevel($.VNRequestTextRecognitionLevelAccurate);
    req.setUsesLanguageCorrection(true);
    req.setRecognitionLanguages($(["pt-BR", "en-US"]));
    const err = Ref();
    if (!handler.performRequestsError($([req]), err) || !req.results) return "";
    let lines = [];
    for (let i = 0; i < req.results.count; i++) {
      const top = req.results.objectAtIndex(i).topCandidates(1);
      if (top && top.count > 0) lines.push(ObjC.unwrap(top.objectAtIndex(0).string));
    }
    return lines.join("\n");
  } catch (e) {
    return "";
  }
}

function run(argv) {
  const doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0]));
  if (!doc.js || doc.pageCount === 0) return;
  let pages = [];
  for (let p = 0; p < doc.pageCount; p++) {
    const pg = doc.pageAtIndex(p);
    let res = extractPageTableOrText(pg);
    let txt = (res && res.text ? res.text : "").trim();
    if (!txt && !(res && res.hitEnd)) {
      let ocr = cleanInvisible(ocrPage(pg)).trim();
      if (ocr.length >= 30) txt = ocr;
    }
    if (txt) pages.push(txt);
    if (res && res.hitEnd) break;
  }
  $(pages.join("\n\n") + "\n").writeToFileAtomicallyEncodingError(argv[1], true, $.NSUTF8StringEncoding, null);
}
JXA_PDF
    ;;
  doc|docx|rtf|odt|html|htm)
    textutil -convert txt -encoding UTF-8 -stdout "$report" > "$tmp_txt" 2>/dev/null
    ;;
  *)
    cp "$report" "$tmp_txt"
    ;;
esac

if [[ ! -s "$tmp_txt" ]]; then
  rm -f "$tmp_txt"
  osascript -e 'display notification "Não foi possível ler texto do relatório selecionado." with title "Organizar por Relatório"' 2>/dev/null || true
  exit 1
fi

qa5_update_status "20.0" "Organizando arquivos e extraindo anexos" "$QA_ALVO"
result=$(/usr/bin/ruby ~/organizar_por_relatorio.rb "$report" "$tmp_txt" "$pasta_mae" "$out_override")
rc=$?
rm -f "$tmp_txt"

echo "$result"

out_dir=$(echo "$result" | awk -F' -> ' '/^ORGANIZACAO_OK /{print $2}')
if [[ -n "$out_dir" && -d "$out_dir" ]]; then
  if [[ -f ~/eml_to_pdf.rb ]]; then
    qa5_update_status "35.0" "Convertendo e-mails (.eml) para PDF" "$QA_ALVO"
    /usr/bin/ruby ~/eml_to_pdf.rb "$out_dir"
  fi
  if [[ -f ~/whatsapp_to_pdf.rb ]]; then
    qa5_update_status "80.0" "Convertendo chats WhatsApp (.txt) para PDF" "$QA_ALVO"
    /usr/bin/ruby ~/whatsapp_to_pdf.rb "$out_dir"
  fi
  qa5_update_status "98.0" "Finalizando permissões e índice mestre" "$QA_ALVO"
  chflags -R nohidden "$out_dir" 2>/dev/null || true
fi

summary=$(echo "$result" | awk '/^ORGANIZACAO_OK /{print $2}')
dest_label="01-Fontes"
if [[ -n "$out_dir" ]]; then
  dest_label=$(basename "$(dirname "$out_dir")")
fi
if [[ $rc -eq 0 && -n "$summary" ]]; then
  osascript -e "display notification \"Concluído! ${summary} itens organizados em ${dest_label}.\" with title \"Organizar por Relatório\"" 2>/dev/null || true
else
  osascript -e 'display notification "Erro ao organizar arquivos pelo relatório." with title "Organizar por Relatório"' 2>/dev/null || true
fi
exit $rc
