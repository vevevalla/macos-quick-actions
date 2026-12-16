#!/usr/bin/env ruby
# frozen_string_literal: true

# Converte trechos de WhatsApp (03_WhatsApp_*.txt) em PDFs A4 visuais em formato de balões de conversa.
# - Preserva os .txt originais intactos
# - Renderiza cabeçalho formal + balões (remetente próprio configurável via WA_OWNER_REGEX à direita em verde, interlocutor à esquerda em branco)
# - Destaca anexos (<attached: ...>) e transcrições de áudio (>>> [TRANSCRIÇÃO DO ÁUDIO ...])
# - Deduplica por SHA-256 e atualiza 00_Indice_Mestre*.md com "+ .pdf"
#
# Uso: /usr/bin/ruby ~/whatsapp_to_pdf.rb <pasta_alvo>

require "cgi"
require "digest"
require "fileutils"
require "open3"
require "tmpdir"

Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

target_dir = ARGV[0]
abort "Uso: whatsapp_to_pdf.rb <pasta_alvo>" unless target_dir && File.directory?(target_dir)

CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HAS_CHROME = File.executable?(CHROME_BIN)
OWNER_RE = Regexp.new(ENV.fetch("WA_OWNER_REGEX", "\\b(Me|Eu|Owner)\\b"), Regexp::IGNORECASE)

def h_esc(s)
  CGI.escapeHTML(s.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "?"))
end

def strip_bidi(s)
  s.to_s.gsub(/[\u200E\u200F\u202A-\u202E\uFEFF]/, "")
end

def parse_whatsapp_txt(path)
  raw_lines = File.readlines(path, encoding: "UTF-8:UTF-8", invalid: :replace, undef: :replace)
  chat_title = File.basename(path, ".txt").sub(/\A03_WhatsApp_/, "")
  source_chat = nil
  messages = []
  dates_seen = []

  raw_lines.each do |raw|
    line = strip_bidi(raw).rstrip
    if line =~ /\A===\s*TRECHO WHATSAPP\s*\(([^)]+)\)\s*===\z/i
      source_chat = Regexp.last_match(1).strip
      next
    end
    next if line.strip.empty? && messages.empty?

    if line =~ /\A\[?(\d{2}\/\d{2}\/\d{2,4})[,\s]+(\d{2}:\d{2}(?::\d{2})?)\]?\s+([^:]+?):\s*(.*)\z/
      dt = Regexp.last_match(1)
      tm = Regexp.last_match(2)
      sender = Regexp.last_match(3).strip
      body = Regexp.last_match(4).strip
      dates_seen << dt unless dates_seen.include?(dt)
      messages << {
        date: dt,
        time: tm,
        sender: sender,
        is_me: !!(sender =~ OWNER_RE),
        lines: [body]
      }
    elsif !messages.empty?
      messages.last[:lines] << line.strip unless line.strip.empty?
    end
  end

  {
    src_name: File.basename(path),
    chat_title: chat_title,
    source_chat: source_chat || File.basename(path),
    dates: dates_seen,
    messages: messages
  }
end

