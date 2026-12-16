#!/bin/zsh
export LANG="en_US.UTF-8"
export LC_ALL="en_US.UTF-8"
pasta="$1"
if [[ -z "$pasta" || ! -d "$pasta" ]]; then
  echo "Uso: $0 <pasta_do_processo>" >&2
  exit 1
fi

nome_pasta=$(basename "$pasta")
saida="$pasta/${nome_pasta}_Pronto_NotebookLM"
fontes="$pasta/01-Fontes"
superados="$pasta/00-Superados"
temp="/tmp/temp_nb_unificado_$$"

QA_STATUS_DIR="/tmp/quickactions_status"
QA_STATUS_FILE="${QA_STATUS_DIR}/qa2_$$.status"
QA_START_TS=$(date '+%Y-%m-%d %H:%M:%S')
mkdir -p "$QA_STATUS_DIR"
qa_update_status() {
  local pct="$1" etapa="$2" detalhe="$3"
  {
    echo "quick_action: 2. Preparar para NotebookLM"
    echo "alvo: ${nome_pasta}"
    echo "pid: $$"
    echo "inicio: ${QA_START_TS}"
    echo "atualizado: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "progresso: ${pct}%"
    echo "etapa: ${etapa}"
    echo "detalhe: ${detalhe}"
  } > "${QA_STATUS_FILE}.tmp" 2>/dev/null && mv -f "${QA_STATUS_FILE}.tmp" "$QA_STATUS_FILE" 2>/dev/null || true
}
qa_cleanup() {
  rm -f "$QA_STATUS_FILE" "${QA_STATUS_FILE}.tmp" 2>/dev/null || true
  rmdir "$QA_STATUS_DIR" 2>/dev/null || true
}
trap qa_cleanup EXIT INT TERM
qa_update_status "1.0" "Preparando pastas e copiando fontes" "$nome_pasta"

mkdir -p "$superados" "$fontes" "$temp"

if [[ -d "$saida" ]]; then
  idx=1
  while [[ -d "$superados/Revisao_$(printf "%02d" $idx)" ]]; do
    idx=$((idx + 1))
  done
  rev_dir="$superados/Revisao_$(printf "%02d" $idx)"
  mkdir -p "$rev_dir"
  mv "$saida" "$rev_dir/"
fi

mkdir -p "$saida"

sufixo=""
hist_file=$(find "$pasta" "$fontes" -maxdepth 1 -type f -iname "*historico*.pdf" 2>/dev/null | head -n 1)
if [[ -n "$hist_file" ]]; then
  hbase=$(basename "${hist_file%.*}")
  if [[ -n "${NB_PREFIX_SPLIT:-}" && "$hbase" == *"${NB_PREFIX_SPLIT}"* ]]; then
    sufixo="${hbase#*${NB_PREFIX_SPLIT}}"
  else
    sufixo="${hbase##*_}"
  fi
fi
[[ -z "$sufixo" ]] && sufixo=$(echo "$nome_pasta" | tr ' ' '_')

# Copia apenas ficheiros reais, ignorando exclusivamente saídas geradas por este script
# (preserva ficheiros originais do cliente mesmo que comecem por 00_..04_)
copy_sources() {
  local src_dir="$1"
  find "$src_dir" -maxdepth 1 -type f \
    ! -name "00_Relatorio_Auditoria_*" \
    ! -name "00_Log_Exportacao_Mail*" \
    ! -name "00_WhatsApp_Chat_*" \
    ! -name "00_Alertas_Conferencia_Visual*" \
    ! -name "00_Log_Extracao_OCR*" \
    ! -name "01_Dados_XML_CSV_TXT_OFX_*" \
    ! -name "02_Imagens_Lote_*" \
    ! -name "03_Documentos_Lote_*" \
    ! -name "04_Emails_OCR*" \
    ! -name "04_Imagens_OCR*" \
    ! -name "04_Documentos_OCR*" \
    ! -name "Transcricoes_Consolidado_*" \
    ! -iname "*lista-cronologica*" \
    ! -name "._*" \
    ! -name ".DS_Store" \
    -exec cp {} "$temp/" \;
}

