#!/bin/zsh

comprimir_pdf() {
    local pdf="$1"
    [[ "${pdf:l}" != *.pdf ]] && return
    [[ "$pdf" == *_comprimido.pdf ]] && return

    brctl download "$pdf" >/dev/null 2>&1

    local dir=$(dirname "$pdf")
    local base=$(basename "$pdf" .pdf)
    [[ "$pdf" == *.PDF ]] && base=$(basename "$pdf" .PDF)
    local saida="$dir/${base}_comprimido.pdf"

    rm -f "$saida"

    # ETAPA 1: Usa o motor nativo Quartz Filter via JavaScript com ObjC.import('QuartzFilters')
    osascript -l JavaScript - "$pdf" "$saida" << 'JSEOF' >/dev/null 2>&1
    ObjC.import('Quartz');
    ObjC.import('QuartzFilters');
    ObjC.import('Foundation');

    function run(argv) {
        var inURL = $.NSURL.fileURLWithPath(argv[0]);
        var pdfDoc = $.PDFDocument.alloc.initWithURL(inURL);
        if (!pdfDoc) return;

        var filterPaths = [
            '/System/Library/Filters/Reduce File Size.qfilter',
            '/System/Library/PDF Services/Save as PDF-X.qfilter'
        ];
        var qFilter = null;
        for (var i = 0; i < filterPaths.length; i++) {
            var u = $.NSURL.fileURLWithPath(filterPaths[i]);
            qFilter = $.QuartzFilter.quartzFilterWithURL(u);
            if (qFilter) break;
        }
        if (qFilter) {
            var opts = $.NSDictionary.dictionaryWithObjectForKey(qFilter, $.kPDFDocumentQuartzFilterKey || 'QuartzFilter');
            pdfDoc.writeToFileWithOptions(argv[1], opts);
        }
    }
JSEOF

    local orig_size=$(stat -f%z "$pdf" 2>/dev/null || echo 0)
    local new_size=$(stat -f%z "$saida" 2>/dev/null || echo 0)

    # Se a Etapa 1 reduziu o ficheiro, envia o original para a Lixeira e termina
    if [[ $new_size -gt 0 && $new_size -lt $orig_size ]]; then
        osascript -e "tell application \"Finder\" to delete POSIX file \"$pdf\"" >/dev/null 2>&1
        return
    fi

    # ETAPA 2: Se a Etapa 1 não reduziu, tenta a compressão forte página a página
    rm -f "$saida"
    osascript -l JavaScript - "$pdf" "$saida" << 'JSEOF' >/dev/null 2>&1
    ObjC.import('Quartz');
    ObjC.import('AppKit');
    ObjC.import('Foundation');

    function run(argv) {
        var inURL = $.NSURL.fileURLWithPath(argv[0]);
        var pdfDoc = $.PDFDocument.alloc.initWithURL(inURL);
        if (!pdfDoc || pdfDoc.pageCount === 0) return;

        var outDoc = $.PDFDocument.alloc.init;
        var count = pdfDoc.pageCount;

        for (var i = 0; i < count; i++) {
            var pool = $.NSAutoreleasePool.alloc.init;
            var page = pdfDoc.pageAtIndex(i);
            var bounds = page.boundsForBox($.kPDFDisplayBoxMediaBox);
            
            var maxW = 900.0;
            var scale = maxW / bounds.size.width;
            if (scale > 1.0) scale = 1.0;

            var newSize = $.NSMakeSize(bounds.size.width * scale, bounds.size.height * scale);

            var img = $.NSImage.alloc.initWithSize(newSize);
            img.lockFocus;
            $.NSColor.whiteColor.set;
            $.NSRectFill($.NSMakeRect(0, 0, newSize.width, newSize.height));
            
            var ctx = $.NSGraphicsContext.currentContext.CGContext;
            $.CGContextSaveGState(ctx);
            $.CGContextScaleCTM(ctx, scale, scale);
            page.drawWithBoxToContext($.kPDFDisplayBoxMediaBox, ctx);
            $.CGContextRestoreGState(ctx);
            img.unlockFocus;

            var tiffData = img.TIFFRepresentation;
            var rep = $.NSBitmapImageRep.imageRepWithData(tiffData);
            var props = $.NSDictionary.dictionaryWithObjectForKey($(0.35), $.NSImageCompressionFactor);
            var jpgData = rep.representationUsingTypeProperties($.NSBitmapImageFileTypeJPEG, props);
            
            var compressedImg = $.NSImage.alloc.initWithData(jpgData);
            var newPage = $.PDFPage.alloc.initWithImage(compressedImg);
            outDoc.insertPageAtIndex(newPage, i);
            pool.drain;
        }

        outDoc.writeToFile(argv[1]);
    }
JSEOF

    new_size=$(stat -f%z "$saida" 2>/dev/null || echo 0)

    # Trava final em zsh: só mantém se ficou realmente menor que o original!
    if [[ $new_size -gt 0 && $new_size -lt $orig_size ]]; then
        osascript -e "tell application \"Finder\" to delete POSIX file \"$pdf\"" >/dev/null 2>&1
    else
        rm -f "$saida"
    fi
}

for item in "$@"; do
    if [ -d "$item" ]; then
        find "$item" -type f -iname "*.pdf" ! -name "*_comprimido.pdf" | while IFS= read -r f; do
            comprimir_pdf "$f"
        done
    elif [ -f "$item" ]; then
        comprimir_pdf "$item"
    fi
done

osascript -e 'display notification "Compressão híbrida concluída!" with title "3. Comprimir PDFs"'
