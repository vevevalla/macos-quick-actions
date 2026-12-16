#!/usr/bin/env ruby
# frozen_string_literal: true

# Parser MIME completo para .eml, .emlx e .mbox (sem dependências externas).
# - Separação estrita entre BINARY (corte MIME e payloads binários) e UTF-8 válido (cabeçalhos, nomes e texto)
# - Separa mensagens individuais de .mbox e limpa cabeçalho/plist de .emlx
# - Decodifica cabeçalhos RFC-2047, nomes de anexos RFC-2231 e entidades HTML PT-BR
# - Deduplica e-mails repetidos por Message-ID e anexos/imagens idênticos por SHA-256
# - Gera 04_Emails_OCR_<sufixo>_Parte_XX.md com teto conservador de 400.000 palavras

require "base64"
require "cgi"
require "digest"
require "fileutils"
require "time"

cwd = ARGV[0]
out_dir = ARGV[1]
frente = ARGV[2] || "GERAL"
suffix = (ARGV[2] && !ARGV[2].empty?) ? "_#{ARGV[2]}" : ""
max_words = (ARGV[3] || "400000").to_i

exit 0 unless cwd && File.directory?(cwd)

email_files = Dir.glob(File.join(cwd, "*")).select do |p|
  File.file?(p) && !File.basename(p).start_with?(".") && p =~ /\.(eml|emlx|mbox)$/i
end.sort

exit 0 if email_files.empty?

shell_log_path = File.join(cwd, ".nb_shell_log")
email_parts_log_path = File.join(cwd, ".nb_email_parts")

HTML_ENTITIES_PT = {
  "nbsp" => " ", "aacute" => "á", "Aacute" => "Á", "agrave" => "à", "Agrave" => "À",
  "acirc" => "â", "Acirc" => "Â", "atilde" => "ã", "Atilde" => "Ã",
  "eacute" => "é", "Eacute" => "É", "ecirc" => "ê", "Ecirc" => "Ê",
  "iacute" => "í", "Iacute" => "Í", "oacute" => "ó", "Oacute" => "Ó",
  "ocirc" => "ô", "Ocirc" => "Ô", "otilde" => "õ", "Otilde" => "Õ",
  "uacute" => "ú", "Uacute" => "Ú", "ccedil" => "ç", "Ccedil" => "Ç",
  "ordm" => "º", "ordf" => "ª", "ndash" => "–", "mdash" => "—",
  "ldquo" => "“", "rdquo" => "”", "lsquo" => "‘", "rsquo" => "’", "bull" => "•"
}.freeze

