#!/usr/bin/env ruby
# frozen_string_literal: true

# Organizador universal de arquivos a partir de um relatório/lista (PDF/MD/TXT/CSV/DOCX)
# Uso: ruby organizar_por_relatorio.rb <arquivo_relatorio> <texto_extraido_path> <pasta_mae> [pasta_saida_override]

require "base64"
require "fileutils"
require "json"
require "open3"
require "time"
require "tmpdir"

Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

# Carrega configuração opcional externa (config.json) para empresas, remetente e canais WhatsApp.
# Copie config.example.json para config.json (ou defina QA_ORGANIZER_CONFIG=/caminho/config.json).
def load_organizer_config
  candidates = [
    ENV["QA_ORGANIZER_CONFIG"],
    File.expand_path("~/.quick_actions_organizer.json"),
    File.expand_path("../config.json", __dir__)
  ].compact.reject(&:empty?)

  cfg_path = candidates.find { |p| File.file?(p) }
  raw = cfg_path ? JSON.parse(File.read(cfg_path, encoding: "UTF-8")) : {}

  owner_pattern = raw["owner_email_regex"].to_s.strip
  owner_re = owner_pattern.empty? ? /\b(owner@example\.com)\b/i : Regexp.new(owner_pattern, Regexp::IGNORECASE)

  companies = Array(raw["companies"]).map do |c|
    {
      folder: c["folder"].to_s,
      label: c["label"].to_s,
      regex: Regexp.new(c["match_regex"].to_s, Regexp::IGNORECASE),
      att_regex: c["attachment_hint_regex"].to_s.empty? ? nil : Regexp.new(c["attachment_hint_regex"].to_s, Regexp::IGNORECASE)
    }
  end

  if companies.empty?
    companies = [
      { folder: "01_Company_A", label: "Company_A", regex: /\bCompany_A\b/i, att_regex: nil },
      { folder: "02_Company_B", label: "Company_B", regex: /\bCompany_B\b/i, att_regex: nil },
      { folder: "03_Personal_PF", label: "Personal_PF", regex: /\bPersonal\s*\(PF\)|\bPF\b/i, att_regex: nil }
    ]
  end

  wa_channels = Array(raw["whatsapp_channels"]).map do |w|
    {
      scope_regex: Regexp.new(w["scope_regex"].to_s, Regexp::IGNORECASE),
      filename_regex: Regexp.new(w["filename_regex"].to_s, Regexp::IGNORECASE)
    }
  end

  { owner_re: owner_re, companies: companies, wa_channels: wa_channels }
rescue StandardError => e
  warn "Aviso: falha ao ler config.json (#{e.message}); usando configuração genérica."
  {
    owner_re: /\b(owner@example\.com)\b/i,
    companies: [
      { folder: "01_Company_A", label: "Company_A", regex: /\bCompany_A\b/i, att_regex: nil },
      { folder: "02_Company_B", label: "Company_B", regex: /\bCompany_B\b/i, att_regex: nil },
      { folder: "03_Personal_PF", label: "Personal_PF", regex: /\bPersonal\s*\(PF\)|\bPF\b/i, att_regex: nil }
    ],
    wa_channels: []
  }
end

