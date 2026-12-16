#!/bin/zsh
# Exporta todos os e-mails SELECIONADOS no Apple Mail (ideal para Smart Mailboxes multi-conta).
# Usa AppleScriptObjC com timeout rígido (15s por e-mail) para nunca travar em e-mails corrompidos/pesados.
# Retomável: pula automaticamente e-mails cujo Message-ID já foi exportado na pasta destino.
#
# Uso:
#   1) No Apple Mail, abra a Smart Mailbox, clique na lista de e-mails e aperte Cmd+A.
#   2) Execute: ~/exportar_emails_mail.sh "/caminho/para/01-Fontes"

dest="$1"
if [[ -z "$dest" ]]; then
  dest="$HOME/Desktop/Emails_Exportados_$(date '+%Y%m%d_%H%M%S')"
  echo "Nenhuma pasta informada. Usando: $dest"
fi

mkdir -p "$dest" || { echo "Erro ao criar pasta de destino: $dest" >&2; exit 1; }

QA_STATUS_DIR="/tmp/quickactions_status"
QA_STATUS_FILE="${QA_STATUS_DIR}/qa4_$$.status"
QA_ALVO=$(basename "$dest")
QA_START_TS=$(date '+%Y-%m-%d %H:%M:%S')
mkdir -p "$QA_STATUS_DIR"
qa4_cleanup() {
  rm -f "$QA_STATUS_FILE" "${QA_STATUS_FILE}.tmp" "$existing_ids_file" 2>/dev/null || true
  rmdir "$QA_STATUS_DIR" 2>/dev/null || true
}
trap qa4_cleanup EXIT INT TERM
{
  echo "quick_action: 4. Exportar E-mails do Mail"
  echo "alvo: ${QA_ALVO}"
  echo "pid: $$"
  echo "inicio: ${QA_START_TS}"
  echo "atualizado: ${QA_START_TS}"
  echo "progresso: 1.0%"
  echo "etapa: Indexando e-mails existentes e lendo seleção no Apple Mail"
  echo "detalhe: ${dest}"
} > "${QA_STATUS_FILE}.tmp" 2>/dev/null && mv -f "${QA_STATUS_FILE}.tmp" "$QA_STATUS_FILE" 2>/dev/null || true

# Pré-indexa Message-IDs já exportados em .eml na pasta (permite retomar instantaneamente sem duplicar)
existing_ids_file="/tmp/mail_existing_ids_$$.txt"
/usr/bin/ruby -e '
  dir = ARGV[0]
  ids = {}
  Dir.glob(File.join(dir, "*.eml")).each do |f|
    begin
      File.foreach(f, encoding: "BINARY") do |line|
        break if line == "\r\n" || line == "\n"
        if line =~ /\AMessage-ID:\s*(.+)\z/i
          id = Regexp.last_match(1).strip.gsub(/^<|>$/, "")
          ids[id] = true unless id.empty?
          break
        end
      end
    rescue StandardError
    end
  end
  puts ids.keys.join("\n")
' "$dest" > "$existing_ids_file" 2>/dev/null

osascript - "$dest" "$existing_ids_file" "$QA_STATUS_FILE" "$QA_ALVO" "$QA_START_TS" << 'APPLESCRIPT_EOF'
use AppleScript version "2.4"
use framework "Foundation"
use scripting additions

on padNum(n, width)
	set s to (n as text)
	repeat while (length of s) < width
		set s to "0" & s
	end repeat
	return s
end padNum

on formatDateTS(d)
	try
		set yr to year of d as integer
		set mo to month of d as integer
		set dy to day of d as integer
		set secs to time of d as integer
		set hr to secs div 3600
		set mn to (secs mod 3600) div 60
		set sc to secs mod 60
		return (yr as text) & my padNum(mo, 2) & my padNum(dy, 2) & "_" & my padNum(hr, 2) & my padNum(mn, 2) & my padNum(sc, 2)
	on error
		return "00000000_000000"
	end try
end formatDateTS