def safe_to_utf8(str, charset = nil)
  return "".dup.force_encoding(Encoding::UTF_8) if str.nil?
  raw = str.to_s.dup.force_encoding(Encoding::BINARY)
  candidates = []
  if charset && !charset.to_s.strip.empty?
    cs = charset.to_s.strip.gsub(/["']/, "")
    cs = "Windows-1252" if cs =~ /^iso-?8859-?1$/i || cs =~ /^latin-?1$/i || cs =~ /^cp1252$/i
    cs = "UTF-8" if cs =~ /^utf-?8$/i
    candidates << cs
  end
  candidates << "UTF-8" << "Windows-1252" << "ISO-8859-1"
  candidates.uniq.each do |enc_name|
    begin
      enc = Encoding.find(enc_name)
      s = raw.dup.force_encoding(enc)
      if s.valid_encoding?
        out = s.encode(Encoding::UTF_8)
        return out.valid_encoding? ? out : out.scrub("?")
      end
    rescue StandardError
      next
    end
  end
  raw.encode(Encoding::UTF_8, Encoding::Windows_1252, invalid: :replace, undef: :replace, replace: "?").scrub("?")
end

def count_words(str)
  return 0 if str.nil? || str.empty?
  s = (str.encoding == Encoding::UTF_8 && str.valid_encoding?) ? str : safe_to_utf8(str)
  ws = s.split.size
  tok = s.scan(/[[:alnum:]]+/).size
  ws > tok ? ws : tok
end

def fmt_bytes(n)
  return "#{n} B" if n < 1024
  return format("%.1f KB", n / 1024.0) if n < 1024 * 1024
  format("%.2f MB", n / (1024.0 * 1024.0))
end

def decode_rfc2047(str)
  return "" if str.nil?
  s = safe_to_utf8(str).gsub(/\?=\s+=\?/, "?==?")
  out = s.gsub(/=\?([^?]+)\?([BQ])\?([^?]*)\?=/i) do
    cs = Regexp.last_match(1)
    enc_type = Regexp.last_match(2).upcase
    payload = Regexp.last_match(3)
    decoded = if enc_type == "B"
                Base64.decode64(payload.b)
              else
                payload.b.tr("_".b, " ".b).gsub(/=([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }
              end
    safe_to_utf8(decoded, cs)
  end
  safe_to_utf8(out)
end

def decode_qp_binary(bin_str)
  s = bin_str.to_s.b.gsub(/=\r?\n/n, "".b)
  s.gsub(/=([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }.b
end

def sanitize_filename(name, max_len = 110)
  n = safe_to_utf8(name)
  n = File.basename(n.tr("\\", "/")).strip
  n = n.gsub(/[\/:*?"<>|\r\n\t]+/, "_").gsub(/\s+/, " ").strip
  n = "anexo" if n.empty? || n == "." || n == ".."
  if n.length > max_len
    ext = File.extname(n)
    stem = File.basename(n, ext)
    keep = [max_len - ext.length, 1].max
    n = "#{stem[0, keep]}#{ext}"
  end
  safe_to_utf8(n)
end

def ext_from_mime(mime)
  case mime.to_s.downcase
  when "image/jpeg", "image/jpg" then ".jpg"
  when "image/png" then ".png"
  when "image/gif" then ".gif"
  when "image/webp" then ".webp"
  when "image/tiff" then ".tiff"
  when "image/bmp" then ".bmp"
  when "image/heic" then ".heic"
  when "application/pdf" then ".pdf"
  when "application/zip", "application/x-zip-compressed" then ".zip"
  when "text/csv" then ".csv"
  when "text/xml", "application/xml" then ".xml"
  when "text/vcard", "text/x-vcard" then ".vcf"
  else ""
  end
end

def parse_headers(header_block_raw)
  headers = Hash.new { |h, k| h[k] = [] }
  utf8_block = safe_to_utf8(header_block_raw)
  unfolded = utf8_block.gsub(/\r?\n[ \t]+/, " ")
  unfolded.split(/\r?\n/).each do |line|
    next unless line =~ /\A([A-Za-z0-9-]+)\s*:\s*(.*)\z/
    k = Regexp.last_match(1).downcase
    v = safe_to_utf8(Regexp.last_match(2).strip)
    headers[k] << v
  end
  headers
end

def extract_param(header_val, param_name)
  return nil if header_val.nil? || header_val.empty?
  hv = safe_to_utf8(header_val)

  # 1. RFC-2231 continuação: filename*0*=...; filename*1*=... ou filename*0=...
  segs = []
  hv.scan(/(?:^|;)\s*#{Regexp.escape(param_name)}\*(\d+)(\*?)\s*=\s*(?:"([^"]*)"|([^;\r\n]*))/i) do |idx, star, qv, uv|
    segs << [idx.to_i, star == "*", (qv || uv || "").strip]
  end
  unless segs.empty?
    segs.sort_by! { |x| x[0] }
    charset = nil
    combined = "".dup.force_encoding(Encoding::BINARY)
    segs.each_with_index do |(_, is_star, val), i|
      if is_star
        v = val.dup
        if i == 0 && v =~ /\A([^']*)'[^']*'(.*)\z/
          charset = Regexp.last_match(1)
          v = Regexp.last_match(2)
        end
        combined << v.b.gsub(/%([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }
      else
        combined << val.b
      end
    end
    return safe_to_utf8(combined, charset)
  end

  # 2. RFC-2231 simples: filename*=UTF-8''...
  if hv =~ /(?:^|;)\s*#{Regexp.escape(param_name)}\*\s*=\s*(?:"([^"]*)"|([^;\r\n]*))/i
    val = (Regexp.last_match(1) || Regexp.last_match(2) || "").strip
    if val =~ /\A([^']*)'[^']*'(.*)\z/
      cs = Regexp.last_match(1)
      raw = Regexp.last_match(2).b.gsub(/%([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }
      return safe_to_utf8(raw, cs)
    end
    return decode_rfc2047(val)
  end

  # 3. Padrão: filename="..." ou filename=...
  if hv =~ /(?:^|;)\s*#{Regexp.escape(param_name)}\s*=\s*(?:"([^"]*)"|([^;\r\n]*))/i
    val = (Regexp.last_match(1) || Regexp.last_match(2) || "").strip
    return decode_rfc2047(val)
  end
  nil
end

def html_to_text(html)
  s = safe_to_utf8(html).dup
  s.gsub!(/<head\b[^>]*>.*?<\/head>/im, " ")
  s.gsub!(/<style\b[^>]*>.*?<\/style>/im, " ")
  s.gsub!(/<script\b[^>]*>.*?<\/script>/im, " ")
  s.gsub!(/<!--.*?-->/m, " ")
  s.gsub!(/<(?:br|\/p|\/div|\/tr|\/li|\/h[1-6])\b[^>]*>/i, "\n")
  s.gsub!(/<td\b[^>]*>/i, " | ")
  s.gsub!(/<[^>]+>/, " ")
  s = CGI.unescapeHTML(s)
  s = s.scrub("") unless s.valid_encoding?
  s.gsub!(/&([A-Za-z]+);/) { HTML_ENTITIES_PT[Regexp.last_match(1)] || Regexp.last_match(0) }
  s.gsub!(/\u00A0/, " ")
  s.gsub!(/[ \t]+/, " ")
  s.gsub!(/ *\n */, "\n")
  s.gsub!(/\n{3,}/, "\n\n")
  safe_to_utf8(s.strip)
end

def split_header_body(raw_bin)
  b = raw_bin.to_s.b
  idx = b.index(/\r?\n\r?\n/n)
  return [b, "".b] unless idx
  sep_len = b[idx, 4].start_with?("\r\n\r\n".b) ? 4 : 2
  [b[0...idx].b, (b[(idx + sep_len)..-1] || "".b).b]
end

def walk_mime(raw_msg_bin, ctx)
  hdr_raw, body_raw = split_header_body(raw_msg_bin)
  headers = parse_headers(hdr_raw)
  ct_full = headers["content-type"].first || "text/plain; charset=UTF-8"
  ct_main = ct_full.split(";").first.to_s.strip.downcase
  cd_full = headers["content-disposition"].first || ""
  cd_main = cd_full.split(";").first.to_s.strip.downcase
  cte = (headers["content-transfer-encoding"].first || "").strip.downcase
  cid = safe_to_utf8((headers["content-id"].first || "").gsub(/[<>]/, "").strip)
  charset = extract_param(ct_full, "charset")

  if ct_main.start_with?("multipart/")
    boundary = extract_param(ct_full, "boundary")
    if boundary && !boundary.empty?
      b_pat = Regexp.new("(?:\r?\n|\\A)--#{Regexp.escape(boundary.b)}(?:--)?[ \t]*(?:\r?\n|\\z)".b)
      parts = body_raw.b.split(b_pat)
      parts[1..-1].to_a.each do |part|
        next if part.nil?
        stripped = part.b.strip
        next if stripped.empty? || stripped == "--".b
        walk_mime(part.b, ctx)
      end
      return
    end
  end

  # Decodifica payload binário da folha MIME
  decoded_bytes = case cte
                  when "base64"
                    Base64.decode64(body_raw.b).b
                  when "quoted-printable"
                    decode_qp_binary(body_raw.b)
                  else
                    body_raw.b
                  end

  if ct_main == "message/rfc822"
    sub_hdr_raw, = split_header_body(decoded_bytes)
    sub_h = parse_headers(sub_hdr_raw)
    sub_subj = decode_rfc2047(sub_h["subject"].first || "(sem assunto)")
    sub_from = decode_rfc2047(sub_h["from"].first || "")
    sub_date = decode_rfc2047(sub_h["date"].first || "")
    ctx[:plain] << "\n--- [E-MAIL ENCAMINHADO ANEXO: #{sub_subj} | De: #{sub_from} | Data: #{sub_date}] ---\n"
    walk_mime(decoded_bytes, ctx)
    return
  end

  filename = extract_param(cd_full, "filename") || extract_param(ct_full, "name")
  is_image = ct_main.start_with?("image/")
  is_text = (ct_main == "text/plain" || ct_main == "text/html")

  is_attachment = (cd_main == "attachment") ||
                  (!filename.nil? && !filename.empty? && !is_text) ||
                  (!is_text && !ct_main.empty? && ct_main != "application/pgp-signature" && ct_main != "application/pkcs7-signature")

  if is_attachment || (is_image && decoded_bytes.bytesize > 0)
    is_inline = is_image && (cd_main == "inline" || (!cid.empty? && cd_main != "attachment"))
    if filename.nil? || filename.strip.empty?
      ext = ext_from_mime(ct_main)
      ctx[:anon_idx] += 1
      filename = is_inline ? "imagem_embutida_#{ctx[:anon_idx]}#{ext}" : "anexo_#{ctx[:anon_idx]}#{ext}"
    end
    rec = {
      name: safe_to_utf8(filename),
      mime: ct_main,
      bytes: decoded_bytes.b,
      size: decoded_bytes.bytesize,
      cid: cid,
      inline: is_inline
    }
    if is_inline
      ctx[:inline] << rec
    else
      ctx[:attachments] << rec
    end
    return
  end

  if ct_main == "text/plain"
    txt = safe_to_utf8(decoded_bytes, charset).strip
    ctx[:plain] << txt unless txt.empty?
  elsif ct_main == "text/html"
    txt = html_to_text(safe_to_utf8(decoded_bytes, charset))
    ctx[:html] << txt unless txt.empty?
  end
end

def read_messages_from_file(fpath)
  ext = File.extname(fpath).downcase
  raw = File.binread(fpath).b
  if ext == ".emlx"
    nl = raw.index("\n".b)
    if nl
      byte_len = raw[0...nl].strip.to_i
      if byte_len > 0 && (nl + 1 + byte_len) <= raw.bytesize
        return [raw[(nl + 1), byte_len].b]
      end
    end
    plist_idx = raw.index("<?xml version=".b)
    body = nl ? raw[(nl + 1)..-1].b : raw
    body = body[0...plist_idx].b if plist_idx
    return [body]
  elsif ext == ".mbox"
    norm = raw.gsub("\r\n".b, "\n".b)
    chunks = norm.split(/(?:\A|\n)From [^\n]*\n/n)
    msgs = chunks.reject { |c| c.nil? || c.strip.empty? }.map { |c| c.gsub(/^>From /n, "From ".b).b }
    return msgs.empty? ? [raw] : msgs
  else
    [raw]
  end
end

# 1. Pré-indexa SHA-256 de todos os ficheiros não-email já presentes em $temp (evita duplicar anexos soltos)
existing_hashes = {}
Dir.glob(File.join(cwd, "*")).each do |p|
  next unless File.file?(p)
  bn = File.basename(p)
  next if bn.start_with?(".") || bn =~ /\.(eml|emlx|mbox)$/i
  begin
    existing_hashes[Digest::SHA256.file(p).hexdigest] = safe_to_utf8(bn)
  rescue StandardError
    next
  end
end

# 2. Processa todos os .eml / .emlx / .mbox (deduplicando e-mails repetidos por Message-ID)
parsed_emails = []
seen_message_ids = {}
shell_log_lines = []
total_att_extracted = 0
total_att_dedup = 0
total_inline_extracted = 0
total_inline_dedup = 0
total_email_dedup = 0
msg_counter = 0

email_files.each do |fpath|
  src_name = safe_to_utf8(File.basename(fpath))
  begin
    raw_msgs = read_messages_from_file(fpath)
    raw_msgs.each_with_index do |raw_msg, sub_idx|
      hdr_raw, = split_header_body(raw_msg)
      headers = parse_headers(hdr_raw)

      msg_id_raw = decode_rfc2047(headers["message-id"].first || "").strip.gsub(/\A<|>\z/, "")
      if !msg_id_raw.empty? && seen_message_ids.key?(msg_id_raw)
        total_email_dedup += 1
        shell_log_lines << "[EMAIL DUPLICADO] #{src_name} -> mesmo Message-ID de #{seen_message_ids[msg_id_raw]} (ignorado)"
        next
      end
      seen_message_ids[msg_id_raw] = src_name unless msg_id_raw.empty?

      msg_counter += 1

      subj = decode_rfc2047(headers["subject"].first || "(sem assunto)").strip
      from_h = decode_rfc2047(headers["from"].first || "").strip
      to_h = decode_rfc2047(headers["to"].join(", ")).strip
      cc_h = decode_rfc2047(headers["cc"].join(", ")).strip
      date_h = decode_rfc2047(headers["date"].first || "").strip
      acct_h = decode_rfc2047(headers["x-export-account"].first || "").strip
      mbox_h = decode_rfc2047(headers["x-export-mailbox"].first || "").strip
      mailapp_atts_h = decode_rfc2047(headers["x-export-mailapp-attachments"].first || "").strip

      parsed_time = begin
                      date_h.empty? ? nil : Time.parse(date_h)
                    rescue StandardError
                      nil
                    end
      yyyymmdd = parsed_time ? parsed_time.strftime("%Y%m%d") : "00000000"
      sort_key = parsed_time ? parsed_time.to_i : 0

      ctx = { plain: [], html: [], attachments: [], inline: [], anon_idx: 0 }
      walk_mime(raw_msg, ctx)

      body_text = if !ctx[:plain].empty?
                    safe_to_utf8(ctx[:plain].join("\n\n"))
                  elsif !ctx[:html].empty?
                    safe_to_utf8(ctx[:html].join("\n\n"))
                  else
                    "[Sem corpo textual legível]"
                  end

      seq_tag = format("%04d", msg_counter)

      # Extrai anexos e imagens embutidas com deduplicação SHA-256
      att_md_lines = []
      ctx[:attachments].each do |att|
        next if att[:size] <= 0
        sha = Digest::SHA256.hexdigest(att[:bytes])
        att_display = safe_to_utf8(att[:name])
        if existing_hashes.key?(sha)
          total_att_dedup += 1
          att_md_lines << "  - `#{att_display}` (#{fmt_bytes(att[:size])} | idêntico a `#{existing_hashes[sha]}` — já incluído no OCR/visual)"
        else
          clean_att = sanitize_filename(att_display)
          out_name = "Email_#{yyyymmdd}_#{seq_tag}__#{clean_att}"
          out_path = File.join(cwd, out_name)
          if File.exist?(out_path)
            ext = File.extname(clean_att)
            stem = File.basename(clean_att, ext)
            out_name = "Email_#{yyyymmdd}_#{seq_tag}_#{sha[0, 6]}__#{stem}#{ext}"
            out_path = File.join(cwd, out_name)
          end
          File.binwrite(out_path, att[:bytes])
          existing_hashes[sha] = out_name
          total_att_extracted += 1
          att_md_lines << "  - `#{att_display}` (#{fmt_bytes(att[:size])} | extraído como `#{out_name}`)"
        end
      end

      inline_md_lines = []
      ctx[:inline].each do |img|
        next if img[:size] <= 0
        sha = Digest::SHA256.hexdigest(img[:bytes])
        img_display = safe_to_utf8(img[:name])
        cid_info = img[:cid].empty? ? "" : " | Content-ID: `#{img[:cid]}`"
        if existing_hashes.key?(sha)
          total_inline_dedup += 1
          inline_md_lines << "  - `#{img_display}` (#{fmt_bytes(img[:size])}#{cid_info} | idêntico a `#{existing_hashes[sha]}` — já incluído no OCR/visual)"
        else
          clean_img = sanitize_filename(img_display)
          out_name = "Email_#{yyyymmdd}_#{seq_tag}_inline__#{clean_img}"
          out_path = File.join(cwd, out_name)
          if File.exist?(out_path)
            ext = File.extname(clean_img)
            stem = File.basename(clean_img, ext)
            out_name = "Email_#{yyyymmdd}_#{seq_tag}_inline_#{sha[0, 6]}__#{stem}#{ext}"
            out_path = File.join(cwd, out_name)
          end
          File.binwrite(out_path, img[:bytes])
          existing_hashes[sha] = out_name
          total_inline_extracted += 1
          inline_md_lines << "  - `#{img_display}` (#{fmt_bytes(img[:size])}#{cid_info} | extraído como `#{out_name}`)"
        end
      end

      meta_lines = []
      meta_lines << "- **Ficheiro fonte:** `#{src_name}`#{raw_msgs.size > 1 ? " (msg #{sub_idx + 1}/#{raw_msgs.size})" : ""}"
      meta_lines << "- **Conta / Caixa:** #{[acct_h, mbox_h].reject(&:empty?).join(" / ")}" unless acct_h.empty? && mbox_h.empty?
      meta_lines << "- **De:** #{from_h}" unless from_h.empty?
      meta_lines << "- **Para:** #{to_h}" unless to_h.empty?
      meta_lines << "- **Cc:** #{cc_h}" unless cc_h.empty?
      meta_lines << "- **Data:** #{date_h}" unless date_h.empty?

      if !att_md_lines.empty?
        meta_lines << "- **Anexos (#{att_md_lines.size}):**\n#{att_md_lines.join("\n")}"
      elsif !mailapp_atts_h.empty?
        meta_lines << "- **Anexos (metadado Apple Mail):** #{mailapp_atts_h}"
      else
        meta_lines << "- **Anexos:** Nenhum"
      end

      unless inline_md_lines.empty?
        meta_lines << "- **Imagens embutidas no corpo (#{inline_md_lines.size}):**\n#{inline_md_lines.join("\n")}"
      end

      date_label = parsed_time ? parsed_time.strftime("%Y-%m-%d %H:%M") : (date_h.empty? ? "sem-data" : date_h)
      block = safe_to_utf8(<<~MD)
        ## E-MAIL ##{seq_tag} — #{date_label} | #{subj}
        #{meta_lines.join("\n")}

        ### CORPO DA MENSAGEM
        #{body_text}
      MD

      parsed_emails << {
        sort_key: sort_key,
        src: src_name,
        subj: subj,
        block: block.rstrip
      }

      shell_log_lines << "[EMAIL OK] #{src_name}#{raw_msgs.size > 1 ? "##{sub_idx + 1}" : ""} | #{date_label} | #{subj[0, 60]} -> #{body_text.length} chars | Anexos: #{ctx[:attachments].size} | Imagens inline: #{ctx[:inline].size}"
    end
    File.delete(fpath)
  rescue StandardError => e
    shell_log_lines << "[EMAIL FALHA] #{src_name} -> #{safe_to_utf8(e.message)}"
    File.delete(fpath) if File.exist?(fpath)
  end
end

# 3. Ordena cronologicamente e grava 04_Emails_OCR_<sufixo>_Parte_XX.md com teto conservador de 400k palavras
parsed_emails.sort_by! { |e| [e[:sort_key], e[:src]] }

chunks = []
cur_blocks = []
cur_w = 0

parsed_emails.each do |em|
  w = count_words(em[:block])
  if !cur_blocks.empty? && (cur_w + w) > max_words
    chunks << { text: cur_blocks.join("\n\n---\n\n") + "\n", words: cur_w }
    cur_blocks = []
    cur_w = 0
  end
  cur_blocks << em[:block]
  cur_w += w
end
chunks << { text: cur_blocks.join("\n\n---\n\n") + "\n", words: cur_w } unless cur_blocks.empty?

part_summary = []
chunks.each_with_index do |ch, idx|
  out_name = format("04_Emails_OCR%s_Parte_%02d.md", suffix, idx + 1)
  out_path = File.join(out_dir, out_name)
  File.write(out_path, ch[:text], encoding: "UTF-8")
  part_summary << "#{out_name}: ~#{ch[:words]} palavras"
end

shell_log_lines << "[EMAIL RESUMO] #{parsed_emails.size} e-mails únicos processados (duplicados por Message-ID: #{total_email_dedup}) -> #{chunks.size} parte(s) .md | Anexos extraídos: #{total_att_extracted} (deduplicados SHA-256: #{total_att_dedup}) | Imagens inline extraídas: #{total_inline_extracted} (deduplicadas SHA-256: #{total_inline_dedup})"

File.open(shell_log_path, "a", encoding: "UTF-8") do |f|
  shell_log_lines.each { |l| f.puts(safe_to_utf8(l)) }
end

File.open(email_parts_log_path, "a", encoding: "UTF-8") do |f|
  part_summary.each { |l| f.puts(safe_to_utf8(l)) }
end