ORGANIZER_CFG = load_organizer_config
OWNER_EMAIL_RE = ORGANIZER_CFG[:owner_re]
COMPANIES_CONFIG = ORGANIZER_CFG[:companies]
COMPANIES_BY_LABEL = COMPANIES_CONFIG.each_with_object({}) { |c, h| h[c[:label]] = c }
WHATSAPP_CHANNELS = ORGANIZER_CFG[:wa_channels]
COMPANY_LABELS_PATTERN = COMPANIES_CONFIG.map { |c| Regexp.escape(c[:label]) }.join("|")
ACCOUNT_COL_RE = /\bConta\s+(?:#{COMPANY_LABELS_PATTERN})\b|p\/\s*(?:#{COMPANY_LABELS_PATTERN})\b/i
COMPANY_PREFIX_RE = /\A((?:#{COMPANY_LABELS_PATTERN}|Personal\s*\(PF\))\s*[—–-]\s*[^\n]{3,40})/i
COMPANY_TITLE_RE = /\A((?:#{COMPANY_LABELS_PATTERN}|Personal\s*\(PF\))\s*[—–-]\s*(?:\d{2}\/\d{4}|\d{2}\/\d{2}\s*a\s*\d{2}\/\d{2}\/\d{4}|\d{2}\/\d{4}\s*a\s*\d{2}\/\d{4}))/i

report_path = ARGV[0] ? ARGV[0].dup.force_encoding(Encoding::UTF_8).scrub : nil
text_path = ARGV[1] ? ARGV[1].dup.force_encoding(Encoding::UTF_8).scrub : nil
pasta_mae = ARGV[2] ? ARGV[2].dup.force_encoding(Encoding::UTF_8).scrub : nil
out_override = ARGV[3] ? ARGV[3].dup.force_encoding(Encoding::UTF_8).scrub : nil

abort "Uso: organizar_por_relatorio.rb <relatorio> <texto_path> <pasta_mae>" unless report_path && text_path && pasta_mae

report_dir = File.dirname(report_path)
has_direct_fontes = File.directory?(File.join(pasta_mae, "01-Fontes"))
fontes_dir = has_direct_fontes ? File.join(pasta_mae, "01-Fontes") : pasta_mae
report_stem = File.basename(report_path, File.extname(report_path))
                .gsub(/\bprovas?\b/i, "")
                .gsub(/[^A-Za-z0-9À-ÖØ-öø-ÿ._ -]+/, "_")
                .gsub(/\s+/, "_")
                .gsub(/_+/, "_")
                .gsub(/\A_+|_+\z/, "")
report_stem = "Relatorio_Organizado" if report_stem.empty?

if out_override && !out_override.empty?
  out_root = out_override
elsif File.basename(report_dir) =~ /\AListas_Mapas_Relatorios\z/i || !has_direct_fontes
  out_root = File.join(report_dir, "00_#{report_stem}")
else
  out_root = File.join(fontes_dir, "00_#{report_stem}")
end

# --- Utilitários UTF-8 / MIME ---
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

def norm_key(str)
  s = safe_to_utf8(str).gsub(/[\u200B\u200C\u200D\u2060\uFEFF\u00AD]/, "")
  s = s.unicode_normalize(:nfc) rescue s
  s = s.downcase.tr("áàâãäéèêëíìîïóòôõöúùûüçñ", "aaaaaeeeeiiiiooooouuuucn")
  s.gsub(/[^a-z0-9.]+/, "")
end

def sanitize_folder(str, max_len = 55)
  s = safe_to_utf8(str)
  s = s.tr("áàâãäÁÀÂÃÄéèêëÉÈÊËíìîïÍÌÎÏóòôõöÓÒÔÕÖúùûüÚÙÛÜçÇñÑ", "aaaaaAAAAAeeeeEEEEiiiiIIIIoooooOOOOOuuuuUUUUcCnN")
  s = s.gsub(/[^A-Za-z0-9._-]+/, "_").gsub(/_+/, "_").gsub(/\A_+|_+\z/, "")
  s = "Item" if s.empty?
  s[0, max_len]
end

def decode_rfc2047(str)
  s = safe_to_utf8(str).gsub(/\?=\s+=\?/, "?==?")
  out = s.gsub(/=\?([^?]+)\?([BQ])\?([^?]*)\?=/i) do
    cs, enc_t, payload = Regexp.last_match(1), Regexp.last_match(2).upcase, Regexp.last_match(3)
    dec = enc_t == "B" ? Base64.decode64(payload.b) : payload.b.tr("_".b, " ".b).gsub(/=([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }
    safe_to_utf8(dec, cs)
  end
  safe_to_utf8(out)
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
  safe_to_utf8(raw_bin).gsub(/\r?\n[ \t]+/, " ").split(/\r?\n/).each do |line|
    h[Regexp.last_match(1).downcase] << Regexp.last_match(2).strip if line =~ /\A([A-Za-z0-9-]+)\s*:\s*(.*)\z/
  end
  h
end

def walk_eml_attachments(eml_path, collect_bytes: false)
  atts = []
  return atts unless File.file?(eml_path)
  walk = lambda do |raw_bin|
    hr, br = split_hb(raw_bin)
    hdrs = parse_hdrs(hr)
    ct = hdrs["content-type"].first || "text/plain"
    ct_main = ct.split(";").first.to_s.strip.downcase
    cd = hdrs["content-disposition"].first || ""
    cte = (hdrs["content-transfer-encoding"].first || "").strip.downcase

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

    dec = if collect_bytes || ct_main == "message/rfc822"
            case cte
            when "base64" then Base64.decode64(br.b).b
            when "quoted-printable" then br.b.gsub(/=\r?\n/n, "".b).gsub(/=([0-9A-Fa-f]{2})/n) { [Regexp.last_match(1)].pack("H2") }.b
            else br.b
            end
          else
            "".b
          end

    if ct_main == "message/rfc822"
      walk.call(dec)
      return
    end

    fn = extract_param(cd, "filename") || extract_param(ct, "name")
    if fn && !fn.empty?
      atts << { name: safe_to_utf8(fn), key: norm_key(fn), bytes: dec }
    end
  end
  walk.call(File.binread(eml_path).b)
  atts
end

# --- 1. Indexa fontes disponíveis (EMLs, ZIPs, ficheiros soltos e WhatsApp irmãos/filhos) ---
# Coleta todas as pastas 01-Fontes relevantes (tanto pasta_mae/01-Fontes quanto subpastas diretas como Emails_Projeto/01-Fontes)
non_wa_fontes_dirs = []
non_wa_fontes_dirs << File.join(pasta_mae, "01-Fontes") if File.directory?(File.join(pasta_mae, "01-Fontes"))
Dir.glob(File.join(pasta_mae, "*")).sort.each do |child|
  next unless File.directory?(child)
  cbn = File.basename(child)
  next if cbn.start_with?(".") || cbn =~ /\A(Listas_Mapas_Relatorios|00-Superados|00_)/i
  next if cbn =~ /whatsapp/i
  cf = File.join(child, "01-Fontes")
  non_wa_fontes_dirs << cf if File.directory?(cf)
end
non_wa_fontes_dirs << fontes_dir if non_wa_fontes_dirs.empty? && File.directory?(fontes_dir)
non_wa_fontes_dirs.uniq!

eml_index = []
seen_msg_ids = {}
eml_paths = non_wa_fontes_dirs.flat_map { |fdir| Dir.glob(File.join(fdir, "*.eml")) }.uniq.sort
eml_paths.each do |p|
  bn = File.basename(p)
  raw = File.binread(p).b
  hr, = split_hb(raw)
  hdrs = parse_hdrs(hr)
  mid = decode_rfc2047(hdrs["message-id"].first || "").strip.gsub(/\A<|>\z/, "")
  # Preferir versão com 6 dígitos do novo exportador se houver duplicata
  if !mid.empty? && seen_msg_ids.key?(mid)
    next
  end
  seen_msg_ids[mid] = true unless mid.empty?

  subj = decode_rfc2047(hdrs["subject"].first || "").strip
  from_h = decode_rfc2047(hdrs["from"].first || "").strip
  to_h = decode_rfc2047(hdrs["to"].join(", ")).strip
  date_h = decode_rfc2047(hdrs["date"].first || "").strip
  mailapp_atts = decode_rfc2047(hdrs["x-export-mailapp-attachments"].first || "").split(";").map(&:strip).reject(&:empty?)

  # Data pelo nome YYYYMMDD_HHMMSS (horário local de Lisboa no Mac) ou pelo cabeçalho Date
  date_ddmm = nil
  hhmm = nil
  ts_min = nil
  if bn =~ /\A(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})_/
    yr, mo, dy, hr_s, mn_s = Regexp.last_match(1), Regexp.last_match(2), Regexp.last_match(3), Regexp.last_match(4), Regexp.last_match(5)
    date_ddmm = "#{dy}/#{mo}/#{yr}"
    hhmm = "#{hr_s}:#{mn_s}"
    ts_min = Time.new(yr.to_i, mo.to_i, dy.to_i, hr_s.to_i, mn_s.to_i).to_i / 60 rescue nil
  elsif !date_h.empty?
    begin
      t = Time.parse(date_h).localtime
      date_ddmm = t.strftime("%d/%m/%Y")
      hhmm = t.strftime("%H:%M")
      ts_min = t.to_i / 60
    rescue StandardError
    end
  end

  mime_atts = walk_eml_attachments(p, collect_bytes: false).map { |a| a[:name] }
  all_atts = (mime_atts + mailapp_atts).uniq
  is_reply = (subj =~ /\A\s*(RES|RE|AW):/i) && !(from_h =~ OWNER_EMAIL_RE)
  is_sent_by_owner = !!(from_h =~ OWNER_EMAIL_RE) || !!(hdrs["x-export-mailbox"].first.to_s =~ /Enviados|Sent/i)

  eml_index << {
    path: p,
    basename: bn,
    subject: subj,
    subj_norm: norm_key(subj.gsub(/\A\s*((RE|RES|ENC|FW|FWD):\s*)+/i, "")),
    from: from_h,
    to: to_h,
    date_ddmm: date_ddmm,
    hhmm: hhmm,
    ts_min: ts_min,
    atts: all_atts,
    att_keys: all_atts.map { |a| norm_key(a) },
    is_reply: is_reply,
    is_sent: is_sent_by_owner
  }
end

# Mapa exato E-mail #NNNN -> EML (lido de *_Pronto_NotebookLM/04_Emails_OCR_*.md na pasta mãe ou subpastas diretas)
email_num_map = {}
eml_by_basename = {}
eml_index.each { |em| eml_by_basename[em[:basename]] = em }
ocr_md_paths = (
  Dir.glob(File.join(pasta_mae, "*_Pronto_NotebookLM", "04_Emails_OCR_*.md")) +
  Dir.glob(File.join(pasta_mae, "*", "*_Pronto_NotebookLM", "04_Emails_OCR_*.md"))
).reject { |p| p =~ /\/(00-Superados|Listas_Mapas_Relatorios)\//i }.uniq.sort
ocr_md_paths.each do |md_path|
  cur_num = nil
  File.foreach(md_path, encoding: "UTF-8:UTF-8", invalid: :replace, undef: :replace) do |line|
    if line =~ /\A##\s+E-MAIL\s+#(\d+)\b/i
      cur_num = Regexp.last_match(1).to_i
    elsif cur_num && line =~ /Ficheiro fonte:\*\*\s*`([^`]+\.eml)`/i
      fn = Regexp.last_match(1).strip
      email_num_map[cur_num] = eml_by_basename[fn] if eml_by_basename[fn]
      cur_num = nil
    end
  end
end

def read_zip_entries_clean(zip_path)
  entries = []
  begin
    bin = File.binread(zip_path).b
    pos = 0
    while (idx = bin.index("PK\x01\x02".b, pos))
      break if idx + 46 > bin.bytesize
      flags, = bin[idx + 8, 2].unpack("v")
      fn_len, ex_len, cm_len = bin[idx + 28, 6].unpack("vvv")
      raw_name = bin[idx + 46, fn_len].to_s.b
      pos = idx + 46 + fn_len + ex_len + cm_len
      next if raw_name.empty? || raw_name.end_with?("/".b)
      # Decodifica nome: bit 11 (0x0800) indica UTF-8; senao tenta UTF-8 -> CP850 -> Windows-1252
      decoded = if (flags & 0x0800) != 0
                  safe_to_utf8(raw_name, "UTF-8")
                else
                  u = raw_name.dup.force_encoding(Encoding::UTF_8)
                  if u.valid_encoding?
                    u
                  else
                    begin
                      raw_name.dup.force_encoding(Encoding::CP850).encode(Encoding::UTF_8)
                    rescue StandardError
                      safe_to_utf8(raw_name, "Windows-1252")
                    end
                  end
                end
      decoded = decoded.unicode_normalize(:nfc) rescue decoded
      next if decoded.start_with?("__MACOSX/") || File.basename(decoded).start_with?("._")
      bn = File.basename(decoded)
      entries << { entry: raw_name, basename: bn, key: norm_key(bn), ascii_only: raw_name.ascii_only? }
    end
  rescue StandardError
    entries = []
  end
  if entries.empty?
    out, st = Open3.capture2("unzip", "-Z1", zip_path)
    if st.success?
      out.b.split("\n".b).each do |e|
        eu = safe_to_utf8(e)
        eu = eu.unicode_normalize(:nfc) rescue eu
        next if eu.start_with?("__MACOSX/") || File.basename(eu).start_with?("._") || eu.end_with?("/")
        bn = File.basename(eu)
        entries << { entry: e, basename: bn, key: norm_key(bn), ascii_only: e.ascii_only? }
      end
    end
  end
  entries
end

$ditto_zip_cache = {}
$ditto_zip_root = nil
at_exit { FileUtils.rm_rf($ditto_zip_root) if $ditto_zip_root && File.directory?($ditto_zip_root) }

def extract_zip_hit(zip_path, hit, dest_dir)
  # Caminho rapido apenas para entradas puramente ASCII (evita corrupcao de acentos no nome pelo unzip)
  if hit[:ascii_only]
    data, st = Open3.capture2("unzip", "-p", zip_path, hit[:entry])
    if st.success? && !data.empty?
      File.binwrite(File.join(dest_dir, hit[:basename]), data)
      return hit[:basename]
    end
  end
  # Caminho nativo macOS (ditto -xk): preserva 100% acentos UTF-8 e pacotes .pages
  unless $ditto_zip_cache[zip_path]
    $ditto_zip_root ||= Dir.mktmpdir("qa5_ditto_")
    ztmp = File.join($ditto_zip_root, "z_#{$ditto_zip_cache.size}")
    FileUtils.mkdir_p(ztmp)
    _, d_st = Open3.capture2("/usr/bin/ditto", "-xk", zip_path, ztmp)
    $ditto_zip_cache[zip_path] = d_st.success? ? ztmp : nil
  end
  ztmp = $ditto_zip_cache[zip_path]
  return nil unless ztmp && File.directory?(ztmp)
  cands = Dir.glob(File.join(ztmp, "**", "*")).select do |p|
    next false if p.include?("/__MACOSX/") || File.basename(p).start_with?("._")
    File.file?(p) || (File.directory?(p) && p =~ /\.pages\z/i)
  end
  df = cands.find { |p| norm_key(File.basename(p)) == hit[:key] } ||
       cands.find { |p| k = norm_key(File.basename(p)); (hit[:key].length >= 10 && k.include?(hit[:key])) || (k.length >= 12 && hit[:key].include?(k)) }
  return nil unless df
  clean_bn = (File.basename(df).unicode_normalize(:nfc) rescue File.basename(df))
  target = File.join(dest_dir, clean_bn)
  if File.directory?(df)
    FileUtils.cp_r(df, target)
  else
    FileUtils.cp(df, target)
  end
  clean_bn
end

# Indexa ZIPs em todas as pastas 01-Fontes de e-mails/documentos
zip_index = []
zip_paths = non_wa_fontes_dirs.flat_map { |fdir| Dir.glob(File.join(fdir, "*.zip")) }.uniq.sort
zip_paths.each do |zp|
  entries = read_zip_entries_clean(zp)
  next if entries.empty?
  zip_index << {
    path: zp,
    basename: safe_to_utf8(File.basename(zp)),
    key: norm_key(File.basename(zp)),
    entries: entries
  }
end

# Indexa ficheiros soltos em 01-Fontes e pastas de WhatsApp (filhas de pasta_mae ou irmãs)
loose_files = []
seen_loose_paths = {}
non_wa_fontes_dirs.each do |fdir|
  Dir.glob(File.join(fdir, "*")).each do |p|
    next unless File.file?(p)
    bn = File.basename(p)
    next if bn.start_with?(".") || bn =~ /\.eml$/i
    next if seen_loose_paths[p]
    seen_loose_paths[p] = true
    loose_files << { path: p, basename: bn, key: norm_key(bn), source: "01-Fontes" }
  end
end

# Busca pastas de WhatsApp (case-insensitive): prioriza filhas diretas de pasta_mae; se não houver, sobe até 2 níveis
wa_chats = {}
wa_search_roots = [pasta_mae, File.dirname(pasta_mae), File.dirname(File.dirname(pasta_mae))].uniq.select { |d| File.directory?(d) }
wa_search_roots.each do |pdir|
  found_in_pdir = false
  Dir.glob(File.join(pdir, "*whatsapp*", "**", "00_WhatsApp_Chat_*.txt"), File::FNM_CASEFOLD).sort.each do |wf|
    next if wf =~ /\/(00-Superados|Listas_Mapas_Relatorios)\//i
    bn = File.basename(wf)
    wa_chats[bn] = wf
    found_in_pdir = true
  end
  [
    File.join(pdir, "*whatsapp*", "01-Fontes", "**", "*"),
    File.join(pdir, "*whatsapp*", "*", "01-Fontes", "**", "*")
  ].each do |pat|
    Dir.glob(pat, File::FNM_CASEFOLD).each do |wp|
      next unless File.file?(wp)
      next if wp =~ /\/(00-Superados|Listas_Mapas_Relatorios)\//i
      bn = File.basename(wp)
      next if bn.start_with?(".") || bn =~ /\.(txt|opus|zip)$/i
      next if seen_loose_paths[wp]
      seen_loose_paths[wp] = true
      loose_files << { path: wp, basename: bn, key: norm_key(bn), source: "WhatsApp" }
      found_in_pdir = true
    end
  end
  # Se já encontrou pastas de WhatsApp dentro de pasta_mae (ex.: Comunicacoes_Projeto), não sobe para pastas externas
  break if found_in_pdir && pdir == pasta_mae
end

# --- 2. Lê e normaliza o relatório de entrada ---
raw_report = safe_to_utf8(File.binread(text_path))
raw_report = raw_report.unicode_normalize(:nfc) rescue raw_report
raw_report = raw_report
  .gsub(/[\u200B\u200C\u200D\u2060\uFEFF\u00AD]/, "")
  .gsub(/\.\s+(pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/i, '.\1')
  .gsub(/\.\s*(pd)\s+(f)\b/i, '.\1\2')
  .gsub(/\.\s*(jp)\s+(e?g)\b/i, '.\1\2')
  .gsub(/\.\s*(pn)\s+(g)\b/i, '.\1\2')
  .gsub(/\.\s*(xm)\s+(l)\b/i, '.\1\2')
  .gsub(/\.\s*(cs)\s+(v)\b/i, '.\1\2')
  .gsub(/\.\s*(of)\s+(x)\b/i, '.\1\2')
  .gsub(/\.\s*(zi)\s+(p)\b/i, '.\1\2')
  .gsub(/\.\s*(spe)\s+(d)\b/i, '.\1\2')

# Reconstrói apenas nomes de ficheiros quebrados no meio de um hífen/UUID/número entre linhas (nunca cola palavras comuns!)
fixed_report = raw_report
  .gsub(/([0-9a-f]{4,}-[0-9a-f-]*|[A-Za-z0-9_-]+-|[A-Za-z0-9_.-]+[0-9]{2})\r?\n([0-9a-zA-Z_().-]+\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped))/i, '\1\2')

# Extrai linhas/itens do relatório (suporta Tabela Markdown, CSV, Lista com bullets ou Tabela de PDF)
FILE_EXT_RE = /(?:[A-Za-z0-9À-ÖØ-öø-ÿ_()., $=°º+~!@\p{M}-]{2,}\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)(?!\s*(?:\(\d+\))?\s*\.pdf\b))/i
DATE_RE = /\b(\d{2}\/\d{2}\/\d{4})\b/
TIME_RE = /\b(\d{2}:\d{2})\b/

def extract_filenames_from_text(txt)
  norm_txt = safe_to_utf8(txt)
  norm_txt = norm_txt.unicode_normalize(:nfc) rescue norm_txt
  names = []
  # Divide primeiro por delimitadores de lista/contexto ("(em ...", ";", "|") para não fundir "arq.png (em pacote.zip)" num único nome .zip
  chunks = norm_txt.split(/(?:\s*\(\s*em\s+|\s*;\s*|\s*\|\s*)/i)
  chunks.each do |chunk|
    chunk.scan(/([A-Za-z0-9À-ÖØ-öø-ÿ_][A-Za-z0-9À-ÖØ-öø-ÿ_()., $=°º+~!@\p{M}-]{1,160}?\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped))(?!\s*(?:\(\d+\))?\s*\.pdf\b)\b/i) do |m|
      cand = m[0].strip.sub(/\A(?:em|de|do|da|e|ou|WhatsApp:|\()\s+/i, "").strip
      cand = cand.sub(/\)\z/, "").strip if cand.end_with?(")") && cand.count("(") < cand.count(")")
      names << cand unless cand.length < 5
    end
  end
  names.uniq!
  # Expande abreviações comuns tipo "arquivo.pdf, .csv, .ofx" ou "arquivo.ofx (+ .pdf e .csv)"
  expanded = names.dup
  names.each do |n|
    ext = File.extname(n)
    stem = n[0...(n.length - ext.length)]
    if norm_txt =~ /#{Regexp.escape(n)}[^;\n]{0,40}/i
      tail = Regexp.last_match(0)
      %w[pdf csv ofx xml].each do |e|
        if tail =~ /\.\b#{e}\b/i && ext.downcase != ".#{e}"
          expanded << "#{stem}.#{e}"
        end
      end
    end
  end
  expanded.uniq
end

def detect_company(txt)
  COMPANIES_CONFIG.each do |entry|
    return [entry[:folder], entry[:label]] if txt =~ entry[:regex]
  end
  ["00_Geral", "Geral"]
end

records = []

# Caso A: Tabela Markdown (| ... | ... |) com suporte a marcadores de secção (Tabela 1A -> T1A, Tabela 1B -> T1B, Tabela 2 -> T2)
def parse_table_tag(heading)
  if heading =~ /\bTabela\s+([0-9]+[A-Za-z]?)\b/i
    "T#{Regexp.last_match(1).upcase}"
  elsif heading =~ /\A([1-9][A-Za-z]?)\.\s+/
    "T#{Regexp.last_match(1).upcase}"
  else
    nil
  end
end

md_stream = fixed_report.lines.map(&:strip).select do |l|
  l.start_with?("### TABLE_SECTION:") ||
    l =~ /\A#*\s*Tabela\s+[0-9]+[A-Za-z]?\b/i ||
    (l.start_with?("|") && l.end_with?("|") && l.count("|") >= 3)
end
md_rows_only = md_stream.select { |l| l.start_with?("|") }
if md_rows_only.size >= 3
  current_table_tag = nil
  auto_table_idx = 0
  last_row_num = 0
  used_row_codes = {}
  row_seq = 0
  md_stream.each do |r|
    if r.start_with?("### TABLE_SECTION:") || r =~ /\A#*\s*Tabela\s+[0-9]+[A-Za-z]?\b/i
      tag = parse_table_tag(r.sub(/\A###\s*TABLE_SECTION:\s*/, "").sub(/\A#+\s*/, ""))
      if tag
        current_table_tag = tag
        last_row_num = 0
      end
      next
    end
    next if r =~ /\A\|[\s:|-]+\|\z/ ||
      (r =~ /\A\|\s*[^|]*•[^|]*\|/ && r !~ /\A\|\s*0*\d{1,3}\s+/) ||
      r =~ /\A\|\s*(?:#|Nº|No\.?|Item|Tipo\s+(?:do|\/)|Im[óo]vel|Emissor|Tomador|Pagador|Conta\s+(?:de\s+Sa[íi]da|Pagadora|Banc[áa]ria)|Data\s+do|Data\s+e\s+Hora|Ordem|Canal|Assunto|Documento|Empresa|Mês\/Ref|Período\s+de|Contrato\s+\/|TIPOS\s+DE|ENVIOS|REENVIOS|MARCOS\s+SEM|DIVERG[ÊE]NCIA|EXTRA[ÇC][ÃA]O|CONTRATOS\s+\/|PERÍODOS|FALHA|Nota\s+Metodol|Distribui)/i ||
      r =~ /\A\|\s*(?:\d+|#|Nº|No\.?)?\s*\|\s*(?:Tipo\s+(?:do|\/)|Im[óo]vel|Emissor|Tomador|Pagador|Conta\s+(?:de\s+Sa[íi]da|Pagadora|Banc[áa]ria)|Período\s+de|Contrato\s+\/|Data\s+e\s+Hora|Ordem\s+de|Canal\s+\/|Nome\s+Exato|Conteúdo\s+Literal)/i ||
      r =~ /Inclui\s+\d+\s+reenvios|Registros\s+de\s+2ª|Mútuo,\s+Cessão,\s+Reforma|Locação,\s+Adm\.,\s+Aditamento|Ref\.\s*Cruzada|detalhados\s+na\s+Lista\s+de|389\/389\s+\.eml|Assinaturas\s+digitais,\s+avisos|Seleção\s+filtrada/i ||
      r =~ /\A\|\s*\d+\.\s+[^|]+\|\s*\|\s*\|/ ||
      (r !~ /\b\d{2}\/\d{2}\/\d{4}\b/ && r !~ /\b\d{2}\/\d{4}\b/ && r !~ /\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|zip|png|jpg|jpeg|eml|pfx|p12|cer|pages|numbers|sped)\b/i)

    cols = r.split("|")[1..-1].map(&:strip)
    next if cols.count { |c| !c.empty? } < 2
    # Descarta cartões de capa que não possuem data completa nem arquivo real
    next if cols[0] =~ /\A\d{2}[–-]\d{2}\/\d{4}\s+a\s+\d{2}\/\d{4}/i
    full = cols.join(" | ")
    # Suporta tabelas de 6+ colunas numeradas (col 0 = "01", "02", ... OU "01 Titulo..." mesclado), e tabelas sem numeração
    has_num_col = !!(cols[0].to_s =~ /\A\d{1,4}\z/ && cols.size >= 5)
    merged_num = (!has_num_col && cols[0].to_s =~ /\A0*(\d{1,3})\s+(.+)\z/) ? [Regexp.last_match(1).to_i, Regexp.last_match(2).strip] : nil
    if merged_num
      cols[0] = merged_num[1]
    end
    title_idx = has_num_col ? 1 : 0
    canal_default_idx = has_num_col ? 4 : 3
    row_seq += 1
    row_num_int = has_num_col ? cols[0].to_i : (merged_num ? merged_num[0] : row_seq)
    # Se a numeração reiniciar sem cabeçalho capturado, avança o código de tabela automaticamente
    if current_table_tag.nil?
      auto_table_idx += 1
      current_table_tag = "T#{auto_table_idx}"
    elsif has_num_col && row_num_int <= last_row_num && row_num_int == 1 && used_row_codes["#{format('%02d', row_num_int)}-#{current_table_tag}"]
      auto_table_idx += 1
      current_table_tag = "T#{auto_table_idx + 1}"
    end
    last_row_num = row_num_int
    row_num_str = format("%02d", row_num_int)
    row_code = "#{row_num_str}-#{current_table_tag}"
    if used_row_codes[row_code]
      used_row_codes[row_code] += 1
      row_code = "#{row_code}_#{used_row_codes[row_code]}"
    else
      used_row_codes[row_code] = 1
    end

    # Deteta empresa priorizando: (1) coluna explícita de Conta de Saída (ex.: "Conta Company_A", "Conta Company_B", "p/ Company_B"), (2) coluna de Tipo/Período, (3) linha inteira
    conta_col = cols.find { |c| c =~ ACCOUNT_COL_RE }
    c_conta_dir, c_conta_lbl = conta_col ? detect_company(conta_col) : ["00_Geral", "Geral"]
    c0_dir, c0_lbl = detect_company(cols[title_idx].to_s)
    comp_dir, comp_lbl = if c_conta_dir != "00_Geral"
                           [c_conta_dir, c_conta_lbl]
                         elsif c0_dir != "00_Geral"
                           [c0_dir, c0_lbl]
                         else
                           detect_company(full)
                         end
    # Prefere a data/hora da coluna específica de data (evita pegar data de período na col de título)
    search_cols = cols[(title_idx + 1)..-1].to_a
    date_col = search_cols.find { |c| c =~ DATE_RE && c =~ TIME_RE } || search_cols.find { |c| c =~ DATE_RE } || full
    dates = (date_col.scan(DATE_RE).flatten + full.scan(DATE_RE).flatten).uniq
    times = (date_col.scan(TIME_RE).flatten + full.scan(TIME_RE).flatten).uniq
    files = extract_filenames_from_text(full)
    t_cand = cols[title_idx].to_s
    raw_title = (t_cand =~ /\A[\d\/:\s·•–-]+\z/ && cols[title_idx + 1]) ? cols[title_idx + 1] : (t_cand.empty? ? "Item_#{row_seq}" : t_cand)
    canal_col = cols[canal_default_idx].to_s
    if canal_col.empty? || canal_col !~ /E-?mail|WhatsApp|Certificado|DocuSign|AASP|De:/i
      detected_canal = search_cols.find { |c| c =~ /\bE-?mails?\b|WhatsApp|Certificado\s+(?:DocuSign|AASP|Gov)|De:/i }
      canal_col = detected_canal if detected_canal
    end
    is_marco = !!(full =~ /Marco\s+sem\s+anexo|Sem\s+anexo\s+direto/i)
    records << {
      idx: row_seq,
      row_num: row_num_str,
      table_tag: current_table_tag,
      row_code: row_code,
      empresa_dir: comp_dir,
      empresa_lbl: comp_lbl,
      titulo: raw_title,
      data: dates.first,
      todas_datas: dates,
      hora: times.first,
      ordem: (full[/(\d+ª\s*vez)/i, 1] || ""),
      canal: canal_col,
      is_marco: is_marco,
      texto: full,
      arquivos: files
    }
  end
end

# Caso B: PDF / Texto estruturado (agrupa linhas por início de registo: Empresa — Mês/Ano ou bullet com Data)
if records.empty?
  lines = fixed_report.lines.map(&:strip).reject(&:empty?)
  cur = nil
  lines.each do |line|
    # Ignora cabeçalhos/rodapés repetidos de página
    next if line =~ /\A(Página \d+|LISTA CRONOLÓGICA|Tipo do Extrato|Data do Envio|Ordem \/ Qtd|Canal \/ Destinatário|Nome Exato do Arquivo)/i
    is_new = false
    if line =~ COMPANY_PREFIX_RE
      is_new = true
    elsif line =~ /\A[\*\-•]\s*\*?\*?(\d{2}\/\d{2}\/\d{4})/
      is_new = true
    elsif line =~ /\A\d{1,3}[\.\)]\s+.*(?:\d{2}\/\d{2}\/\d{4}|\.(?:pdf|xml|csv|ofx|zip|xlsx|docx|pfx|p12|cer))/i
      is_new = true
    end

    if is_new
      records << cur if cur
      cur = line.dup
    elsif cur
      cur << " " << line
    end
  end
  records << cur if cur

  records = records.each_with_index.map do |txt, idx|
    comp_dir, comp_lbl = detect_company(txt)
    dates = txt.scan(DATE_RE).flatten.uniq
    times = txt.scan(TIME_RE).flatten.uniq
    files = extract_filenames_from_text(txt)
    # Tenta extrair título curto (ex.: Company_A — 04/2026)
    titulo = if txt =~ COMPANY_TITLE_RE
               Regexp.last_match(1).strip
             else
               txt[0, 50].strip
             end
    {
      idx: idx + 1,
      empresa_dir: comp_dir,
      empresa_lbl: comp_lbl,
      titulo: titulo,
      data: dates.first,
      todas_datas: dates,
      hora: times.first,
      ordem: (txt[/Enviado\s+(\d+ª\s*vez)/i, 1] || ""),
      texto: txt,
      arquivos: files
    }
  end
end

# Caso C: Fallback genérico — qualquer linha contendo um nome de ficheiro ou data
if records.empty?
  idx = 0
  fixed_report.lines.map(&:strip).each do |line|
    files = extract_filenames_from_text(line)
    dates = line.scan(DATE_RE).flatten.uniq
    next if files.empty? && dates.empty?
    idx += 1
    comp_dir, comp_lbl = detect_company(line)
    records << {
      idx: idx,
      empresa_dir: comp_dir,
      empresa_lbl: comp_lbl,
      titulo: files.first || dates.first || "Item_#{idx}",
      data: dates.first,
      todas_datas: dates,
      hora: line[TIME_RE, 1],
      ordem: "",
      texto: line,
      arquivos: files
    }
  end
end

# --- 3. Matching inteligente e cópia para subpastas ---
# Se já existir pasta 00_* anterior no destino (Listas_Mapas_Relatorios ou 01-Fontes), move atomicamente para 00-Superados (evita conflitos "* 2" do iCloud Drive!)
allowed_parent = (File.dirname(out_root) == fontes_dir || File.dirname(out_root) == report_dir)
if File.directory?(out_root) && File.basename(out_root).start_with?("00_") && allowed_parent
  sup_dir = File.join(pasta_mae, "00-Superados", "Org_Anterior_#{Time.now.strftime('%Y%m%d_%H%M%S')}")
  FileUtils.mkdir_p(sup_dir)
  FileUtils.mv(out_root, File.join(sup_dir, File.basename(out_root)))
end
FileUtils.mkdir_p(out_root)

def extract_wa_for_dates(chat_path, dates_ddmmyyyy, label, dest_dir)
  return nil unless chat_path && File.file?(chat_path)
  short_dates = dates_ddmmyyyy.flat_map { |d| [d, d.sub(/\/20(\d{2})\z/, '/\1')] }.uniq
  lines = File.readlines(chat_path, encoding: "UTF-8:UTF-8", invalid: :replace, undef: :replace)
  matched = []
  in_date = false
  lines.each do |l|
    clean = l.gsub(/[\u200E\u200F\u202A-\u202E\uFEFF]/, "")
    if clean =~ /\A\[?(\d{2}\/\d{2}\/\d{2,4})[,\s]/
      in_date = short_dates.include?(Regexp.last_match(1))
    end
    matched << l if in_date
  end
  return nil if matched.empty?
  out_name = "03_WhatsApp_#{sanitize_folder(label, 45)}.txt"
  File.write(File.join(dest_dir, out_name), "=== TRECHO WHATSAPP (#{File.basename(chat_path)}) ===\n\n#{matched.join}", encoding: "UTF-8")
  out_name
end

def find_matching_emls(rec, eml_index, email_num_map)
  # 1. Prioridade absoluta: números exatos de e-mail citados no relatório (ex.: E-mail #0090, #0181 e #0182, #0312/#0323/#0325/#0332)
  cited_nums = rec[:texto].scan(/#0*(\d{1,4})\b/).flatten.map(&:to_i).uniq
  unless cited_nums.empty?
    direct = cited_nums.map { |n| email_num_map[n] }.compact.uniq { |e| e[:path] }
    return direct unless direct.empty?
  end

  # 2. Se o canal for exclusivamente WhatsApp ou Certificado digital (sem E-mail), não associa nenhum .eml
  canal = rec[:canal].to_s
  if (!canal.empty? && canal =~ /WhatsApp|Certificado\s+(?:DocuSign|AASP|Gov\.?br)/i && canal !~ /E-?mail/i) ||
     (rec[:texto] =~ /\bWhatsApp\b|Certificado\s+(?:DocuSign|AASP|Gov\.?br)/i && rec[:texto] !~ /\bE-?mails?\b/i)
    return []
  end

  req_non_zip = rec[:arquivos].reject { |f| f =~ /\.zip$/i }.map { |f| norm_key(f) }
  req_zips = rec[:arquivos].select { |f| f =~ /\.zip$/i }.map { |f| norm_key(f) }
  rec_min = nil
  if rec[:data] && rec[:hora]
    d, m, y = rec[:data].split("/").map(&:to_i)
    h, mn = rec[:hora].split(":").map(&:to_i)
    rec_min = Time.new(y, m, d, h, mn).to_i / 60 rescue nil
  end

  scored = eml_index.map do |em|
    att_hits = (em[:att_keys] & req_non_zip).size
    zip_hits = (em[:att_keys] & req_zips).size
    same_date = !!(rec[:data] && em[:date_ddmm] == rec[:data])

    # Nunca faz match sem evidência real de data OU anexo exato
    next [0, em] unless same_date || att_hits > 0 || zip_hits > 0

    # Se o relatório informa uma data específica, rejeita e-mails de outras datas distantes (> 2 dias)
    if rec[:data] && !same_date && rec_min && em[:ts_min]
      next [0, em] if (em[:ts_min] - rec_min).abs > (48 * 60)
    elsif rec[:data] && !same_date
      next [0, em] if att_hits == 0 && zip_hits == 0
    end

    score = 0
    score += att_hits * 65
    score += zip_hits * 55

    if same_date
      score += 40
      if rec_min && em[:ts_min]
        diff = (em[:ts_min] - rec_min).abs
        # Aceita diferença exata (0-2 min) OU exatamente +60 min (verão europeu Lisboa UTC+1 vs exportação UTC+0)
        adj_diff = [diff, (diff - 60).abs].min
        score += 95 if adj_diff == 0
        score += 75 if adj_diff == 1
        score += 50 if adj_diff > 1 && adj_diff <= 3
        score += 22 if adj_diff > 3 && adj_diff <= 12
        score += 8 if adj_diff > 12 && adj_diff <= 65
      end
    end

    # Desempate por empresa (só aplicado quando já existe match de data ou anexo!)
    atts_joined = em[:atts].join(" ")
    comp_cfg = COMPANIES_BY_LABEL[rec[:empresa_lbl]]
    if comp_cfg && comp_cfg[:att_regex] && atts_joined =~ comp_cfg[:att_regex]
      score += 35
    end

    score += 10 if em[:is_sent]
    score -= 8 if em[:is_reply]

    if em[:subj_norm].length >= 8 && norm_key(rec[:texto]).include?(em[:subj_norm][0, 14])
      score += 15
    end

    [score, em]
  end

  best_score, best_em = scored.max_by { |sc, _| sc }
  return [] unless best_score && best_score >= 55
  [best_em]
end

def find_reply_emls(sent_em, eml_index)
  return [] unless sent_em && sent_em[:ts_min]
  eml_index.select do |em|
    next false if em[:path] == sent_em[:path]
    next false unless em[:is_reply]
    next false unless em[:ts_min]
    diff = em[:ts_min] - sent_em[:ts_min]
    diff >= 0 && diff <= (48 * 60) && (em[:subj_norm] == sent_em[:subj_norm] || (!sent_em[:subj_norm].empty? && em[:subj_norm].include?(sent_em[:subj_norm][0, 16])))
  end.sort_by { |e| e[:ts_min] }.first(2)
end

index_lines = [
  "# Índice Mestre — #{report_stem.tr("_", " ")}",
  "",
  "- **Relatório de origem:** `#{File.basename(report_path)}`",
  "- **Data da organização:** #{Time.now.strftime("%Y-%m-%d %H:%M:%S")}",
  "- **Nota:** Todos os ficheiros são **cópias organizadas** (os originais nas pastas de origem permaneceram intactos).",
  "",
  "| # | Item / Categoria | Data | Pasta | Ficheiros Incluídos |",
  "|---:|---|---|---|---|"
]

matched_count = 0
unmatched_rows = []
used_rel_dirs = Hash.new(0)

records.each do |rec|
  row_code = rec[:row_code] || format("%02d-T1", rec[:idx])
  topic_slug = sanitize_folder(rec[:titulo], 45)
  date_slug = rec[:data] ? rec[:data].split("/").reverse.join("-") : "sem_data"
  time_slug = rec[:hora] ? "_#{rec[:hora].tr(":", "h")}" : ""
  folder_name = "#{row_code}_#{topic_slug}_#{date_slug}#{time_slug}"

  base_rel_dir = if rec[:is_marco]
                   File.join(rec[:empresa_dir], "00_Marcos_Sem_Anexo", folder_name)
                 else
                   File.join(rec[:empresa_dir], folder_name)
                 end
  used_rel_dirs[base_rel_dir] += 1
  rel_dir = used_rel_dirs[base_rel_dir] > 1 ? "#{base_rel_dir}_#{used_rel_dirs[base_rel_dir]}" : base_rel_dir
  dest_dir = File.join(out_root, rel_dir)
  FileUtils.mkdir_p(dest_dir)

  collected = []
  extracted_keys = {}

  # 1. Encontra e copia EML(s) principal(is) + respostas de confirmação
  matched_emls = find_matching_emls(rec, eml_index, email_num_map)
  reply_seen = {}
  matched_emls.each_with_index do |best_em, eidx|
    eml_prefix = matched_emls.size > 1 ? format("01_Email_Envio_%02d__", eidx + 1) : "01_Email_Envio__"
    FileUtils.cp(best_em[:path], File.join(dest_dir, "#{eml_prefix}#{best_em[:basename]}"))
    collected << "EML Envio (`#{best_em[:basename]}`)"

    # Extrai anexos solicitados diretamente do EML (ou todos os documentos relevantes se o relatório não citou nomes)
    req_non_zip = rec[:arquivos].reject { |f| f =~ /\.zip$/i }
    req_keys = req_non_zip.map { |f| norm_key(f) }
    inline_req_map = {}
    req_non_zip.each do |rf|
      rf_compact = rf.gsub(/_\s+/, "_").gsub(/\s+_/, "_").gsub(/-\s+/, "-")
      if rf_compact =~ /\AEmail_\d{8}_\d{4}_inline_+(.+)\z/i
        inline_req_map[norm_key(Regexp.last_match(1))] = rf_compact
      end
    end

    all_eml_atts = walk_eml_attachments(best_em[:path], collect_bytes: true).reject { |a| a[:bytes].empty? }
    eml_zip_atts = all_eml_atts.select { |a| a[:name] =~ /\.zip\z/i }

    # Ordena anexos inline por tamanho decrescente para priorizar comprovantes reais sobre logos de assinatura (< 15 KB)
    inline_candidates = all_eml_atts.select { |a| inline_req_map.key?(a[:key]) }
    inline_req_map.each do |ikey, req_name|
      rk_full = norm_key(req_name)
      next if extracted_keys[rk_full]
      cands = inline_candidates.select { |a| a[:key] == ikey }.sort_by { |a| -a[:bytes].bytesize }
      best_inline = cands.find { |a| a[:bytes].bytesize >= 15_000 } || cands.first
      if best_inline
        clean = File.basename(req_name.tr("\\", "/")).gsub(/[\/:*?"<>|\r\n\t]+/, "_").strip
        File.binwrite(File.join(dest_dir, clean), best_inline[:bytes])
        extracted_keys[rk_full] = true
        extracted_keys[best_inline[:key]] = true
        collected << "Anexo Inline (`#{clean}`)"
      end
    end

    all_eml_atts.each do |att|
      next if att[:name] =~ /\.zip\z/i
      explicit_hit = req_keys.any? { |rk| att[:key] == rk || (rk.length >= 10 && att[:key].include?(rk)) || (att[:key].length >= 12 && rk.include?(att[:key])) }
      if !explicit_hit && att[:name] =~ /\A(?:image\d*|~WRD\d+|Outlook-[^.]*)\.(?:png|jpg|jpeg|gif)\z/i
        next
      end
      want = if !req_keys.empty?
               explicit_hit
             else
               att[:name] =~ /\.(?:pdf|csv|ofx|xml|xlsx|xls|docx|doc|pfx|p12|cer|pages|numbers|sped)$/i
             end
      if want && !extracted_keys[att[:key]]
        clean = File.basename(att[:name].tr("\\", "/")).gsub(/[\/:*?"<>|\r\n\t]+/, "_").strip
        File.binwrite(File.join(dest_dir, clean), att[:bytes])
        extracted_keys[att[:key]] = true
        collected << "Anexo (`#{clean}`)"
      end
    end

    # Extrai arquivos solicitados de dentro de ZIPs anexados ao próprio EML (ex.: Documentos_Anexo.zip)
    if !eml_zip_atts.empty? && !req_non_zip.empty?
      Dir.mktmpdir("emlzip_") do |eztmp|
        eml_zip_atts.each_with_index do |zatt, zi|
          zpath = File.join(eztmp, "att_#{zi}.zip")
          File.binwrite(zpath, zatt[:bytes])
          zentries = read_zip_entries_clean(zpath)
          next if zentries.empty?

          req_non_zip.each do |req_f|
            rk = norm_key(req_f)
            next if extracted_keys.keys.any? { |ek| ek == rk || (rk.length >= 10 && ek.include?(rk)) || (ek.length >= 10 && rk.include?(ek)) }
            req_ext = File.extname(req_f).downcase
            same_ext = zentries.select { |e| req_ext.empty? || File.extname(e[:basename]).downcase == req_ext }
            hit = same_ext.find { |e| e[:key] == rk } ||
                  same_ext.find { |e| (rk.length >= 10 && e[:key].include?(rk)) || (e[:key].length >= 12 && rk.include?(e[:key])) }
            next unless hit
            extracted_bn = extract_zip_hit(zpath, hit, dest_dir)
            if extracted_bn
              extracted_keys[hit[:key]] = true
              collected << "ZIP EML `#{zatt[:name]}` (`#{extracted_bn}`)"
            end
          end
        end
      end
    end

    # Respostas de confirmação do destinatário (apenas quando o e-mail principal foi enviado pelo remetente configurado)
    if best_em[:is_sent]
      find_reply_emls(best_em, eml_index).each_with_index do |rep, ridx|
        next if reply_seen[rep[:path]] || matched_emls.any? { |me| me[:path] == rep[:path] }
        reply_seen[rep[:path]] = true
        FileUtils.cp(rep[:path], File.join(dest_dir, format("02_Email_Confirmacao_%02d__%s", reply_seen.size, rep[:basename])))
        collected << "EML Confirmação (`#{rep[:basename]}`)"
      end
    end
  end

  # 2. Para ficheiros mencionados que ainda não foram extraídos: procura em ZIPs mencionados ou em 01-Fontes/WhatsApp
  rec[:arquivos].reject { |f| f =~ /\.zip$/i }.each do |req_f|
    rk = norm_key(req_f)
    next if extracted_keys.keys.any? { |ek| ek == rk || (rk.length >= 10 && ek.include?(rk)) || (ek.length >= 10 && rk.include?(ek)) }

    # 2a. Procura em ZIPs (priorizando match EXATO de nome antes de match parcial)
    found = false
    preferred_zips = zip_index.select { |z| norm_key(rec[:texto]).include?(z[:key].sub(/\.zip\z/, "")) }
    search_zips = preferred_zips.empty? ? zip_index : (preferred_zips + (zip_index - preferred_zips))
    search_zips.each do |z|
      req_ext = File.extname(req_f).downcase
      same_ext = z[:entries].select { |e| req_ext.empty? || File.extname(e[:basename]).downcase == req_ext }
      hit = same_ext.find { |e| e[:key] == rk } ||
            same_ext.find { |e| (rk.length >= 10 && e[:key].include?(rk)) || (e[:key].length >= 12 && rk.include?(e[:key])) }
      if hit
        extracted_bn = extract_zip_hit(z[:path], hit, dest_dir)
        if extracted_bn
          extracted_keys[hit[:key]] = true
          collected << "ZIP `#{z[:basename]}` (`#{extracted_bn}`)"
          found = true
          break
        end
      end
    end
    next if found

    # 2b. Procura em ficheiros soltos (01-Fontes e pastas WhatsApp irmãs) — SEMPRE priorizando match EXATO de nome e respeitando a origem do canal
    req_ext = File.extname(req_f).downcase
    prefer_wa = !!(rec[:canal].to_s =~ /WhatsApp/i || req_f =~ /\A\d{8}-/)
    ordered_loose = if prefer_wa
                      loose_files.select { |lf| lf[:source] == "WhatsApp" } + loose_files.reject { |lf| lf[:source] == "WhatsApp" }
                    else
                      loose_files
                    end
    same_ext_loose = ordered_loose.select { |lf| req_ext.empty? || File.extname(lf[:basename]).downcase == req_ext }
    lhit = same_ext_loose.find { |lf| lf[:key] == rk } ||
           same_ext_loose.find { |lf| (rk.length >= 10 && lf[:key].include?(rk)) || (lf[:key].length >= 12 && rk.include?(lf[:key])) }
    if lhit
      FileUtils.cp(lhit[:path], File.join(dest_dir, lhit[:basename]))
      extracted_keys[lhit[:key]] = true
      collected << "#{lhit[:source]} (`#{lhit[:basename]}`)"
    end
  end

  # 2c. Fallback para certificados digitais citados pelo código (ex.: 0000-0000-0000-0000) sem o nome completo do .pdf
  if collected.empty? && rec[:texto] =~ /\b(\d{4}-\d{4}-\d{4}-\d{4})\b/
    cert_code = norm_key(Regexp.last_match(1))
    lhit = loose_files.find { |lf| lf[:key].include?(cert_code) }
    if lhit
      FileUtils.cp(lhit[:path], File.join(dest_dir, lhit[:basename]))
      extracted_keys[lhit[:key]] = true
      collected << "#{lhit[:source]} (`#{lhit[:basename]}`)"
    end
  end

  # 3. Trechos de WhatsApp se o registo citar WhatsApp ou chats configurados (prioriza a coluna Canal para não cruzar chats)
  wa_scope = (rec[:canal].to_s =~ /WhatsApp|0[1-9]-/i) ? rec[:canal].to_s : rec[:texto].to_s
  if wa_scope =~ /WhatsApp|\bWA\b|0[1-9]-(?:Chatwhatsapp_)?/i && !rec[:todas_datas].empty?
    wa_chats.each do |wname, wpath|
      want = if !WHATSAPP_CHANNELS.empty?
               WHATSAPP_CHANNELS.any? { |ch| wa_scope =~ ch[:scope_regex] && wname =~ ch[:filename_regex] }
             else
               # Fallback genérico: casa prefixo numérico (ex.: 01-, 02-) ou inclui todos quando há apenas 1 chat
               pref = wa_scope[/\b(0[1-9])-(?:Chatwhatsapp_)?/i, 1] || wa_scope[/\bWA\s*\((0[1-9])\)/i, 1]
               pref ? (wname =~ /\b#{pref}-/i) : (wa_chats.size == 1)
             end
      next unless want
      wn = extract_wa_for_dates(wpath, rec[:todas_datas], "#{wname.sub(/^00_WhatsApp_Chat_/, '').sub(/_Parte_\d+\.txt$/, '')}_#{date_slug}", dest_dir)
      collected << "WhatsApp (`#{wn}`)" if wn
    end
  end

  row_lbl = row_code
  if collected.empty?
    unmatched_rows << safe_to_utf8("##{row_lbl} — #{rec[:titulo]} (#{rec[:data] || "sem data"})")
    FileUtils.rmdir(dest_dir) rescue nil
  else
    matched_count += 1
    safe_collected = collected.map { |c| safe_to_utf8(c) }.join("<br>")
    safe_title = safe_to_utf8(rec[:titulo])
    safe_ordem = safe_to_utf8(rec[:ordem])
    safe_rel = safe_to_utf8(rel_dir)
    index_lines << "| #{row_lbl} | #{safe_title}#{safe_ordem.empty? ? "" : " (#{safe_ordem})"} | #{rec[:data] || "-"}#{rec[:hora] ? " #{rec[:hora]}" : ""} | `#{safe_rel}` | #{safe_collected} |"
  end
end

index_lines << ""
index_lines << "## Resumo"
index_lines << "- **Total de itens lidos no relatório:** #{records.size}"
index_lines << "- **Itens organizados com ficheiros correspondentes:** #{matched_count} / #{records.size}"
index_lines << "- **Itens sem correspondência automática:** #{unmatched_rows.size}"
unmatched_rows.each { |u| index_lines << "  - #{safe_to_utf8(u)}" }

File.write(File.join(out_root, "00_Indice_Mestre_#{report_stem}.md"), index_lines.map { |l| safe_to_utf8(l) }.join("\n") + "\n", encoding: "UTF-8")

puts "ORGANIZACAO_OK #{matched_count}/#{records.size} -> #{out_root}"
unmatched_rows.each { |u| puts "SEM_MATCH: #{u}" }
