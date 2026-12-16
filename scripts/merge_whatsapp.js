ObjC.import("Foundation");
function run(argv) {
  const cwd = argv[0];
  const fm = $.NSFileManager.defaultManager;
  const chatPath = `${cwd}/_chat.txt`;
  if (!fm.fileExistsAtPath(chatPath)) return;
  const files = ObjC.unwrap(fm.contentsOfDirectoryAtPathError(cwd, null)).map(f => f.js);
  const txtMap = {};
  files.forEach(f => {
    if (f.toLowerCase().endsWith(".txt") && f !== "_chat.txt") {
      const cleanName = f.includes("__") ? f.split("__").slice(1).join("__") : f;
      const baseKey = cleanName.slice(0, -4);
      txtMap[baseKey] = f;
      txtMap[f.slice(0, -4)] = f;
    }
  });
  const rawChat = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(chatPath, $.NSUTF8StringEncoding, null)) || "";
  const lines = rawChat.split(/\r?\n/);
  const out = [];
  const used = new Set();
  const consolidated = [];
  const re = /([A-Za-z0-9_.-]+\.(?:opus|ogg|m4a|mp3|wav))/i;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    out.push(line);
    const m = line.match(re);
    if (m) {
      const audioName = m[1];
      const base = audioName.replace(/\.[^.]+$/, "");
      if (txtMap[base]) {
        const tFile = txtMap[base];
        const tPath = `${cwd}/${tFile}`;
        const tContent = (ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(tPath, $.NSUTF8StringEncoding, null)) || "").trim();
        out.push(`   >>> [TRANSCRIÇÃO DO ÁUDIO ${audioName}]: ${tContent}`);
        if (!used.has(tFile)) {
          consolidated.push(`============================================================\nÁUDIO: ${audioName}\n============================================================\n${tContent}\n`);
          used.add(tFile);
        }
      }
    }
  }
  $(out.join("\n")).writeToFileAtomicallyEncodingError(chatPath, true, $.NSUTF8StringEncoding, null);
  if (consolidated.length > 0) {
    $(consolidated.join("\n")).writeToFileAtomicallyEncodingError(`${cwd}/_transcricoes_consolidadas.tmp`, true, $.NSUTF8StringEncoding, null);
  }
  used.forEach(u => fm.removeItemAtPathError(`${cwd}/${u}`, null));
  if (used.size > 0) {
    files.forEach(f => {
      if (/\.(opus|ogg|m4a|mp3|wav)$/i.test(f)) fm.removeItemAtPathError(`${cwd}/${f}`, null);
    });
  }
}
