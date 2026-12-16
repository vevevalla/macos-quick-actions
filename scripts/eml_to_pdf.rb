#!/usr/bin/env ruby
# frozen_string_literal: true

# Converte todos os .eml dentro de uma pasta (recursivamente) em PDFs A4 legíveis ao lado de cada .eml.
# - Preserva os .eml originais intactos
# - Renderiza cabeçalhos completos (De/Para/Cc/Data/Assunto/Conta/Lista de Anexos) + corpo HTML/texto + imagens inline (CID)
# - Deduplica por SHA-256 para renderizar cada e-mail único apenas 1 vez (super rápido)
# - Usa Google Chrome headless (--print-to-pdf) com fallback automático para cupsfilter
#
# Uso: /usr/bin/ruby ~/eml_to_pdf.rb <pasta_alvo>

require "base64"
require "cgi"
require "digest"
require "fileutils"
require "open3"
require "tmpdir"

Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

target_dir = ARGV[0]
abort "Uso: eml_to_pdf.rb <pasta_alvo>" unless target_dir && File.directory?(target_dir)

CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HAS_CHROME = File.executable?(CHROME_BIN)

def safe_to_utf8(str, charset = nil)
  return "".dup.force_encoding(Encoding::UTF_8) if str.nil?
  raw = str.to_s.dup.force_encoding(Encoding::BINARY)
  cands = []
  if charset && !charset.to_s.strip.empty?
    cs = charset.to_s.strip.gsub(/["']/, "")
    cs = "Windows-1252" if cs =~ /^iso-?8859-?1$/i || cs =~ /^latin-?1$/i || cs =~ /^cp1252$/i
    cs = "UTF-8" if cs =~ /^utf-?8$/i
    cands << cs
  end
  cands << "UTF-8" << "Windows-1252" << "ISO-8859-1"
  cands.uniq.each do |enc_name|
    begin
      s = raw.dup.force_encoding(Encoding.find(enc_name))
      return s.encode(Encoding::UTF_8).scrub("?") if s.valid_encoding?
    rescue StandardError
      next
    end
  end
  raw.encode(Encoding::UTF_8, Encoding::Windows_1252, invalid: :replace, undef: :replace, replace: "?").scrub("?")
end

def decode_rfc2047(str)
  return "" if str.nil?
  s = safe_to_utf8(str).gsub(/\?=\s+=\?/, "?==?")
  out = s.gsub(/=\?([^?]+)\?([BQ])\?([^?]*)\?=/i) do
    cs, enc_t, payload = Regexp.last_match(1), Regexp.last_match(2).upcase, Regexp.last_match(3)
    dec = enc_t == "B" ? Base64.decode64(payload.b) : payload.b.tr("_".b, " ".b).gsub(/=([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }
    safe_to_utf8(dec, cs)
  end
  safe_to_utf8(out)
end

def decode_qp_bin(bin_str)
  bin_str.to_s.b.gsub(/=\r?\n/n, "".b).gsub(/=([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }.b
end

def extract_param(hv, pname)
  return nil if hv.nil? || hv.empty?
  hv = safe_to_utf8(hv)
  segs = []
  hv.scan(/(?:^|;)\s*#{Regexp.escape(pname)}\*(\d+)(\*?)\s*=\s*(?:"([^"]*)"|([^;\r\n]*))/i) do |idx, star, qv, uv|
    segs << [idx.to_i, star == "*", (qv || uv || "").strip]
  end
  unless segs.empty?
    segs.sort_by! { |x| x[0] }
    cs = nil
    comb = "".b
    segs.each_with_index do |(_, is_star, val), i|
      if is_star
        v = val.dup
        if i == 0 && v =~ /\A([^']*)'[^']*'(.*)\z/
          cs = Regexp.last_match(1)
          v = Regexp.last_match(2)
        end
        comb << v.b.gsub(/%([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }
      else
        comb << val.b
      end
    end
    return safe_to_utf8(comb, cs)
  end
  if hv =~ /(?:^|;)\s*#{Regexp.escape(pname)}\*\s*=\s*(?:"([^"]*)"|([^;\r\n]*))/i
    val = (Regexp.last_match(1) || Regexp.last_match(2) || "").strip
    if val =~ /\A([^']*)'[^']*'(.*)\z/
      return safe_to_utf8(Regexp.last_match(2).b.gsub(/%([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }, Regexp.last_match(1))
    end
    return decode_rfc2047(val)
  end
  if hv =~ /(?:^|;)\s*#{Regexp.escape(pname)}\s*=\s*(?:"([^"]*)"|([^;\r\n]*))/i
    return decode_rfc2047((Regexp.last_match(1) || Regexp.last_match(2) || "").strip)
  end
  nil
end

def split_hb(raw_bin)
  b = raw_bin.to_s.b
  idx = b.index(/\r?\n\r?\n/n)
  return [b, "".b] unless idx
  sep = b[idx, 4].start_with?("\r\n\r\n".b) ? 4 : 2
  [b[0...idx].b, (b[(idx + sep)..-1] || "".b).b]
end

def parse_hdrs(raw_bin)
  h = Hash.new { |hh, k| hh[k] = [] }
  safe_to_utf8(raw_bin).gsub(/\r?\n[ \t]+/, " ").split(/\r?\n/).each do |l|
    h[Regexp.last_match(1).downcase] << Regexp.last_match(2).strip if l =~ /\A([A-Za-z0-9-]+)\s*:\s*(.*)\z/
  end
  h
end

def fmt_bytes(n)
  return "#{n} B" if n < 1024
  return format("%.1f KB", n / 1024.0) if n < 1024 * 1024
  format("%.2f MB", n / (1024.0 * 1024.0))
end

def h_esc(str)
  CGI.escapeHTML(safe_to_utf8(str))
end

def parse_eml_for_render(eml_path)
  raw_bin = File.binread(eml_path).b
  hdr_raw, = split_hb(raw_bin)
  top_h = parse_hdrs(hdr_raw)

  ctx = { plain: [], html: [], atts: [], inline: [], cid_map: {} }

  walk = lambda do |msg_bin|
    hr, br = split_hb(msg_bin)
    hdrs = parse_hdrs(hr)
    ct = hdrs["content-type"].first || "text/plain; charset=UTF-8"
    ct_main = ct.split(";").first.to_s.strip.downcase
    cd = hdrs["content-disposition"].first || ""
    cd_main = cd.split(";").first.to_s.strip.downcase
    cte = (hdrs["content-transfer-encoding"].first || "").strip.downcase
    cid = safe_to_utf8((hdrs["content-id"].first || "").gsub(/[<>]/, "").strip)
    charset = extract_param(ct, "charset")

    if ct_main.start_with?("multipart/")
      bnd = extract_param(ct, "boundary")
      if bnd && !bnd.empty?
        pat = Regexp.new("(?:\r?\n|\\A)--#{Regexp.escape(bnd.b)}(?:--)?[ \t]*(?:\r?\n|\\z)".b)
        br.b.split(pat)[1..-1].to_a.each do |p|
          next if p.nil? || p.b.strip.empty? || p.b.strip == "--".b
          walk.call(p.b)
        end
        return
      end
    end

    dec = case cte
          when "base64" then Base64.decode64(br.b).b
          when "quoted-printable" then decode_qp_bin(br.b)
          else br.b
          end

    if ct_main == "message/rfc822"
      sub_hr, = split_hb(dec)
      sub_h = parse_hdrs(sub_hr)
      sub_subj = decode_rfc2047(sub_h["subject"].first || "(sem assunto)")
      sub_from = decode_rfc2047(sub_h["from"].first || "")
      sub_date = decode_rfc2047(sub_h["date"].first || "")
      ctx[:plain] << "\n--- [E-mail encaminhado anexo: #{sub_subj} | De: #{sub_from} | Data: #{sub_date}] ---\n"
      ctx[:html] << "<hr><p><strong>[E-mail encaminhado anexo: #{h_esc(sub_subj)} | De: #{h_esc(sub_from)} | Data: #{h_esc(sub_date)}]</strong></p>"
      walk.call(dec)
      return
    end

    fn = extract_param(cd, "filename") || extract_param(ct, "name")
    is_img = ct_main.start_with?("image/")
    is_txt = (ct_main == "text/plain" || ct_main == "text/html")
    is_att = (cd_main == "attachment") || (!fn.nil? && !fn.empty? && !is_txt) || (!is_txt && !ct_main.empty? && ct_main != "application/pgp-signature" && ct_main != "application/pkcs7-signature")

    if is_att || (is_img && dec.bytesize > 0)
      is_inline = is_img && (cd_main == "inline" || (!cid.empty? && cd_main != "attachment"))
      name = (fn && !fn.empty?) ? safe_to_utf8(fn) : (is_inline ? "imagem_embutida" : "anexo")
      if is_img && dec.bytesize > 0 && dec.bytesize <= 8 * 1024 * 1024
        data_uri = "data:#{ct_main};base64,#{Base64.strict_encode64(dec)}"
        ctx[:cid_map][cid] = data_uri unless cid.empty?
        ctx[:cid_map][name] = data_uri
      end
      if is_inline
        ctx[:inline] << { name: name, size: dec.bytesize }
      else
        ctx[:atts] << { name: name, size: dec.bytesize }
      end
      return
    end

    if ct_main == "text/plain"
      t = safe_to_utf8(dec, charset).strip
      ctx[:plain] << t unless t.empty?
    elsif ct_main == "text/html"
      t = safe_to_utf8(dec, charset).strip
      ctx[:html] << t unless t.empty?
    end
  end

  walk.call(raw_bin)

  {
    src_name: safe_to_utf8(File.basename(eml_path)),
    subject: decode_rfc2047(top_h["subject"].first || "(sem assunto)").strip,
    from: decode_rfc2047(top_h["from"].first || "").strip,
    to: decode_rfc2047(top_h["to"].join(", ")).strip,
    cc: decode_rfc2047(top_h["cc"].join(", ")).strip,
    date: decode_rfc2047(top_h["date"].first || "").strip,
    account: decode_rfc2047(top_h["x-export-account"].first || "").strip,
    mailbox: decode_rfc2047(top_h["x-export-mailbox"].first || "").strip,
    mailapp_atts: decode_rfc2047(top_h["x-export-mailapp-attachments"].first || "").strip,
    atts: ctx[:atts],
    inline: ctx[:inline],
    cid_map: ctx[:cid_map],
    html: ctx[:html],
    plain: ctx[:plain]
  }
end

def build_html(data)
  body_html = if !data[:html].empty?
                h = data[:html].join("<hr>")
                # Remove scripts e extrai apenas conteúdo interno de <body> se presente
                h = h.gsub(/<script\b[^>]*>.*?<\/script>/im, "")
                h = h.gsub(/<style\b[^>]*>.*?<\/style>/im, "")
                if h =~ /<body\b[^>]*>(.*)<\/body>/im
                  h = Regexp.last_match(1)
                end
                # Substitui imagens inline cid:... por data: URI (renderiza comprovantes colados no PDF!)
                h = h.gsub(/src=["']cid:([^"']+)["']/i) do
                  key = Regexp.last_match(1).strip
                  uri = data[:cid_map][key] || data[:cid_map][key.split("@").first]
                  uri ? %(src="#{uri}") : %(src="")
                end
                # Remove imagens remotas http(s):// para evitar travamento/timeout offline no headless Chrome
                h = h.gsub(/<img\b[^>]*src=["']https?:\/\/[^"']+["'][^>]*>/i, "")
                h
              elsif !data[:plain].empty?
                %(<pre class="plain">#{h_esc(data[:plain].join("\n\n"))}</pre>)
              else
                %(<p><em>[Sem corpo textual]</em></p>)
              end

  att_html = if !data[:atts].empty?
               items = data[:atts].map { |a| "<li><code>#{h_esc(a[:name])}</code> (#{fmt_bytes(a[:size])})</li>" }.join
               "<ul>#{items}</ul>"
             elsif !data[:mailapp_atts].empty?
               "<span>#{h_esc(data[:mailapp_atts])}</span>"
             else
               "<span>Nenhum</span>"
             end

  acct_row = (!data[:account].empty? || !data[:mailbox].empty?) ?
    "<tr><th>Conta / Caixa:</th><td>#{h_esc([data[:account], data[:mailbox]].reject(&:empty?).join(" / "))}</td></tr>" : ""
  cc_row = !data[:cc].empty? ? "<tr><th>Cc:</th><td>#{h_esc(data[:cc])}</td></tr>" : ""

  <<~HTML
    <!DOCTYPE html>
    <html lang="pt-BR">
    <head>
      <meta charset="UTF-8">
      <title>#{h_esc(data[:subject])}</title>
      <style>
        @page { size: A4; margin: 12mm 14mm; }
        body { font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif; font-size: 11px; line-height: 1.45; color: #1e293b; margin: 0; padding: 0; }
        .hdr-box { border: 1px solid #cbd5e1; border-top: 4px solid #1e3a5f; border-radius: 4px; background: #f8fafc; padding: 10px 14px; margin-bottom: 14px; }
        .hdr-title { font-size: 14px; font-weight: 700; color: #0f172a; margin: 0 0 8px 0; word-break: break-word; }
        .meta { width: 100%; border-collapse: collapse; font-size: 10.5px; }
        .meta th { text-align: left; vertical-align: top; color: #475569; width: 115px; padding: 2px 6px 2px 0; font-weight: 600; white-space: nowrap; }
        .meta td { vertical-align: top; padding: 2px 0; word-break: break-word; }
        .meta ul { margin: 2px 0 0 16px; padding: 0; }
        .meta li { margin: 1px 0; }
        code { font-family: Menlo, Consolas, monospace; font-size: 9.8px; background: #eef2f7; padding: 1px 4px; border-radius: 3px; }
        .body-box { word-break: break-word; overflow-wrap: anywhere; }
        .body-box img { max-width: 100% !important; height: auto !important; display: block; margin: 6px 0; }
        .body-box table { max-width: 100% !important; border-collapse: collapse; }
        pre.plain { white-space: pre-wrap; word-wrap: break-word; font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif; font-size: 11px; line-height: 1.5; margin: 0; }
      </style>
    </head>
    <body>
      <div class="hdr-box">
        <div class="hdr-title">#{h_esc(data[:subject])}</div>
        <table class="meta">
          <tr><th>De:</th><td>#{h_esc(data[:from])}</td></tr>
          <tr><th>Para:</th><td>#{h_esc(data[:to])}</td></tr>
          #{cc_row}
          <tr><th>Data:</th><td>#{h_esc(data[:date])}</td></tr>
          #{acct_row}
          <tr><th>Ficheiro .eml:</th><td><code>#{h_esc(data[:src_name])}</code></td></tr>
          <tr><th>Anexos (#{data[:atts].size}):</th><td>#{att_html}</td></tr>
        </table>
      </div>
      <div class="body-box">
        #{body_html}
      </div>
    </body>
    </html>
  HTML
end

def render_html_to_pdf(html_path, pdf_path, user_data_dir)
  if HAS_CHROME
    cmd = [
      CHROME_BIN,
      "--headless=new",
      "--disable-gpu",
      "--no-first-run",
      "--no-default-browser-check",
      "--user-data-dir=#{user_data_dir}",
      "--no-pdf-header-footer",
      "--print-to-pdf=#{pdf_path}",
      "file://#{html_path}"
    ]
    _, _, st = Open3.capture3(*cmd)
    return true if st.success? && File.file?(pdf_path) && File.size(pdf_path) > 500
  end
  # Fallback nativo macOS (cupsfilter)
  out, st = Open3.capture2("/usr/sbin/cupsfilter", "-m", "application/pdf", html_path)
  if st.success? && !out.empty?
    File.binwrite(pdf_path, out)
    return true
  end
  false
end

emls = Dir.glob(File.join(target_dir, "**", "*.eml")).sort
if emls.empty?
  puts "EML_TO_PDF_OK 0/0 (nenhum .eml encontrado)"
  exit 0
end

# Agrupa por SHA-256 para renderizar cada e-mail único apenas 1 vez
groups = Hash.new { |h, k| h[k] = [] }
emls.each do |ep|
  sha = Digest::SHA256.file(ep).hexdigest
  groups[sha] << ep
end

ok_files = 0
err_files = 0

qa_status_file = ENV["QA_STATUS_FILE"]
qa_alvo = ENV["QA_ALVO"] || File.basename(target_dir)
qa_start = ENV["QA_START_TS"] || Time.now.strftime("%Y-%m-%d %H:%M:%S")
total_groups = [groups.size, 1].max

Dir.mktmpdir("eml2pdf_") do |tmpdir|
  chrome_profile = File.join(tmpdir, "chrome_prof")
  FileUtils.mkdir_p(chrome_profile)

  groups.each_with_index do |(sha, paths), idx|
    first_eml = paths.first
    if qa_status_file && !qa_status_file.empty?
      pct = format("%.1f", 35.0 + (45.0 * idx / total_groups))
      st_txt = "quick_action: 5. Organizar por Relatório\nalvo: #{qa_alvo}\npid: #{Process.pid}\ninicio: #{qa_start}\natualizado: #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}\nprogresso: #{pct}%\netapa: Convertendo e-mails para PDF (#{idx + 1}/#{groups.size})\ndetalhe: #{File.basename(first_eml)}\n"
      begin
        File.write("#{qa_status_file}.tmp", st_txt, encoding: "UTF-8")
        File.rename("#{qa_status_file}.tmp", qa_status_file)
      rescue StandardError
      end
    end
    html_path = File.join(tmpdir, "mail_#{idx}.html")
    tmp_pdf = File.join(tmpdir, "mail_#{idx}.pdf")
    begin
      data = parse_eml_for_render(first_eml)
      File.write(html_path, build_html(data), encoding: "UTF-8")
      if render_html_to_pdf(html_path, tmp_pdf, chrome_profile)
        paths.each do |ep|
          dest_pdf = ep.sub(/\.eml\z/i, ".pdf")
          FileUtils.cp(tmp_pdf, dest_pdf)
          ok_files += 1
        end
      else
        err_files += paths.size
      end
    rescue StandardError => e
      warn "Erro ao converter #{File.basename(first_eml)}: #{e.message}"
      err_files += paths.size
    end
  end
end

# Atualiza 00_Indice_Mestre_*.md na pasta alvo para refletir os .pdf gerados ao lado de cada .eml
Dir.glob(File.join(target_dir, "00_Indice_Mestre*.md")).each do |idx_path|
  txt = File.read(idx_path, encoding: "UTF-8")
  unless txt.include?("cópia em `.pdf`")
    txt.sub!(/(- \*\*Nota:\*\* [^\n]+)/, '\1 Cada `.eml` possui também uma cópia em `.pdf` (A4 pesquisável) na mesma pasta.')
  end
  txt = txt.gsub(/(EML (?:Envio|Confirmação) \(`[^`]+\.eml`\))(?! \+ `\.pdf`)/, '\1 + `.pdf`')
  File.write(idx_path, txt, encoding: "UTF-8")
end

puts "EML_TO_PDF_OK #{ok_files}/#{emls.size} (unicos renderizados: #{groups.size}, erros: #{err_files})"