copy_sources "$fontes"
copy_sources "$pasta"

# Também recolhe .emlx se o utilizador tiver copiado pastas .mbox do Apple Mail
for base_dir in "$fontes" "$pasta"; do
  find "$base_dir" -maxdepth 2 -type d -iname "*.mbox" 2>/dev/null | while IFS= read -r mboxdir; do
    mbname=$(basename "${mboxdir%.*}")
    find "$mboxdir" -type f -iname "*.emlx" ! -name "._*" 2>/dev/null | while IFS= read -r emlx; do
      cp "$emlx" "$temp/${mbname}__$(basename "$emlx")"
    done
  done
done

# Ficheiros de controlo ocultos (não colidem com merge_whatsapp.js nem com *.txt)
shell_log="$temp/.nb_shell_log"
standalone_list="$temp/.nb_standalone_pdfs"
zip_map="$temp/.nb_zip_map"
email_parts_log="$temp/.nb_email_parts"
: > "$shell_log"
: > "$standalone_list"
: > "$zip_map"
: > "$email_parts_log"

unpack_zips() {
  while [[ -n $(find "$temp" -maxdepth 1 -type f -iname "*.zip" ! -name "._*" 2>/dev/null) ]]; do
    find "$temp" -maxdepth 1 -type f -iname "*.zip" ! -name "._*" | sort | while IFS= read -r z; do
      zfile=$(basename "$z")
      zbase=$(basename "${z%.*}")
      zdir="$temp/unzip_${RANDOM}_$$"
      mkdir -p "$zdir"
      /usr/bin/ditto -xk "$z" "$zdir" </dev/null 2>/dev/null || /usr/bin/unzip -o -q "$z" -d "$zdir" -x "__MACOSX/*" "*/__MACOSX/*" "*/._*" "._*" </dev/null 2>/dev/null
      rm -rf "$zdir/__MACOSX" 2>/dev/null
      extracted_items=()
      while IFS= read -r item; do
        [[ -z "$item" ]] && continue
        relpath="${item#$zdir/}"
        ibname=$(basename "$item")
        dest_name="${zbase}__${ibname}"
        if [[ -e "$temp/$dest_name" ]]; then
          if [[ "$ibname" == *.* && "$ibname" != .* ]]; then
            istem="${ibname%.*}"
            iext=".${ibname##*.}"
          else
            istem="$ibname"
            iext=""
          fi
          c=2
          while [[ -e "$temp/${zbase}__${istem}_${c}${iext}" ]]; do
            c=$((c + 1))
          done
          dest_name="${zbase}__${istem}_${c}${iext}"
        fi
        mv "$item" "$temp/$dest_name"
        extracted_items+=("${relpath} -> ${dest_name}")
      done < <(find "$zdir" -type f ! -name "._*" ! -name ".DS_Store" ! -path "*/__MACOSX/*" | sort)
      if [[ ${#extracted_items[@]} -gt 0 ]]; then
        {
          echo "[ZIP] ${zfile} (${#extracted_items[@]} ficheiro(s) internos):"
          for entry in "${extracted_items[@]}"; do
            echo "  - ${entry}"
          done
        } >> "$zip_map"
      else
        echo "[ZIP VAZIO/ERRO] ${zfile} (0 ficheiros extraídos)" >> "$zip_map"
      fi
      rm -rf "$zdir" "$z"
    done
  done
}

# 1ª passagem de ZIPs (antes de extrair e-mails, caso haja .eml/.mbox dentro de ZIPs)
qa_update_status "3.0" "Descompactando ZIPs (1ª passagem)" "$nome_pasta"
unpack_zips

# Extração MIME completa de .eml / .emlx / .mbox (lista anexos sem truncar + extrai anexos/imagens inline com dedup SHA-256)
if [[ -f ~/parse_emails.rb ]]; then
  qa_update_status "5.0" "Extraindo e-mails MIME e anexos" "$nome_pasta"
  /usr/bin/ruby ~/parse_emails.rb "$temp" "$saida" "$sufixo" 400000
fi

# 2ª passagem de ZIPs (descompacta automaticamente quaisquer .zip anexados dentro dos e-mails!)
qa_update_status "7.0" "Descompactando ZIPs de anexos (2ª passagem)" "$nome_pasta"
unpack_zips
qa_update_status "9.0" "Consolidando WhatsApp, planilhas e dados" "$nome_pasta"

relatorio="$fontes/00_Relatorio_Auditoria_${sufixo}.txt"
{
  echo "=== RELATÓRIO DE AUDITORIA DE FONTES (${sufixo}) ==="
  echo "Data: $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Total de ficheiros detetados (incluindo anexos de e-mails e conteúdo de ZIPs): $(find "$temp" -maxdepth 1 -type f ! -name "._*" ! -name ".DS_Store" ! -name ".nb_*" | wc -l | tr -d ' ')"
  echo "============================================================"
  if [[ -s "$zip_map" ]]; then
    echo ""
    echo "=== MAPA DE CONTEÚDO INTERNO DOS PACOTES ZIP ==="
    cat "$zip_map"
  fi
  echo ""
  echo "=== LISTA DE FICHEIROS EM PROCESSAMENTO ==="
  find "$temp" -maxdepth 1 -type f ! -name "._*" ! -name ".DS_Store" ! -name ".nb_*" -exec basename {} \; | sort
} > "$relatorio"

find "$temp" -maxdepth 1 -type f -name "*___chat.txt" -exec mv {} "$temp/_chat.txt" \;

if [[ -f "$temp/_chat.txt" ]]; then
  osascript -l JavaScript ~/merge_whatsapp.js "$temp"
  if [[ -f "$temp/_transcricoes_consolidadas.tmp" ]]; then
    mv "$temp/_transcricoes_consolidadas.tmp" "$fontes/Transcricoes_Consolidado_${sufixo}.txt"
  fi
  chat_parts=$(ruby -e '
    inpath, base, sufixo = ARGV[0], ARGV[1], ARGV[2]
    max_words = 400000
    part = 1
    cur_words = 0
    open_part = lambda do |p|
      f = File.open(format("%s_Parte_%02d.txt", base, p), "w")
      f.puts format("=== HISTORICO WHATSAPP (%s) - PARTE %02d ===", sufixo, p)
      f
    end
    out = open_part.call(part)
    File.foreach(inpath, encoding: "UTF-8:UTF-8", invalid: :replace, undef: :replace) do |line|
      w = [line.split.size, line.scan(/[[:alnum:]]+/).size].max
      if cur_words > 0 && (cur_words + w) > max_words
        out.close
        part += 1
        cur_words = 0
        out = open_part.call(part)
      end
      out.write(line)
      cur_words += w
    end
    out.close
    puts part
  ' "$temp/_chat.txt" "$saida/00_WhatsApp_Chat_${sufixo}" "$sufixo")
  echo "[WHATSAPP OK] _chat.txt -> ${chat_parts:-1} parte(s) (teto 400k palavras)" >> "$shell_log"
  rm -f "$temp/_chat.txt" "$temp"/chat_parte_*
fi

# PDFs maiores (> 30 MB) ou *historico*: copia original como 00_ (sem duplicar no lote visual),
# mas mantém em $temp para extração 100% Texto nativo + OCR e auditoria no nb_helper.js.
LARGE_PDF_BYTES=31457280
MAX_NBLM_BYTES=204472320
find "$temp" -maxdepth 1 -type f -iname "*.pdf" ! -name "._*" | while IFS= read -r f; do
  tamanho=$(stat -f%z "$f" 2>/dev/null || echo 0)
  bname=$(basename "$f")
  if [[ "${bname:l}" == *historico* || "${bname:l}" == *histórico* || $tamanho -gt $LARGE_PDF_BYTES ]]; then
    cp "$f" "$saida/00_${bname}"
    echo "$bname" >> "$standalone_list"
    if [[ $tamanho -gt $MAX_NBLM_BYTES ]]; then
      echo "[PDF AVISO TAMANHO] ${bname} -> $((tamanho / 1048576)) MB (próximo/acima do limite de 200 MB do NotebookLM)" >> "$shell_log"
    fi
  fi
done

# Consolidação de dados estruturados, planilhas e documentos Word/RTF
dados_tmp="/tmp/nb_dados_all_$$"
: > "$dados_tmp"

find "$temp" -maxdepth 1 -type f \( -iname "*.xml" -o -iname "*.csv" -o -iname "*.txt" -o -iname "*.ofx" -o -iname "*.vcf" \) ! -name "._*" | sort | while IFS= read -r f; do
  bname=$(basename "$f")
  chars=$(wc -m < "$f" | tr -d ' ')
  {
    echo "============================================================"
    echo "FICHEIRO: ${bname}"
    echo "============================================================"
    cat "$f"
    echo ""
    echo ""
  } >> "$dados_tmp"
  echo "[DADOS OK] ${bname} -> ${chars} chars" >> "$shell_log"
  rm -f "$f"
done

extract_spreadsheet_ruby() {
  local infile="$1"
  local ext="${infile:e:l}"
  local workdir="$temp/xls_${RANDOM}_$$"
  mkdir -p "$workdir"
  unzip -o -q "$infile" -d "$workdir" 2>/dev/null || { rm -rf "$workdir"; return 1; }
  ruby -r rexml/document -e '
    workdir = ARGV[0]
    ext = ARGV[1]
    if ext == "xlsx"
      shared = []
      ss_path = File.join(workdir, "xl", "sharedStrings.xml")
      if File.exist?(ss_path)
        doc = REXML::Document.new(File.read(ss_path))
        doc.elements.each("sst/si") do |si|
          txt = []
          si.elements.each(".//t") { |t| txt << t.text.to_s }
          shared << txt.join("")
        end
      end
      sheet_names = {}
      wb_path = File.join(workdir, "xl", "workbook.xml")
      if File.exist?(wb_path)
        wb = REXML::Document.new(File.read(wb_path))
        idx = 1
        wb.elements.each("workbook/sheets/sheet") do |s|
          sheet_names[idx] = s.attributes["name"] || "Aba_#{idx}"
          idx += 1
        end
      end
      sheets = Dir.glob(File.join(workdir, "xl", "worksheets", "sheet*.xml")).sort_by { |p| p[/sheet(\d+)\.xml/, 1].to_i }
      sheets.each_with_index do |sp, i|
        sname = sheet_names[i + 1] || File.basename(sp, ".xml")
        puts "--- ABA: #{sname} ---"
        sdoc = REXML::Document.new(File.read(sp))
        sdoc.elements.each("worksheet/sheetData/row") do |row|
          vals = []
          row.elements.each("c") do |c|
            t = c.attributes["t"]
            v = c.elements["v"]&.text
            if t == "s" && v
              vals << (shared[v.to_i] || "")
            elsif t == "inlineStr"
              txt = []
              c.elements.each(".//t") { |tn| txt << tn.text.to_s }
              vals << txt.join("")
            else
              vals << v.to_s
            end
          end
          line = vals.map { |x| x.gsub(/[\r\n\t]+/, " ").strip }.join(" | ")
          puts line unless line.gsub("|", "").strip.empty?
        end
        puts ""
      end
    elsif ext == "ods"
      cpath = File.join(workdir, "content.xml")
      if File.exist?(cpath)
        doc = REXML::Document.new(File.read(cpath))
        doc.elements.each("//table:table") do |tbl|
          puts "--- ABA: #{tbl.attributes["table:name"] || "Planilha"} ---"
          tbl.elements.each("table:table-row") do |row|
            vals = []
            row.elements.each("table:table-cell") do |cell|
              txt = []
              cell.elements.each(".//text:p") { |p| txt << p.text.to_s }
              val = txt.join(" ").gsub(/[\r\n\t]+/, " ").strip
              rep = (cell.attributes["table:number-columns-repeated"] || "1").to_i
              rep = 1 if rep > 50 && val.empty?
              [rep, 50].min.times { vals << val }
            end
            while !vals.empty? && vals.last.empty?
              vals.pop
            end
            puts vals.join(" | ") unless vals.empty?
          end
          puts ""
        end
      end
    end
  ' "$workdir" "$ext" 2>/dev/null
  local rc=$?
  rm -rf "$workdir"
  return $rc
}

find "$temp" -maxdepth 1 -type f \( -iname "*.xls" -o -iname "*.xlsx" -o -iname "*.ods" \) ! -name "._*" | sort | while IFS= read -r xlsf; do
  bname=$(basename "$xlsf")
  ext="${bname:e:l}"
  if [[ -x "/Applications/LibreOffice.app/Contents/MacOS/soffice" ]]; then
    "/Applications/LibreOffice.app/Contents/MacOS/soffice" --headless --convert-to pdf --outdir "$temp" "$xlsf" >/dev/null 2>&1
    echo "[PLANILHA->PDF] ${bname}" >> "$shell_log"
    rm -f "$xlsf"
  elif [[ "$ext" == "xlsx" || "$ext" == "ods" ]]; then
    extracted=$(extract_spreadsheet_ruby "$xlsf")
    chars=${#extracted}
    if [[ $chars -gt 0 ]]; then
      {
        echo "============================================================"
        echo "PLANILHA: ${bname}"
        echo "============================================================"
        printf "%s\n\n" "$extracted"
      } >> "$dados_tmp"
      echo "[PLANILHA OK] ${bname} -> ${chars} chars" >> "$shell_log"
    else
      echo "[PLANILHA FALHA] ${bname} -> 0 chars" >> "$shell_log"
    fi
    rm -f "$xlsf"
  else
    # Formato legado .xls sem LibreOffice
    extracted=$(strings -n 4 "$xlsf" 2>/dev/null | head -n 5000)
    chars=${#extracted}
    if [[ $chars -gt 0 ]]; then
      {
        echo "============================================================"
        echo "PLANILHA LEGADA (.xls - extração textual parcial): ${bname}"
        echo "============================================================"
        printf "%s\n\n" "$extracted"
      } >> "$dados_tmp"
      echo "[PLANILHA AVISO] ${bname} -> ${chars} chars (formato .xls legado sem LibreOffice; recomenda-se converter para .xlsx ou instalar LibreOffice)" >> "$shell_log"
    else
      echo "[PLANILHA FALHA] ${bname} -> 0 chars (formato .xls legado sem LibreOffice)" >> "$shell_log"
    fi
    rm -f "$xlsf"
  fi
done

find "$temp" -maxdepth 1 -type f \( -iname "*.doc" -o -iname "*.docx" -o -iname "*.rtf" -o -iname "*.odt" \) ! -name "._*" | sort | while IFS= read -r docf; do
  bname=$(basename "$docf")
  extracted=$(textutil -convert txt -encoding UTF-8 -stdout "$docf" 2>/dev/null)
  chars=${#extracted}
  if [[ $chars -gt 0 ]]; then
    {
      echo "============================================================"
      echo "DOCUMENTO TEXTO/WORD: ${bname}"
      echo "============================================================"
      printf "%s\n\n" "$extracted"
    } >> "$dados_tmp"
    echo "[WORD OK] ${bname} -> ${chars} chars" >> "$shell_log"
  else
    echo "[WORD FALHA] ${bname} -> 0 chars" >> "$shell_log"
  fi
  rm -f "$docf"
done

# Grava 01_Dados_XML_CSV_TXT_OFX (fatiando automaticamente a cada 400.000 palavras conservadoras)
if [[ -s "$dados_tmp" ]]; then
  ruby -r fileutils -e '
    inpath, base = ARGV[0], ARGV[1]
    max_words = 400000
    total_w = 0
    File.foreach(inpath, encoding: "UTF-8:UTF-8", invalid: :replace, undef: :replace) do |line|
      total_w += [line.split.size, line.scan(/[[:alnum:]]+/).size].max
    end
    if total_w <= max_words
      FileUtils.mv(inpath, "#{base}.txt")
    else
      part = 1
      cur_words = 0
      out = File.open(format("%s_Parte_%02d.txt", base, part), "w")
      File.foreach(inpath, encoding: "UTF-8:UTF-8", invalid: :replace, undef: :replace) do |line|
        w = [line.split.size, line.scan(/[[:alnum:]]+/).size].max
        if cur_words > 0 && (cur_words + w) > max_words
          out.close
          part += 1
          cur_words = 0
          out = File.open(format("%s_Parte_%02d.txt", base, part), "w")
        end
        out.write(line)
        cur_words += w
      end
      out.close
      File.delete(inpath)
    end
  ' "$dados_tmp" "$saida/01_Dados_XML_CSV_TXT_OFX_${sufixo}"
else
  rm -f "$dados_tmp"
fi

# Converte formatos de imagem menos comuns (WEBP/HEIC/TIFF/BMP) para JPEG em alta qualidade
# SEM redimensionar antes do Vision OCR (preserva nitidez máxima para leitura de texto)
find "$temp" -maxdepth 1 -type f \( -iname "*.webp" -o -iname "*.heic" -o -iname "*.heif" -o -iname "*.tif" -o -iname "*.tiff" -o -iname "*.bmp" \) ! -name "._*" | while IFS= read -r imgf; do
  base="${imgf%.*}"
  ext="${imgf##*.}"
  sips -s format jpeg -s formatOptions 90 "$imgf" --out "${base}__orig_${ext}_conv.jpg" >/dev/null 2>&1 && rm -f "$imgf"
done

qa_update_status "10.0" "Iniciando OCR e lotes visuais (nb_helper)" "$nome_pasta"
osascript -l JavaScript ~/nb_helper.js "$temp" "$saida" "$sufixo" "$QA_STATUS_FILE" "$nome_pasta" "$QA_START_TS"
rm -rf "$temp"
chflags nohidden "$saida"/* 2>/dev/null || true

qa_update_status "96.0" "Finalizando relatório de auditoria" "$nome_pasta"
total_fontes=$(find "$saida" -maxdepth 1 -type f ! -name "._*" ! -name ".DS_Store" | wc -l | tr -d ' ')
{
  echo ""
  echo "=== FICHEIROS LOTE GERADOS (_Pronto_NotebookLM) — TOTAL: ${total_fontes} / 300 fontes ==="
  ls -lh "$saida" | awk 'NR>1 {print $9 " (" $5 ")"}'
} >> "$relatorio"

find "$pasta" -maxdepth 1 -type f ! -name "._*" ! -name ".DS_Store" ! -iname "*lista-cronologica*" -exec mv {} "$fontes/" \;

# Se houver relatórios lista-cronologica na raiz da pasta mãe, executa automaticamente a Quick Action 5
listas_org=0
if [[ -f ~/5_organizar_por_relatorio.sh ]]; then
  while IFS= read -r lista_file; do
    [[ -z "$lista_file" ]] && continue
    qa_update_status "98.0" "Executando Quick Action 5 automaticamente" "$(basename "$lista_file")"
    /bin/zsh ~/5_organizar_por_relatorio.sh "$lista_file" >/dev/null 2>&1 && listas_org=$((listas_org + 1))
  done < <(find "$pasta" -maxdepth 1 -type f -iname "*lista-cronologica*" \( -iname "*.pdf" -o -iname "*.md" -o -iname "*.txt" -o -iname "*.csv" -o -iname "*.docx" -o -iname "*.rtf" \) ! -name "._*" | sort)
fi

if [[ $listas_org -gt 0 ]]; then
  osascript -e "display notification \"Concluído! ${total_fontes} fontes geradas + ${listas_org} lista(s) organizada(s) em 01-Fontes.\" with title \"Preparar para NotebookLM\"" 2>/dev/null || true
else
  osascript -e "display notification \"Concluído! ${total_fontes} fontes geradas em _Pronto_NotebookLM.\" with title \"Preparar para NotebookLM\"" 2>/dev/null || true
fi
