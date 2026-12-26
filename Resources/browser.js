(() => {
  "use strict";

  const element = (tag, text, className) => {
    const node = document.createElement(tag);
    if (text !== undefined) node.textContent = text;
    if (className) node.className = className;
    return node;
  };
  const directory = new URL(window.location.href);
  directory.hash = "";
  directory.search = "";
  if (!directory.pathname.endsWith("/")) directory.pathname += "/";

  const storageKey = "HarborDAV.showHidden." + harborConfig.shareID;
  function storedChoice() {
    try {
      const value = localStorage.getItem(storageKey);
      return value === null ? null : value === "1";
    } catch { return null; }
  }
  function remember(value) {
    try { localStorage.setItem(storageKey, value ? "1" : "0"); } catch { /* The URL carries the choice without storage. */ }
  }
  function listingURL(input, show) {
    const url = new URL(input, window.location.href);
    const fields = url.search.slice(1).split(/[;&]/).filter(field => field && !/^showHidden(?:=|$)/.test(field));
    if (show) fields.push("showHidden=1");
    url.search = fields.join(";");
    return url;
  }
  // Keep the user's sort order on directory links, even for a direct deep link.
  const sortFields = window.location.search.slice(1).split(/[;&]/)
    .filter(field => /^(C=[NMSD]|O=[AD])$/.test(field));
  function directoryURL(input, show) {
    const url = new URL(input, directory);
    url.search = sortFields.join(";");
    return listingURL(url, show);
  }
  const flag = /(?:^|[?;&])showHidden=([^;&]*)/.exec(window.location.search);
  const servedChoice = flag?.[1] === "1";
  const returning = performance.getEntriesByType("navigation")[0]?.type === "back_forward";
  const initialChoice = flag && !returning ? servedChoice : storedChoice() ?? servedChoice;
  // Runs in the document head. Conceal only the stale list while restoring a remembered view.
  let conceal;
  if (initialChoice !== servedChoice) {
    conceal = element("style", "body table,.hd-empty,.hd-count{visibility:hidden!important}");
    document.head.append(conceal);
  }

  function pathSegment(name) {
    if (!name || name === "." || name === ".." || /[/\\\u0000-\u001f\u007f]/u.test(name)) {
      throw new Error("名称中包含无效字符。");
    }
    return encodeURIComponent(name);
  }
  const targetURL = path => new URL(path.map(pathSegment).join("/"), directory);
  const child = name => targetURL([name]);

  const preferences = { credentials: "same-origin", mode: "same-origin", cache: "no-store", redirect: "error" };
  const request = (url, options) => fetch(url, { ...preferences, ...options });

  function check(response) {
    if (response.ok) return;
    const reasons = {
      401: "请重新登录。",
      403: "没有写入权限。",
      405: "此名称已被占用，或目录仅允许读取。",
      409: "目录已移动或不存在。",
      412: "文件已发生变化，请刷新后重试。",
      423: "文件正在被其他客户端锁定。",
      507: "磁盘空间不足。"
    };
    throw new Error(reasons[response.status] || ("服务器返回 HTTP " + response.status + "。"));
  }

  async function upload(file, path, onBytes) {
    const url = targetURL(path);
    let head = await request(url, { method: "HEAD" });
    // Apache may mark a file weak for the first second after a write. Wait for
    // a stable version before asking to replace it, keeping the PUT conditional.
    if (head.ok && head.headers.get("ETag")?.startsWith("W/")) {
      await new Promise(resolve => setTimeout(resolve, 1100));
      head = await request(url, { method:"HEAD" });
    }
    let condition = ["If-None-Match", "*"];
    if (head.status !== 404) {
      check(head);
      const tag = head.headers.get("ETag");
      if (!tag || !tag.startsWith('"')) {
        throw new Error("服务器未提供可用于覆盖的文件版本，请稍后重试或更换文件名。");
      }
      if (!window.confirm("已存在「" + path.join("/") + "」。确定覆盖这个文件？")) return false;
      condition = ["If-Match", tag];
    }
    await new Promise((resolve, reject) => {
      const xhr = new XMLHttpRequest();
      xhr.open("PUT", url);
      xhr.setRequestHeader(...condition);
      // File is the raw body. These events count uploaded bytes without estimating
      // progress from time or from the number of files in the batch.
      xhr.upload.onprogress = event => onBytes(event.loaded);
      xhr.upload.onload = event => onBytes(event.loaded);
      xhr.onerror = () => reject(new Error("网络连接失败，文件未获服务器确认。"));
      xhr.onabort = () => reject(new Error("传输已中断。"));
      xhr.onload = () => {
        try {
          if (xhr.responseURL !== url.href) throw new Error("服务器更改了目标地址。");
          check({ ok: xhr.status >= 200 && xhr.status < 300, status: xhr.status });
          onBytes(file.size);
          resolve();
        } catch (error) { reject(error); }
      };
      xhr.send(file);
    });
    return true;
  }

  async function ensureCollection(path) {
    const url = targetURL(path).href + "/";
    const result = await request(url, { method:"MKCOL", headers:{ "If-None-Match":"*" } });
    if (result.ok) return true;
    if ([403, 405, 412].includes(result.status)) {
      // MKCOL can race with another upload. Reuse a verified collection only.
      const info = await request(url, {
        method:"PROPFIND", headers:{ Depth:"0", "Content-Type":"application/xml; charset=utf-8" },
        body:'<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>'
      });
      if (info.status === 207) {
        const xml = new DOMParser().parseFromString(await info.text(), "application/xml");
        if (xml.getElementsByTagNameNS("DAV:", "collection").length) return false;
      }
    }
    check(result);
  }

  // Build the manifest before transferring so total bytes and empty directories
  // are known up front. Map insertion order always puts parents before children.
  function manifest() {
    const dirs = new Map(), files = [], failures = [];
    function addDirectory(path) {
      if (!path.length || dirs.has(path.join("/"))) return;
      path.forEach(pathSegment);
      addDirectory(path.slice(0, -1));
      dirs.set(path.join("/"), path);
    }
    function addFile(file, path) {
      path.forEach(pathSegment);
      addDirectory(path.slice(0, -1));
      files.push({ file, path });
    }
    return { dirs, files, failures, addDirectory, addFile };
  }

  async function scanEntry(source, parents, batch) {
    const path = [...parents, source.name];
    try {
      // FileSystemHandle from the native picker or the FileSystemEntry drag API.
      if (source.kind === "file" || source.isFile) {
        const file = source.getFile ? await source.getFile() : await new Promise((ok, fail) => source.file(ok, fail));
        batch.addFile(file, path);
        return;
      }
      batch.addDirectory(path);
      if (source.kind === "directory") {
        for await (const entry of source.values()) await scanEntry(entry, path, batch);
      } else {
        const reader = source.createReader();
        while (true) {
          const group = await new Promise((ok, fail) => reader.readEntries(ok, fail));
          if (!group.length) break;
          for (const entry of group) await scanEntry(entry, path, batch);
        }
      }
    } catch (error) { batch.failures.push(path.join("/") + " — " + error.message); }
  }

  function includeFiles(files, batch, folder) {
    for (const file of files) {
      try {
        const path = folder ? (file.webkitRelativePath || "").split("/") : [file.name];
        if (folder && (path.length < 2 || path.at(-1) !== file.name)) {
          throw new Error("选择器没有提供文件夹路径，请尝试拖入文件夹。");
        }
        batch.addFile(file, path);
      } catch (error) { batch.failures.push(file.name + " — " + error.message); }
    }
  }

  function formatBytes(value) {
    let amount = value, index = 0;
    const units = ["B", "KiB", "MiB", "GiB", "TiB"];
    while (amount >= 1024 && index < units.length - 1) { amount /= 1024; index++; }
    return amount.toLocaleString("zh-CN", { maximumFractionDigits:1 }) + " " + units[index];
  }

  const stylesheet = `
    :root {
      font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      --paper:#243244; --muted:#b9c8d6; --line:rgb(168 194 213 / .22);
      --faint:#2f4052; --hover:#34485b; --solid:#a5c9e1; --on-solid:#152d43;
      --glyph:#b0c9db; --track:#91a5b6; --focus:#b4dfff; --error:#f3aba9;
      --sky:#264752; --iris:#313e57; --glint:rgb(188 215 238 / .095);
      --glass:rgb(31 46 61 / .75); --rim:rgb(195 214 229 / .22);
      --list-ground:rgb(31 46 61 / .34); --head:rgb(45 63 83 / .66); --rail:rgb(50 77 97 / .42);
      --folder:#98c1e0; --folder-wash:rgb(60 85 107 / .70);
      --good:#bbded5; --good-wash:rgb(42 72 72 / .85);
      --primary:linear-gradient(140deg,#b2d8e6,#a5bedf);
      --elevation:0 11px 28px -15px rgb(7 18 35 / .54);
    }
    *,*::before,*::after { box-sizing:border-box }
    [hidden] { display:none!important }
    body { margin:0; min-height:100vh; background:var(--canvas); color:var(--ink); isolation:isolate }
    body::before {
      content:''; position:fixed; inset:0; z-index:-1; pointer-events:none;
      background:
        var(--matte-grain,none) 0 0 / 64px 64px repeat,
        radial-gradient(ellipse 82% 100% at 84% -60%,transparent 77%,var(--glint) 84%,transparent 93%),
        radial-gradient(ellipse 85% 86% at 2% 119%,transparent 59%,var(--glint) 67%,transparent 78%),
        radial-gradient(ellipse at 4% 13%,var(--sky),transparent 54%),
        radial-gradient(ellipse at 96% 6%,var(--iris),transparent 65%),var(--canvas);
    }
    button { font:inherit; color:inherit; cursor:pointer }
    a { text-decoration:none; color:inherit }
    :focus-visible { outline:2px solid var(--focus); outline-offset:3px }
    .hd-width { width:min(1280px,100%); margin-inline:auto; padding-inline:clamp(18px,3.8vw,58px) }
    .hd-top { position:relative; background:var(--glass); border-bottom:1px solid var(--rim); box-shadow:0 1px 0 var(--line) }
    .hd-top,.hd-workspace.hd-with-mounts,.hd-library,#hd-transfer { -webkit-backdrop-filter:blur(26px) saturate(118%); backdrop-filter:blur(26px) saturate(118%) }
    .hd-bar { display:flex; align-items:center; gap:22px; min-height:62px }
    .hd-brand { display:inline-flex; align-items:center; flex:none; gap:10px; font-size:19px; font-weight:720; letter-spacing:-.045em }
    .hd-logo { display:block; flex:none; object-fit:contain }
    .hd-crumb { display:flex; align-items:baseline; gap:8px; flex-wrap:wrap; min-width:0; border-left:1px solid var(--line); padding-left:20px; font-size:13px; color:var(--muted); overflow-wrap:anywhere }
    .hd-crumb a:hover,.hd-brand:hover { color:var(--ink); text-decoration:underline; text-underline-offset:3px }
    .hd-crumb span { opacity:.66 }
    .hd-permission { display:inline-flex; flex:none; align-items:center; gap:7px; margin-left:auto; padding:4px 10px; border-radius:99px; border:1px solid var(--line); color:var(--muted); font-size:12px; font-weight:550 }
    .hd-permission::before { content:''; width:6px; height:6px; border:1.3px solid currentColor; border-radius:50% }
    .hd-write { color:var(--good); background:var(--good-wash); border-color:transparent }
    .hd-write::before { background:currentColor }
    main { padding-block:clamp(28px,4.5vw,55px) 64px }
    .hd-title { display:flex; align-items:center; justify-content:space-between; flex-wrap:wrap; gap:14px 20px; margin-bottom:clamp(20px,2.6vw,34px) }
    .hd-location { display:flex; align-items:center; min-width:0; max-width:100%; gap:12px }
    .hd-parent {
      display:grid; place-items:center; flex:none; width:44px; height:44px;
      border-radius:50%; color:var(--ink); background:var(--glass);
      border:1px solid var(--rim); box-shadow:inset 0 1px 0 rgb(255 255 255 / .07),0 3px 9px rgb(8 20 36 / .12);
      -webkit-backdrop-filter:blur(14px); backdrop-filter:blur(14px);
    }
    .hd-parent::before {
      content:''; width:11px; height:11px; border-left:2px solid currentColor;
      border-bottom:2px solid currentColor; transform:translateX(2px) rotate(45deg);
    }
    .hd-parent:hover,.hd-parent:focus-visible { background:var(--hover); border-color:var(--track) }
    .hd-parent:active { background:var(--faint) }
    h1,h2,p { margin:0 }
    h1 { min-width:0; max-width:100%; font-size:clamp(30px,3.2vw,43px); font-weight:720; line-height:1.16; letter-spacing:-.045em; overflow-wrap:anywhere }
    h2 { font-size:16px; line-height:1.4; font-weight:650; letter-spacing:-.02em }
    #hd-tools { display:flex; align-items:center; flex-wrap:wrap; gap:7px; max-width:100% }
    #hd-tools button { display:inline-flex; align-items:center; justify-content:center; gap:6px; min-height:38px; padding:7px 12px; border:1px solid var(--line); border-radius:10px; background:var(--glass); font-size:13px; font-weight:600; white-space:nowrap; box-shadow:inset 0 1px 0 var(--rim),0 2px 5px rgb(48 69 116 / .08) }
    #hd-tools button:first-child { background:var(--primary); border-color:transparent; color:var(--on-solid); box-shadow:inset 0 1px 0 rgb(255 255 255 / .16),0 2px 6px rgb(52 72 100 / .16) }
    #hd-tools button:not(:disabled):hover { border-color:var(--glyph) }
    #hd-tools button:not(:disabled):active { transform:translateY(1px) }
    #hd-tools button:disabled { cursor:progress; opacity:.52 }
    .hd-action { display:inline-grid; place-items:center; width:14px; font-size:17px; line-height:1 }
    #hd-status { margin:0 0 17px; color:var(--muted); font-size:13px; white-space:pre-line; overflow-wrap:anywhere }
    #hd-status:empty { display:none }
    #hd-status.hd-error,#hd-transfer:is([data-state=partial],[data-state=error]) .hd-progress-label { color:var(--error) }
    #hd-transfer { margin:0 0 14px; padding:15px 18px; background:var(--glass); border:1px solid var(--rim); border-radius:14px; box-shadow:var(--elevation) }
    .hd-transfer-heading { display:flex; align-items:baseline; justify-content:space-between; gap:12px }
    .hd-progress-label { min-width:0; overflow-wrap:anywhere; font-size:14px; font-weight:640 }
    .hd-progress-value { flex:none; font:600 13px/1.4 ui-monospace,Menlo,monospace }
    #hd-progress { display:block; appearance:none; accent-color:var(--solid); width:100%; height:6px; border:0; border-radius:4px; overflow:hidden; color:var(--solid); background:var(--faint); margin:9px 0 }
    #hd-progress::-webkit-progress-bar { background:var(--faint) }
    #hd-progress::-webkit-progress-value { background:var(--primary); border-radius:4px }
    #hd-progress::-moz-progress-bar { background:var(--primary); border-radius:4px }
    .hd-progress-detail { color:var(--muted); font-size:12px; font-variant-numeric:tabular-nums; overflow-wrap:anywhere }
    .hd-workspace { display:grid; grid-template-columns:minmax(0,1fr); gap:20px; align-items:start }
    .hd-library { min-width:0; border:1px solid var(--rim); border-radius:16px; background:var(--glass); box-shadow:var(--elevation) }
    #hd-mounts { min-width:0 }
    #hd-mounts h2 { display:flex; align-items:center; min-height:30px; margin-bottom:8px; padding-left:3px; font-size:14px; color:var(--muted) }
    #hd-mounts ul { display:grid; grid-template-columns:repeat(auto-fit,minmax(min(190px,100%),1fr)); list-style:none; margin:0; padding:0; gap:8px }
    #hd-mounts li { min-width:0; position:relative; display:grid; border:1px solid var(--rim); border-radius:12px; background:var(--glass); box-shadow:var(--elevation) }
    #hd-mounts li:hover,#hd-mounts li:focus-within { border-color:var(--track); background:var(--hover) }
    #hd-mounts a { min-width:0; display:flex; align-items:center; gap:10px; min-height:55px; padding:10px 12px; border-radius:inherit; font-size:14px; font-weight:590; overflow-wrap:anywhere }
    #hd-mounts a::after { content:''; flex:none; margin-left:auto; width:6px; height:6px; border-top:1.4px solid var(--track); border-right:1.4px solid var(--track); transform:rotate(45deg) }
    #hd-mounts .hd-offline { border-style:dashed }
    #hd-mounts small { margin:-7px 12px 8px 51px; color:var(--error); font-size:12px }
    .hd-drive,.hd-file-icon { display:grid; place-items:center; flex:none; width:32px; height:32px; border-radius:8px; background:var(--faint); color:var(--glyph) }
    .hd-drive { color:var(--glyph); background:var(--faint) }
    .hd-device { position:relative; width:18px; height:14px; border:1.5px solid currentColor; border-radius:3px }
    .hd-device::before { content:''; position:absolute; inset:5px 0 auto; border-top:1.5px solid currentColor }
    .hd-device::after { content:''; position:absolute; right:2px; bottom:1.5px; width:2px; height:2px; border-radius:50%; background:currentColor }
    .hd-list-head { display:flex; justify-content:space-between; align-items:center; flex-wrap:wrap; gap:6px 12px; padding:14px 17px }
    .hd-list-details { display:flex; align-items:baseline; flex-wrap:wrap; gap:8px }
    .hd-count { font-size:12px; color:var(--muted); font-variant-numeric:tabular-nums }
    .hd-hidden-choice { display:inline-flex; align-items:center; gap:7px; padding:4px 0; font-size:12px; color:var(--muted); cursor:pointer; white-space:nowrap }
    #hd-show-hidden { appearance:none; display:inline-flex; flex:none; margin:0; width:30px; height:18px; padding:2px; border:1px solid var(--track); border-radius:12px; background:var(--track); cursor:pointer }
    #hd-show-hidden::before { content:''; width:12px; height:12px; border-radius:50%; background:white }
    #hd-show-hidden:checked { border-color:var(--solid); background:var(--solid) }
    #hd-show-hidden:checked::before { transform:translateX(12px); background:var(--on-solid) }
    #hd-show-hidden:disabled { opacity:.55 }
    .hd-sheet { background:var(--list-ground); border-top:1px solid var(--line); border-radius:0 0 13px 13px; overflow:hidden }
    .hd-drag .hd-library { outline:2px dashed var(--focus); outline-offset:3px }
    table { border-collapse:collapse; width:100%; table-layout:fixed; font-size:14px }
    th,td { padding:9px 16px; text-align:left; overflow-wrap:anywhere }
    th { padding-block:8px; color:var(--muted); background:var(--head); font-weight:550; font-size:12px }
    th a, .hd-name a { border-radius:3px }
    th a:hover,.hd-name a:hover { text-decoration:underline; text-underline-offset:3px }
    th[aria-sort] a::after { content:'↓'; display:inline-block; margin-left:5px }
    th[aria-sort=ascending] a::after { content:'↑' }
    td { border-top:1px solid var(--line); vertical-align:middle }
    .hd-date { width:150px }
    .hd-size { width:78px; text-align:right }
    td.hd-date,td.hd-size { font-size:12px; color:var(--muted); font-variant-numeric:tabular-nums }
    .hd-time { white-space:nowrap }
    .hd-file-row:hover,.hd-file-row:focus-within { background:var(--hover) }
    .hd-name a { display:inline-flex; align-items:center; gap:10px; max-width:100%; min-height:30px; font-weight:530; vertical-align:middle }
    .hd-filename { min-width:0; overflow-wrap:anywhere }
    .hd-file-icon { width:31px; height:33px; border-radius:8px; color:var(--glyph); background:var(--faint) }
    .hd-file-icon:has(.hd-folder) { color:var(--folder); background:var(--folder-wash) }
    .hd-symbol { width:19px; height:23px; display:block; position:relative; border:1.3px solid currentColor; border-radius:3px; color:inherit }
    .hd-symbol::before { content:''; position:absolute; top:-1.3px; right:-1.3px; width:7px; height:7px; border-left:1.2px solid currentColor; border-bottom:1.2px solid currentColor; background:var(--paper); border-radius:0 2px 0 2px }
    .hd-symbol::after { content:''; position:absolute; left:3px; right:3px; top:14px; border-top:1.3px solid currentColor }
    .hd-symbol[data-ext]::after { content:attr(data-ext); width:max-content; white-space:nowrap; inset:auto auto 2px 50%; transform:translateX(-50%); border:0; font:700 7px/1 ui-monospace,Menlo,monospace; letter-spacing:-.03em }
    .hd-folder { width:23px; height:16px; margin-top:3px; border:0; border-radius:2px 3px 3px 3px; background:currentColor }
    .hd-folder::before { inset:-4px auto auto 0; width:10px; height:5px; background:currentColor; border:0; border-radius:2px 3px 0 0 }
    .hd-folder::after { inset:3px 3px auto; border-color:var(--paper); opacity:.62 }
    .hd-empty { padding:33px 18px; color:var(--muted); font-size:14px; text-align:center }
    .hd-empty-icon { display:grid; place-items:center; width:48px; height:48px; margin:0 auto 10px; border-radius:13px; background:var(--faint) }
    .hd-empty strong { display:block; color:var(--ink); font-weight:600 }
    .hd-empty p { margin-top:4px; font-size:13px }
    @media(min-width:900px) {
      .hd-with-mounts { grid-template-columns:clamp(176px,18vw,218px) minmax(0,1fr); align-items:stretch; gap:0; border:1px solid var(--rim); border-radius:16px; background:var(--glass); box-shadow:var(--elevation) }
      .hd-with-mounts .hd-library { border:0; box-shadow:none; background:transparent; -webkit-backdrop-filter:none; backdrop-filter:none }
      .hd-with-mounts .hd-sheet { border-bottom-left-radius:0 }
      #hd-mounts { padding:13px 10px; border-right:1px solid var(--line); border-radius:15px 0 0 15px; background:linear-gradient(150deg,var(--rail),transparent) }
      #hd-mounts h2 { margin:0 0 6px; padding:0 9px }
      #hd-mounts ul { grid-template-columns:minmax(0,1fr); gap:3px }
      #hd-mounts li { background:transparent; border-color:transparent; box-shadow:none }
      #hd-mounts li:hover,#hd-mounts li:focus-within { background:var(--paper); border-color:var(--line) }
      #hd-mounts .hd-offline { border-color:var(--line) }
      #hd-mounts a { min-height:44px; padding:6px; gap:8px }
      .hd-drive { border:1px solid var(--rim); box-shadow:0 1px 3px rgb(43 68 99 / .08) }
    }
    @media(max-width:600px) {
      .hd-bar { flex-wrap:wrap; gap:0 12px; padding-block:10px; min-height:52px }
      .hd-crumb { order:3; flex-basis:100%; border:0; padding:6px 0 0; font-size:12px }
      main { padding-top:23px }
      .hd-title { align-items:flex-start; flex-direction:column; gap:15px; margin-bottom:18px }
      #hd-tools { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); width:100%; gap:5px }
      #hd-tools button { min-height:42px; padding:6px 3px; font-size:13px; gap:4px }
      .hd-workspace { gap:17px }
      #hd-mounts h2 { min-height:0; margin-bottom:8px; font-size:13px }
      #hd-mounts ul { grid-template-columns:repeat(2,minmax(0,1fr)); gap:7px }
      #hd-mounts a { min-height:45px; gap:7px; padding:8px; font-size:13px }
      #hd-mounts small { margin:0 8px 6px; font-size:11px }
      .hd-drive { width:26px; height:27px; border-radius:6px }
      .hd-list-head { padding:11px 12px }
      .hd-list-details { flex-direction:column; align-items:flex-start; gap:1px }
      .hd-location { width:100%; gap:10px }
      .hd-list-head h2 { font-size:15px }
      .hd-count { font-size:11px }
      table,tbody,thead { display:block }
      .hd-columns { display:flex; align-items:center; background:var(--head); padding:0 12px; gap:13px }
      th { width:auto; padding:7px 0; font-size:11px; background:transparent }
      th.hd-name { flex:1 }
      th.hd-date,th.hd-size { width:auto }
      .hd-file-row { position:relative; display:grid; grid-template-columns:minmax(0,1fr) max-content; gap:1px 9px; padding:10px 12px 10px 50px; border-top:1px solid var(--line) }
      td { width:auto; padding:0; border:0 }
      td.hd-name { grid-row:1; grid-column:1 }
      td.hd-date { grid-row:2; grid-column:1; width:auto; font-size:11px }
      td.hd-size { grid-row:1 / 3; grid-column:2; align-self:center; width:auto; font-size:12px }
      td.hd-description { grid-column:1 / -1; color:var(--muted); font-size:12px }
      .hd-name a { min-height:20px }
      .hd-file-icon { position:absolute; left:10px; top:50%; transform:translateY(-50%) }
    }
    .hd-top,.hd-library,#hd-transfer { background-image:var(--matte-grain,none); background-size:64px 64px }
    @media(min-width:900px) {
      .hd-workspace.hd-with-mounts { background-image:var(--matte-grain,none); background-size:64px 64px }
      .hd-with-mounts .hd-library { background-image:none }
    }
    @media(prefers-reduced-transparency:reduce) {
      body::before { display:none }
      .hd-top,.hd-parent,.hd-workspace.hd-with-mounts,.hd-library,#hd-transfer,#hd-mounts li,#hd-tools button:not(:first-child) {
        background:var(--paper); -webkit-backdrop-filter:none; backdrop-filter:none;
      }
      #hd-mounts { background:var(--faint) }
    }
    @media(max-width:360px) { .hd-width { padding-inline:12px } #hd-tools button { font-size:12px } }
  `;
  const labels = { Name:"名称", "Last modified":"修改时间", Size:"大小", Description:"描述" };
  const classes = { Name:"hd-name", "Last modified":"hd-date", Size:"hd-size", Description:"hd-description" };

  function drive() {
    const shell = element("span", undefined, "hd-drive");
    shell.setAttribute("aria-hidden", "true");
    shell.append(element("i", undefined, "hd-device"));
    return shell;
  }
  function decode(part) {
    try { return decodeURIComponent(part); } catch { return part; }
  }
  function initialize() {
    let table = document.querySelector("table");
    const heading = document.querySelector("h1");
    if (!table || !heading) { conceal?.remove(); return; }
    document.documentElement.lang = "zh-CN";
    if (harborConfig.grain) {
      document.documentElement.style.setProperty("--matte-grain", "url(data:image/png;base64," + harborConfig.grain + ")");
    }
    const viewport = element("meta");
    viewport.name = "viewport";
    viewport.content = "width=device-width,initial-scale=1";
    document.head.append(viewport, element("style", stylesheet));

    const parts = directory.pathname.split("/").filter(Boolean);
    const title = parts.length ? decode(parts.at(-1)) : "共享文件";
    heading.textContent = title;
    document.title = title + " · HarborDAV";
    const header = element("header", undefined, "hd-top");
    const bar = element("div", undefined, "hd-bar hd-width");
    const home = element("a", undefined, "hd-brand");
    home.href = "/";
    home.setAttribute("aria-label", "HarborDAV 共享首页");
    const logo = element("img", undefined, "hd-logo");
    logo.alt = "";
    logo.width = logo.height = 30;
    logo.src = document.head.querySelector('link[rel="apple-touch-icon"]')?.href ?? "/.harbordav/brand-v1/mark.png";
    home.append(logo, element("span", "HarborDAV"));
    const readOnly = harborConfig.readOnly;
    let showHidden = servedChoice;
    bar.append(home, element("span", readOnly ? "只读访问" : "可读写", "hd-permission" + (readOnly ? "" : " hd-write")));
    header.append(bar);

    const main = element("main", undefined, "hd-width");
    if (parts.length) {
      const crumbs = element("nav", undefined, "hd-crumb");
      crumbs.setAttribute("aria-label", "上级目录");
      let path = "/";
      for (let i = 0; i < parts.length; i++) {
        const link = element("a", i === 0 ? "共享文件" : decode(parts[i - 1]));
        link.href = path;
        const separator = element("span", "/");
        separator.setAttribute("aria-hidden", "true");
        crumbs.append(link, separator);
        path += parts[i] + "/";
      }
      home.after(crumbs);
    }
    const titleRow = element("div", undefined, "hd-title");
    const locationRow = element("div", undefined, "hd-location");
    if (parts.length) {
      const parent = element("a", undefined, "hd-parent");
      parent.href = directoryURL("../", showHidden).href;
      parent.setAttribute("aria-label", "返回上一级");
      parent.title = "返回上一级 · " + (parts.length > 1 ? decode(parts.at(-2)) : "共享文件");
      locationRow.append(parent);
    }
    locationRow.append(heading);
    titleRow.append(locationRow);
    const status = element("p");
    status.id = "hd-status";
    status.setAttribute("role", "status");
    main.append(titleRow, status);

    const workspace = element("div", undefined, "hd-workspace");
    main.append(workspace);
    const nav = document.getElementById("hd-mounts");
    if (nav && !parts.length) {
      workspace.classList.add("hd-with-mounts");
      workspace.append(nav);
      const links = Array.from(nav.querySelectorAll("a"));
      for (const link of links) {
        const name = element("span", link.textContent);
        link.replaceChildren(drive(), name);
      }
      async function checkMounts() {
        await Promise.all(links.map(async link => {
          let online;
          try { online = (await request(link.href, { method:"HEAD" })).ok; } catch { online = false; }
          link.parentElement.classList.toggle("hd-offline", !online);
          const note = link.parentElement.querySelector("small");
          if (!online && !note) link.after(element("small", "暂不可用"));
          if (online && note) note.remove();
        }));
      }
      void checkMounts();
      window.addEventListener("pageshow", event => { if (event.persisted) void checkMounts(); });
    }
    const section = element("section", undefined, "hd-library");
    const listHeader = element("div", undefined, "hd-list-head");
    const count = element("span", undefined, "hd-count");
    const details = element("div", undefined, "hd-list-details");
    details.append(element("h2", "目录内容"), count);
    const toggle = element("input");
    toggle.id = "hd-show-hidden";
    toggle.type = "checkbox";
    toggle.checked = initialChoice;
    const toggleLabel = element("label", undefined, "hd-hidden-choice");
    toggleLabel.append(toggle, element("span", "显示隐藏文件"));
    listHeader.append(details, toggleLabel);
    const sheet = element("div", undefined, "hd-sheet");
    const empty = element("div", undefined, "hd-empty");
    const emptyIcon = element("span", undefined, "hd-empty-icon");
    emptyIcon.setAttribute("aria-hidden", "true");
    emptyIcon.append(element("i", undefined, "hd-symbol hd-folder"));
    empty.append(emptyIcon, element("strong", "这个文件夹是空的"));
    if (!readOnly) empty.append(element("p", "将文件或文件夹拖到这里即可上传。"));
    sheet.append(table, empty);
    section.append(listHeader, sheet);
    workspace.append(section);
    document.body.replaceChildren(header, main);

    function decorate(list, show) {
      const headerRow = Array.from(list.rows).find(row => row.querySelector("th a"));
      if (!headerRow) return;
      headerRow.classList.add("hd-columns");
      const columns = Array.from(headerRow.cells, cell => cell.textContent.trim());
      const active = /(?:^|[?;&])C=([NMSD])/.exec(window.location.search)?.[1] || "N";
      for (const [i, cell] of Array.from(headerRow.cells).entries()) {
        const key = columns[i];
        cell.scope = "col";
        const link = cell.querySelector("a");
        if (link) {
          link.textContent = labels[key] || key;
          link.href = listingURL(link.getAttribute("href"), show).href;
        }
        if (key[0] === active || (key === "Last modified" && active === "M")) {
          cell.setAttribute("aria-sort", /[?;&]O=D/.test(window.location.search) ? "descending" : "ascending");
        }
      }
      let files = 0, folders = 0;
      const rows = Array.from(list.rows);
      const description = columns.indexOf("Description");
      const hideDescription = description !== -1 && rows.every(row => row === headerRow || !row.cells[description]?.textContent.trim());
      for (const row of rows) {
        const nameCell = row.cells[columns.indexOf("Name")];
        const link = nameCell?.querySelector("a");
        // Autoindex uses an absolute path for its parent row and relative names for real entries.
        // Comparing encoded paths directly fails when percent escapes differ in case.
        const href = link?.getAttribute("href");
        const parentRow = href === "../" || (href?.startsWith("/") && link.textContent.trim() === "Parent Directory");
        if (row !== headerRow && (!link || parentRow)) {
          row.remove();
          continue;
        }
        for (const [i, cell] of Array.from(row.cells).entries()) {
          if (classes[columns[i]]) cell.classList.add(classes[columns[i]]);
          if (hideDescription && i === description) cell.hidden = true;
        }
        if (row === headerRow) continue;
        row.classList.add("hd-file-row");
        const folder = new URL(link.getAttribute("href"), directory).pathname.endsWith("/");
        if (folder) {
          folders++;
          link.href = directoryURL(link.getAttribute("href"), show).href;
        } else files++;
        const icon = element("span", undefined, "hd-file-icon");
        icon.setAttribute("aria-hidden", "true");
        const symbol = element("i", undefined, "hd-symbol" + (folder ? " hd-folder" : ""));
        const name = link.textContent.trim();
        const displayName = folder ? name.replace(/\/$/, "") : name;
        const extension = !folder && name.match(/^.+\.([a-z0-9]{1,4})$/i);
        if (extension) symbol.dataset.ext = extension[1].toUpperCase();
        icon.append(symbol);
        link.replaceChildren(icon, element("span", displayName, "hd-filename"));
        const date = row.querySelector(".hd-date");
        const timestamp = date?.textContent.trim().match(/^(\S+)\s+(\d\d:\d\d)$/);
        if (timestamp) date.replaceChildren(timestamp[1] + " ", element("span", timestamp[2], "hd-time"));
        const size = row.querySelector(".hd-size");
        if (size && /^\d+$/.test(size.textContent.trim())) size.textContent = size.textContent.trim() + " B";
      }
      const items = [];
      if (folders) items.push(folders + " 个文件夹");
      if (files) items.push(files + " 个文件");
      count.textContent = items.join(" · ") || "0 项";
      empty.hidden = files + folders > 0;
      list.hidden = !empty.hidden;
    }
    function updateLinks() {
      main.dataset.showHidden = showHidden ? "1" : "0";
      toggle.checked = showHidden;
      for (const link of document.querySelectorAll(".hd-brand, .hd-crumb a, .hd-parent, #hd-mounts a")) {
        link.href = directoryURL(link.href, showHidden).href;
      }
    }
    decorate(table, showHidden);
    updateLinks();
    async function refresh(choice) {
      const response = await request(listingURL(window.location.href, choice), {});
      check(response);
      const page = new DOMParser().parseFromString(await response.text(), "text/html");
      const replacement = page.querySelector("table");
      if (!replacement) throw new Error("无法读取目录。");
      decorate(replacement, choice);
      table.replaceWith(replacement);
      table = replacement;
    }
    async function changeVisibility(value) {
      if (toggle.disabled) return;
      toggle.disabled = true;
      toggle.checked = value;
      const buttons = Array.from(document.querySelectorAll("#hd-tools button"));
      for (const button of buttons) button.disabled = true;
      try {
        await refresh(value);
        showHidden = value;
        const url = listingURL(window.location.href, value);
        history.replaceState(history.state, "", url.href);
        remember(value);
      } catch (error) {
        status.classList.add("hd-error");
        status.textContent = "无法更新文件列表。" + error.message;
      } finally {
        updateLinks();
        conceal?.remove();
        toggle.disabled = false;
        for (const button of buttons) button.disabled = false;
      }
    }
    toggle.addEventListener("change", () => void changeVisibility(toggle.checked));
    // Defer until the controls have been built, including in a read-only share.
    queueMicrotask(() => {
      if (initialChoice !== servedChoice) void changeVisibility(initialChoice);
      else if (flag) remember(servedChoice);
    });
    window.addEventListener("pageshow", event => {
      const saved = storedChoice();
      if (event.persisted && saved !== null && saved !== showHidden) void changeVisibility(saved);
    });
    if (readOnly) return;
    const toolbar = element("div");
    toolbar.id = "hd-tools";
    const action = (text, icon) => {
      const button = element("button");
      const glyph = element("span", icon, "hd-action");
      glyph.setAttribute("aria-hidden", "true");
      button.append(glyph, element("span", text));
      return button;
    };
    const uploadButton = action("上传文件", "↑");
    uploadButton.id = "hd-upload-files";
    const folderButton = action("上传文件夹", "↑");
    folderButton.id = "hd-upload-folder";
    const createButton = action("新建文件夹", "+");
    const picker = element("input");
    picker.id = "hd-files-input";
    picker.type = "file";
    picker.multiple = true;
    picker.hidden = true;
    const folderPicker = picker.cloneNode();
    folderPicker.id = "hd-directory-input";
    folderPicker.setAttribute("webkitdirectory", "");
    toolbar.append(uploadButton, folderButton, createButton, picker, folderPicker);
    titleRow.append(toolbar);

    const transfer = element("section");
    transfer.id = "hd-transfer";
    transfer.hidden = true;
    const transferHeading = element("div", undefined, "hd-transfer-heading");
    const transferTitle = element("span", undefined, "hd-progress-label");
    transferTitle.id = "hd-transfer-title";
    const percent = element("span", undefined, "hd-progress-value");
    percent.id = "hd-progress-label";
    transferHeading.append(transferTitle, percent);
    const progress = element("progress");
    progress.id = "hd-progress";
    progress.max = 100;
    progress.setAttribute("aria-label", "已发送字节进度");
    const detail = element("div", undefined, "hd-progress-detail");
    detail.id = "hd-transfer-detail";
    transfer.setAttribute("aria-labelledby", transferTitle.id);
    transfer.append(transferHeading, progress, detail);
    status.before(transfer);

    async function perform(operation) {
      if (uploadButton.disabled) return;
      toggle.disabled = uploadButton.disabled = folderButton.disabled = createButton.disabled = true;
      status.classList.remove("hd-error");
      try {
        if (await operation()) {
          try { await refresh(showHidden); }
          catch { status.textContent += "\n请刷新页面查看最新目录。"; }
        }
      } catch (error) {
        status.classList.add("hd-error");
        status.textContent = error.message;
      } finally {
        picker.value = "";
        folderPicker.value = "";
        toggle.disabled = uploadButton.disabled = folderButton.disabled = createButton.disabled = false;
      }
    }

    function uploadBatch(collect, pickerNote = "") {
      return perform(async () => {
        transfer.hidden = false;
        transfer.dataset.state = "scanning";
        transferTitle.textContent = "正在读取文件列表";
        progress.removeAttribute("value");
        percent.textContent = detail.textContent = status.textContent = "";
        const batch = manifest();
        try { await collect(batch); }
        catch (error) {
          transfer.hidden = true;
          if (error.name === "AbortError") return false;
          throw error;
        }
        if (!batch.files.length && !batch.dirs.size && !batch.failures.length) {
          transfer.hidden = true;
          status.textContent = pickerNote || "没有可上传的项目。";
          return false;
        }
        const total = batch.files.reduce((sum, entry) => sum + entry.file.size, 0);
        let sent = 0, created = 0, uploaded = 0, skipped = 0;
        const blocked = new Set();
        transfer.dataset.state = "uploading";
        function showBytes(path, complete = false) {
          const value = total ? Math.min(100, Math.floor(sent / total * 100)) : (complete ? 100 : 0);
          progress.value = value;
          percent.textContent = value + "%";
          progress.dataset.loaded = String(sent);
          progress.dataset.total = String(total);
          detail.textContent = (path ? path + " · " : "") + "已发送 " + formatBytes(sent) + " / " + formatBytes(total);
        }
        showBytes("");
        for (const [key, path] of batch.dirs) {
          if (blocked.has(path.slice(0, -1).join("/"))) { blocked.add(key); continue; }
          transferTitle.textContent = "正在准备文件夹";
          showBytes(key);
          try { if (await ensureCollection(path)) created++; }
          catch (error) { blocked.add(key); batch.failures.push(key + " — " + error.message); }
        }
        for (const [index, { file, path }] of batch.files.entries()) {
          if (blocked.has(path.slice(0, -1).join("/"))) { skipped++; continue; }
          const name = path.join("/");
          const previous = sent;
          transferTitle.textContent = "正在上传 " + (index + 1) + " / " + batch.files.length;
          showBytes(name);
          try {
            const accepted = await upload(file, path, bytes => {
              sent = Math.max(sent, previous + Math.min(bytes, file.size));
              showBytes(name);
              if (bytes === file.size) transferTitle.textContent = "正在等待服务器确认";
            });
            if (accepted) uploaded++; else skipped++;
          } catch (error) { batch.failures.push(name + " — " + error.message); }
        }
        const failed = batch.failures.length > 0;
        const complete = !failed && skipped === 0;
        const changed = uploaded > 0 || created > 0;
        transfer.dataset.state = complete ? "complete" : (failed && !changed ? "error" : "partial");
        transferTitle.textContent = complete ? "上传完成" : (transfer.dataset.state === "error" ? "上传失败" : "上传结束，部分项目未上传");
        showBytes("", complete);
        const report = ["已上传 " + uploaded + " 个文件。"];
        if (batch.dirs.size) report.push("已新建 " + created + " 个文件夹。");
        if (skipped) report.push("已跳过 " + skipped + " 个文件。");
        if (pickerNote) report.push(pickerNote);
        status.classList.toggle("hd-error", failed);
        status.textContent = report.concat(batch.failures).join("\n");
        return changed;
      });
    }
    uploadButton.addEventListener("click", () => picker.click());
    picker.addEventListener("change", () => {
      const files = Array.from(picker.files);
      if (files.length) void uploadBatch(batch => includeFiles(files, batch, false));
    });
    const emptyFolderNote = "此浏览器的文件夹选择器仅返回文件。要包含空文件夹，请将整个文件夹拖入页面。";
    let nativeFolderPicker = window.isSecureContext && typeof window.showDirectoryPicker === "function";
    folderButton.addEventListener("click", () => {
      if (nativeFolderPicker) {
        void uploadBatch(async batch => {
          let handle;
          try { handle = await window.showDirectoryPicker({ mode:"read" }); }
          catch (error) {
            if (error.name === "SecurityError" || error.name === "NotAllowedError") {
              nativeFolderPicker = false;
              throw new Error("浏览器未授予目录读取权限。可以再次点击「上传文件夹」使用文件选择器，或将文件夹拖入页面。");
            }
            throw error;
          }
          await scanEntry(handle, [], batch);
        });
      } else if ("webkitdirectory" in folderPicker) {
        status.classList.remove("hd-error");
        status.textContent = emptyFolderNote;
        folderPicker.click();
      } else {
        status.textContent = "此浏览器没有文件夹选择器，请拖入文件夹或选择多个文件。";
      }
    });
    folderPicker.addEventListener("change", () => {
      const entries = Array.from(folderPicker.webkitEntries || []);
      const files = Array.from(folderPicker.files);
      if (entries.length) void uploadBatch(async batch => {
        for (const entry of entries) await scanEntry(entry, [], batch);
      });
      else void uploadBatch(batch => includeFiles(files, batch, true), emptyFolderNote);
    });
    createButton.addEventListener("click", () => perform(async () => {
      const name = window.prompt("新文件夹的名称");
      if (name === null) return false;
      check(await request(child(name), { method:"MKCOL", headers:{ "If-None-Match":"*" } }));
      status.textContent = "已创建「" + name + "」。";
      return true;
    }));
    main.addEventListener("dragover", event => {
      if (!event.dataTransfer.types.includes("Files")) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = uploadButton.disabled ? "none" : "copy";
      main.classList.add("hd-drag");
    });
    main.addEventListener("dragleave", event => {
      if (!main.contains(event.relatedTarget)) main.classList.remove("hd-drag");
    });
    main.addEventListener("drop", event => {
      if (!event.dataTransfer.types.includes("Files")) return;
      event.preventDefault();
      main.classList.remove("hd-drag");
      if (uploadButton.disabled) return;
      // Grab every drag handle synchronously; browsers release the data store
      // as soon as the drop handler returns.
      const items = Array.from(event.dataTransfer.items).filter(item => item.kind === "file").map(item => {
        const entry = item.webkitGetAsEntry?.();
        const handle = !entry && item.getAsFileSystemHandle?.().catch(() => null);
        return { entry, handle, file:item.getAsFile() };
      });
      const files = Array.from(event.dataTransfer.files);
      void uploadBatch(async batch => {
        if (!items.length) includeFiles(files, batch, false);
        for (const item of items) {
          const source = item.entry || await item.handle;
          if (source) await scanEntry(source, [], batch);
          else if (item.file) includeFiles([item.file], batch, false);
          else batch.failures.push("浏览器未提供此拖放项目的读取权限。");
        }
      });
    });
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", initialize, { once:true });
  else initialize();
})();