on sanitizeText(strVal, maxLen)
	try
		set ns to current application's NSString's stringWithString:(strVal as text)
		set ns to ns's stringByFoldingWithOptions:(current application's NSDiacriticInsensitiveSearch) locale:(missing value)
		set cleaned to (ns's stringByReplacingOccurrencesOfString:"[^A-Za-z0-9._ -]+" withString:"_" options:(current application's NSRegularExpressionSearch) range:{0, ns's |length|()})
		set cleaned to (cleaned's stringByReplacingOccurrencesOfString:"\\s+" withString:"_" options:(current application's NSRegularExpressionSearch) range:{0, cleaned's |length|()})
		set cleaned to (cleaned's stringByReplacingOccurrencesOfString:"_+" withString:"_" options:(current application's NSRegularExpressionSearch) range:{0, cleaned's |length|()})
		set cleaned to (cleaned's stringByTrimmingCharactersInSet:(current application's NSCharacterSet's characterSetWithCharactersInString:"_"))
		set outStr to cleaned as text
		if outStr is "" then set outStr to "sem_assunto"
		if (length of outStr) > maxLen then set outStr to text 1 thru maxLen of outStr
		return outStr
	on error
		return "sem_assunto"
	end try
end sanitizeText

on writeTextFile(filePath, contentStr)
	set nsStr to current application's NSString's stringWithString:(contentStr as text)
	set ok to nsStr's writeToFile:filePath atomically:true encoding:(current application's NSUTF8StringEncoding) |error|:(missing value)
	if not (ok as boolean) then
		set ok to nsStr's writeToFile:filePath atomically:true encoding:(current application's NSISOLatin1StringEncoding) |error|:(missing value)
	end if
	return (ok as boolean)
end writeTextFile

on cleanHeaderLine(strVal)
	try
		set ns to current application's NSString's stringWithString:(strVal as text)
		set cleaned to (ns's stringByReplacingOccurrencesOfString:"[\\r\\n]+" withString:" " options:(current application's NSRegularExpressionSearch) range:{0, ns's |length|()})
		return cleaned as text
	on error
		return ""
	end try
end cleanHeaderLine

on joinList(theList, delim)
	set oldTIDs to AppleScript's text item delimiters
	set AppleScript's text item delimiters to delim
	set outText to theList as text
	set AppleScript's text item delimiters to oldTIDs
	return outText
end joinList

on run argv
	set outDir to item 1 of argv
	set existingIdsPath to item 2 of argv
	set statusFilePath to ""
	set alvoLabel to ""
	set startTSLabel to ""
	if (count of argv) >= 5 then
		set statusFilePath to item 3 of argv
		set alvoLabel to item 4 of argv
		set startTSLabel to item 5 of argv
	end if

	-- Carrega conjunto de Message-IDs já exportados
	set existingSet to current application's NSMutableSet's alloc()'s init()
	try
		set rawIds to current application's NSString's stringWithContentsOfFile:existingIdsPath encoding:(current application's NSUTF8StringEncoding) |error|:(missing value)
		if rawIds is not missing value then
			set idArr to rawIds's componentsSeparatedByString:linefeed
			repeat with anId in idArr
				if (anId's |length|()) > 0 then
					existingSet's addObject:anId
				end if
			end repeat
		end if
	end try

	tell application "System Events"
		set mailRunning to (exists process "Mail")
	end tell
	if not mailRunning then
		log "ERRO: O Apple Mail não está aberto. Abra o Mail, selecione os e-mails na Smart Mailbox (Cmd+A) e tente novamente."
		error number -128
	end if

	tell application "Mail"
		if (count of message viewers) is 0 then
			log "ERRO: Nenhuma janela do Apple Mail encontrada."
			error number -128
		end if
		with timeout of 30 seconds
			set msgs to selected messages of message viewer 1
		end timeout
	end tell

	set totalCount to count of msgs
	if totalCount is 0 then
		log "ERRO: Nenhum e-mail selecionado no Apple Mail. Abra a Smart Mailbox, clique na lista, aperte Cmd+A e rode novamente."
		error number -128
	end if

	log "Iniciando exportação de " & totalCount & " e-mail(s) selecionado(s) para: " & outDir

	set okCount to 0
	set fallbackCount to 0
	set skipCount to 0
	set errCount to 0
	set logLines to {"=== LOG DE EXPORTAÇÃO APPLE MAIL (SMART MAILBOX) ===", "Pasta destino: " & outDir, "Total selecionado: " & totalCount, ""}

	repeat with i from 1 to totalCount
		set idxStr to (my padNum(i, 4)) & "/" & (my padNum(totalCount, 4))
		if statusFilePath is not "" then
			try
				set pctTenth to (((i - 1) * 1000) div totalCount)
				set pctVal to ((pctTenth div 10) as text) & "." & ((pctTenth mod 10) as text)
				set df to current application's NSDateFormatter's alloc()'s init()
				df's setDateFormat:"yyyy-MM-dd HH:mm:ss"
				set nowTS to (df's stringFromDate:(current application's NSDate's |date|())) as text
				set stTxt to "quick_action: 4. Exportar E-mails do Mail" & linefeed & "alvo: " & alvoLabel & linefeed & "inicio: " & startTSLabel & linefeed & "atualizado: " & nowTS & linefeed & "progresso: " & pctVal & "%" & linefeed & "etapa: Exportando e-mail " & i & "/" & totalCount & " (OK: " & okCount & " | Já exist.: " & skipCount & " | Erros: " & errCount & ")" & linefeed & "detalhe: " & outDir & linefeed
				my writeTextFile(statusFilePath, stTxt)
			end try
		end if
		try
			set m to item i of msgs
			set subj to "sem_assunto"
			set senderStr to ""
			set dt to missing value
			set msgIdStr to ""
			set mailDbId to i
			set mboxName to ""
			set acctName to ""
			set attNames to {}

			tell application "Mail"
				with timeout of 8 seconds
					try
						set subj to (subject of m) as text
					end try
					try
						set senderStr to (sender of m) as text
					end try
					try
						set dt to date received of m
					on error
						try
							set dt to date sent of m
						end try
					end try
					try
						set msgIdStr to (message id of m) as text
					end try
					try
						set mailDbId to (id of m) as integer
					end try
					try
						set mboxName to (name of mailbox of m) as text
					end try
					try
						set acctName to (name of account of mailbox of m) as text
					end try
					try
						set attNames to name of every mail attachment of m
					end try
				end timeout
			end tell

			-- Limpa <...> do Message-ID para deduplicar
			set cleanMsgId to msgIdStr
			if cleanMsgId starts with "<" and cleanMsgId ends with ">" and (length of cleanMsgId) > 2 then
				set cleanMsgId to text 2 thru -2 of cleanMsgId
			end if

			set ts to my formatDateTS(dt)

			if cleanMsgId is not "" and ((existingSet's containsObject:cleanMsgId) as boolean) then
				set skipCount to skipCount + 1
				set end of logLines to "[SKIP] " & idxStr & " | " & ts & " | " & acctName & "/" & mboxName & " | " & subj & " (já exportado)"
			else
				set attCount to count of attNames
				set attJoined to my joinList(attNames, " ; ")
				set fname to ts & "_" & (my padNum(mailDbId, 6)) & "_" & (my sanitizeText(subj, 55)) & ".eml"
				set fpath to outDir & "/" & fname

				set rawSource to ""
				set srcTimedOut to false
				try
					tell application "Mail"
						with timeout of 15 seconds
							set rawSource to source of m
						end timeout
					end tell
				on error errMsg
					set rawSource to ""
					set srcTimedOut to true
				end try

				set crlf to return & linefeed
				set xHeaders to "X-Export-Account: " & (my cleanHeaderLine(acctName)) & crlf & "X-Export-Mailbox: " & (my cleanHeaderLine(mboxName)) & crlf
				if attCount > 0 then
					set xHeaders to xHeaders & "X-Export-MailApp-Attachments: " & (my cleanHeaderLine(attJoined)) & crlf
				end if

				if rawSource is not "" then
					my writeTextFile(fpath, xHeaders & rawSource)
					if cleanMsgId is not "" then existingSet's addObject:cleanMsgId
					set okCount to okCount + 1
					set shortSubj to subj
					if (length of shortSubj) > 55 then set shortSubj to text 1 thru 55 of shortSubj
					log "[" & idxStr & "] OK       | " & ts & " | " & acctName & " | Anexos: " & attCount & " | " & shortSubj
					set end of logLines to "[OK] " & idxStr & " | " & fname & " | Conta: " & acctName & "/" & mboxName & " | Anexos(" & attCount & "): " & attJoined
				else
					-- Fallback rápido (timeout 8s, sem travar salvando anexos no sandbox do Mail)
					set toStr to ""
					set ccStr to ""
					set bodyStr to ""
					tell application "Mail"
						with timeout of 8 seconds
							try
								set toStr to my joinList(address of every to recipient of m, ", ")
							end try
							try
								set ccStr to my joinList(address of every cc recipient of m, ", ")
							end try
							try
								set bodyStr to (content of m) as text
							end try
						end timeout
					end tell

					set dateTxt to ""
					try
						if dt is not missing value then set dateTxt to (dt as text)
					end try

					set synth to xHeaders & "X-Export-Fallback: true" & crlf & "From: " & (my cleanHeaderLine(senderStr)) & crlf & "To: " & (my cleanHeaderLine(toStr)) & crlf
					if ccStr is not "" then set synth to synth & "Cc: " & (my cleanHeaderLine(ccStr)) & crlf
					if cleanMsgId is not "" then set synth to synth & "Message-ID: <" & cleanMsgId & ">" & crlf
					set synth to synth & "Date: " & (my cleanHeaderLine(dateTxt)) & crlf & "Subject: " & (my cleanHeaderLine(subj)) & crlf & "Content-Type: text/plain; charset=UTF-8" & crlf & crlf & bodyStr

					my writeTextFile(fpath, synth)
					if cleanMsgId is not "" then existingSet's addObject:cleanMsgId
					set fallbackCount to fallbackCount + 1
					set shortSubj to subj
					if (length of shortSubj) > 55 then set shortSubj to text 1 thru 55 of shortSubj
					log "[" & idxStr & "] FALLBACK | " & ts & " | " & acctName & " | Anexos: " & attCount & " | " & shortSubj
					set end of logLines to "[FALLBACK - source timeout/indisponível] " & idxStr & " | " & fname & " | Conta: " & acctName & "/" & mboxName & " | Anexos(" & attCount & "): " & attJoined
				end if
			end if
		on error errMsg
			set errCount to errCount + 1
			log "[" & idxStr & "] ERRO     | " & errMsg
			set end of logLines to "[ERRO] " & idxStr & " -> " & errMsg
		end try
	end repeat

	set end of logLines to ""
	set end of logLines to "=== RESUMO DA EXPORTAÇÃO ==="
	set end of logLines to "Total selecionado: " & totalCount
	set end of logLines to "Exportados completos (.eml MIME bruto): " & okCount
	set end of logLines to "Exportados via fallback (sem source MIME): " & fallbackCount
	set end of logLines to "Ignorados (já exportados anteriormente): " & skipCount
	set end of logLines to "Erros: " & errCount

	set logPath to outDir & "/00_Log_Exportacao_Mail.txt"
	my writeTextFile(logPath, (my joinList(logLines, linefeed)) & linefeed)

	log "Concluído! OK: " & okCount & " | Fallback: " & fallbackCount & " | Já existentes: " & skipCount & " | Erros: " & errCount
	log "Log salvo em: " & logPath
end run
APPLESCRIPT_EOF

rm -f "$existing_ids_file"
chflags nohidden "$dest"/*.eml "$dest"/00_Log_Exportacao_Mail.txt 2>/dev/null || true
osascript -e "display notification \"Exportação do Apple Mail concluída! Veja 00_Log_Exportacao_Mail.txt.\" with title \"Exportar E-mails Mail\"" 2>/dev/null || true