def format_msg_body(lines)
  html_parts = []
  in_audio = false
  audio_title = nil
  audio_lines = []

  flush_audio = lambda do
    return unless in_audio
    body_html = audio_lines.map { |al| %(<div>#{h_esc(al)}</div>) }.join("\n")
    html_parts << %(<div class="audio-box"><div class="audio-lbl">Transcrição automática do áudio (<code>#{h_esc(audio_title)}</code>):</div>#{body_html}</div>)
    in_audio = false
    audio_title = nil
    audio_lines = []
  end

  lines.each do |l|
    next if l.nil? || l.empty?
    if l =~ /\A>>>\s*\[TRANSCRI[ÇC][ÃA]O DO [ÁA]UDIO\s+([^\]]+)\]:\s*(.*)\z/i
      flush_audio.call
      in_audio = true
      audio_title = Regexp.last_match(1).strip
      first_txt = Regexp.last_match(2).strip
      audio_lines << first_txt unless first_txt.empty?
    elsif l =~ /<attached:\s*([^>]+)>/i
      flush_audio.call
      att = Regexp.last_match(1).strip
      before = l.sub(/<attached:\s*[^>]+>/i, "").strip
      html_parts << %(<div class="msg-line">#{h_esc(before)}</div>) unless before.empty?
      html_parts << %(<div class="att-pill">Anexo enviado no chat: <code>#{h_esc(att)}</code></div>)
    elsif in_audio
      audio_lines << l
    else
      html_parts << %(<div class="msg-line">#{h_esc(l)}</div>)
    end
  end
  flush_audio.call
  html_parts.join("\n")
end

def build_whatsapp_html(data)
  bubbles = []
  last_date = nil
  data[:messages].each do |m|
    if m[:date] != last_date
      bubbles << %(<div class="date-sep"><span>#{h_esc(m[:date])}</span></div>)
      last_date = m[:date]
    end
    side_cls = m[:is_me] ? "row-me" : "row-them"
    bub_cls = m[:is_me] ? "bubble bubble-me" : "bubble bubble-them"
    bubbles << <<~HTML
      <div class="msg-row #{side_cls}">
        <div class="#{bub_cls}">
          <div class="msg-meta"><span class="sender">#{h_esc(m[:sender])}</span> <span class="ts">#{h_esc(m[:date])} · #{h_esc(m[:time])}</span></div>
          <div class="msg-body">#{format_msg_body(m[:lines])}</div>
        </div>
      </div>
    HTML
  end

  <<~HTML
    <!DOCTYPE html>
    <html lang="pt-BR">
    <head>
      <meta charset="UTF-8">
      <title>WhatsApp — #{h_esc(data[:chat_title])}</title>
      <style>
        @page { size: A4; margin: 12mm 14mm; }
        body { font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif; font-size: 11px; line-height: 1.45; color: #1e293b; margin: 0; padding: 0; background: #ffffff; }
        .hdr-box { border: 1px solid #cbd5e1; border-top: 4px solid #075e54; border-radius: 5px; background: #f8fafc; padding: 10px 14px; margin-bottom: 12px; }
        .hdr-title { font-size: 14px; font-weight: 700; color: #0f172a; margin: 0 0 6px 0; }
        .meta { width: 100%; border-collapse: collapse; font-size: 10.5px; }
        .meta th { text-align: left; color: #475569; width: 125px; padding: 2px 6px 2px 0; font-weight: 600; }
        .meta td { padding: 2px 0; word-break: break-word; }
        code { font-family: Menlo, Consolas, monospace; font-size: 9.6px; background: #eef2f7; padding: 1px 4px; border-radius: 3px; }
        .chat-wrap { background: #efeae2; border: 1px solid #d6d3cd; border-radius: 6px; padding: 12px 14px; }
        .date-sep { text-align: center; margin: 8px 0 10px 0; break-after: avoid; }
        .date-sep span { display: inline-block; background: #e2e8f0; color: #334155; font-size: 10px; font-weight: 600; padding: 2px 10px; border-radius: 10px; }
        .msg-row { display: flex; margin-bottom: 7px; break-inside: avoid; }
        .row-me { justify-content: flex-end; }
        .row-them { justify-content: flex-start; }
        .bubble { max-width: 80%; padding: 7px 10px; border-radius: 8px; box-shadow: 0 1px 1px rgba(0,0,0,0.08); word-break: break-word; overflow-wrap: anywhere; }
        .bubble-me { background: #dcf8c6; border: 1px solid #b8e09b; }
        .bubble-them { background: #ffffff; border: 1px solid #dcdcdc; }
        .msg-meta { display: flex; justify-content: space-between; gap: 10px; font-size: 9.5px; margin-bottom: 3px; }
        .sender { font-weight: 700; color: #075e54; }
        .bubble-me .sender { color: #166534; }
        .ts { color: #64748b; white-space: nowrap; }
        .msg-line { margin: 1px 0; }
        .att-pill { margin-top: 4px; padding: 4px 7px; background: #eff6ff; border: 1px solid #bfdbfe; border-radius: 4px; font-size: 10px; color: #1e40af; }
        .audio-box { margin-top: 5px; padding: 5px 8px; background: #fffbeb; border-left: 3px solid #d97706; border-radius: 3px; font-size: 10.2px; color: #78350f; }
        .audio-lbl { font-weight: 700; margin-bottom: 2px; }
        .footnote { margin-top: 12px; padding: 8px 11px; background: #f8fafc; border: 1px solid #cbd5e1; border-radius: 5px; font-size: 9.5px; line-height: 1.4; color: #475569; break-inside: avoid; }
      </style>
    </head>
    <body>
      <div class="hdr-box">
        <div class="hdr-title">Registro de Conversa WhatsApp — #{h_esc(data[:chat_title])}</div>
        <table class="meta">
          <tr><th>Chat de origem:</th><td><code>#{h_esc(data[:source_chat])}</code></td></tr>
          <tr><th>Data(s) do trecho:</th><td>#{h_esc(data[:dates].empty? ? "-" : data[:dates].join(", "))}</td></tr>
          <tr><th>Mensagens no trecho:</th><td>#{data[:messages].size}</td></tr>
          <tr><th>Ficheiro .txt:</th><td><code>#{h_esc(data[:src_name])}</code></td></tr>
        </table>
      </div>
      <div class="chat-wrap">
        #{bubbles.join("\n")}
      </div>
      <div class="footnote">
        <strong>Nota metodológica:</strong> Este PDF é uma formatação visual gerada diretamente, linha por linha e sem alterações de conteúdo, a partir da exportação de texto do WhatsApp (<code>#{h_esc(data[:src_name])}</code>). Datas e horários seguem o fuso horário gravado pelo dispositivo na exportação original. Blocos destacados como <em>Transcrição automática do áudio</em> são auxiliares de leitura gerados por reconhecimento de voz — para conferência integral, prevalece sempre o arquivo de áudio original (<code>.opus</code>) indicado na etiqueta azul acima de cada transcrição.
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
  out, st = Open3.capture2("/usr/sbin/cupsfilter", "-m", "application/pdf", html_path)
  if st.success? && !out.empty?
    File.binwrite(pdf_path, out)
    return true
  end
  false
end

txts = Dir.glob(File.join(target_dir, "**", "03_WhatsApp_*.txt")).sort
if txts.empty?
  puts "WA_TO_PDF_OK 0/0 (nenhum 03_WhatsApp_*.txt encontrado)"
  exit 0
end

groups = Hash.new { |h, k| h[k] = [] }
txts.each { |tp| groups[Digest::SHA256.file(tp).hexdigest] << tp }

ok_files = 0
err_files = 0

qa_status_file = ENV["QA_STATUS_FILE"]
qa_alvo = ENV["QA_ALVO"] || File.basename(target_dir)
qa_start = ENV["QA_START_TS"] || Time.now.strftime("%Y-%m-%d %H:%M:%S")
total_groups = [groups.size, 1].max

Dir.mktmpdir("wa2pdf_") do |tmpdir|
  chrome_profile = File.join(tmpdir, "chrome_prof")
  FileUtils.mkdir_p(chrome_profile)

  groups.each_with_index do |(_sha, paths), idx|
    first_txt = paths.first
    if qa_status_file && !qa_status_file.empty?
      pct = format("%.1f", 80.0 + (18.0 * idx / total_groups))
      st_txt = "quick_action: 5. Organizar por Relatório\nalvo: #{qa_alvo}\npid: #{Process.pid}\ninicio: #{qa_start}\natualizado: #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}\nprogresso: #{pct}%\netapa: Convertendo chats WhatsApp para PDF (#{idx + 1}/#{groups.size})\ndetalhe: #{File.basename(first_txt)}\n"
      begin
        File.write("#{qa_status_file}.tmp", st_txt, encoding: "UTF-8")
        File.rename("#{qa_status_file}.tmp", qa_status_file)
      rescue StandardError
      end
    end
    html_path = File.join(tmpdir, "wa_#{idx}.html")
    tmp_pdf = File.join(tmpdir, "wa_#{idx}.pdf")
    begin
      data = parse_whatsapp_txt(first_txt)
      File.write(html_path, build_whatsapp_html(data), encoding: "UTF-8")
      if render_html_to_pdf(html_path, tmp_pdf, chrome_profile)
        paths.each do |tp|
          FileUtils.cp(tmp_pdf, tp.sub(/\.txt\z/i, ".pdf"))
          ok_files += 1
        end
      else
        err_files += paths.size
      end
    rescue StandardError => e
      warn "Erro ao converter #{File.basename(first_txt)}: #{e.message}"
      err_files += paths.size
    end
  end
end

# Sincroniza 00_Indice_Mestre*.md adicionando "+ .pdf" ao lado dos WhatsApp .txt
Dir.glob(File.join(target_dir, "00_Indice_Mestre*.md")).each do |idx_path|
  txt = File.read(idx_path, encoding: "UTF-8")
  unless txt.include?("e cada chat WhatsApp")
    txt.sub!(/Cada `\.eml` possui também uma cópia em `\.pdf` \(A4 pesquisável\) na mesma pasta\./, 'Cada `.eml` e cada chat WhatsApp (`.txt`) possui também uma cópia em `.pdf` (A4 pesquisável) na mesma pasta.')
  end
  txt = txt.gsub(/(WhatsApp \(`[^`]+\.txt`\))(?! \+ `\.pdf`)/, '\1 + `.pdf`')
  File.write(idx_path, txt, encoding: "UTF-8")
end

puts "WA_TO_PDF_OK #{ok_files}/#{txts.size} (unicos renderizados: #{groups.size}, erros: #{err_files})"
