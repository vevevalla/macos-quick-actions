#!/bin/bash
cd "$1" || exit 1

ZIP_FILE=$(ls WhatsApp*.zip 2>/dev/null | head -n 1)
[ -z "$ZIP_FILE" ] && ZIP_FILE=$(ls *.zip 2>/dev/null | head -n 1)
[ -z "$ZIP_FILE" ] && osascript -e 'display notification "Nenhum arquivo .zip encontrado." with title "Erro"' && exit 1

mkdir -p "1_EXTRAIDO_WHATSAPP" "2_ENVIAR_TURBOSCRIBE"
unzip -q -o "$ZIP_FILE" -d "1_EXTRAIDO_WHATSAPP"
cd "1_EXTRAIDO_WHATSAPP"

shopt -s nullglob nocaseglob
count=0
for f in *.opus *.mp4 *.m4a *.mp3 *.mov *.aac *.ogg; do
    if cp "$f" "../2_ENVIAR_TURBOSCRIBE/"; then
        rm "$f"
        ((count++))
    fi
done

osascript -e "display notification \"$count ficheiros movidos para 2_ENVIAR_TURBOSCRIBE\" with title \"1. Pronto para TurboScribe!\""
