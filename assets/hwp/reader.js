// Thin, read-only FReader host. The vendored rhwp engine is unmodified.
const host = document.getElementById('pages');
const MAX_BYTES = 256 * 1024 * 1024;
const CACHE_BYTES = 12 * 1024 * 1024;
const cache = new Map();
const fonts = new Map();
let activeEntries = new Set();
let cachedBytes = 0;
let engine, doc, incoming, received = 0;
let page = 0, count = 0, renderSerial = 0, disposed = false;
let options = { theme: 'white', spread: false, rtl: false, position: null, progress: 0 };
let readyReported = false;
let pendingEvents = [];
let flushingEvents = false;

function bridge() {
  return window.flutter_inappwebview?.callHandler ? window.flutter_inappwebview : null;
}
function emit(type, data = {}) {
  pendingEvents.push({ type, ...data });
  void flushEvents();
  retryBridge();
}
async function flushEvents() {
  if (!bridge() || flushingEvents || disposed) return;
  flushingEvents = true;
  try {
    while (pendingEvents.length && !disposed) {
      // A handler can exist before Android's platform bridge is ready. Keep
      // the event until native acknowledges it, including the initial ready.
      await bridge().callHandler('freaderHwp', pendingEvents[0]);
      pendingEvents.shift();
    }
  } catch (_) {
    // The platform-ready event or interval retries without losing ordering.
  } finally { flushingEvents = false; }
}
window.addEventListener('flutterInAppWebViewPlatformReady', flushEvents);
// FReader(배터리): 보낼 알림이 남아 있을 때만 0.15초마다 다시 시도한다 (예전에는 책을 펴 둔 내내 계속 깨어 있었음)
let bridgeTimer = 0;
function retryBridge() {
  if (bridgeTimer || disposed) return;
  bridgeTimer = setInterval(() => {
    if (disposed || !pendingEvents.length) { clearInterval(bridgeTimer); bridgeTimer = 0; return; }
    void flushEvents();
  }, 150);
}

function fail(error) {
  const message = String(error?.message || error).slice(0, 600);
  emit('error', { message });
  return false;
}
function fontKind(name) {
  if (/equation|hwp.?eq|hancom.?eq|math|수식/i.test(name)) return 'math';
  return /바탕|명조|궁서|batang|myeong|serif|times|cambria/i.test(name) ? 'serif' : 'sans';
}
// 같은 크기(글자 폭)로 만든 무료 글꼴 (Arial·Times New Roman·Courier New·Calibri·Cambria 대신, 영문 부분만)
const METRIC_FONTS = [
  [/^(arial|helvetica|arimo|liberation sans)$/i, 'LiberationSans'],
  [/^(times new roman|times|tinos|liberation serif)$/i, 'LiberationSerif'],
  [/^(courier new|courier|cousine|liberation mono)$/i, 'LiberationMono'],
  [/^(calibri|carlito)$/i, 'Carlito'],
  [/^(cambria|caladea)$/i, 'Caladea'],
];
const LATIN_RANGE = 'U+0000-024F, U+2000-206F, U+20A0-20CF, U+2100-214F';
function metricFont(name) {
  const n = String(name).replace(/^DOCX /, '').trim();
  for (const [re, base] of METRIC_FONTS) if (re.test(n)) return base;
  return null;
}
// 사용자가 넣은 글꼴 중 이 이름의 것 (기기에 없는 원래 글꼴 대신 씀)
// 한컴바탕·한컴돋움이 없으면 사용자가 넣은 함초롬바탕·함초롬돋움으로 대신 보여 줌
const USER_FONT_ALIASES = [
  [/^(한컴\s?바탕|hancom\s?batang|haansoft\s?batang)$/i, ['함초롬바탕', 'hcr batang', '함초롬 바탕']],
  [/^(한컴\s?돋움|hancom\s?dotum|haansoft\s?dotum)$/i, ['함초롬돋움', 'hcr dotum', '함초롬 돋움']],
];
function userFontFacesExact(n) {
  return (options.userFonts || []).filter(f => (f.n || []).some(x => String(x).trim().toLowerCase() === n));
}
function userFontFaces(name) {
  const n = String(name).replace(/^DOCX /, '').trim().toLowerCase();
  const own = userFontFacesExact(n);
  if (own.length) return own;
  for (const [re, targets] of USER_FONT_ALIASES) {
    if (!re.test(n)) continue;
    for (const t of targets) {
      const faces = userFontFacesExact(t);
      if (faces.length) return faces;
    }
  }
  return [];
}
async function addUserFaces(name, faces) {
  await Promise.all(faces.map(async f => {
    try {
      const face = new FontFace(name, `url(/userfonts/${encodeURIComponent(f.f)})`, { weight: String(f.w || 400), style: f.i ? 'italic' : 'normal' });
      await face.load(); document.fonts.add(face);
    } catch (e) {}
  }));
}
// 앱에 들어 있는 무료 한글 글꼴 (문서가 이 이름을 쓰면 원본 글꼴로 보여 줌)
const FREE_FONTS = [
  [/^(나눔고딕|nanumgothic|nanum gothic)$/i, 'NanumGothic', true],
  [/^(나눔명조|nanummyeongjo|nanum myeongjo)$/i, 'NanumMyeongjo', true],
  [/^(나눔고딕코딩|nanumgothiccoding|nanum gothic coding)$/i, 'NanumGothicCoding', true],
  [/^(고운바탕|gowunbatang|gowun batang)$/i, 'GowunBatang', true],
  [/^(고운돋움|gowundodum|gowun dodum)$/i, 'GowunDodum', false],
];
function freeFont(name) {
  const n = String(name).replace(/^DOCX /, '').trim();
  for (const [re, base, bold] of FREE_FONTS) if (re.test(n)) return { base, bold };
  return null;
}
async function addFreeFaces(name, free, dir) {
  await Promise.all((free.bold ? [400, 700] : [400]).map(async w => {
    try {
      const face = new FontFace(name, `url(${dir}/${free.base}-${w === 700 ? 'Bold' : 'Regular'}.woff2)`, { weight: String(w) });
      await face.load(); document.fonts.add(face);
    } catch (e) {}
  }));
}
async function loadFontAliases(names) {
  await Promise.all([...new Set(names)].slice(0, 128).map(async raw => {
    const name = String(raw).trim();
    if (!name || name.length > 160 || fonts.has(name)) return;
    const user = userFontFaces(name);
    if (user.length) {
      // 사용자 글꼴: 굵은 글꼴이 없으면 브라우저가 굵게 만들어 그림
      const job = addUserFaces(name, user);
      fonts.set(name, job);
      await job;
      return;
    }
    const free = freeFont(name);
    if (free) {
      const job = addFreeFaces(name, free, '../docx/fonts/free');
      fonts.set(name, job);
      await job;
      return;
    }
    const kind = fontKind(name);
    const basename = kind === 'math' ? 'LatinModernMath' : kind === 'serif' ? 'NotoSerifKR' : 'NotoSansKR';
    const metric = kind === 'math' ? null : metricFont(name);
    const job = Promise.all((kind === 'math' ? [400] : [400, 700]).map(async weight => {
      const suffix = weight === 700 ? 'Bold' : 'Regular';
      const face = new FontFace(name, `url(fonts/${basename}-${suffix}.woff2)`, { weight: String(weight) });
      await face.load(); document.fonts.add(face);
      if (metric) {
        // 나중에 넣은 글꼴부터 쓰므로 영문은 같은 폭 글꼴, 한글은 본고딕/본명조
        const latin = new FontFace(name, `url(../docx/fonts/metric/${metric}-${suffix}.woff2)`, { weight: String(weight), unicodeRange: LATIN_RANGE });
        try { await latin.load(); document.fonts.add(latin); } catch (e) {}
      }
    }));
    fonts.set(name, job);
    await job;
  }));
}
function installFontMeasurement() {
  const ctx = document.createElement('canvas').getContext('2d');
  if (!ctx) throw new Error('문서 표시용 Canvas를 초기화하지 못했어요');
  globalThis.measureTextWidth = (font, text) => {
    const fallback = fontKind(font) === 'serif' ? 'FReaderSerif' : fontKind(font) === 'math' ? 'FReaderMath' : 'FReaderSans';
    ctx.font = `${font}, ${fallback}`;
    return ctx.measureText(text).width;
  };
}
let docReady = false;
function configure(next = {}) {
  const previousSpread = options.spread, previousTrim = options.trimMargins;
  options = { ...options, ...next };
  slideGen++; slideDropAll();
  document.body.dataset.theme = ['white', 'sepia', 'dark'].includes(options.theme) ? options.theme : 'white';
  // FReader: 쪽 뒤 바탕 = 앱 테마 색 (흰색/검은색). 쪽 사이 간격 줄은 고정 색
  if (options.backdrop) document.documentElement.style.setProperty('--backdrop', options.backdrop);
  else document.documentElement.style.removeProperty('--backdrop');
  host.classList.toggle('rtl', !!options.rtl);
  // FReader: 문서를 다 연 뒤에만 스크롤 보기를 켜고 끔 (여는 도중이면 열 때 한 번에 맞춤)
  if (!docReady) return;
  if (doc && 'vertical' in next && !!next.vertical !== vertical) return setVertical(!!next.vertical);
  if (vertical) {
    if (previousTrim !== options.trimMargins && vhost) { vLayout(true); vReportMetrics(); }
    return;
  }
  if (doc && previousSpread !== options.spread) return render();
  fitPages();
  slidePrebuild();
}
function beginDocument(length, config) {
  if (!Number.isSafeInteger(length) || length < 1 || length > MAX_BYTES) throw new Error('열 수 있는 문서 크기는 256MB 이하예요');
  releaseDocument();
  incoming = new Uint8Array(length); received = 0;
  configure(config);
  return true;
}
function appendChunk(offset, encoded) {
  if (!incoming || offset !== received) throw new Error('문서 전송 순서가 올바르지 않아요');
  const binary = atob(encoded);
  if (received + binary.length > incoming.length) throw new Error('문서 전송 크기가 일치하지 않아요');
  for (let i = 0; i < binary.length; i++) incoming[received + i] = binary.charCodeAt(i);
  received += binary.length;
  return received;
}
async function openDocument(password = null) {
  let candidate;
  try {
    if (disposed) return false;
    if (!incoming || received !== incoming.length) throw new Error('문서 데이터를 모두 받지 못했어요');
    candidate = password === null ? new engine.HwpDocument(incoming) : engine.HwpDocument.openWithPassword(incoming, password);
    password = null;
    const info = JSON.parse(candidate.getDocumentInfo());
    await loadFontAliases(info.fontsUsed || []);
    if (disposed) { candidate.free(); return false; }
    doc = candidate; candidate = null;
    count = doc.pageCount();
    if (count < 1) throw new Error('표시할 페이지가 없는 문서예요');
    fixOverflowedCells();
    const saved = /^hwp:(\d+)$/.exec(options.position || '');
    page = clampPage(saved ? Number(saved[1]) : Math.round(Number(options.progress || 0) * (count - 1)));
    incoming.fill(0); incoming = null; received = 0;
    if (vertical) setVertical(false);
    if (options.vertical) setVertical(true); else await render();
    if (disposed) return false;
    docReady = true;
    emit('loaded', { pageCount: count });
    reportLocation();
    return true;
  } catch (error) {
    if (candidate) candidate.free();
    const message = String(error?.message || error);
    if (message.includes('비밀번호가 필요한') || message.includes('비밀번호가 일치하지')) {
      emit('password', { incorrect: password !== null });
      return false;
    }
    if (/DRM/.test(message)) return fail('DRM으로 보호된 문서는 이 뷰어에서 열 수 없어요');
    return fail(error);
  } finally { password = null; }
}
/**
 * 표 칸 글자가 칸 밖으로 넘쳐 잘려 보이는 문제 바로잡기.
 * 한글은 칸 높이를 '최소 높이'로 보고 글이 길면 행을 늘리는데, 줄 배치 정보가 없는 파일(다른 프로그램으로 만든 HWPX 등)은
 * 엔진이 행 높이를 글보다 낮게 잡아 아래 줄이 잘린다 → 넘친 칸만 모자란 만큼 늘림 (넘친 칸이 없으면 아무것도 하지 않음)
 */
function fixOverflowedCells(budgetMs = 500) {
  if (!doc || typeof doc.getPageControlLayout !== 'function' || typeof doc.resizeTableCells !== 'function') return;
  const started = performance.now();
  const HU_PER_PX = 75; // 7200 HWPUNIT = 1인치 = 96px
  const fixes = new Map(); // 표 열쇠 → { sec, para, ctrl, cells: Map(칸 번호 → 모자란 높이 px) }
  for (let p = 0; p < count; p++) {
    if (performance.now() - started > budgetMs) break;
    let controls, runs;
    try { controls = JSON.parse(doc.getPageControlLayout(p)).controls || []; } catch (_) { continue; }
    const tables = controls.filter(c => c.type === 'table' && Array.isArray(c.cells));
    if (!tables.length) continue;
    try { runs = JSON.parse(doc.getPageTextLayout(p)).runs || []; } catch (_) { continue; }
    // 칸마다 글자가 차지한 맨 위·맨 아래
    const ink = new Map();
    for (const r of runs) {
      if (r == null || r.cellIdx == null || !Array.isArray(r.cellPath) || r.cellPath.length !== 1) continue;
      const k = `${r.secIdx}:${r.parentParaIdx}:${r.controlIdx}:${r.cellIdx}`;
      const v = ink.get(k);
      if (v) { v.top = Math.min(v.top, r.y); v.bottom = Math.max(v.bottom, r.y + r.h); }
      else ink.set(k, { top: r.y, bottom: r.y + r.h });
    }
    for (const t of tables) {
      for (const cell of t.cells) {
        const v = ink.get(`${t.secIdx}:${t.paraIdx}:${t.controlIdx}:${cell.cellIdx}`);
        if (!v || (v.bottom <= cell.y + cell.h + 0.5 && v.top >= cell.y - 0.5)) continue;
        const key = `${t.secIdx}:${t.paraIdx}:${t.controlIdx}`;
        let f = fixes.get(key);
        if (!f) fixes.set(key, f = { sec: t.secIdx, para: t.paraIdx, ctrl: t.controlIdx, cells: new Map() });
        // 칸 안 그림·글상자 글자는 칸 밖에 놓일 수 있으므로, 칸 본문 글의 끝 자리가 정말 넘쳤는지 엔진에 다시 확인
        let deficit = 0;
        try {
          const sec = t.secIdx, para = t.paraIdx, ctrl = t.controlIdx, ci = cell.cellIdx;
          const n = doc.getCellParagraphCount(sec, para, ctrl, ci);
          if (!(n > 0)) continue;
          const last = JSON.parse(doc.getCursorRectInCell(sec, para, ctrl, ci, n - 1, doc.getCellParagraphLength(sec, para, ctrl, ci, n - 1)));
          if (!last || !last.cellOverflowed || !last.cellBounds) continue;
          const first = JSON.parse(doc.getCursorRectInCell(sec, para, ctrl, ci, 0, 0));
          const props = JSON.parse(doc.getCellProperties(sec, para, ctrl, ci));
          const pad = ((props.paddingTop || 0) + (props.paddingBottom || 0)) / HU_PER_PX;
          deficit = (last.y + last.height) - Math.min(first.y, last.y) + pad - last.cellBounds.h;
        } catch (_) { continue; }
        if (deficit > 0.5) f.cells.set(cell.cellIdx, Math.max(f.cells.get(cell.cellIdx) || 0, deficit));
      }
    }
  }
  let changed = false;
  for (const f of fixes.values()) {
    if (!f.cells.size) continue;
    const updates = [...f.cells].map(([cellIdx, px]) => ({ cellIdx, heightDelta: Math.ceil(px * HU_PER_PX) + 20 }));
    try { doc.resizeTableCells(f.sec, f.para, f.ctrl, JSON.stringify(updates)); changed = true; } catch (_) {}
  }
  if (changed) count = Math.max(1, doc.pageCount());
}
function clampPage(value) { return Math.max(0, Math.min(count - 1, Number.isFinite(value) ? Math.trunc(value) : 0)); }
function reportLocation() { emit('location', { page, pageCount: count, position: `hwp:${page}`, progress: count > 1 ? page / (count - 1) : 1 }); }
async function display(position) {
  if (!doc) return;
  if (!slideDisplaying) slideRemoveCover();
  const match = /^hwp:(\d+)$/.exec(String(position));
  const target = clampPage(match ? Number(match[1]) : Number(position));
  page = target;
  if (vertical) { vGoto(page); reportLocation(); return; }
  try { await render(); reportLocation(); } catch (error) { fail(error); }
}
function next() { if (vertical) return vScrollBy(1); return display(page + (options.spread ? 2 : 1)); }
function previous() { if (vertical) return vScrollBy(-1); return display(page - (options.spread ? 2 : 1)); }
function progress(value) { return display(Math.round(Math.max(0, Math.min(1, Number(value))) * (count - 1))); }
function releaseEntry(entry) {
  for (const url of entry.urls) URL.revokeObjectURL(url);
  entry.urls = [];
}
function releaseIfUnused(entry) {
  if (!activeEntries.has(entry) && cache.get(entry.index) !== entry && !slideHolds(entry)) releaseEntry(entry);
}
/**
 * 쪽 그림 안의 이름표(id)를 쪽마다 다르게 바꿈.
 * 스크롤 보기·두 쪽 보기는 여러 쪽 그림이 한 화면에 함께 있어서, 쪽마다 같은 이름(clip1 등)을 쓰면
 * 표 칸 글자를 자르는 틀(clip-path)이 다른 쪽 것으로 잘못 걸려 칸 글자가 사라졌음
 */
function uniqueSvgIds(svg, tag) {
  const map = new Map();
  for (const el of svg.querySelectorAll('[id]')) { const id = el.id; const next = `${id}--${tag}`; map.set(id, next); el.id = next; }
  if (!map.size) return;
  const fix = (value) => value.replace(/url\(\s*(['"]?)#([^'")\s]+)\1\s*\)/g, (all, q, id) => map.has(id) ? `url(#${map.get(id)})` : all);
  for (const el of svg.querySelectorAll('*')) {
    for (const attr of [...el.attributes]) {
      const v = attr.value;
      if (attr.localName === 'href' && v.startsWith('#')) { const id = v.slice(1); if (map.has(id)) attr.value = `#${map.get(id)}`; }
      else if (v.includes('url(')) attr.value = fix(v);
    }
  }
  for (const st of svg.querySelectorAll('style')) if (st.textContent.includes('#')) {
    st.textContent = st.textContent.replace(/url\(\s*(['"]?)#([^'")\s]+)\1\s*\)/g, (all, q, id) => map.has(id) ? `url(#${map.get(id)})` : all);
  }
}
function svgForPage(index) {
  let entry = cache.get(index);
  if (entry) { cache.delete(index); cache.set(index, entry); return entry; }
  const source = doc.renderPageSvg(index), template = safeSvg(source), urls = [];
  uniqueSvgIds(template, `p${index}`);
  let size = source.length * 2;
  try {
    for (const img of template.querySelectorAll('image')) {
      for (const attr of [...img.attributes]) {
        if (attr.localName !== 'href' || !attr.value.startsWith('data:image/')) continue;
        const uri = attr.value, comma = uri.indexOf(',');
        if (comma < 0) continue;
        const header = uri.slice(5, comma), mime = header.split(';')[0];
        let data;
        if (/;base64/i.test(header)) {
          const binary = atob(uri.slice(comma + 1));
          data = new Uint8Array(binary.length);
          for (let i = 0; i < binary.length; i++) data[i] = binary.charCodeAt(i);
        } else data = new TextEncoder().encode(decodeURIComponent(uri.slice(comma + 1)));
        const blob = new Blob([data], { type: mime }), url = URL.createObjectURL(blob);
        urls.push(url); attr.value = url; size += blob.size - uri.length * 2 + url.length * 2;
      }
    }
  } catch (error) { for (const url of urls) URL.revokeObjectURL(url); throw error; }
  entry = { index, template, urls, size: Math.max(0, size) };
  // Keep only recent pages. A single very large page is displayable, but is
  // released on navigation instead of expanding the cache indefinitely.
  if (entry.size <= CACHE_BYTES) {
    while (cache.size && (cache.size >= 8 || cachedBytes + entry.size > CACHE_BYTES)) {
      const oldest = cache.keys().next().value, removed = cache.get(oldest);
      cachedBytes -= removed.size; cache.delete(oldest); releaseIfUnused(removed);
    }
    cache.set(index, entry); cachedBytes += entry.size;
  }
  return entry;
}
function safeSvg(source) {
  const parsed = new DOMParser().parseFromString(source, 'image/svg+xml');
  const svg = parsed.documentElement;
  if (svg.localName !== 'svg' || parsed.querySelector('parsererror')) throw new Error('페이지를 표시할 SVG 데이터가 올바르지 않아요');
  for (const el of svg.querySelectorAll('*')) {
    if (['script', 'foreignObject', 'iframe', 'object', 'embed', 'style'].includes(el.localName)) { el.remove(); continue; }
    for (const attr of [...el.attributes]) {
      const name = attr.localName.toLowerCase();
      if (name.startsWith('on')) el.removeAttributeNode(attr);
      else if (name === 'href' && !attr.value.startsWith('#') &&
          !(el.localName === 'image' && /^data:image\/(png|jpeg|jpg|gif|webp|bmp|svg\+xml)[;,]/i.test(attr.value))) el.removeAttributeNode(attr);
    }
  }
  for (const attr of [...svg.attributes]) if (attr.localName.toLowerCase().startsWith('on')) svg.removeAttributeNode(attr);
  return document.importNode(svg, true);
}
/** 한 쪽 자리(section.page)에 쪽 그림을 담음 */
function pageFrame(index, entry) {
  const svg = entry.template.cloneNode(true);
  const box = svg.getAttribute('viewBox')?.trim().split(/[\s,]+/).map(Number);
  const width = box?.[2] || parseFloat(svg.getAttribute('width'));
  const height = box?.[3] || parseFloat(svg.getAttribute('height'));
  if (!(width > 0 && height > 0 && Number.isFinite(width + height))) throw new Error('문서 페이지 크기가 올바르지 않아요');
  const frame = document.createElement('section');
  frame.className = 'page'; frame.dataset.page = String(index);
  frame.dataset.width = String(width); frame.dataset.height = String(height);
  const trim = pageBox(index, width, height); if (trim) frame.dataset.box = JSON.stringify(trim);
  frame.setAttribute('aria-label', `${index + 1} / ${count}`);
  frame.appendChild(svg);
  return frame;
}
// FReader: 두 쪽 보기에서 마지막 쪽이 홀로 남으면 책처럼 왼쪽에 두고 오른쪽은 비워 둠
function addSpreadSpacer(box) {
  if (!options.spread || box.childElementCount !== 1) return;
  const only = box.firstElementChild, spacer = document.createElement('div');
  spacer.className = 'page-spacer'; spacer.dataset.width = only.dataset.width; spacer.dataset.height = only.dataset.height;
  if (only.dataset.box) spacer.dataset.box = only.dataset.box;
  Object.assign(spacer.style, { flex: 'none', visibility: 'hidden' });
  box.appendChild(spacer);
}
async function render() {
  if (zoomView) zoomClear(); // 다른 쪽으로 바뀌면 확대 끝 (밑그림도 버림)
  if (!doc || disposed) return;
  // 두 쪽 보기는 PDF처럼 늘 (1·2), (3·4)… 짝으로: 짝수 쪽에서 두 쪽 보기로 바꾸면 그 쪽이 오른쪽으로 (앞 짝과 겹치지 않게)
  if (options.spread && page % 2) { page -= 1; reportLocation(); }
  const serial = ++renderSerial;
  const fragment = document.createDocumentFragment(), nextEntries = new Set();
  const pages = options.spread && page + 1 < count ? [page, page + 1] : [page];
  for (const index of pages) {
    const entry = svgForPage(index); nextEntries.add(entry);
    fragment.appendChild(pageFrame(index, entry));
  }
  addSpreadSpacer(fragment);
  if (serial !== renderSerial || disposed) return;
  host.replaceChildren(fragment);
  const previousEntries = activeEntries; activeEntries = nextEntries;
  for (const entry of previousEntries) releaseIfUnused(entry);
  fitPages();
  applySearchHighlights();
  await new Promise(resolve => requestAnimationFrame(resolve));
  void finishPage(serial, [...nextEntries]);
}
// FReader: 쪽 안 그림을 다 풀면 'pageReady'를 알리고(앱이 이 쪽 화면을 저장해 다음에 먼저 띄움),
// 잠시 뒤 다음 쪽을 미리 만들어 둔다 (그림이 많은 쪽은 만드는 데 오래 걸림).
function decodeEntry(entry) {
  return Promise.all(entry.urls.map(url => { const probe = new Image(); probe.src = url; return probe.decode().catch(() => {}); }));
}
async function finishPage(serial, entries) {
  await Promise.all(entries.map(decodeEntry));
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  if (disposed || serial !== renderSerial) return;
  emit('pageReady', { page, position: `hwp:${page}` });
  slidePrebuild();
  // FReader: 넘기기 전에 다음 쪽(두 쪽 보기면 두 쪽)과 이전 쪽을 미리 만들어 둠 → 넘길 때 빈 화면이 덜 보임
  setTimeout(() => {
    if (disposed || serial !== renderSerial || !doc) return;
    const span = options.spread ? 2 : 1;
    const order = [];
    for (let i = 0; i < span; i++) order.push(page + span + i);
    for (let i = 1; i <= span; i++) order.push(page - i);
    try {
      for (const index of order) {
        if (index >= 0 && index < count && !cache.has(index)) void decodeEntry(svgForPage(index));
      }
    } catch (_) {}
  }, 120);
}
// 지금 보이는 쪽(들)이 화면에서 차지하는 자리 (화면 크기 대비 0~1) — 스크롤 보기용 쪽 그림 자르기
// FReader: 두 쪽 보기의 홀수 마지막 쪽은 왼쪽에 놓고 오른쪽은 빈 자리(page-spacer)로 채움 → 실제 쪽만 셈
function realFrames() { return [...host.children].filter(f => f.classList.contains('page')); }
function pageRect() {
  const frames = realFrames(); if (!frames.length) return null;
  let l = 1e9, t = 1e9, r = -1e9, b = -1e9;
  const W = window.innerWidth || 1, H = window.innerHeight || 1, list = [], layout = [];
  for (const f of frames) {
    const q = f.getBoundingClientRect(); l = Math.min(l, q.left); t = Math.min(t, q.top); r = Math.max(r, q.right); b = Math.max(b, q.bottom);
    list.push({ x: q.left / W, y: q.top / H, w: q.width / W, h: q.height / H });
  }
  if (!(r > l && b > t)) return null;
  // 쪽 자리마다: 보이는 자리, 쪽 전체 자리(여백까지), 여백 줄이기 네모(쪽 대비), 빈 자리(두 쪽 보기의 홀수 마지막 쪽 옆)인지
  for (const f of host.children) {
    const q = f.getBoundingClientRect();
    let fit = null; try { fit = f.dataset.fit ? JSON.parse(f.dataset.fit) : null; } catch (_) {}
    const [tx, ty, pw, ph, bx, by, bw, bh] = fit || [0, 0, q.width, q.height, 0, 0, 1, 1];
    layout.push({ x: q.left / W, y: q.top / H, w: q.width / W, h: q.height / H, px: (q.left + tx) / W, py: (q.top + ty) / H, pw: pw / W, ph: ph / H, bx, by, bw, bh, real: f.classList.contains('page') });
  }
  return { x: Math.max(0, l / W), y: Math.max(0, t / H), w: Math.min(1, (r - l) / W), h: Math.min(1, (b - t) / H), frames: list, layout };
}
// FReader: 앱에서 고른 글에 형광펜 (화면 크기 대비 0~1 네모들)
function highlightBoxes(boxes) {
  const W = window.innerWidth || 1, H = window.innerHeight || 1;
  markRects((boxes || []).map(b => ({ left: b.x * W, top: b.y * H, width: b.w * W, height: b.h * H, right: (b.x + b.w) * W, bottom: (b.y + b.h) * H })));
}
// FReader: 여백 줄이기 — 쪽 여백을 대부분 잘라 내고 본문(머리말·꼬리말 포함)을 화면에 크게 보여 줌
const TRIM_KEEP_X = 0.25;
const pageBoxCache = new Map();
function pageBox(index, width, height) {
  if (pageBoxCache.has(index)) return pageBoxCache.get(index);
  let box = null;
  try {
    const info = JSON.parse(doc.getPageInfo(index));
    // 엔진이 알려 준 쪽 크기와 그림 크기가 다르면 비율을 맞춤
    const k = info.width > 0 ? width / info.width : 1;
    const left = Number(info.bodyLeft ?? info.marginLeft) || 0, right = Number(info.bodyRight) || (info.width - (Number(info.marginRight) || 0));
    let top = Number(info.marginTop) || 0, bottom = info.height - (Number(info.marginBottom) || 0);
    if (info.headerArea) top = Math.min(top, Number(info.headerArea.y));
    if (info.footerArea) bottom = Math.max(bottom, Number(info.footerArea.y) + Number(info.footerArea.height));
    // 위아래는 넉넉히 남김: 첫 줄 글자 윗부분(본문 위 여백에 걸친 큰 글씨·표 선 등)이 잘리지 않게
    if (right - left > 16 && bottom - top > 16) box = { x: left * k, y: Math.max(0, top - 18) * k, w: (right - left) * k, h: (Math.min(info.height, bottom + 12) - Math.max(0, top - 18)) * k };
  } catch (_) {}
  pageBoxCache.set(index, box);
  return box;
}
const inkCache = new Map(); // 쪽 번호 → [글자 맨 위, 글자 맨 아래] (쪽 좌표)
function inkExtent(frame, W, H) {
  const index = Number(frame.dataset.page);
  if (inkCache.has(index)) return inkCache.get(index);
  const svg = frame.firstElementChild;
  if (!svg || svg.localName !== 'svg') return null;
  const r = svg.getBoundingClientRect();
  if (!(r.height > 1)) return null;
  const k = H / r.height;
  let top = Infinity, bottom = -Infinity;
  for (const el of svg.querySelectorAll('text, image')) {
    const e = el.getBoundingClientRect();
    if (e.height < 0.5) continue;
    top = Math.min(top, (e.top - r.top) * k); bottom = Math.max(bottom, (e.bottom - r.top) * k);
  }
  const ink = top < bottom ? [top, bottom] : null;
  inkCache.set(index, ink);
  return ink;
}
function trimBox(frame) {
  const W = Number(frame.dataset.width), H = Number(frame.dataset.height);
  let b = null; try { b = frame.dataset.box ? JSON.parse(frame.dataset.box) : null; } catch (_) {}
  if (!b || options.trimMargins === false) return { x: 0, y: 0, w: W, h: H };
  // 실제 글자·그림이 여백 계산보다 위·아래로 나와 있으면 그만큼 더 남김 (맨 위 글씨가 잘리지 않게)
  const ink = inkExtent(frame, W, H);
  if (ink) { const top = Math.max(0, Math.min(b.y, ink[0] - 6)), bottom = Math.min(H, Math.max(b.y + b.h, ink[1] + 6)); b = { ...b, y: top, h: bottom - top }; }
  const x0 = b.x * (1 - TRIM_KEEP_X), x1 = W - Math.max(0, W - b.x - b.w) * (1 - TRIM_KEEP_X);
  return { x: x0, y: b.y, w: Math.max(16, x1 - x0), h: Math.max(16, b.h) };
}
function fitPages(box = host) {
  const frames = [...box.children];
  if (!frames.length) return;
  const zv = box === host ? zoomView : null; // 확대는 실제 화면에만
  const boxes = frames.map(trimBox);
  const trimming = boxes.some((b, i) => b.w < Number(frames[i].dataset.width) - 0.5 || b.h < Number(frames[i].dataset.height) - 0.5);
  const pad = trimming ? 0.96 : 1; // 잘라 낸 쪽은 화면 끝에 딱 붙지 않게 살짝 띄움
  // 확대해 다시 그릴 때: 확대 전 화면 크기로 자리를 정한 뒤 모든 크기에 배율(Z)을 곱함 (CSS zoom을 쓰지 않아 기기 브라우저 버전에 따라 달라지지 않음)
  const Z = zv ? zoomDrawn : 1;
  const availW = (zv ? zoomBase[0] : box.clientWidth) - (frames.length - 1) * (8 / 3), availH = zv ? zoomBase[1] : box.clientHeight;
  const totalWidth = boxes.reduce((total, b) => total + b.w, 0);
  const maxHeight = Math.max(...boxes.map(b => b.h));
  const scale = Math.max(0.01, Math.min(availW * pad / totalWidth, availH * pad / maxHeight));
  frames.forEach((frame, i) => {
    const b = boxes[i], W = Number(frame.dataset.width), H = Number(frame.dataset.height);
    const slotW = Math.min(W * scale, availW * b.w / totalWidth), slotH = Math.min(H * scale, availH);
    const clamp = (v, lo) => Math.min(0, Math.max(lo, v));
    const tx = clamp((slotW - b.w * scale) / 2 - b.x * scale, slotW - W * scale);
    const ty = clamp((slotH - b.h * scale) / 2 - b.y * scale, slotH - H * scale);
    frame.style.width = `${slotW * Z}px`;
    frame.style.height = `${slotH * Z}px`;
    // 쪽 전체 자리·여백 줄이기 네모 (앱이 메모를 쪽에 붙이고, 화면을 돌릴 때 새 자리를 미리 계산하는 데 씀)
    frame.dataset.fit = JSON.stringify([tx, ty, W * scale, H * scale, b.x / W, b.y / H, b.w / W, b.h / H]);
    const svg = frame.firstElementChild;
    if (svg && svg.localName === 'svg') Object.assign(svg.style, { position: 'absolute', left: `${tx * Z}px`, top: `${ty * Z}px`, width: `${W * scale * Z}px`, height: `${H * scale * Z}px` });
  });
}
// ── FReader: 옆으로 밀어 넘기기 (한 쪽·두 쪽) ──
// 넘어갈 쪽을 화면 옆에 미리 그려 두고(.pages-peer), 손가락을 따라 지금 쪽과 함께 옮김.
// 문서 화면 안에서 직접 옮기므로 화면을 찍어 둘 필요가 없고, 새 쪽이 그려지길 기다리며 멈추지 않음
const slidePeers = new Map(); // 방향(+1 다음, -1 이전) → { el, start, key, ... }
let slideNow = null; // 손가락으로 옮기는 중인 넘김 { dir, fromRight, peer, w, dx, ending }
let slideCover = null; // 넘긴 뒤 아래 화면이 새 쪽을 다 그릴 때까지 덮어 두는 쪽
let slideGen = 0, slidePrebuildTimer = 0, slideDisplaying = false;
function slideKey() { return `${slideGen}|${options.spread ? 1 : 0}|${options.trimMargins === false ? 0 : 1}|${options.rtl ? 1 : 0}|${host.clientWidth}x${host.clientHeight}`; }
function slideTargetStart(dir) {
  const span = options.spread ? 2 : 1;
  let t = page + dir * span;
  if (options.spread && t % 2) t -= 1;
  return t >= 0 && t < slideCount() ? t : -1;
}
function slideCanUse() { return !vertical && !zoomView && !disposed && docReady && slideEditOff() && slideCount() > 0; }
function slideDropPeer(dir) {
  const p = slidePeers.get(dir); if (!p) return;
  slidePeers.delete(dir); p.el.remove(); slideReleasePeer(p);
}
function slideDropAll() {
  clearTimeout(slidePrebuildTimer);
  for (const d of [...slidePeers.keys()]) slideDropPeer(d);
  slideRemoveCover();
}
function slideRemoveCover() {
  const c = slideCover; if (!c) return;
  slideCover = null; c.el.remove(); slideReleasePeer(c);
}
function slideHide(el) { el.style.visibility = 'hidden'; el.style.transform = 'translate3d(-300vw,0,0)'; el.style.transition = ''; el.style.willChange = ''; }
/** 넘어갈 쪽을 옆에 그려 둠 (이미 있으면 그대로 씀) */
function slidePeer(dir) {
  if (!slideCanUse()) return null;
  const start = slideTargetStart(dir); if (start < 0) return null;
  const key = slideKey(), have = slidePeers.get(dir);
  if (have && have.start === start && have.key === key) return have;
  slideDropPeer(dir);
  const el = document.createElement('div');
  el.className = 'pages-peer' + (options.rtl ? ' rtl' : '');
  slideHide(el);
  let p;
  try { p = { el, start, key, ...slideFill(el, start) }; } catch (_) { return null; }
  if (!el.childElementCount) return null;
  document.body.appendChild(el);
  fitPages(el);
  slidePeers.set(dir, p);
  slideAfterBuild(p);
  return p;
}
/** 지금 쪽을 다 그린 뒤 다음·이전 쪽을 옆에 미리 그려 둠 (넘기기 시작할 때 바로 보이게) */
function slidePrebuild() {
  clearTimeout(slidePrebuildTimer);
  if (!options.slideTurn || !slideCanUse()) return;
  slidePrebuildTimer = setTimeout(() => {
    if (slideNow || !options.slideTurn || !slideCanUse()) return;
    slidePeer(1);
    slidePrebuildTimer = setTimeout(() => { if (!slideNow && options.slideTurn && slideCanUse()) slidePeer(-1); }, 60);
  }, 80);
}
function slideApply(dx) {
  const s = slideNow; if (!s) return;
  dx = s.fromRight ? Math.max(-s.w, Math.min(0, dx)) : Math.max(0, Math.min(s.w, dx));
  s.dx = dx;
  host.style.transform = `translate3d(${dx}px,0,0)`;
  s.peer.el.style.transform = `translate3d(${dx + (s.fromRight ? s.w : -s.w)}px,0,0)`;
}
/** 넘기기 시작 (dir: 1 다음, -1 이전 / fromRight: 새 쪽이 오른쪽에서 들어옴). 넘길 쪽이 없으면 false */
function slideBegin(dir, fromRight) {
  dir = Number(dir) < 0 ? -1 : 1;
  if (slideNow) return false;
  slideRemoveCover();
  const peer = slidePeer(dir); if (!peer) return false;
  const w = host.clientWidth || window.innerWidth;
  slideNow = { dir, fromRight: !!fromRight, peer, w, dx: 0, ending: false };
  for (const el of [host, peer.el]) { el.style.transition = 'none'; el.style.willChange = 'transform'; }
  peer.el.style.visibility = 'visible';
  slideApply(0);
  return true;
}
function slideMove(dx) { if (slideNow && !slideNow.ending) slideApply(Number(dx) || 0); }
/** 손을 뗐을 때: 넘기거나(commit) 제자리로 돌아감. 다 끝나면(새 쪽 위치를 알린 뒤) 넘겼는지 돌려줌 */
async function slideEnd(commit, ms) {
  const s = slideNow; if (!s || s.ending) return false;
  s.ending = true; commit = !!commit;
  ms = Math.max(0, Math.min(1000, Number(ms) || 0));
  const to = commit ? (s.fromRight ? -s.w : s.w) : 0;
  const left = Math.abs(to - s.dx);
  if (ms > 0 && left > 0.5) {
    // 남은 거리에 맞춰 시간을 줄임 (조금만 남았으면 짧게)
    const t = Math.round(Math.max(90, ms * Math.min(1, left / s.w + 0.25)));
    const ease = `transform ${t}ms cubic-bezier(0.22, 0.61, 0.36, 1)`;
    host.style.transition = ease; s.peer.el.style.transition = ease;
    void host.offsetWidth;
    slideApply(to);
    await new Promise(resolve => {
      let done = false; const fin = () => { if (!done) { done = true; resolve(); } };
      s.peer.el.addEventListener('transitionend', fin, { once: true });
      setTimeout(fin, t + 60);
    });
  } else slideApply(to);
  host.style.transition = ''; host.style.willChange = '';
  s.peer.el.style.transition = '';
  if (!commit) {
    host.style.transform = '';
    slideHide(s.peer.el);
    slideNow = null;
    return false;
  }
  // 넘김: 옮겨 둔 새 쪽이 화면을 덮은 채로 아래 실제 화면을 새 쪽으로 다시 그린 뒤 걷어 냄 (깜빡임 없게)
  const peer = s.peer;
  slidePeers.delete(s.dir);
  peer.el.style.zIndex = '3';
  peer.el.style.transform = 'translate3d(0,0,0)';
  peer.el.style.willChange = '';
  host.style.transform = '';
  slideCover = peer;
  slideNow = null;
  for (const d of [...slidePeers.keys()]) slideDropPeer(d);
  slideDisplaying = true;
  try { await display(peer.start); } catch (_) {} finally { slideDisplaying = false; }
  void (async () => {
    await slideCovered();
    if (slideCover === peer) slideRemoveCover();
  })();
  return true;
}
/** 손가락 없이 한 번에 넘김 (누르기·음량 버튼·빠른 밀기) */
async function slideAuto(dir, fromRight, ms) {
  if (!slideBegin(dir, fromRight)) return false;
  return slideEnd(true, ms);
}
function slideFrames(n) { return new Promise(resolve => { const step = () => (--n <= 0 ? resolve() : requestAnimationFrame(step)); requestAnimationFrame(step); }); }
// 한글: 넘어갈 쪽 그림 (쪽 그림 저장소에서 꺼내 씀 — 쓰는 동안 그림 주소를 풀지 않게 붙잡아 둠)
function slideCount() { return doc ? count : 0; }
function slideEditOff() { return !editModeOn; }
function slideFill(el, start) {
  const entries = new Set();
  for (const index of (options.spread && start + 1 < count ? [start, start + 1] : [start])) {
    const entry = svgForPage(index); entries.add(entry); el.appendChild(pageFrame(index, entry));
  }
  addSpreadSpacer(el);
  return { entries };
}
function slideHolds(entry) {
  for (const p of slidePeers.values()) if (p.entries?.has(entry)) return true;
  return !!slideCover?.entries?.has(entry);
}
function slideReleasePeer(p) { for (const entry of p.entries || []) releaseIfUnused(entry); }
function slideAfterBuild(p) { for (const entry of p.entries) void decodeEntry(entry); }
async function slideCovered() { await slideFrames(2); }
function highlightSelection() {
  const selection = window.getSelection();
  if (!selection?.rangeCount || selection.isCollapsed) return;
  markRects([...selection.getRangeAt(0).getClientRects()]);
  selection.removeAllRanges();
}
function markRects(rects) {
  for (const frame of pageFrames()) {
    const svg = frame.firstElementChild, bounds = svg.getBoundingClientRect();
    const scale = Number(frame.dataset.width) / bounds.width;
    for (const box of rects) {
      if (box.width < 1 || box.height < 1 || box.left < bounds.left - 1 || box.right > bounds.right + 1 || box.top < bounds.top - 1 || box.bottom > bounds.bottom + 1) continue;
      const rect = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
      for (const [key, value] of Object.entries({ x: (box.left - bounds.left) * scale, y: (box.top - bounds.top) * scale, width: box.width * scale, height: box.height * scale, fill: '#ffc107', opacity: 0.35, 'pointer-events': 'none' })) rect.setAttribute(key, String(value));
      svg.appendChild(rect);
    }
  }
}
function releaseDocument() {
  renderSerial++;
  slideDropAll(); slideNow = null; host.style.transform = ''; host.style.transition = '';
  docReady = false;
  if (vertical) {
    vertical = false; vResize.disconnect(); vMounted.clear();
    vhost?.remove(); vhost = null; vinner = null; vSlots = []; vTops = []; vRatios = []; host.style.display = '';
  }
  if (doc) { doc.free(); doc = null; }
  layoutCache.clear(); pageBoxCache.clear(); inkCache.clear(); searchState = { query: '', results: [], current: -1 };
  if (incoming) incoming.fill(0);
  incoming = null; received = 0; count = 0; page = 0;
  for (const entry of new Set([...cache.values(), ...activeEntries])) releaseEntry(entry);
  cache.clear(); activeEntries.clear(); cachedBytes = 0; host.replaceChildren();
}
function destroy() {
  disposed = true; clearInterval(bridgeTimer); resizeObserver.disconnect(); releaseDocument(); pendingEvents = [];
}
const resizeObserver = new ResizeObserver(() => { fitPages(); slideGen++; if (!slideNow) { slideDropAll(); slidePrebuild(); } }); resizeObserver.observe(host);
// ── FReader: 스크롤 보기 — 쪽을 그대로 세로로 늘어놓고 쪽 사이를 살짝 띄움 (보이는 쪽 근처만 그림) ──
let vertical = false, vhost = null, vSlots = [], vTops = [], vRaf = 0, vMetricsTimer = 0;
const vMounted = new Map(); // 쪽 번호 → { frame, entry }
const V_GAP = 10; // 스크롤 보기 쪽 사이 간격
const V_PAD = 10; // 스크롤 보기 바깥쪽 여백 (좌·우·상·하 통일)
function pageFrames() { return vertical ? [...vMounted.values()].map(m => m.frame) : realFrames(); }
const vResize = new ResizeObserver(() => { if (vertical) vLayout(true); });
function setVertical(on) {
  on = !!on;
  slideDropAll();
  if (on === vertical) return;
  if (on) {
    vertical = true;
    renderSerial++;
    host.replaceChildren(); host.style.display = 'none';
    const old = activeEntries; activeEntries = new Set();
    for (const entry of old) releaseIfUnused(entry);
    vhost = document.createElement('div'); vhost.id = 'vpages';
    vinner = document.createElement('div'); vinner.id = 'vinner'; vhost.appendChild(vinner);
    document.body.appendChild(vhost);
    vhost.addEventListener('scroll', () => { vSchedule(); updateCaretPos(); }, { passive: true });
    vResize.observe(vhost);
    vZoomListen(vhost);
    vLayout(false);
    vGoto(page);
  } else {
    vertical = false;
    vResize.disconnect();
    for (const index of [...vMounted.keys()]) vUnmount(index);
    vhost?.remove(); vhost = null; vinner = null; vSlots = []; vTops = []; vRatios = []; vZoom = 1; vPinch = null;
    host.style.display = '';
    void render().then(reportLocation).catch(fail);
  }
}
// ── FReader: 스크롤 보기 두 손가락 확대·축소 (줄이면 쪽이 작아져 가운데에, 늘리면 옆으로도 움직일 수 있음) ──
let vZoom = 1, vPinch = null, vinner = null;
const V_ZOOM_MIN = 0.5, V_ZOOM_MAX = 3;
function vTouchInfo(t) {
  return { d: Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY), x: (t[0].clientX + t[1].clientX) / 2, y: (t[0].clientY + t[1].clientY) / 2 };
}
function vPinchStart(e) {
  if (!vertical || !vhost || e.touches.length !== 2 || !vTops.length) return;
  if (editModeOn) document.body.classList.add('eri-scrolling');
  const t = vTouchInfo(e.touches);
  // 손가락 가운데에 있던 글 자리 (몇째 쪽의 어느 비율 자리인지) — 크기를 바꿔도 그 글이 손가락 아래 남게
  const cy = vhost.scrollTop + t.y, cx = vhost.scrollLeft + t.x, i = vIndexAt(cy);
  const sh = Math.max(1, vTops[i + 1] - vTops[i] - V_GAP), sw = Math.max(1, vPageWidth());
  vPinch = { d0: Math.max(1, t.d), z0: vZoom, z: vZoom, i, fy: (cy - vTops[i]) / sh, fx: (cx - vLeft()) / sw, cx, cy, x: t.x, y: t.y, raf: 0 };
  // 줄이면 화면에 들어올 위아래 쪽을 미리 붙여 둠 (줄이는 동안 빈 곳이 보이지 않게)
  const r = V_ZOOM_MIN / vZoom, H = vhost.clientHeight || innerHeight;
  vMountRange(vIndexAt(cy - t.y / r), vIndexAt(cy + (H - t.y) / r));
  e.preventDefault();
}
function vPinchMove(e) {
  if (!vPinch || !vhost) return;
  e.preventDefault();
  if (e.touches.length !== 2) return;
  const t = vTouchInfo(e.touches);
  vPinch.z = Math.max(V_ZOOM_MIN, Math.min(V_ZOOM_MAX, vPinch.z0 * t.d / vPinch.d0));
  vPinch.x = t.x; vPinch.y = t.y;
  if (!vPinch.raf) vPinch.raf = requestAnimationFrame(vPinchFrame);
}
// 손가락이 움직이는 동안: 이미 그려 둔 쪽들을 통째로 옮기고 크기만 바꿈 (다시 그리지 않아 빠르고 빈 곳이 없음)
function vPinchFrame() {
  const p = vPinch; if (!p || !vinner) return;
  p.raf = 0;
  const r = p.z / p.z0;
  const tx = p.x + vhost.scrollLeft - p.cx * r, ty = p.y + vhost.scrollTop - p.cy * r;
  vinner.style.transform = `translate(${tx}px, ${ty}px) scale(${r})`;
  // 줄이고 늘리는 동안에도 쪽 자리를 앱에 알림 (고른 글 바탕이 글과 함께 움직이게)
  vReportMetrics();
}
function vPinchEnd(e) {
  if (!vPinch || !vhost) return;
  if (e.touches.length >= 2) return;
  const p = vPinch;
  if (p.raf) { cancelAnimationFrame(p.raf); p.raf = 0; }
  vPinch = null;
  // 거의 원래 크기면 딱 원래 크기로
  if (Math.abs(p.z - 1) < 0.05) p.z = 1;
  // 손가락을 떼면 그 크기로 다시 놓고 다시 그림 (또렷하게), 손가락 아래 글은 그대로
  vZoom = p.z;
  vSize();
  vinner.style.transform = '';
  const sh = Math.max(1, vTops[p.i + 1] - vTops[p.i] - V_GAP);
  const maxSt = Math.max(0, vhost.scrollHeight - vhost.clientHeight);
  const maxSl = Math.max(0, vhost.scrollWidth - vhost.clientWidth);
  vhost.scrollTop = Math.max(0, Math.min(maxSt, vTops[p.i] + p.fy * sh - p.y));
  if (editModeOn) { if (editSelection) renderEditSelection(); else if (editCursor) updateCaretPos(); if (hwpScrollHideTimer) clearTimeout(hwpScrollHideTimer); hwpScrollHideTimer = setTimeout(() => { hwpScrollHideTimer = 0; document.body.classList.remove('eri-scrolling'); }, 180); }
  vhost.scrollLeft = Math.max(0, Math.min(maxSl, vLeft() + p.fx * vPageWidth() - p.x));
  vUpdate();
  lastPinchEndedAt = Date.now();
  vReportMetrics();
}
/** [a, b] 쪽을 한꺼번에 붙임 (두 손가락으로 줄이기 전에) */
function vMountRange(a, b) {
  for (let i = Math.max(0, a - 1); i <= Math.min(vSlots.length - 1, b + 1); i++) {
    if (!vMounted.has(i)) { try { vMount(i); } catch (error) { console.warn(error); } }
  }
}
// FReader: 스크롤 보기 북마크 — 북마크한 쪽 왼쪽 위에 책갈피 (쪽과 함께 움직이고 확대·축소돼도 보임)
let vMarks = new Set();
function vApplyMarks() { vSlots.forEach((slot, i) => slot.classList.toggle('bm', vMarks.has(i))); }
function setScrollMarks(pages) { vMarks = new Set((pages || []).map(Number)); vApplyMarks(); return true; }

// FReader: 스크롤 보기 메모 — 넘겨 보기와 같은 쪽 메모(쪽 전체 크기 대비 0~1 자리)를 쪽 위에 그려 쪽과 함께 움직이고 확대·축소됨
let vMemos = {}; // 쪽 번호 → [{ x: [..], y: [..], c: ARGB, w: 쪽 너비 대비 굵기 }]
function vArgb(c) { c = Number(c) >>> 0; return `rgba(${(c >>> 16) & 255},${(c >>> 8) & 255},${c & 255},${((c >>> 24) & 255) / 255})`; }
function vDrawMemo(i) {
  const slot = vFull(i); if (!slot) return;
  let svg = slot.querySelector(':scope > svg.vmemo');
  const list = vMemos[i];
  if (!list || !list.length) { svg?.remove(); return; }
  const r = vRatios[i] || 1.414, H = 1000 * r;
  if (!svg) {
    svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg.setAttribute('class', 'vmemo'); svg.setAttribute('preserveAspectRatio', 'none');
    slot.appendChild(svg);
  }
  svg.setAttribute('viewBox', `0 0 1000 ${H}`);
  const renderOne = (s) => {
    const xs = s.x || [], ys = s.y || [];
    if (!xs.length) return '';
    const w = Math.max(0.5, (Number(s.w) || 0.004) * 1000);
    const col = vArgb(s.c);
    const kind = s.k || 'pen';
    if (kind === 'tape') {
      const pts = [];
      const minStep = Math.max(5, w * 0.22);
      for (let k = 0; k < xs.length; k++) {
        const px = xs[k] * 1000, py = ys[k] * H;
        if (!pts.length || Math.hypot(px - pts[pts.length - 1][0], py - pts[pts.length - 1][1]) >= minStep) {
          pts.push([px, py]);
        }
      }
      if (xs.length >= 2) {
        const lx = xs[xs.length - 1] * 1000, ly = ys[ys.length - 1] * H;
        if (Math.hypot(lx - pts[pts.length - 1][0], ly - pts[pts.length - 1][1]) >= 1.5) pts.push([lx, ly]);
      }
      const endSafe = Math.max(w * 0.95, 18);
      while (pts.length >= 3 && Math.hypot(pts[pts.length - 1][0] - pts[pts.length - 2][0], pts[pts.length - 1][1] - pts[pts.length - 2][1]) < endSafe) {
        const a = pts[pts.length - 3], b = pts[pts.length - 2], c = pts[pts.length - 1];
        if ((b[0] - a[0]) * (c[0] - b[0]) + (b[1] - a[1]) * (c[1] - b[1]) < 0) pts.pop();
        else pts.splice(pts.length - 2, 1);
      }
      while (pts.length >= 3 && Math.hypot(pts[1][0] - pts[0][0], pts[1][1] - pts[0][1]) < endSafe) {
        const a = pts[0], b = pts[1], c = pts[2];
        if ((b[0] - a[0]) * (c[0] - b[0]) + (b[1] - a[1]) * (c[1] - b[1]) < 0) pts.shift();
        else pts.splice(1, 1);
      }
      if (!pts.length) return '';
      if (pts.length === 1) {
        const [x0, y0] = pts[0];
        pts.push([x0 + 0.5, y0]);
      }
      const first = pts[0], last = pts[pts.length - 1];
      let d = `M${first[0].toFixed(1)} ${first[1].toFixed(1)}`;
      for (let k = 1; k < pts.length; k++) d += ` L${pts[k][0].toFixed(1)} ${pts[k][1].toFixed(1)}`;
      const dirAt = (start) => {
        const n = pts.length, base = start ? first : last;
        const step = start ? 1 : -1;
        for (let idx = start ? 1 : n - 2; idx >= 0 && idx < n; idx += step) {
          const dx = base[0] - pts[idx][0], dy = base[1] - pts[idx][1];
          const dist = Math.hypot(dx, dy);
          if (dist > 0.01) return [dx / dist, dy / dist];
        }
        return start ? [-1, 0] : [1, 0];
      };
      const teethPath = (p, dir) => {
        const nx = -dir[1], ny = dir[0];
        const half = w / 2;
        const cnt = Math.max(3, Math.round(w / 14));
        const depth = Math.min(w * 0.24, 14);
        const overlap = Math.max(2.5, w * 0.12);
        const bx = p[0] - dir[0] * overlap, by = p[1] - dir[1] * overlap;
        let td = `M${(bx + nx * half).toFixed(1)} ${(by + ny * half).toFixed(1)}`;
        td += ` L${(p[0] + nx * half).toFixed(1)} ${(p[1] + ny * half).toFixed(1)}`;
        for (let j = 0; j < cnt; j++) {
          const a0 = half - (2 * half) * j / cnt;
          const mid = a0 - half / cnt;
          const pkx = p[0] + dir[0] * depth + nx * mid;
          const pky = p[1] + dir[1] * depth + ny * mid;
          const vOff = a0 - 2 * half / cnt;
          const vlx = p[0] + nx * vOff;
          const vly = p[1] + ny * vOff;
          td += ` L${pkx.toFixed(1)} ${pky.toFixed(1)} L${vlx.toFixed(1)} ${vly.toFixed(1)}`;
        }
        td += ` L${(bx - nx * half).toFixed(1)} ${(by - ny * half).toFixed(1)} Z`;
        return td;
      };
      const t1 = teethPath(first, dirAt(true));
      const t2 = teethPath(last, dirAt(false));
      const opaqueCol = `rgb(${(Number(s.c) >>> 16) & 255},${(Number(s.c) >>> 8) & 255},${Number(s.c) & 255})`;
      const inner = `<path d="${d}" fill="none" stroke="${opaqueCol}" stroke-width="${w.toFixed(2)}" stroke-linecap="butt" stroke-linejoin="round"/><path d="${t1}" fill="${opaqueCol}"/><path d="${t2}" fill="${opaqueCol}"/>`;
      return s.th ? `<g opacity="0.3">${inner}</g>` : inner;
    }
    let d = `M${(xs[0] * 1000).toFixed(1)} ${(ys[0] * H).toFixed(1)}`;
    if (xs.length === 1) d += ` L${(xs[0] * 1000 + 0.1).toFixed(1)} ${(ys[0] * H).toFixed(1)}`;
    for (let k = 1; k < xs.length; k++) d += ` L${(xs[k] * 1000).toFixed(1)} ${(ys[k] * H).toFixed(1)}`;
    const cap = kind === 'hl' ? 'square' : 'round';
    return `<path d="${d}" fill="none" stroke="${col}" stroke-width="${w.toFixed(2)}" stroke-linecap="${cap}" stroke-linejoin="round"/>`;
  };
  const hls = list.filter(s => s.k === 'hl').map(renderOne);
  const others = list.filter(s => s.k !== 'hl').map(renderOne);
  svg.innerHTML = hls.concat(others).join('');
}
function vApplyMemos() { for (let i = 0; i < vSlots.length; i++) vDrawMemo(i); }
/** 모든 쪽 메모를 한꺼번에 ({쪽: 획들}) */
function setScrollMemos(all) { vMemos = all || {}; vApplyMemos(); return true; }
/** 한 쪽 메모만 바꿈 (쓰거나 지운 뒤) */
function setScrollMemo(index, strokes) {
  index = Number(index);
  if (strokes && strokes.length) vMemos[index] = strokes; else delete vMemos[index];
  vDrawMemo(index);
  return true;
}
/** 화면에 보이는 쪽들의 자리 (화면 크기 대비 0~1): 메모를 쓸 때 쪽 안 자리로 바꾸는 데 씀 */
function vVisibleSlots() {
  if (!vertical || !vhost || !vTops.length) return [];
  const W = window.innerWidth || 1, H = window.innerHeight || 1, st = vhost.scrollTop, VH = vhost.clientHeight || H;
  const out = [];
  for (let i = Math.max(0, vIndexAt(st) - 1); i < vSlots.length && vTops[i] < st + VH; i++) {
    const v = vSlots[i].getBoundingClientRect();
    if (v.bottom < 0 || v.top > H) continue;
    const q = vFull(i).getBoundingClientRect(); // 쪽 전체(여백 줄이기로 가린 여백까지) — 메모는 늘 쪽 전체 기준
    out.push({ page: i, left: q.left / W, top: q.top / H, width: q.width / W, height: q.height / H,
      vleft: v.left / W, vtop: v.top / H, vwidth: v.width / W, vheight: v.height / H });
  }
  return out;
}
// 화면에 가장 많이(비율로) 보이는 쪽 (스크롤 보기에서 북마크할 쪽)
function vMostVisible() {
  if (!vertical || !vhost || !vSlots.length) return page;
  const y0 = vhost.scrollTop, y1 = y0 + vhost.clientHeight;
  let best = page, bestF = -1;
  for (let i = Math.max(0, vIndexAt(y0) - 1); i < vSlots.length && vTops[i] < y1; i++) {
    const h = Math.max(1, vTops[i + 1] - vTops[i] - V_GAP);
    const f = (Math.min(vTops[i] + h, y1) - Math.max(vTops[i], y0)) / h;
    if (f > bestF + 0.001) { bestF = f; best = i; }
  }
  return best;
}
// FReader: 스크롤 보기에서 확대·축소해 둔 것을 원래 크기로 (화면 가운데 있던 글 자리를 그대로 두고)
function vResetZoom() {
  if (!vertical || !vhost || vZoom === 1) return false;
  const fyScreen = (vhost.clientHeight || innerHeight) / 2, fxScreen = (vhost.clientWidth || innerWidth) / 2;
  const cy = vhost.scrollTop + fyScreen, i = vIndexAt(cy), slot = vSlots[i];
  const sh = Math.max(1, slot ? slot.offsetHeight : 1), sw = Math.max(1, slot ? slot.offsetWidth : 1);
  const fy = (cy - vTops[i]) / sh, fx = (vhost.scrollLeft + fxScreen - (slot ? slot.offsetLeft : 0)) / sw;
  vZoom = 1;
  vLayout(true);
  const s2 = vSlots[i];
  if (s2) {
    vhost.scrollTop = vTops[i] + fy * s2.offsetHeight - fyScreen;
    vhost.scrollLeft = s2.offsetLeft + fx * s2.offsetWidth - fxScreen;
  }
  vUpdate(); vReportMetrics();
  return true;
}
function vZoomListen(el) {
  el.addEventListener('touchstart', vPinchStart, { passive: false });
  el.addEventListener('touchmove', vPinchMove, { passive: false });
  el.addEventListener('touchend', vPinchEnd);
  el.addEventListener('touchcancel', vPinchEnd);
}
/** 확대 배율에 맞춘 쪽 너비 (바깥쪽 여백 V_PAD 반영) */
function vPageWidth() { return Math.max(40, ((innerWidth || vhost.clientWidth) - V_PAD * 2) * vZoom); }
/** 화면보다 좁게 줄였으면 쪽을 가로 가운데에 (쪽 왼쪽 끝 자리) */
function vLeft() {
  const VW = innerWidth || vhost.clientWidth, W = vPageWidth();
  return W < VW - 0.5 ? Math.floor((VW - W) / 2) : V_PAD;
}
// 쪽 크기는 쪽마다 정해 둔 비율 × 쪽 너비(--vw) — 확대·축소할 때는 너비 하나만 바꾸면 모든 쪽이 따라 바뀜
let vRatios = [];
function vSetRatio(i, r) {
  if (vRatios[i] === r) return;
  vRatios[i] = r;
  vSlots[i].style.height = `calc(var(--vw) * ${vVisRatio(i)})`;
  if (vMemos[i]) vDrawMemo(i);
}
// ── FReader: 여백 줄이기 (스크롤 보기) — 쪽 칸은 보이는 자리(여백을 잘라 낸 본문)만큼, 쪽 전체(.vfull)는 그 안에서 여백만큼 밀려 놓임
// 메모·고른 글 바탕·화면 좌표는 모두 쪽 전체 기준이라 여백 줄이기를 켜고 꺼도 자리가 그대로임
let vTrim = [];
function vFull(i) { return vSlots[i]?.firstElementChild || vSlots[i] || null; }
function vTrimFor(i, w, h) {
  if (options.trimMargins !== true || !(w > 0 && h > 0)) return null;
  const b = pageBox(i, w, h);
  if (!b) return null;
  const x0 = b.x * (1 - TRIM_KEEP_X), x1 = w - Math.max(0, w - b.x - b.w) * (1 - TRIM_KEEP_X);
  const y0 = Math.max(0, b.y), y1 = Math.min(h, b.y + b.h);
  if (!(x1 - x0 > 16 && y1 - y0 > 16)) return null;
  return { x: x0 / w, y: y0 / h, w: (x1 - x0) / w, h: (y1 - y0) / h };
}
function vVisRatio(i) { const t = vTrim[i], r = vRatios[i] || 1.414; return t ? r * t.h / t.w * TRIM_PAD : r; }
// 여백 줄이기: 바깥쪽 여백(V_PAD)이 이미 확보되어 있어 여백 줄이기 시에도 동일한 바깥쪽 회색 테두리 유지
const TRIM_PAD = 1.0;
function vSlotWidthCss(i) { return vTrim[i] ? `calc(var(--vw) * ${TRIM_PAD})` : ''; }
function vSlotLeftCss(i) { return vTrim[i] ? `calc(var(--vml, 0px) + var(--vw) * ${(1 - TRIM_PAD) / 2})` : ''; }
function vApplyTrim(sizes) {
  vTrim = vSlots.map((_, i) => { const [w, h] = sizes[i] || [0, 0]; return vTrimFor(i, w, h); });
  vSlots.forEach((slot, i) => {
    let full = slot.firstElementChild;
    if (!full || !full.classList.contains('vfull')) { full = document.createElement('div'); full.className = 'vfull'; slot.prepend(full); }
    const t = vTrim[i];
    Object.assign(full.style, t
      ? { left: `${-t.x / t.w * 100}%`, top: `${-t.y / t.h * 100}%`, width: `${100 / t.w}%`, height: `${100 / t.h}%` }
      : { left: '0', top: '0', width: '100%', height: '100%' });
    slot.style.width = vSlotWidthCss(i);
    slot.style.marginLeft = vSlotLeftCss(i);
    if (vRatios[i]) slot.style.height = `calc(var(--vw) * ${vVisRatio(i)})`;
  });
}
/** 지금 배율로 쪽 너비·자리를 다시 셈 (쪽을 다시 그리지 않음) */
function vSize() {
  const W = vPageWidth();
  vhost.style.setProperty('--vw', `${W}px`);
  vhost.style.setProperty('--vml', `${vLeft()}px`);
  vhost.style.overflowX = vZoom > 1.001 ? 'auto' : 'hidden';
  vTops = []; let y = V_PAD;
  for (let i = 0; i < vRatios.length; i++) { vTops.push(y); y += W * vVisRatio(i) + (i < vRatios.length - 1 ? V_GAP : V_PAD); }
  vTops.push(y);
  // 쪽이 화면보다 짧으면(1쪽뿐인 문서 등) 위에 붙이지 않고 화면 가운데에
  const total = y, viewH = innerHeight || vhost.clientHeight;
  const pad = total < viewH ? Math.floor((viewH - total) / 2) : 0;
  if (vSlots.length) {
    vSlots[0].style.marginTop = `${V_PAD + pad}px`;
    vSlots[vSlots.length - 1].style.marginBottom = `${V_PAD}px`;
  }
  if (pad) for (let i = 0; i < vTops.length; i++) vTops[i] += pad;
  if (editModeOn) { if (editSelection) renderEditSelection(); else if (editCursor) updateCaretPos(); }
}
// 길게 눌러 고른 글 바탕 (스크롤 보기): 앱이 [쪽, 왼쪽, 위, 너비, 높이](쪽 크기 대비 0~1)로 보내 주면
// 쪽 칸 안에 붙여 그림 → 스크롤·확대·축소 중에도 글과 한 몸으로 움직임 (앱 위에 그리면 한 박자 늦게 따라와 어긋났음)
let copyMarks = [];
const copyMarkEls = new Map(); // 쪽 칸 → 그 안의 바탕 네모들
function vApplyCopyMarks() {
  const bySlot = new Map();
  if (vertical) {
    for (const q of copyMarks) {
      const slot = vFull(q[0]);
      if (!slot) continue;
      if (!bySlot.has(slot)) bySlot.set(slot, []);
      bySlot.get(slot).push(q);
    }
  }
  for (const [slot, els] of copyMarkEls) {
    if (bySlot.has(slot) && slot.isConnected) continue;
    for (const el of els) el.remove();
    copyMarkEls.delete(slot);
  }
  for (const [slot, qs] of bySlot) {
    const els = copyMarkEls.get(slot) || [];
    while (els.length > qs.length) els.pop().remove();
    qs.forEach((q, i) => {
      let el = els[i];
      if (!el) { el = document.createElement('div'); el.className = 'eri-copy-mark'; slot.appendChild(el); els.push(el); }
      el.style.left = `${q[1] * 100}%`; el.style.top = `${q[2] * 100}%`;
      el.style.width = `${q[3] * 100}%`; el.style.height = `${q[4] * 100}%`;
    });
    copyMarkEls.set(slot, els);
  }
}
function setCopyMarks(list) {
  copyMarks = Array.isArray(list) ? list.filter(q => Array.isArray(q) && q.length >= 5) : [];
  vApplyCopyMarks();
  return true;
}
function vLayout(keep) {
  if (!vhost || !doc) return;
  let anchor = page, frac = 0;
  if (keep && vTops.length) {
    const st = vhost.scrollTop;
    anchor = vIndexAt(st);
    frac = (st - vTops[anchor]) / Math.max(1, vTops[anchor + 1] - vTops[anchor]);
  }
  if (vSlots.length !== count) {
    for (const index of [...vMounted.keys()]) vUnmount(index);
    vinner.replaceChildren();
    vSlots = []; vRatios = [];
    for (let i = 0; i < count; i++) {
      const slot = document.createElement('div'); slot.className = 'vslot'; slot.dataset.page = String(i);
      vinner.appendChild(slot); vSlots.push(slot);
    }
  }
  const sizes = pageSizes();
  vRatios.length = 0;
  for (let i = 0; i < count; i++) { const [w, h] = sizes[i] || [0, 0]; vRatios[i] = w > 0 && h > 0 ? h / w : 1.414; }
  vApplyTrim(sizes);
  vApplyMarks();
  vApplyCopyMarks();
  for (let i = 0; i < count; i++) {
    const [w, h] = sizes[i] || [0, 0];
    vSetRatio(i, w > 0 && h > 0 ? h / w : 1.414);
  }
  vRatios.length = count;
  vSize();
  vApplyMemos();
  vhost.scrollTop = vTops[anchor] + frac * (vTops[anchor + 1] - vTops[anchor]);
  vUpdate();
}
function vIndexAt(y) {
  let lo = 0, hi = count - 1;
  while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (vTops[mid] <= y) lo = mid; else hi = mid - 1; }
  return lo;
}
function vGoto(index) {
  if (!vhost || !vTops.length) return;
  vhost.scrollTop = vTops[clampPage(index)];
  vUpdate();
}
function vScrollBy(dir) {
  if (!vhost) return;
  vhost.scrollBy({ top: dir * (innerHeight || vhost.clientHeight) * 0.9, behavior: 'smooth' });
}
function vScrollToRatio(t) {
  if (!vhost) return;
  vhost.scrollTop = Math.max(0, Math.min(1, Number(t) || 0)) * Math.max(0, vhost.scrollHeight - vhost.clientHeight);
}
let hwpScrollHideTimer = 0;
function markHwpScrolling() {
  if (!editModeOn || selHandleDragging || caretHandleDragging) return;
  document.body.classList.add('eri-scrolling');
  if (hwpScrollHideTimer) clearTimeout(hwpScrollHideTimer);
  hwpScrollHideTimer = setTimeout(() => {
    hwpScrollHideTimer = 0;
    document.body.classList.remove('eri-scrolling');
  }, 180);
}
function vSchedule() {
  markHwpScrolling();
  if (vRaf) return;
  vRaf = requestAnimationFrame(() => { vRaf = 0; vUpdate(); });
  if (!vMetricsTimer) vMetricsTimer = setTimeout(() => { vMetricsTimer = 0; vReportMetrics(); }, 30);
}
/** 화면 가까이 있는 쪽들의 화면 자리 [쪽, 왼쪽, 위, 너비, 높이] (화면 크기 대비 0~1) —
 * 앱이 길게 눌러 고른 글 바탕을 쪽에 붙여 그리는 데 씀 (스크롤·확대·축소·두 손가락으로 줄이는 중에도 글과 딱 맞게) */
function vSlotGeom() {
  if (!vertical || !vhost || !vTops.length || !vSlots.length) return [];
  const W = innerWidth || 1, H = innerHeight || 1, out = [];
  const at = vIndexAt(vhost.scrollTop + (vhost.clientHeight || H) / 2);
  const push = (i) => {
    const q = vFull(i).getBoundingClientRect();
    out.push([i, q.left / W, q.top / H, q.width / W, q.height / H]);
    return vSlots[i].getBoundingClientRect();
  };
  push(at);
  // 화면 밖으로 한 쪽 더 나갈 때까지 위·아래로 (줄이는 중이면 여러 쪽이 보임)
  for (let i = at - 1, n = 0; i >= 0 && n < 40; i--, n++) { if (push(i).bottom < -H * 0.5) break; }
  for (let i = at + 1, n = 0; i < vSlots.length && n < 40; i++, n++) { if (push(i).top > H * 1.5) break; }
  return out;
}
function vReportMetrics() {
  if (!vhost) return;
  emit('scrollMetrics', { top: vhost.scrollTop, height: vhost.scrollHeight, client: vhost.clientHeight, zoom: vZoom, slots: vSlotGeom() });
}
function vMount(index) {
  if (vMounted.has(index) || !doc) return;
  const entry = svgForPage(index);
  const svg = entry.template.cloneNode(true);
  const box = svg.getAttribute('viewBox')?.trim().split(/[\s,]+/).map(Number);
  const frame = document.createElement('section');
  frame.className = 'page'; frame.dataset.page = String(index);
  frame.dataset.width = String(box?.[2] || parseFloat(svg.getAttribute('width')) || 1);
  frame.dataset.height = String(box?.[3] || parseFloat(svg.getAttribute('height')) || 1);
  frame.appendChild(svg);
  vFull(index).appendChild(frame);
  activeEntries.add(entry);
  vMounted.set(index, { frame, entry });
}
function vUnmount(index) {
  const m = vMounted.get(index); if (!m) return;
  m.frame.remove(); vMounted.delete(index);
  if (![...vMounted.values()].some(o => o.entry === m.entry)) { activeEntries.delete(m.entry); releaseIfUnused(m.entry); }
}
function vUpdate() {
  if (!vhost || !vTops.length || disposed) return;
  const st = vhost.scrollTop, H = vhost.clientHeight || innerHeight;
  const first = vIndexAt(st), last = vIndexAt(st + H);
  // 지금 쪽: 화면 위에서 3분의 1 지점에 걸친 쪽
  const current = vIndexAt(st + H * 0.33);
  if (current !== page) { page = current; reportLocation(); }
  const keepPage = (idx) => {
    if (editSelection && (idx === editSelection.start?.pageIdx || idx === editSelection.end?.pageIdx)) return true;
    if (selAnchorHit && idx === selAnchorHit.pageIdx) return true;
    return false;
  };
  for (const index of [...vMounted.keys()]) if ((index < first - 3 || index > last + 3) && !keepPage(index)) vUnmount(index);
  // 보이는 쪽부터, 한 번에 두 쪽까지만 새로 그림 (빨리 넘길 때도 끊기지 않게)
  const want = [];
  for (let i = Math.max(0, first - 1); i <= Math.min(count - 1, last + 1); i++) if (!vMounted.has(i)) want.push(i);
  want.sort((a, b) => (a >= first && a <= last ? 0 : 1) - (b >= first && b <= last ? 0 : 1));
  let made = 0;
  for (const i of want) {
    if (made >= (editModeOn ? 1 : 2)) { vSchedule(); break; }
    try { vMount(i); made++; } catch (error) { console.warn(error); }
  }
  if (made) applySearchHighlights();
}
// ── 파일 내 단어 검색: 엔진이 알려 주는 쪽별 글자 위치로 노란 형광펜을 그린다 ──
let searchState = { query: '', results: [], current: -1 };
const layoutCache = new Map();
function searchNorm(text) { return text.replace(/\u00a0/g, ' ').toLowerCase(); }
function pageRuns(index) {
  if (layoutCache.has(index)) return layoutCache.get(index);
  let runs = [];
  try { runs = (JSON.parse(doc.getPageTextLayout(index)).runs || []).filter(r => r && typeof r.text === 'string' && r.text.length); } catch (_) {}
  layoutCache.set(index, runs);
  if (layoutCache.size > 60) layoutCache.delete(layoutCache.keys().next().value);
  return runs;
}
/** 한 쪽에서 찾은 곳들: 찾은 곳마다 쪽 좌표의 사각형 목록 */
function pageMatches(index, q) {
  const runs = pageRuns(index), owner = [];
  let text = '';
  runs.forEach((run, r) => { for (let c = 0; c < run.text.length; c++) owner.push([r, c]); text += run.text; });
  const hay = searchNorm(text), found = [];
  for (let at = hay.indexOf(q); at >= 0; at = hay.indexOf(q, at + q.length)) {
    const rects = [];
    for (let i = at; i < at + q.length && i < owner.length; i++) {
      const [r, c] = owner[i], run = runs[r], xs = run.charX || [];
      const x0 = run.x + (xs[c] ?? 0), x1 = run.x + (xs[c + 1] ?? xs[c] ?? run.w);
      const last = rects[rects.length - 1];
      if (last && last.run === r && Math.abs(last.x + last.w - x0) < 0.5) last.w = x1 - last.x;
      else rects.push({ run: r, x: x0, y: run.y, w: Math.max(0.5, x1 - x0), h: run.h });
    }
    found.push(rects);
  }
  return found;
}
async function search(query) {
  const q = searchNorm(String(query || '').trim());
  searchState = { query: q, results: [], current: -1 };
  if (!q || !doc) { applySearchHighlights(); return { count: 0, pages: [] }; }
  const results = [];
  for (let i = 0; i < count; i++) {
    const found = pageMatches(i, q);
    for (let k = 0; k < found.length; k++) results.push({ page: i, k });
    if (i % 15 === 14) await new Promise(resolve => setTimeout(resolve, 0)); // 긴 문서에서도 화면이 멈추지 않게
    if (searchState.query !== q) return { count: 0, pages: [] }; // 그 사이 다른 검색이 시작됨
  }
  searchState.results = results;
  applySearchHighlights();
  return { count: results.length, pages: results.map(r => r.page) };
}
async function showSearchResult(index) {
  const r = searchState.results[index]; if (!r) return;
  searchState.current = index;
  if (vertical) { page = r.page; vGoto(r.page); applySearchHighlights(); reportLocation(); return; }
  const shown = [...host.children].some(frame => Number(frame.dataset.page) === r.page);
  if (shown) { applySearchHighlights(); return; }
  await display(r.page);
}
function clearSearch() { searchState = { query: '', results: [], current: -1 }; applySearchHighlights(); }
function applySearchHighlights() {
  for (const old of document.querySelectorAll('.freader-search-mark')) old.remove();
  if (!searchState.query || !searchState.results.length || !doc) return;
  const current = searchState.results[searchState.current];
  for (const frame of pageFrames()) {
    const index = Number(frame.dataset.page), svg = frame.firstElementChild;
    if (!svg || !searchState.results.some(r => r.page === index)) continue;
    const found = pageMatches(index, searchState.query);
    found.forEach((rects, k) => {
      const isCurrent = current && current.page === index && current.k === k;
      for (const box of rects) {
        const rect = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
        rect.setAttribute('class', 'freader-search-mark');
        for (const [key, value] of Object.entries({ x: box.x, y: box.y, width: box.w, height: box.h, fill: isCurrent ? '#ffb300' : '#ffeb3b', opacity: isCurrent ? 0.6 : 0.45, 'pointer-events': 'none' })) rect.setAttribute(key, String(value));
        rect.style.mixBlendMode = 'multiply';
        svg.appendChild(rect);
      }
    });
  }
}
/** 지금 화면에 보이는 글과 그 위치 (화면 크기 대비 0~1) — 내보낸 PDF에 보이지 않는 글자 층을 넣는 데 씀 */
function visibleTextBoxes() {
  const W = innerWidth || 1, H = innerHeight || 1, out = [];
  for (const frame of pageFrames()) {
    const index = Number(frame.dataset.page), svg = frame.firstElementChild;
    if (!svg || !Number.isFinite(index)) continue;
    const r = svg.getBoundingClientRect(), vw = Number(frame.dataset.width) || r.width;
    const s = vw > 0 ? r.width / vw : 1;
    // 스크롤 보기: 낱말이 몇째 쪽 어디에 있는지도 알려 줌 (앱이 고른 글 바탕을 쪽에 붙여 그림)
    const slot = vertical ? frame.closest('.vslot') : null;
    const sq = slot ? (slot.querySelector(':scope > .vfull') || slot).getBoundingClientRect() : null;
    for (const run of pageRuns(index)) {
      if (!run.text || !run.text.trim() || !(run.w > 0 && run.h > 0)) continue;
      const left = r.left + run.x * s, top = r.top + run.y * s, w = run.w * s, h = run.h * s;
      const o = { t: run.text, x: left / W, y: top / H, w: w / W, h: h / H };
      if (sq && sq.width > 0 && sq.height > 0) {
        o.p = Number(slot.dataset.page);
        o.px = (left - sq.left) / sq.width; o.py = (top - sq.top) / sq.height;
        o.pw = w / sq.width; o.ph = h / sq.height;
      }
      out.push(o);
    }
  }
  return out;
}
/** 쪽마다의 글 (문단마다 줄바꿈) — 앱이 '목차' 쪽을 찾는 데 씀 */
async function pageText(from, to) {
  if (!doc) return [];
  const out = [], current = doc, end = Math.min(count, Math.max(0, to | 0));
  for (let i = Math.max(0, from | 0); i < end; i++) {
    let text = '', key = null;
    for (const run of pageRuns(i)) {
      const k = run.paraIdx == null ? `c${run.y ?? ''}` : `${run.secIdx}:${run.paraIdx}`;
      if (key !== null && k !== key) text += '\n';
      text += run.text; key = k;
    }
    out.push(text);
    if (i % 20 === 19) await new Promise(resolve => setTimeout(resolve, 0));
    if (doc !== current) return [];
  }
  return out;
}
// ── 목차 후보: 번호로 시작하거나 굵은 글씨가 있는 짧은 문단 {title, page, bold, boldRatio, centered, fs}
// 앱이 '목차 쪽 → 번호 → 굵은 글씨(가운데 정렬 또는 전체 굵게)' 순서로 고른다. [from, to) 쪽만 (진행률 표시용) ──
const NUMBERED_START = /^\s*(?:[ⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩⅪⅫ]|[IVX]{1,5}\s*[.)]|\(\s*\d|\d)/;
async function headingCandidates(from = 0, to = 1e9) {
  if (!doc) return [];
  const out = [], current = doc, end = Math.min(count, to);
  const sizeChars = new Map(); // 본문 글자 크기 = 이 쪽들에서 가장 많이 쓴 크기
  for (let i = Math.max(0, from); i < end; i++) {
    const runs = pageRuns(i);
    for (const run of runs) {
      const k = Math.round((run.fontSize || 0) * 10) / 10;
      if (k > 0) sizeChars.set(k, (sizeChars.get(k) || 0) + run.text.trim().length);
    }
    // 쪽의 글 영역 (가운데 정렬 가늠용)
    let L = Infinity, R = -Infinity;
    for (const run of runs) { L = Math.min(L, run.x); R = Math.max(R, run.x + (run.w || 0)); }
    const paras = new Map();
    for (const run of runs) {
      if (run.secIdx == null || run.paraIdx == null) continue; // 표 안 글자 등
      const key = `${run.secIdx}:${run.paraIdx}`;
      let b = paras.get(key);
      if (!b) { b = { text: '', bold: 0, chars: 0, fs: 0, x0: Infinity, x1: -Infinity }; paras.set(key, b); }
      b.text += run.text;
      const n = run.text.trim().length;
      b.chars += n; if (run.bold) b.bold += n;
      b.fs = Math.max(b.fs, run.fontSize || 0);
      if (n) { b.x0 = Math.min(b.x0, run.x); b.x1 = Math.max(b.x1, run.x + (run.w || 0)); }
    }
    const width = R - L;
    for (const b of paras.values()) {
      const text = b.text.replace(/\s+/g, ' ').trim();
      if (!text || !b.chars || text.length > 100) continue;
      const boldRatio = b.bold / b.chars;
      if (!NUMBERED_START.test(text) && boldRatio < 0.5) continue;
      const centered = width > 0 && b.x1 - b.x0 < width * 0.85 && Math.abs((b.x0 - L) - (R - b.x1)) < width * 0.06 + 2;
      out.push({ title: text, page: i, bold: boldRatio >= 0.9, boldRatio, centered, fs: b.fs });
    }
    if (i % 10 === 9) await new Promise(resolve => setTimeout(resolve, 0));
    if (doc !== current) return [];
  }
  let body = 0, most = -1;
  for (const [k, n] of sizeChars) if (n > most) { most = n; body = k; }
  return out.slice(0, 3000).map(c => ({ ...c, body }));
}
// FReader: 모든 쪽의 크기 [너비, 높이] (스크롤 보기에서 쪽 자리를 먼저 잡아 두고 그림은 차례로 채움)
function pageSizes() {
  const out = [];
  for (let i = 0; i < count; i++) {
    let w = 0, h = 0;
    try { const info = JSON.parse(doc.getPageInfo(i)); w = Number(info.width) || 0; h = Number(info.height) || 0; } catch (e) {}
    out.push([w, h]);
  }
  return out;
}

// ── 확대해 둔 화면을 선명하게: 앱이 화면 그림을 키우는 대신, 쪽 상자 자체를 그 배율로 다시 그림 ──
// (앱은 그 배율만큼 화면 그림을 되돌려 겹치게 하므로 보이는 자리는 그대로, 글씨만 선명해짐)
let zoomView = null, zoomBase = [0, 0]; // [배율, 가로 이동, 세로 이동] (CSS px), 확대 전 문서 화면 크기
// 넘겨 보기 확대: 손가락이 움직이는 동안에는 이미 그려 둔 그림을 옮기고 크기만 바꿔(빠름)
// 손가락이 멈추면 그 배율로 쪽을 다시 놓아 또렷하게. 줄일 때 아직 안 그려진 가장자리는 밑그림(1배 쪽 복사본)이 채움
let zoomDrawn = 1, zoomSettle = 0, zoomUnder = null;
function zoomApply() {
  const [s, tx, ty] = zoomView;
  host.style.transform = `translate(${tx}px, ${ty}px) scale(${s / zoomDrawn})`;
  if (zoomUnder) zoomUnder.style.transform = `matrix(${s}, 0, 0, ${s}, ${tx}, ${ty})`;
  updateCaretPos();
}
/** [zoomDrawn] 배율로 쪽을 다시 놓음 (문서 화면도 그만큼 크게 — 잘리는 곳이 없게) */
function zoomRedraw() {
  Object.assign(host.style, { width: `${zoomBase[0] * zoomDrawn}px`, height: `${zoomBase[1] * zoomDrawn}px`, gap: zoomDrawn === 1 ? '' : `${(8 / 3) * zoomDrawn}px` });
  fitPages();
  zoomApply();
}
function zoomMakeUnder() {
  zoomUnder?.remove();
  const u = host.cloneNode(true);
  u.removeAttribute('id'); u.id = 'pages-under'; u.setAttribute('aria-hidden', 'true');
  Object.assign(u.style, { transform: '', width: `${zoomBase[0]}px`, height: `${zoomBase[1]}px`, display: '' });
  host.parentNode.insertBefore(u, host);
  zoomUnder = u;
}
function zoomClear() {
  clearTimeout(zoomSettle); zoomSettle = 0;
  zoomView = null; zoomDrawn = 1;
  zoomUnder?.remove(); zoomUnder = null;
  host.classList.remove('zooming');
  Object.assign(host.style, { transform: '', width: '', height: '', gap: '' });
  fitPages();
  updateCaretPos();
}
function setView(s, tx, ty) {
  if (editModeOn) markHwpScrolling();
  if (typeof resetSlideKbShift === 'function') resetSlideKbShift();
  if (!(s > 1.001)) { if (zoomView) zoomClear(); return true; }
  if (!zoomView) {
    zoomBase = [host.clientWidth, host.clientHeight]; zoomDrawn = 1;
    zoomMakeUnder();
    host.classList.add('zooming');
    zoomView = [s, tx, ty];
    zoomRedraw();
  } else {
    zoomView = [s, tx, ty];
    zoomApply();
  }
  clearTimeout(zoomSettle);
  zoomSettle = setTimeout(() => {
    zoomSettle = 0;
    if (!zoomView || Math.abs(zoomView[0] - zoomDrawn) < 0.005) return;
    zoomDrawn = zoomView[0];
    zoomRedraw();
  }, 140);
  return true;
}
// 자리를 재는 일(쪽 위치·글자 상자·표시)은 확대하지 않은 자리로 (앱 쪽 좌표와 맞게)
function withoutZoom(fn) {
  return function (...args) {
    if (!zoomView) return fn.apply(this, args);
    // 확대 전 자리로 잠깐 되돌려 잰 뒤 다시 확대
    const keep = zoomDrawn;
    zoomDrawn = 1;
    Object.assign(host.style, { transform: '', width: `${zoomBase[0]}px`, height: `${zoomBase[1]}px`, gap: '' });
    fitPages();
    try { return fn.apply(this, args); } finally { zoomDrawn = keep; zoomRedraw(); }
  };
}

// ── 화면 위 실시간 커서·키보드 직접 편집 (로컬 고속 편집 · 서식(볼드/크기/색) · Undo/Redo · 취소 복원 · 저장 전용) ──
let editModeOn = false;
let editDirty = false;
let editPaginationPending = false;
let editCursor = null; // { pageIdx, sec, para, parentPara, offset, inTable, pathJson, ctrl, cell, cellPara }
let editImeEl = null;
let editStyleInjected = false;
let imeComposing = false;
let lastCompEndAt = 0;
let lastCompEndText = '';
let suppressingImeReset = false;
let imeCompBase = 0;
let imeCompLen = 0;
let lastPinchEndedAt = 0;
let redrawRafId = 0;
let pendingRedrawPage = -1;
let flowFlushTimer = 0;
let sessionBaseSnapId = null;
let editUndoStack = [];
let editRedoStack = [];
let pendingFormat = {}; // { bold?, fontSizePt?, textColor? }
let editSpanStart = null;
let editSelection = null; // { cursor, start, end } (same paragraph/cell dragged range)
let selDragTimer = 0;
let selDragActive = false;
let selAnchorHit = null;
let selJustFinishedAt = 0;
const pageEngineSizeCache = new Map();
const MAX_EDIT_UNDO = 40;
const IME_SENTINEL = '\u200B';
const SVG_NS = 'http://www.w3.org/2000/svg';

function clearPageCache() {
  for (const e of cache.values()) releaseEntry(e);
  cache.clear();
  cachedBytes = 0;
}

function evictSinglePageCache(pIdx) {
  layoutCache.delete(pIdx); inkCache.delete(pIdx);
  const e = cache.get(pIdx);
  if (e) {
    cache.delete(pIdx);
    cachedBytes = Math.max(0, cachedBytes - (e.size || 0));
    releaseEntry(e);
  }
}

let imeResetTimer = null;
function resetImeBuffer() {
  if (!editImeEl) return;
  const prev = suppressingImeReset;
  suppressingImeReset = true;
  try {
    editImeEl.value = IME_SENTINEL;
    editImeEl.setSelectionRange(1, 1);
  } catch (_) {}
  suppressingImeReset = prev;
}
function scheduleResetImeBuffer() {
  if (imeResetTimer) clearTimeout(imeResetTimer);
  imeResetTimer = setTimeout(() => {
    imeResetTimer = null;
    if (!imeComposing) resetImeBuffer();
  }, 0);
}

function discardSnapSafe(id) {
  if (id === null || id === undefined) return;
  try { if (doc && typeof doc.discardSnapshot === 'function') doc.discardSnapshot(id); } catch (_) {}
}

function clearEditHistory() {
  for (const op of editUndoStack) {
    if (op.beforeSnap !== undefined) discardSnapSafe(op.beforeSnap);
    if (op.afterSnap !== undefined) discardSnapSafe(op.afterSnap);
  }
  for (const op of editRedoStack) {
    if (op.beforeSnap !== undefined) discardSnapSafe(op.beforeSnap);
    if (op.afterSnap !== undefined) discardSnapSafe(op.afterSnap);
  }
  editUndoStack = [];
  editRedoStack = [];
}

function readCurrentCharProps() {
  if (!doc || disposed || !editCursor) return null;
  const c = editCursor;
  const probeOff = Math.max(0, c.offset > 0 ? c.offset - 1 : 0);
  try {
    let raw = null;
    if (c.inTable && c.pathJson && typeof doc.getCellCharPropertiesAtByPath === 'function') {
      raw = doc.getCellCharPropertiesAtByPath(c.sec, c.parentPara, c.pathJson, probeOff);
    } else if (c.inTable && c.cell !== undefined && c.cell !== null && typeof doc.getCellCharPropertiesAt === 'function') {
      raw = doc.getCellCharPropertiesAt(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, probeOff);
    } else if (typeof doc.getCharPropertiesAt === 'function') {
      raw = doc.getCharPropertiesAt(c.sec, c.para, probeOff);
    }
    return parseJsonSafe(raw);
  } catch (_) {
    return null;
  }
}

function emitEditState(typed = false) {
  const props = readCurrentCharProps();
  const bold = pendingFormat.bold !== undefined ? Boolean(pendingFormat.bold) : Boolean(props && props.bold);
  const italic = pendingFormat.italic !== undefined ? Boolean(pendingFormat.italic) : Boolean(props && props.italic);
  const underline = pendingFormat.underline !== undefined ? Boolean(pendingFormat.underline) : Boolean(props && props.underline);
  let fontSizePt = pendingFormat.fontSizePt;
  if (!fontSizePt) {
    const rawFs = Number(props && props.fontSize);
    fontSizePt = rawFs >= 100 ? Math.round(rawFs / 100) : (rawFs > 0 ? Math.round(rawFs) : 10);
  }
  const textColor = pendingFormat.textColor || (props && props.textColor) || '#000000';
  emit('editState', {
    canUndo: editUndoStack.length > 0,
    canRedo: editRedoStack.length > 0,
    dirty: editDirty,
    bold,
    italic,
    underline,
    fontSizePt,
    textColor,
    hasCursor: Boolean(editCursor),
    hasSelection: Boolean(editSelection && compareEditPos(editSelection.start, editSelection.end) < 0),
    typed: Boolean(typed),
  });
}

function sameCursorTarget(a, b) {
  if (!a || !b) return false;
  return a.sec === b.sec && a.para === b.para && a.parentPara === b.parentPara &&
    Boolean(a.inTable) === Boolean(b.inTable) && a.pathJson === b.pathJson &&
    a.ctrl === b.ctrl && a.cell === b.cell && a.cellPara === b.cellPara;
}

function pushUndoOp(op) {
  const now = Date.now();
  op.ts = now;
  const top = editUndoStack.length > 0 ? editUndoStack[editUndoStack.length - 1] : null;
  // 연속으로 글자를 지운 경우(백스페이스 꾹 누르기 등) 하나의 되돌리기 단위로 합쳐 한 번에 복구
  if (top && op.kind === 'text' && top.kind === 'text' &&
      op.newText === '' && top.newText === '' &&
      op.oldText.length > 0 && top.oldText.length > 0 &&
      sameCursorTarget(top.cursor, op.cursor) &&
      (now - (top.ts || 0)) < 1000 &&
      (op.off + op.oldText.length === top.off)) {
    top.off = op.off;
    top.oldText = op.oldText + top.oldText;
    top.ts = now;
    editRedoStack = [];
    emitEditState();
    return;
  }
  editUndoStack.push(op);
  if (editUndoStack.length > MAX_EDIT_UNDO) {
    const dropped = editUndoStack.shift();
    if (dropped && dropped.beforeSnap !== undefined) discardSnapSafe(dropped.beforeSnap);
    if (dropped && dropped.afterSnap !== undefined) discardSnapSafe(dropped.afterSnap);
  }
  for (const r of editRedoStack) {
    if (r.beforeSnap !== undefined) discardSnapSafe(r.beforeSnap);
    if (r.afterSnap !== undefined) discardSnapSafe(r.afterSnap);
  }
  editRedoStack = [];
  emitEditState();
}

function flushPendingPaginationNow(redrawAll) {
  if (flowFlushTimer) { clearTimeout(flowFlushTimer); flowFlushTimer = 0; }
  if (!doc || disposed) return;
  if (editPaginationPending) {
    editPaginationPending = false;
    try {
      if (typeof doc.flushDeferredPagination === 'function') {
        doc.flushDeferredPagination();
      }
    } catch (_) {}
    if (redrawAll) {
      redrawAllVisiblePages();
    }
  }
}

function scheduleFlowFlushIfNeeded() {
  if (flowFlushTimer) clearTimeout(flowFlushTimer);
  flowFlushTimer = setTimeout(() => {
    flowFlushTimer = 0;
    flushPendingPaginationNow(true);
  }, 1500);
}

function scheduleFastRedraw(pIdx) {
  pendingRedrawPage = pIdx;
  if (redrawRafId) return;
  redrawRafId = requestAnimationFrame(() => {
    redrawRafId = 0;
    const target = pendingRedrawPage;
    pendingRedrawPage = -1;
    if (!doc || disposed) return;
    if (target >= 0) {
      redrawSinglePage(target);
    }
    updateCaretPos();
  });
}

function redrawSinglePage(pIdx) {
  if (!doc || disposed) return;
  evictSinglePageCache(pIdx);
  if (vertical && vhost) {
    const m = vMounted.get(pIdx);
    if (!m || !m.frame) return;
    const entry = svgForPage(pIdx);
    const newSvg = entry.template.cloneNode(true);
    const oldSvg = m.frame.querySelector(':scope > svg');
    if (oldSvg) {
      if (oldSvg.style.cssText) newSvg.style.cssText = oldSvg.style.cssText;
      oldSvg.replaceWith(newSvg);
    } else {
      m.frame.prepend(newSvg);
    }
    const prevEntry = m.entry;
    m.entry = entry;
    activeEntries.add(entry);
    if (prevEntry && prevEntry !== entry && ![...vMounted.values()].some(o => o.entry === prevEntry)) {
      activeEntries.delete(prevEntry);
      releaseIfUnused(prevEntry);
    }
  } else {
    const frame = findPageFrameByIndex(pIdx);
    if (!frame) return;
    const entry = svgForPage(pIdx);
    const newSvg = entry.template.cloneNode(true);
    const oldSvg = frame.querySelector(':scope > svg');
    if (oldSvg) {
      if (oldSvg.style.cssText) newSvg.style.cssText = oldSvg.style.cssText;
      oldSvg.replaceWith(newSvg);
    } else {
      frame.prepend(newSvg);
    }
  }
}

function redrawAllVisiblePages() {
  if (!doc || disposed) return;
  clearPageCache();
  // 고친 뒤에는 글 배치가 바뀌므로 쪽별 글자 자리·여백 계산도 새로
  layoutCache.clear(); pageBoxCache.clear(); inkCache.clear();
  const newCount = Math.max(1, doc.pageCount ? doc.pageCount() : count);
  const countChanged = newCount !== count;
  if (countChanged) pageEngineSizeCache.clear();
  count = newCount;
  if (vertical && vhost) {
    if (countChanged || vSlots.length !== count) {
      vLayout(true);
    }
    for (const [idx, m] of [...vMounted.entries()]) {
      if (idx >= count) { vUnmount(idx); continue; }
      const entry = svgForPage(idx);
      const newSvg = entry.template.cloneNode(true);
      const oldSvg = m.frame.querySelector(':scope > svg');
      if (oldSvg) {
        if (oldSvg.style.cssText) newSvg.style.cssText = oldSvg.style.cssText;
        oldSvg.replaceWith(newSvg);
      } else {
        m.frame.prepend(newSvg);
      }
      const prevEntry = m.entry;
      m.entry = entry;
      activeEntries.add(entry);
      if (prevEntry && prevEntry !== entry && ![...vMounted.values()].some(o => o.entry === prevEntry)) {
        activeEntries.delete(prevEntry);
        releaseIfUnused(prevEntry);
      }
    }
  } else {
    const frames = [...host.querySelectorAll(':scope > .page')];
    if (frames.length > 0 && !countChanged) {
      for (const frame of frames) {
        const idx = Number(frame.dataset.page);
        if (!Number.isFinite(idx) || idx < 0 || idx >= count) continue;
        const entry = svgForPage(idx);
        const newSvg = entry.template.cloneNode(true);
        const oldSvg = frame.querySelector(':scope > svg');
        if (oldSvg) {
          if (oldSvg.style.cssText) newSvg.style.cssText = oldSvg.style.cssText;
          oldSvg.replaceWith(newSvg);
        } else {
          frame.prepend(newSvg);
        }
      }
    } else {
      void render().then(updateCaretPos);
      return;
    }
  }
  updateCaretPos();
}

function readTextSliceAt(c, off, len) {
  if (!doc || disposed || !c || len <= 0) return '';
  try {
    if (c.inTable && c.pathJson && typeof doc.getTextInCellByPath === 'function') {
      return String(doc.getTextInCellByPath(c.sec, c.parentPara, c.pathJson, off, len) ?? '');
    }
    if (c.inTable && c.cell !== undefined && c.cell !== null && typeof doc.getTextInCell === 'function') {
      return String(doc.getTextInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, off, len) ?? '');
    }
    if (typeof doc.getTextRange === 'function') {
      return String(doc.getTextRange(c.sec, c.para, off, len) ?? '');
    }
  } catch (_) {}
  return '';
}

function getParagraphLenAt(c) {
  if (!doc || disposed || !c) return 0;
  try {
    if (c.inTable && c.pathJson && typeof doc.getCellParagraphLengthByPath === 'function') {
      return Number(doc.getCellParagraphLengthByPath(c.sec, c.parentPara, c.pathJson) || 0);
    }
    if (c.inTable && c.cell !== undefined && c.cell !== null && typeof doc.getCellParagraphLength === 'function') {
      return Number(doc.getCellParagraphLength(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara) || 0);
    }
    if (typeof doc.getParagraphLength === 'function') {
      return Number(doc.getParagraphLength(c.sec, c.para) || 0);
    }
  } catch (_) {}
  return 0;
}

function applyCharFormatRange(c, startOff, endOff, overrides) {
  if (!doc || disposed || !c || endOff <= startOff || !overrides) return false;
  // 요청된 속성만 전달해 서로 다른 볼드체·기울임·밑줄·글자 크기가 섞인 영역에서 다른 속성이 통일되지 않게 보존
  const merged = {};
  if (overrides.bold !== undefined) merged.bold = Boolean(overrides.bold);
  if (overrides.italic !== undefined) merged.italic = Boolean(overrides.italic);
  if (overrides.underline !== undefined) merged.underline = Boolean(overrides.underline);
  if (overrides.fontSizePt !== undefined) merged.fontSize = Math.round(Number(overrides.fontSizePt) * 100);
  if (overrides.textColor !== undefined) merged.textColor = String(overrides.textColor);
  if (Object.keys(merged).length === 0) return false;
  const propsJson = JSON.stringify(merged);
  try {
    let raw = null;
    if (c.inTable && c.pathJson && typeof doc.applyCharFormatInCellByPath === 'function') {
      raw = doc.applyCharFormatInCellByPath(c.sec, c.parentPara, c.pathJson, startOff, endOff, propsJson);
    } else if (c.inTable && c.cell !== undefined && c.cell !== null && typeof doc.applyCharFormatInCell === 'function') {
      raw = doc.applyCharFormatInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, startOff, endOff, propsJson);
    } else if (typeof doc.applyCharFormat === 'function') {
      raw = doc.applyCharFormat(c.sec, c.para, startOff, endOff, propsJson);
    }
    const res = parseJsonSafe(raw);
    return Boolean(res && res.ok);
  } catch (_) {
    return false;
  }
}

function applyPendingFormatIfAny(c, startOff, len) {
  if (!c || len <= 0) return;
  if (pendingFormat.bold === undefined && pendingFormat.italic === undefined && pendingFormat.underline === undefined && pendingFormat.fontSizePt === undefined && pendingFormat.textColor === undefined) return;
  applyCharFormatRange(c, startOff, startOff + len, pendingFormat);
}

function ensureEditDom() {
  if (!editStyleInjected) {
    editStyleInjected = true;
    const st = document.createElement('style');
    st.textContent = [
      '@keyframes eriBlink{0%,49%{opacity:1}50%,100%{opacity:0}}',
      '.eri-caret-rect{fill:#2F7D32;pointer-events:none;animation:eriBlink 1s step-end infinite;}',
      '.eri-sel-rect{fill:rgba(47,125,50,0.28);pointer-events:none;}',
      '.eri-sel-handle{position:absolute;width:48px;height:48px;z-index:20;touch-action:none;pointer-events:auto;}',
      '.eri-sel-handle-stem{display:none;}',
      '.eri-sel-handle-knob{position:absolute;left:14px;top:6px;width:20px;height:20px;background:#2f7d32;border:2px solid #fff;box-shadow:0 2px 6px rgba(0,0,0,0.32);box-sizing:border-box;border-radius:0 50% 50% 50%;transform:rotate(45deg);}',
      '.eri-sel-handle[data-kind="start"] .eri-sel-handle-knob{border-radius:50% 0 50% 50%;transform:rotate(45deg);left:8px;}',
      '.eri-sel-handle[data-kind="end"] .eri-sel-handle-knob{border-radius:0 50% 50% 50%;transform:rotate(45deg);left:20px;}',
      '.eri-caret-handle{position:absolute;width:48px;height:48px;z-index:45;touch-action:none;pointer-events:auto;}',
      '.eri-caret-handle-knob{position:absolute;left:14px;top:6px;width:20px;height:20px;background:#2f7d32;border:2px solid #fff;box-shadow:0 2px 6px rgba(0,0,0,0.32);box-sizing:border-box;border-radius:0 50% 50% 50%;transform:rotate(45deg);}',
      'body.eri-scrolling .eri-sel-handle,body.eri-scrolling .eri-caret-handle{opacity:0!important;pointer-events:none!important;transition:opacity 80ms ease;}',
      '#eri-ime{position:fixed;left:0;top:0;opacity:0.001;width:2px;height:20px;border:0;padding:0;margin:0;resize:none;z-index:9998;pointer-events:none;font-size:16px;background:transparent;color:transparent;caret-color:transparent;}',
    ].join(' ');
    document.head.appendChild(st);
  }
  if (!editImeEl) {
    editImeEl = document.createElement('textarea');
    editImeEl.id = 'eri-ime';
    editImeEl.setAttribute('autocomplete', 'off');
    editImeEl.setAttribute('autocorrect', 'off');
    editImeEl.setAttribute('autocapitalize', 'off');
    editImeEl.setAttribute('spellcheck', 'false');
    editImeEl.setAttribute('inputmode', 'text');
    document.body.appendChild(editImeEl);

    editImeEl.addEventListener('compositionstart', () => {
      if (imeResetTimer) { clearTimeout(imeResetTimer); imeResetTimer = null; }
      if (suppressingImeReset || !editModeOn || !editCursor) return;
      if (editSelection && compareEditPos(editSelection.start, editSelection.end) < 0) {
        deleteEditSelection();
      }
      imeComposing = true;
      imeCompBase = editCursor.offset;
      imeCompLen = 0;
    });
    editImeEl.addEventListener('compositionupdate', (e) => {
      if (suppressingImeReset || !editModeOn || !editCursor) return;
      let str = String(e.data ?? '').replace(/\u200B/g, '');
      // Android 한글 IME가 직전 확정 글자('안')를 새 조합 앞에 다시 실어 보낼 때 중복 삽입 방지
      if (imeCompLen === 0 && lastCompEndText.length > 0 && Date.now() - lastCompEndAt < 350 && str.startsWith(lastCompEndText)) {
        if (imeCompBase >= lastCompEndText.length) {
          imeCompBase -= lastCompEndText.length;
          imeCompLen = lastCompEndText.length;
        }
        lastCompEndAt = 0;
        lastCompEndText = '';
      }
      if (editSpanStart === null) editSpanStart = imeCompBase;
      applyDeltaFast(imeCompBase, imeCompLen, str, false);
      if (str.length > 0) applyPendingFormatIfAny(editCursor, imeCompBase, str.length);
      imeCompLen = str.length;
      editCursor.offset = imeCompBase + imeCompLen;
      scheduleFastRedraw(editCursor.pageIdx);
      emitEditState(true);
    });
    editImeEl.addEventListener('compositionend', (e) => {
      if (suppressingImeReset || !imeComposing) { imeComposing = false; imeCompLen = 0; return; }
      if (!editModeOn || !editCursor) { imeComposing = false; scheduleResetImeBuffer(); return; }
      const str = String(e.data ?? '').replace(/\u200B/g, '');
      applyDeltaFast(imeCompBase, imeCompLen, str, false);
      if (str.length > 0) {
        applyPendingFormatIfAny(editCursor, imeCompBase, str.length);
        pushUndoOp({ kind: 'text', cursor: { ...editCursor }, off: imeCompBase, oldText: '', newText: str });
      }
      lastCompEndAt = Date.now();
      lastCompEndText = str;
      editCursor.offset = imeCompBase + str.length;
      imeComposing = false;
      imeCompLen = 0;
      scheduleResetImeBuffer();
      scheduleFastRedraw(editCursor.pageIdx);
      emitEditState(true);
    });
    editImeEl.addEventListener('input', (e) => {
      if (suppressingImeReset || !editModeOn || !editCursor || imeComposing || e.isComposing) return;
      const it = e.inputType || '';
      // Android WebView + 삼성 키보드가 compositionend 직후 중복으로 흘리는 조합 완료 input 차단
      if (it === 'insertCompositionText' || it === 'insertFromComposition') {
        scheduleResetImeBuffer();
        return;
      }
      const rawVal = editImeEl.value || '';
      let cleanPre = rawVal.replace(/\u200B/g, '');
      if (cleanPre.length > 0 && lastCompEndText.length > 0 && Date.now() - lastCompEndAt < 350) {
        if (cleanPre === lastCompEndText) {
          lastCompEndAt = 0;
          scheduleResetImeBuffer();
          return;
        }
        if (cleanPre.startsWith(lastCompEndText)) {
          cleanPre = cleanPre.slice(lastCompEndText.length);
          lastCompEndAt = 0;
          lastCompEndText = '';
          if (cleanPre.length === 0) {
            scheduleResetImeBuffer();
            return;
          }
          // 중복 prefix만 제거한 나머지 문자를 버퍼에 반영
          const prevSup = suppressingImeReset;
          suppressingImeReset = true;
          try { editImeEl.value = IME_SENTINEL + cleanPre; } catch (_) {}
          suppressingImeReset = prevSup;
        }
      }
      if (it === 'deleteContentBackward' || rawVal.length === 0) {
        handleBackspace();
        resetImeBuffer();
        emitEditState(true);
        return;
      }
      if (it === 'insertLineBreak' || it === 'insertParagraph') {
        handleEnter();
        resetImeBuffer();
        emitEditState(true);
        return;
      }
      const clean = rawVal.replace(/\u200B/g, '');
      if (clean.includes('\n')) {
        const parts = clean.split('\n');
        for (let i = 0; i < parts.length; i++) {
          if (parts[i].length > 0) {
            const startOff = editCursor.offset;
            const nextOff = applyDeltaFast(startOff, 0, parts[i], true);
            applyPendingFormatIfAny(editCursor, startOff, parts[i].length);
            editCursor.offset = nextOff !== null ? nextOff : (startOff + parts[i].length);
          }
          if (i < parts.length - 1) handleEnter();
        }
        resetImeBuffer();
        emitEditState(true);
        return;
      }
      if (clean.length > 0) {
        if (editSelection && compareEditPos(editSelection.start, editSelection.end) < 0) {
          deleteEditSelection();
        }
        const startOff = editCursor.offset;
        if (editSpanStart === null) editSpanStart = startOff;
        const nextOff = applyDeltaFast(startOff, 0, clean, true);
        applyPendingFormatIfAny(editCursor, startOff, clean.length);
        editCursor.offset = nextOff !== null ? nextOff : (startOff + clean.length);
        scheduleFastRedraw(editCursor.pageIdx);
        resetImeBuffer();
        emitEditState(true);
      }
    });
    editImeEl.addEventListener('keydown', (e) => {
      if (!editModeOn || !editCursor || imeComposing) return;
      if (e.key === 'Backspace') {
        e.preventDefault();
        handleBackspace();
        resetImeBuffer();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        handleEnter();
        resetImeBuffer();
      }
    });
    editImeEl.addEventListener('blur', () => {
      if (editModeOn && !suppressingImeReset && (selDragActive || selHandleDragging || selDragTimer)) {
        try { editImeEl.focus({ preventScroll: true }); } catch (_) {}
      }
    });
  }
}

function preventEditBlurMouseDown(e) {
  if (!editModeOn || !editImeEl) return;
  if (document.activeElement === editImeEl && e.target !== editImeEl) {
    e.preventDefault();
  }
}

function parseJsonSafe(raw) {
  if (!raw) return null;
  if (typeof raw === 'object') return raw;
  try { return JSON.parse(raw); } catch (_) { return null; }
}

function getPageEngineSize(pIdx, svg) {
  const cached = pageEngineSizeCache.get(pIdx);
  if (cached) return cached;
  let w = 0, h = 0;
  try {
    const info = parseJsonSafe(doc.getPageInfo(pIdx));
    if (info && info.width > 0 && info.height > 0) {
      w = Number(info.width);
      h = Number(info.height);
    }
  } catch (_) {}
  if (w > 0 && h > 0) {
    const sz = { w, h };
    pageEngineSizeCache.set(pIdx, sz);
    return sz;
  }
  if (svg) {
    const vb = svg.viewBox && svg.viewBox.baseVal;
    if (vb && vb.width > 0 && vb.height > 0) return { w: vb.width, h: vb.height };
    const r = svg.getBoundingClientRect();
    return { w: r.width || 595, h: r.height || 842 };
  }
  return { w: 595, h: 842 };
}

function markEditDirty() {
  if (!editDirty) {
    editDirty = true;
    emitEditState();
  }
}

let caretHandleEl = null;
let caretHandleDragging = false;

function removeAllCarets(keepHandle = false) {
  for (const el of document.querySelectorAll('.eri-caret-rect')) el.remove();
  if (!keepHandle) {
    for (const el of document.querySelectorAll('.eri-caret-handle')) el.remove();
    caretHandleEl = null;
  }
}

function mountCaretHandle(frame, leftPct, topPct) {
  if (!frame) return;
  if (!caretHandleEl) {
    const h = document.createElement('div');
    h.className = 'eri-caret-handle';
    const knob = document.createElement('div');
    knob.className = 'eri-caret-handle-knob';
    h.appendChild(knob);
    caretHandleEl = h;
  }
  const cx = Math.max(1, Math.min(99, Number(leftPct) || 0));
  const cy = Math.max(1, Math.min(99, Number(topPct) || 0));
  if (vertical && vinner) {
    const full = frame.closest?.('.vfull'), slot = frame.closest?.('.vslot') || frame;
    const box = full || slot, ox = full ? slot.offsetLeft + full.offsetLeft : slot.offsetLeft, oy = full ? slot.offsetTop + full.offsetTop : slot.offsetTop;
    const lx = ox + (cx / 100) * box.offsetWidth;
    const ly = oy + (cy / 100) * box.offsetHeight;
    caretHandleEl.style.left = `${lx}px`;
    caretHandleEl.style.top = `${ly}px`;
    if (caretHandleEl.parentNode !== vinner) vinner.appendChild(caretHandleEl);
  } else {
    caretHandleEl.style.left = `${cx}%`;
    caretHandleEl.style.top = `${cy}%`;
    if (caretHandleEl.parentNode !== frame) frame.appendChild(caretHandleEl);
  }
  caretHandleEl.style.marginLeft = '-24px';
  caretHandleEl.style.marginTop = '-2px';
  caretHandleEl.style.display = 'block';
  caretHandleEl.style.visibility = 'visible';
  caretHandleEl.style.zIndex = '45';
}

function replaceBodyLocalChunked(sec, para, off, del, ins) {
  if (typeof doc.replaceBodyTextLocal !== 'function') return null;
  if (/[\r\n\t]/.test(ins)) return null;
  let curOff = off;
  let remDel = del;
  let lastRes = null;
  let flowChanged = false;
  try {
    if (ins.length === 0) {
      while (remDel > 0) {
        const d = Math.min(8, remDel);
        lastRes = parseJsonSafe(doc.replaceBodyTextLocal(sec, para, curOff, d, ''));
        if (!lastRes || !lastRes.ok) return null;
        if (lastRes.flowChanged) flowChanged = true;
        remDel -= d;
      }
      return { ok: true, charOffset: curOff, flowChanged };
    }
    let pos = 0;
    while (pos < ins.length) {
      const chunk = ins.slice(pos, pos + 8);
      const d = Math.min(8, remDel);
      lastRes = parseJsonSafe(doc.replaceBodyTextLocal(sec, para, curOff, d, chunk));
      if (!lastRes || !lastRes.ok) return null;
      if (lastRes.flowChanged) flowChanged = true;
      curOff = typeof lastRes.charOffset === 'number' ? lastRes.charOffset : (curOff + chunk.length);
      remDel -= d;
      pos += chunk.length;
    }
    while (remDel > 0) {
      const d = Math.min(8, remDel);
      lastRes = parseJsonSafe(doc.replaceBodyTextLocal(sec, para, curOff, d, ''));
      if (!lastRes || !lastRes.ok) return null;
      if (lastRes.flowChanged) flowChanged = true;
      remDel -= d;
    }
    return { ok: true, charOffset: curOff, flowChanged };
  } catch (_) {
    return null;
  }
}

function deleteEditSelection() {
  if (!doc || disposed || !editSelection) return false;
  const st = editSelection.start, en = editSelection.end;
  if (!st || !en || compareEditPos(st, en) >= 0) return false;
  flushPendingPaginationNow(false);
  const beforeSnap = typeof doc.saveSnapshot === 'function' ? doc.saveSnapshot() : undefined;
  const beforeCursor = { ...st };
  try {
    let raw = null;
    if (st.inTable && st.pathJson && typeof doc.deleteRangeInCellByPath === 'function') {
      raw = doc.deleteRangeInCellByPath(st.sec, st.parentPara, st.pathJson, st.cellPara, st.offset, en.cellPara, en.offset);
    } else if (st.inTable && st.cell !== undefined && st.cell !== null && typeof doc.deleteRangeInCell === 'function') {
      raw = doc.deleteRangeInCell(st.sec, st.parentPara, st.ctrl, st.cell, st.cellPara, st.offset, en.cellPara, en.offset);
    } else if (typeof doc.deleteRange === 'function') {
      raw = doc.deleteRange(st.sec, st.para, st.offset, en.para, en.offset);
    }
    const res = parseJsonSafe(raw);
    if (res && res.ok !== false) {
      editCursor = { ...st };
      editSelection = null;
      removeAllSelRects();
      markEditDirty();
      pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...editCursor }, pageIdx: st.pageIdx });
      redrawSinglePage(st.pageIdx);
      if (en.pageIdx !== st.pageIdx) redrawSinglePage(en.pageIdx);
      updateCaretPos();
      emitEditState(true);
      return true;
    }
    discardSnapSafe(beforeSnap);
  } catch (_) {
    discardSnapSafe(beforeSnap);
  }
  return false;
}

function handleBackspace() {
  if (!doc || disposed || !editCursor) return;
  if (editSelection && compareEditPos(editSelection.start, editSelection.end) < 0) {
    if (deleteEditSelection()) return;
  }
  const c = editCursor;
  if (c.offset > 0) {
    const nextOff = applyDeltaFast(c.offset - 1, 1, '', true);
    c.offset = nextOff !== null ? nextOff : Math.max(0, c.offset - 1);
    return;
  }
  flushPendingPaginationNow(false);
  const beforeSnap = typeof doc.saveSnapshot === 'function' ? doc.saveSnapshot() : undefined;
  const beforeCursor = { ...c };
  try {
    let res = null;
    if (c.inTable && c.pathJson && typeof doc.mergeParagraphInCellByPath === 'function') {
      res = parseJsonSafe(doc.mergeParagraphInCellByPath(c.sec, c.parentPara, c.pathJson));
      if (res && res.ok) {
        const arr = parseJsonSafe(c.pathJson);
        if (Array.isArray(arr) && arr.length > 0 && typeof res.cellParaIndex === 'number') {
          arr[arr.length - 1].cellParaIndex = res.cellParaIndex;
          c.pathJson = JSON.stringify(arr);
          c.cellPara = res.cellParaIndex;
        }
        c.offset = Number(res.charOffset ?? 0);
        markEditDirty();
        pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...c }, pageIdx: c.pageIdx });
        scheduleFastRedraw(c.pageIdx);
      } else {
        discardSnapSafe(beforeSnap);
      }
    } else if (c.inTable && c.cell !== undefined && c.cellPara > 0 && typeof doc.mergeParagraphInCell === 'function') {
      res = parseJsonSafe(doc.mergeParagraphInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara));
      if (res && res.ok) {
        c.cellPara = Number(res.cellParaIndex ?? Math.max(0, c.cellPara - 1));
        c.offset = Number(res.charOffset ?? 0);
        markEditDirty();
        pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...c }, pageIdx: c.pageIdx });
        scheduleFastRedraw(c.pageIdx);
      } else {
        discardSnapSafe(beforeSnap);
      }
    } else if (!c.inTable && c.para > 0 && typeof doc.mergeParagraph === 'function') {
      res = parseJsonSafe(doc.mergeParagraph(c.sec, c.para));
      if (res && res.ok) {
        c.para = Number(res.paraIdx ?? Math.max(0, c.para - 1));
        c.offset = Number(res.charOffset ?? 0);
        markEditDirty();
        pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...c }, pageIdx: c.pageIdx });
        scheduleFastRedraw(c.pageIdx);
      } else {
        discardSnapSafe(beforeSnap);
      }
    } else {
      discardSnapSafe(beforeSnap);
    }
  } catch (err) {
    discardSnapSafe(beforeSnap);
    console.warn('HWP backspace merge failed:', err);
  }
}

function handleEnter() {
  if (!doc || disposed || !editCursor) return;
  flushPendingPaginationNow(false);
  const c = editCursor;
  const beforeSnap = typeof doc.saveSnapshot === 'function' ? doc.saveSnapshot() : undefined;
  const beforeCursor = { ...c };
  try {
    let res = null;
    if (c.inTable && c.pathJson && typeof doc.splitParagraphInCellByPath === 'function') {
      res = parseJsonSafe(doc.splitParagraphInCellByPath(c.sec, c.parentPara, c.pathJson, c.offset));
      if (res && res.ok) {
        const arr = parseJsonSafe(c.pathJson);
        if (Array.isArray(arr) && arr.length > 0 && typeof res.cellParaIndex === 'number') {
          arr[arr.length - 1].cellParaIndex = res.cellParaIndex;
          c.pathJson = JSON.stringify(arr);
          c.cellPara = res.cellParaIndex;
        }
        c.offset = 0;
        markEditDirty();
        pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...c }, pageIdx: c.pageIdx });
        scheduleFastRedraw(c.pageIdx);
      } else {
        discardSnapSafe(beforeSnap);
      }
    } else if (c.inTable && c.cell !== undefined && typeof doc.splitParagraphInCell === 'function') {
      res = parseJsonSafe(doc.splitParagraphInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, c.offset));
      if (res && res.ok) {
        c.cellPara = Number(res.cellParaIndex ?? (c.cellPara + 1));
        c.offset = 0;
        markEditDirty();
        pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...c }, pageIdx: c.pageIdx });
        scheduleFastRedraw(c.pageIdx);
      } else {
        discardSnapSafe(beforeSnap);
      }
    } else if (!c.inTable && typeof doc.splitParagraph === 'function') {
      res = parseJsonSafe(doc.splitParagraph(c.sec, c.para, c.offset));
      if (res && res.ok) {
        c.para = Number(res.paraIdx ?? (c.para + 1));
        c.offset = 0;
        markEditDirty();
        pushUndoOp({ kind: 'snap', beforeSnap, beforeCursor, afterCursor: { ...c }, pageIdx: c.pageIdx });
        scheduleFastRedraw(c.pageIdx);
      } else {
        discardSnapSafe(beforeSnap);
      }
    } else {
      discardSnapSafe(beforeSnap);
    }
  } catch (err) {
    discardSnapSafe(beforeSnap);
    console.warn('HWP enter split failed:', err);
  }
}

function applyDeltaFast(offset, delCount, insertStr, recordUndo = false) {
  if (!doc || disposed || !editCursor) return null;
  const c = editCursor;
  const off = Math.max(0, Number(offset));
  const del = Math.max(0, Number(delCount));
  const ins = String(insertStr ?? '');
  if (del === 0 && ins.length === 0) return off;
  const oldText = (recordUndo && del > 0) ? readTextSliceAt(c, off, del) : '';
  let lastRes = null;
  let usedDeferred = false;
  let flowChanged = false;
  try {
    if (c.inTable && c.pathJson) {
      if (del > 0) lastRes = parseJsonSafe(doc.deleteTextInCellByPath(c.sec, c.parentPara, c.pathJson, off, del));
      if (ins.length > 0) lastRes = parseJsonSafe(doc.insertTextInCellByPath(c.sec, c.parentPara, c.pathJson, off, ins));
    } else if (c.inTable && c.cell !== undefined && c.cell !== null) {
      if (typeof doc.replaceTextInCellDeferredPagination === 'function') {
        lastRes = parseJsonSafe(doc.replaceTextInCellDeferredPagination(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, off, del, ins));
        usedDeferred = true;
        flowChanged = Boolean(lastRes && lastRes.cellFlowChanged);
      } else {
        if (del > 0) lastRes = parseJsonSafe(doc.deleteTextInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, off, del));
        if (ins.length > 0) lastRes = parseJsonSafe(doc.insertTextInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, off, ins));
      }
    } else {
      const localRes = replaceBodyLocalChunked(c.sec, c.para, off, del, ins);
      if (localRes && localRes.ok) {
        lastRes = localRes;
        usedDeferred = true;
        flowChanged = Boolean(localRes.flowChanged);
      } else {
        if (del > 0) lastRes = parseJsonSafe(doc.deleteText(c.sec, c.para, off, del));
        if (ins.length > 0) lastRes = parseJsonSafe(doc.insertText(c.sec, c.para, off, ins));
      }
    }
    markEditDirty();
    if (recordUndo) {
      pushUndoOp({ kind: 'text', cursor: { ...c }, off, oldText, newText: ins });
    }
    scheduleFastRedraw(c.pageIdx);
    if (usedDeferred) {
      editPaginationPending = true;
      if (flowChanged && count < 200) scheduleFlowFlushIfNeeded();
    }
    if (lastRes && lastRes.ok && typeof lastRes.charOffset === 'number') {
      return lastRes.charOffset;
    }
  } catch (err) {
    console.warn('HWP applyDeltaFast failed:', err);
  }
  return null;
}

function compareEditPos(a, b) {
  if (a.sec !== b.sec) return a.sec - b.sec;
  if (a.inTable && b.inTable) {
    if (a.parentPara !== b.parentPara) return a.parentPara - b.parentPara;
    if (a.cellPara !== b.cellPara) return a.cellPara - b.cellPara;
    return a.offset - b.offset;
  }
  if (a.para !== b.para) return a.para - b.para;
  return a.offset - b.offset;
}

function sameSelContainer(a, b) {
  if (!a || !b || a.sec !== b.sec) return false;
  if (Boolean(a.inTable) !== Boolean(b.inTable)) return false;
  if (!a.inTable) return true; // 본문에서는 위·아래 여러 문단에 걸쳐 자유롭게 드래그 가능!
  return a.parentPara === b.parentPara && a.ctrl === b.ctrl && a.cell === b.cell && a.pathJson === b.pathJson;
}

const selHandleEls = { start: null, end: null };

function removeAllSelRects(keepHandles = false) {
  for (const el of document.querySelectorAll('.eri-sel-rect')) el.remove();
  if (!keepHandles) {
    for (const el of document.querySelectorAll('.eri-sel-handle')) el.remove();
    selHandleEls.start = null;
    selHandleEls.end = null;
  }
}

let selHandleDragging = false;
let eriDragRaf = 0;
let eriDragPending = null;

function cancelDragRaf() {
  if (eriDragRaf) { cancelAnimationFrame(eriDragRaf); eriDragRaf = 0; }
  eriDragPending = null;
}

let hwpAutoScrollRaf = 0;
let hwpAutoScrollPt = null;

function stopHwpAutoScroll() {
  if (hwpAutoScrollRaf) { cancelAnimationFrame(hwpAutoScrollRaf); hwpAutoScrollRaf = 0; }
  hwpAutoScrollPt = null;
}

let hwpLastHitKey = '';
let hwpCaretStartPt = null;
let hwpCaretMoved = false;

function applyHwpHandlePoint(x, y) {
  const hit = hitTestClientPoint(x, caretHandleDragging ? (y - 26) : (y - 18));
  if (!hit) return;
  const hk = `${hit.pageIdx}:${hit.sec}:${hit.para}:${hit.offset}:${hit.inTable}:${hit.cell}:${hit.cellPara}`;
  if (hk === hwpLastHitKey) return;
  hwpLastHitKey = hk;
  if (caretHandleDragging) {
    editCursor = { ...hit };
    editSelection = null;
    updateCaretPos();
    return;
  }
  if (!selHandleDragging || !selAnchorHit || !sameSelContainer(selAnchorHit, hit)) return;
  const cmp = compareEditPos(selAnchorHit, hit);
  const st = cmp <= 0 ? { ...selAnchorHit } : { ...hit };
  const en = cmp <= 0 ? { ...hit } : { ...selAnchorHit };
  if (compareEditPos(st, en) === 0) {
    const pLen = getParagraphLenAt(st);
    const ne = Math.min(pLen, st.offset + 1);
    editSelection = { start: st, end: { ...en, offset: ne } };
  } else {
    editSelection = { start: st, end: en };
  }
  renderEditSelection();
}

function tickHwpAutoScroll() {
  hwpAutoScrollRaf = 0;
  if ((!selHandleDragging && !caretHandleDragging) || !hwpAutoScrollPt || !vertical || !vhost) return;
  const { x, y } = hwpAutoScrollPt;
  const topEdge = 64;
  const botEdge = window.innerHeight - (editKeyboardInset > 0 ? editKeyboardInset + 72 : 48);
  let dy = 0;
  if (y > botEdge - 48) {
    dy = Math.min(18, Math.max(4, ((y - (botEdge - 48)) / 48) * 14));
  } else if (y < topEdge + 44) {
    dy = -Math.min(18, Math.max(4, (((topEdge + 44) - y) / 44) * 14));
  }
  if (dy !== 0) {
    const prevTop = vhost.scrollTop;
    vhost.scrollTop = Math.max(0, Math.min(vhost.scrollHeight - vhost.clientHeight, prevTop + dy));
    if (vhost.scrollTop !== prevTop) {
      vUpdate();
      vReportMetrics();
      applyHwpHandlePoint(x, y);
    }
    hwpAutoScrollRaf = requestAnimationFrame(tickHwpAutoScroll);
  }
}

function handleSelHandleDocStart(e) {
  if (!editModeOn || !doc || disposed || e.touches.length !== 1) return;
  const t = e.touches[0];

  // 1) 선택 손잡이(양쪽) 우선 확인
  if (editSelection) {
    const handles = [...document.querySelectorAll('.eri-sel-handle')];
    let best = null, bestDist = 64;
    for (const h of handles) {
      const r = h.getBoundingClientRect();
      const cx = (r.left + r.right) * 0.5;
      const cy = r.top + 18;
      const d = Math.hypot(t.clientX - cx, t.clientY - cy);
      if (d <= bestDist) { bestDist = d; best = h; }
    }
    if (best) {
      e.stopImmediatePropagation();
      e.stopPropagation();
      e.preventDefault();
      if (selDragTimer) { clearTimeout(selDragTimer); selDragTimer = 0; }
      const kind = best.dataset.kind;
      hwpLastHitKey = '';
      selHandleDragging = true;
      caretHandleDragging = false;
      document.body.classList.remove('eri-scrolling');
      selDragActive = false;
      selAnchorHit = kind === 'start' ? { ...editSelection.end } : { ...editSelection.start };
      return;
    }
  }

  // 2) 커서 밑 손잡이 확인 (물방울 노브 28px 반경만 잡아 커서 주변 글자 탭을 방해하지 않음)
  if (!editSelection && editCursor && caretHandleEl && caretHandleEl.isConnected) {
    const r = caretHandleEl.getBoundingClientRect();
    const cx = (r.left + r.right) * 0.5;
    const cy = r.top + 22;
    if (Math.hypot(t.clientX - cx, t.clientY - cy) <= 28) {
      e.stopImmediatePropagation();
      e.stopPropagation();
      e.preventDefault();
      if (selDragTimer) { clearTimeout(selDragTimer); selDragTimer = 0; }
      hwpLastHitKey = '';
      hwpCaretStartPt = { x: t.clientX, y: t.clientY };
      hwpCaretMoved = false;
      caretHandleDragging = true;
      selHandleDragging = false;
      document.body.classList.remove('eri-scrolling');
      return;
    }
  }
}

function handleSelHandleDocMove(e) {
  if ((!selHandleDragging && !caretHandleDragging) || !e.touches.length) return;
  e.stopImmediatePropagation();
  e.stopPropagation();
  e.preventDefault();
  const t = e.touches[0];
  if (caretHandleDragging && hwpCaretStartPt && Math.hypot(t.clientX - hwpCaretStartPt.x, t.clientY - hwpCaretStartPt.y) >= 4) {
    hwpCaretMoved = true;
  }
  hwpAutoScrollPt = { x: t.clientX, y: t.clientY };
  if (vertical && vhost && !hwpAutoScrollRaf) {
    const topEdge = 64;
    const botEdge = window.innerHeight - (editKeyboardInset > 0 ? editKeyboardInset + 72 : 48);
    if (t.clientY > botEdge - 48 || t.clientY < topEdge + 44) {
      hwpAutoScrollRaf = requestAnimationFrame(tickHwpAutoScroll);
    }
  }
  eriDragPending = { x: t.clientX, y: t.clientY };
  if (eriDragRaf) return;
  eriDragRaf = requestAnimationFrame(() => {
    eriDragRaf = 0;
    const p = eriDragPending;
    eriDragPending = null;
    if (!p || (!selHandleDragging && !caretHandleDragging)) return;
    applyHwpHandlePoint(p.x, p.y);
  });
}

function handleSelHandleDocEnd(e) {
  stopHwpAutoScroll();
  if (!selHandleDragging && !caretHandleDragging) return;
  cancelDragRaf();
  const wasCaret = caretHandleDragging;
  selHandleDragging = false;
  caretHandleDragging = false;
  selDragActive = false;
  selJustFinishedAt = Date.now();
  if (e && e.stopPropagation) e.stopPropagation();
  hwpLastHitKey = '';
  if (wasCaret) {
    if (!hwpCaretMoved && hwpCaretStartPt) {
      const hitTap = hitTestClientPoint(hwpCaretStartPt.x, hwpCaretStartPt.y);
      if (hitTap) editCursor = { ...hitTap };
    }
    hwpCaretStartPt = null;
    hwpCaretMoved = false;
    updateCaretPos();
  }
  if (editImeEl) {
    suppressingImeReset = false;
    resetImeBuffer();
    editImeEl.focus({ preventScroll: true });
  }
  emitEditState();
}

function mountSelHandle(frame, kind, leftPx, topPx) {
  if (!frame) return;
  let h = selHandleEls[kind];
  if (!h) {
    h = document.createElement('div');
    h.className = 'eri-sel-handle';
    h.dataset.kind = kind;
    const stem = document.createElement('div');
    stem.className = 'eri-sel-handle-stem';
    const knob = document.createElement('div');
    knob.className = 'eri-sel-handle-knob';
    h.appendChild(stem);
    h.appendChild(knob);
    h.addEventListener('touchstart', (e) => {
      e.stopPropagation();
      e.preventDefault();
      if (!editSelection) return;
      selHandleDragging = true;
      selDragActive = true;
      selAnchorHit = kind === 'start' ? { ...editSelection.end } : { ...editSelection.start };
    }, { passive: false });
    selHandleEls[kind] = h;
  }
  const cx = Math.max(1, Math.min(99, Number(leftPx) || 0));
  const cy = Math.max(1, Math.min(99, Number(topPx) || 0));
  if (vertical && vinner) {
    const full = frame.closest?.('.vfull'), slot = frame.closest?.('.vslot') || frame;
    const box = full || slot, ox = full ? slot.offsetLeft + full.offsetLeft : slot.offsetLeft, oy = full ? slot.offsetTop + full.offsetTop : slot.offsetTop;
    const lx = ox + (cx / 100) * box.offsetWidth;
    const ly = oy + (cy / 100) * box.offsetHeight;
    h.style.left = `${lx}px`;
    h.style.top = `${ly}px`;
    if (h.parentNode !== vinner) vinner.appendChild(h);
  } else {
    h.style.left = `${cx}%`;
    h.style.top = `${cy}%`;
    if (h.parentNode !== frame) frame.appendChild(h);
  }
  h.style.marginLeft = '-24px';
  h.style.marginTop = '-2px';
  h.style.display = 'block';
  h.style.visibility = 'visible';
  h.style.opacity = '1';
  h.style.pointerEvents = 'auto';
  h.style.zIndex = '45';
}

function collectSelRects(st, en) {
  const out = [];
  const pushFromRaw = (raw) => {
    const list = parseJsonSafe(raw);
    const rects = Array.isArray(list) ? list : (list && Array.isArray(list.rects) ? list.rects : []);
    for (const r of rects) out.push(r);
  };
  if (st.inTable && st.pathJson && typeof doc.getSelectionRectsInCellByPath === 'function') {
    pushFromRaw(doc.getSelectionRectsInCellByPath(st.sec, st.parentPara, st.pathJson, st.cellPara, st.offset, en.cellPara, en.offset));
  } else if (st.inTable && st.cell !== undefined && st.cell !== null && typeof doc.getSelectionRectsInCell === 'function') {
    pushFromRaw(doc.getSelectionRectsInCell(st.sec, st.parentPara, st.ctrl, st.cell, st.cellPara, st.offset, en.cellPara, en.offset));
  } else if (typeof doc.getSelectionRects === 'function') {
    pushFromRaw(doc.getSelectionRects(st.sec, st.para, st.offset, en.para, en.offset));
    if (out.length === 0) {
      for (let p = st.para; p <= en.para; p++) {
        const target = { ...st, para: p };
        const pLen = getParagraphLenAt(target);
        const sOff = p === st.para ? st.offset : 0;
        const eOff = p === en.para ? en.offset : pLen;
        if (eOff > sOff) {
          pushFromRaw(doc.getSelectionRects(st.sec, p, sOff, p, eOff));
        }
      }
    }
  }
  return out;
}

function getCursorRectForPos(c) {
  if (!doc || !c) return null;
  try {
    let raw = null;
    if (c.inTable && c.pathJson && typeof doc.getCursorRectByPath === 'function') {
      raw = doc.getCursorRectByPath(c.sec, c.parentPara, c.pathJson, c.offset);
    } else if (c.inTable && c.cell !== undefined && c.cell !== null && typeof doc.getCursorRectInCell === 'function') {
      raw = doc.getCursorRectInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, c.offset);
    } else if (typeof doc.getCursorRect === 'function') {
      raw = doc.getCursorRect(c.sec, c.para, c.offset);
    }
    const r = parseJsonSafe(raw);
    if (r && Number.isFinite(r.x) && Number.isFinite(r.y)) return r;
  } catch (_) {}
  return null;
}

function renderBodySelectionBySvgLines(st, en) {
  const sc = getCursorRectForPos(st);
  const ec = getCursorRectForPos(en);
  if (!sc || !ec) return false;
  const pStart = typeof sc.pageIndex === 'number' && Number.isFinite(sc.pageIndex) ? sc.pageIndex : st.pageIdx;
  const pEnd = typeof ec.pageIndex === 'number' && Number.isFinite(ec.pageIndex) ? ec.pageIndex : en.pageIdx;
  if (pEnd < pStart) return false;

  let drawn = 0;
  let firstHandle = null, lastHandle = null;

  for (let p = pStart; p <= pEnd; p++) {
    const frame = findPageFrameByIndex(p);
    const svg = frame ? frame.querySelector(':scope > svg') : null;
    if (!frame || !svg) continue;
    const vb = svg.viewBox && svg.viewBox.baseVal && svg.viewBox.baseVal.width > 0
      ? svg.viewBox.baseVal
      : { x: 0, y: 0, width: parseFloat(frame.dataset.width) || 595, height: parseFloat(frame.dataset.height) || 842 };
    const { w: engW, h: engH } = getPageEngineSize(p, svg);
    const sx = vb.width / engW, sy = vb.height / engH;

    const sX = vb.x + sc.x * sx, sY = vb.y + sc.y * sy, sH = Math.max(10, (sc.height > 0 ? sc.height : 12) * sy);
    const eX = vb.x + ec.x * sx, eY = vb.y + ec.y * sy, eH = Math.max(10, (ec.height > 0 ? ec.height : 12) * sy);

    const addRect = (rx, ry, rw, rh) => {
      if (!(rw > 0 && rh > 0)) return;
      const el = document.createElementNS(SVG_NS, 'rect');
      el.setAttribute('class', 'eri-sel-rect');
      el.setAttribute('x', String(rx));
      el.setAttribute('y', String(ry));
      el.setAttribute('width', String(rw));
      el.setAttribute('height', String(rh));
      el.setAttribute('rx', '2');
      svg.appendChild(el);
      drawn++;
    };

    const fRect = frame.getBoundingClientRect();
    const sRect = svg.getBoundingClientRect();
    const toFramePt = (vx, vy) => {
      if (!(sRect.width > 0 && sRect.height > 0 && fRect.width > 0 && fRect.height > 0)) return null;
      const px = (sRect.left - fRect.left) + ((vx - vb.x) / vb.width) * sRect.width;
      const py = (sRect.top - fRect.top) + ((vy - vb.y) / vb.height) * sRect.height;
      return {
        frame,
        x: (px / fRect.width) * 100,
        y: (py / fRect.height) * 100,
      };
    };

    if (p === pStart && p === pEnd && Math.abs((sY + sH * 0.5) - (eY + eH * 0.5)) < Math.max(6, Math.min(sH, eH) * 0.65)) {
      const rx = Math.min(sX, eX);
      const rw = Math.max(2, Math.abs(eX - sX));
      const ry = Math.min(sY, eY);
      const rh = Math.max(sH, eH);
      addRect(rx, ry, rw, rh);
      firstHandle = toFramePt(rx, ry + rh - 2);
      lastHandle = toFramePt(rx + rw, ry + rh - 2);
      continue;
    }

    // SVG 내 실제 <text> 요소들을 시각적 줄 단위로 묶어 중간 줄이 절대 누락되지 않게 그림
    const boxes = [];
    for (const tEl of svg.querySelectorAll('text')) {
      if (!tEl.textContent || !tEl.textContent.trim()) continue;
      try {
        const b = tEl.getBBox();
        if (b && b.width > 0 && b.height > 0) {
          boxes.push({ left: b.x, right: b.x + b.width, top: b.y, bottom: b.y + b.height, midY: b.y + b.height * 0.5 });
        }
      } catch (_) {}
    }
    if (boxes.length === 0) continue;
    boxes.sort((a, b) => a.midY - b.midY || a.left - b.left);

    const lines = [];
    for (const b of boxes) {
      const prev = lines.length > 0 ? lines[lines.length - 1] : null;
      if (prev && Math.abs(b.midY - prev.midY) <= Math.max(4, Math.min(prev.bottom - prev.top, b.bottom - b.top) * 0.55)) {
        prev.left = Math.min(prev.left, b.left);
        prev.right = Math.max(prev.right, b.right);
        prev.top = Math.min(prev.top, b.top);
        prev.bottom = Math.max(prev.bottom, b.bottom);
        prev.midY = (prev.top + prev.bottom) * 0.5;
      } else {
        lines.push({ ...b });
      }
    }

    const sMid = sY + sH * 0.5;
    const eMid = eY + eH * 0.5;
    for (const ln of lines) {
      const lnH = Math.max(8, ln.bottom - ln.top);
      const tolS = Math.max(4, Math.max(sH, lnH) * 0.55);
      const tolE = Math.max(4, Math.max(eH, lnH) * 0.55);
      const isStartLine = p === pStart && Math.abs(ln.midY - sMid) <= tolS;
      const isEndLine = p === pEnd && Math.abs(ln.midY - eMid) <= tolE;
      if (p === pStart && !isStartLine && ln.midY < sMid) continue;
      if (p === pEnd && !isEndLine && ln.midY > eMid) continue;

      let x1 = ln.left;
      let x2 = ln.right;
      if (isStartLine) x1 = Math.max(ln.left, Math.min(sX, ln.right));
      if (isEndLine) x2 = Math.min(ln.right, Math.max(eX, ln.left));
      if (x2 <= x1) {
        if (isStartLine) x2 = Math.max(ln.right, x1 + 4);
        else if (isEndLine) x1 = Math.min(ln.left, x2 - 4);
      }
      addRect(x1, ln.top, Math.max(2, x2 - x1), lnH);
    }

    if (p === pStart) firstHandle = toFramePt(sX, sY + sH - 2);
    if (p === pEnd) lastHandle = toFramePt(eX, eY + eH - 2);
  }

  if (drawn === 0) return false;
  if (firstHandle) mountSelHandle(firstHandle.frame, 'start', firstHandle.x, firstHandle.y);
  if (lastHandle) mountSelHandle(lastHandle.frame, 'end', lastHandle.x, lastHandle.y);
  return true;
}

function renderEditSelection() {
  if (!editModeOn || !doc || !editSelection) { removeAllSelRects(false); return; }
  const st = editSelection.start, en = editSelection.end;
  if (!st || !en || compareEditPos(st, en) >= 0) { removeAllSelRects(false); return; }
  removeAllSelRects(true);
  try {
    if (!st.inTable && renderBodySelectionBySvgLines(st, en)) return;
    const rects = collectSelRects(st, en);
    let firstHandle = null, lastHandle = null;
    for (const r of rects) {
      const pIdx = typeof r.pageIndex === 'number' ? r.pageIndex : st.pageIdx;
      const frame = findPageFrameByIndex(pIdx);
      const svg = frame ? frame.querySelector(':scope > svg') : null;
      if (!frame || !svg) continue;
      const vb = svg.viewBox && svg.viewBox.baseVal && svg.viewBox.baseVal.width > 0
        ? svg.viewBox.baseVal
        : { x: 0, y: 0, width: parseFloat(frame.dataset.width) || 595, height: parseFloat(frame.dataset.height) || 842 };
      const { w: engW, h: engH } = getPageEngineSize(pIdx, svg);
      const sx = vb.width / engW, sy = vb.height / engH;
      const w = Number(r.width ?? r.w ?? 0);
      let h = Number(r.height ?? r.h ?? 0);
      if (!(w > 0)) continue;
      if (!(h > 0)) h = 12;
      const el = document.createElementNS(SVG_NS, 'rect');
      el.setAttribute('class', 'eri-sel-rect');
      el.setAttribute('x', String(vb.x + Number(r.x || 0) * sx));
      el.setAttribute('y', String(vb.y + Number(r.y || 0) * sy));
      el.setAttribute('width', String(w * sx));
      el.setAttribute('height', String(h * sy));
      el.setAttribute('rx', '2');
      svg.appendChild(el);

      const fRect = frame.getBoundingClientRect();
      const sRect = svg.getBoundingClientRect();
      if (sRect.width > 0 && sRect.height > 0) {
        const offX = sRect.left - fRect.left;
        const offY = sRect.top - fRect.top;
        const relX = offX + (Number(r.x || 0) / engW) * sRect.width;
        const relY = offY + (Number(r.y || 0) / engH) * sRect.height;
        const relW = (w / engW) * sRect.width;
        const relH = (h / engH) * sRect.height;
        const fw = Math.max(1, fRect.width);
        const fh = Math.max(1, fRect.height);
        if (!firstHandle) firstHandle = { frame, x: (relX / fw) * 100, y: ((relY + relH) / fh) * 100 };
        lastHandle = { frame, x: ((relX + relW) / fw) * 100, y: ((relY + relH) / fh) * 100 };
      }
    }
    if (firstHandle) mountSelHandle(firstHandle.frame, 'start', firstHandle.x, firstHandle.y);
    if (lastHandle) mountSelHandle(lastHandle.frame, 'end', lastHandle.x, lastHandle.y);
  } catch (_) {}
}

function hitTestWithEdgeFallback(pIdx, rawX, rawY, engW, engH) {
  if (rawX < -36 || rawY < -36 || rawX > engW + 36 || rawY > engH + 36) return null;
  const cx = Math.max(0.5, Math.min(engW - 0.5, rawX));
  const cy = Math.max(0.5, Math.min(engH - 0.5, rawY));
  let hit = parseJsonSafe(doc.hitTest(pIdx, cx, cy));
  if (hit && hit.hit !== false) return hit;
  const dirX = cx < engW * 0.5 ? 1 : -1;
  const dirY = cy < engH * 0.5 ? 1 : -1;
  const dxList = [10, 22, 36];
  for (const dx of dxList) {
    const nx = Math.max(0.5, Math.min(engW - 0.5, cx + dirX * dx));
    hit = parseJsonSafe(doc.hitTest(pIdx, nx, cy));
    if (hit && hit.hit !== false) return hit;
  }
  for (const dy of [8, 18]) {
    const ny = Math.max(0.5, Math.min(engH - 0.5, cy + dirY * dy));
    hit = parseJsonSafe(doc.hitTest(pIdx, cx, ny));
    if (hit && hit.hit !== false) return hit;
    const nx = Math.max(0.5, Math.min(engW - 0.5, cx + dirX * 18));
    hit = parseJsonSafe(doc.hitTest(pIdx, nx, ny));
    if (hit && hit.hit !== false) return hit;
  }
  return null;
}

function hitTestClientPoint(clientX, clientY) {
  const el = document.elementFromPoint(clientX, clientY);
  const targetPageEl = el && el.closest ? el.closest('.page, .vslot') : null;
  let frame = targetPageEl && targetPageEl.classList.contains('page')
    ? targetPageEl
    : (targetPageEl ? targetPageEl.querySelector('.page') : null);
  if (!frame || (frame.closest && frame.closest('#pages-under'))) {
    frame = host.querySelector(':scope > .page') || document.querySelector('#vpages .page');
  }
  const svg = frame ? frame.querySelector(':scope > svg') : null;
  if (!frame || !svg) return null;
  const rect = svg.getBoundingClientRect();
  if (!(rect.width > 0 && rect.height > 0)) return null;
  let pIdx = page;
  if (frame.dataset && frame.dataset.page !== undefined) pIdx = Number(frame.dataset.page);
  else if (targetPageEl && targetPageEl.dataset && targetPageEl.dataset.page !== undefined) pIdx = Number(targetPageEl.dataset.page);
  const { w: engW, h: engH } = getPageEngineSize(pIdx, svg);
  const xEng = ((clientX - rect.left) / rect.width) * engW;
  const yEng = ((clientY - rect.top) / rect.height) * engH;
  const hit = hitTestWithEdgeFallback(pIdx, xEng, yEng, engW, engH);
  if (!hit || hit.hit === false) return null;
  const sec = Number(hit.sectionIndex ?? hit.sectionIdx ?? 0);
  const hasPath = Array.isArray(hit.cellPath) && hit.cellPath.length > 0;
  const cellVal = hit.cellIndex ?? hit.cellIdx;
  const inTable = Boolean(hasPath || (cellVal !== undefined && cellVal !== null));
  const parentPara = Number(hit.parentParaIndex ?? hit.parentParaIdx ?? hit.paragraphIndex ?? hit.paraIndex ?? 0);
  const para = Number(hit.paragraphIndex ?? hit.paraIndex ?? hit.paraIdx ?? 0);
  const ctrl = Number(hit.controlIndex ?? hit.controlIdx ?? 0);
  const cellPara = Number(hit.cellParaIndex ?? hit.cellParagraphIndex ?? hit.cellParaIdx ?? 0);
  const offset = Math.max(0, Number(hit.charOffset ?? 0));
  return { pageIdx: pIdx, sec, para, parentPara, offset, inTable, pathJson: hasPath ? JSON.stringify(hit.cellPath) : null, ctrl, cell: cellVal, cellPara };
}

let selDownX = 0, selDownY = 0;

function expandHwpWordBounds(h) {
  const pLen = getParagraphLenAt(h);
  if (pLen <= 0) return { s0: 0, e0: 0 };
  const idx = Math.max(0, Math.min(pLen - 1, h.offset >= pLen ? pLen - 1 : h.offset));
  const winStart = Math.max(0, idx - 32);
  const winLen = Math.min(pLen - winStart, 64);
  const txt = readTextSliceAt(h, winStart, winLen);
  if (!txt) {
    return { s0: idx, e0: Math.min(pLen, idx + 1) };
  }
  const rel = Math.max(0, Math.min(txt.length - 1, idx - winStart));
  const isWordChar = (ch) => ch && !/[\s.,!?;:()\[\]{}"'·•❖\-\/]/.test(ch);
  let l = rel, r = rel + 1;
  if (isWordChar(txt[rel])) {
    while (l > 0 && isWordChar(txt[l - 1])) l--;
    while (r < txt.length && isWordChar(txt[r])) r++;
  }
  return { s0: winStart + l, e0: Math.min(pLen, winStart + r) };
}

function handleEditTouchStart(e) {
  if (!editModeOn || !doc || disposed || selHandleDragging || caretHandleDragging) return;
  if (e.target && e.target.closest && e.target.closest('.eri-sel-handle, .eri-caret-handle')) return;
  if (e.touches.length !== 1) {
    if (selDragTimer) { clearTimeout(selDragTimer); selDragTimer = 0; }
    return;
  }
  const t = e.touches[0];
  selDownX = t.clientX;
  selDownY = t.clientY;
  if (selDragTimer) { clearTimeout(selDragTimer); selDragTimer = 0; }
  // 한 단어를 길게 누르면 단어 전체를 하이라이트하고 양쪽 손잡이 표시 (영역 확장은 손잡이로만)
  selDragTimer = setTimeout(() => {
    selDragTimer = 0;
    const h = hitTestClientPoint(selDownX, selDownY);
    if (!h) return;
    const { s0, e0 } = expandHwpWordBounds(h);
    if (e0 <= s0) return;
    selDragActive = false;
    selAnchorHit = null;
    selJustFinishedAt = Date.now();
    editCursor = { ...h, offset: e0 };
    editSelection = { start: { ...h, offset: s0 }, end: { ...h, offset: e0 } };
    removeAllCarets();
    renderEditSelection();
    emitEditState();
  }, 300);
}

function handleEditTouchMove(e) {
  if (!editModeOn || !doc || disposed) return;
  if (e.touches.length !== 1) {
    if (selDragTimer) { clearTimeout(selDragTimer); selDragTimer = 0; }
    return;
  }
  const t = e.touches[0];
  if (selDragTimer && Math.hypot(t.clientX - selDownX, t.clientY - selDownY) > 14) {
    clearTimeout(selDragTimer);
    selDragTimer = 0;
  }
}

function handleEditTouchEnd() {
  if (selDragTimer) { clearTimeout(selDragTimer); selDragTimer = 0; }
  if (editSelection && Date.now() - selJustFinishedAt < 800) {
    selJustFinishedAt = Date.now();
  }
}

function editApplyFormat(opts) {
  if (!editModeOn || !doc || disposed || !opts) return false;
  if (opts.bold !== undefined) pendingFormat.bold = Boolean(opts.bold);
  if (opts.italic !== undefined) pendingFormat.italic = Boolean(opts.italic);
  if (opts.underline !== undefined) pendingFormat.underline = Boolean(opts.underline);
  if (opts.fontSizePt !== undefined) pendingFormat.fontSizePt = Number(opts.fontSizePt);
  if (opts.textColor !== undefined) pendingFormat.textColor = String(opts.textColor);
  // 1) 이미 써진 글을 드래그로 선택한 상태(한 줄 또는 위·아래 여러 줄)면 선택 구간 전체에 즉시 적용 (자판 유지)
  if (editSelection && compareEditPos(editSelection.start, editSelection.end) < 0) {
    const st = editSelection.start, en = editSelection.end;
    let applied = false;
    if (!st.inTable) {
      for (let p = st.para; p <= en.para; p++) {
        const target = { ...st, para: p };
        const pLen = getParagraphLenAt(target);
        const sOff = p === st.para ? st.offset : 0;
        const eOff = p === en.para ? en.offset : pLen;
        if (eOff > sOff && applyCharFormatRange(target, sOff, eOff, opts)) applied = true;
      }
    } else {
      for (let cp = st.cellPara; cp <= en.cellPara; cp++) {
        const target = { ...st, cellPara: cp };
        const pLen = getParagraphLenAt(target);
        const sOff = cp === st.cellPara ? st.offset : 0;
        const eOff = cp === en.cellPara ? en.offset : pLen;
        if (eOff > sOff && applyCharFormatRange(target, sOff, eOff, opts)) applied = true;
      }
    }
    if (applied) {
      markEditDirty();
      redrawSinglePage(st.pageIdx);
      if (en.pageIdx !== st.pageIdx) redrawSinglePage(en.pageIdx);
      renderEditSelection();
    }
  }
  // 2) 커서만 둔 상태면 진행 중이던 한글 조합을 현재 커서에서 끊어, 이전 문구 색은 그대로 두고 이후 치는 글자만 새 서식 적용
  // blur() 때 Android WebView가 이전 조합 글자를 compositionend/input으로 다시 흘려 복사되는 현상을 막음
  suppressingImeReset = true;
  if (imeComposing) {
    imeComposing = false;
    imeCompLen = 0;
    if (editCursor) imeCompBase = editCursor.offset;
  }
  if (editImeEl) {
    editImeEl.blur();
    resetImeBuffer();
    editImeEl.focus({ preventScroll: true });
  }
  setTimeout(() => { suppressingImeReset = false; }, 80);
  emitEditState();
  return true;
}

function editUndo() {
  if (!editModeOn || !doc || disposed || editUndoStack.length === 0) return false;
  const op = editUndoStack.pop();
  if (op.kind === 'text') {
    editCursor = { ...op.cursor };
    applyDeltaFast(op.off, op.newText.length, op.oldText, false);
    editCursor.offset = op.off + op.oldText.length;
    editRedoStack.push(op);
    scheduleFastRedraw(editCursor.pageIdx);
  } else if (op.kind === 'snap' && op.beforeSnap !== undefined && typeof doc.restoreSnapshot === 'function') {
    const afterSnap = typeof doc.saveSnapshot === 'function' ? doc.saveSnapshot() : undefined;
    doc.restoreSnapshot(op.beforeSnap);
    editCursor = { ...op.beforeCursor };
    editRedoStack.push({ ...op, afterSnap });
    redrawAllVisiblePages();
  }
  emitEditState();
  return true;
}

function editRedo() {
  if (!editModeOn || !doc || disposed || editRedoStack.length === 0) return false;
  const op = editRedoStack.pop();
  if (op.kind === 'text') {
    editCursor = { ...op.cursor };
    applyDeltaFast(op.off, op.oldText.length, op.newText, false);
    editCursor.offset = op.off + op.newText.length;
    editUndoStack.push(op);
    scheduleFastRedraw(editCursor.pageIdx);
  } else if (op.kind === 'snap' && op.afterSnap !== undefined && typeof doc.restoreSnapshot === 'function') {
    doc.restoreSnapshot(op.afterSnap);
    editCursor = { ...op.afterCursor };
    editUndoStack.push(op);
    redrawAllVisiblePages();
  }
  emitEditState();
  return true;
}

function cancelEditSession() {
  if (!doc || disposed) return false;
  if (flowFlushTimer) { clearTimeout(flowFlushTimer); flowFlushTimer = 0; }
  const hadChanges = editDirty || editUndoStack.length > 0;
  editPaginationPending = false;
  if (hadChanges && sessionBaseSnapId !== null && typeof doc.restoreSnapshot === 'function') {
    try { doc.restoreSnapshot(sessionBaseSnapId); } catch (_) {}
  }
  discardSnapSafe(sessionBaseSnapId);
  sessionBaseSnapId = null;
  clearEditHistory();
  pendingFormat = {};
  editDirty = false;
  setEditMode(false);
  if (hadChanges) redrawAllVisiblePages();
  return true;
}

function findPageFrameByIndex(pIdx) {
  if (vertical && vMounted.has(pIdx)) {
    const m = vMounted.get(pIdx);
    if (m && m.frame) return m.frame;
  }
  const pages = [...host.querySelectorAll(':scope > .page')];
  for (const fr of pages) {
    if (fr.dataset && fr.dataset.page !== undefined && Number(fr.dataset.page) === pIdx) {
      return fr;
    }
  }
  return host.querySelector('.page') || document.querySelector('.page');
}

function updateCaretPos() {
  removeAllCarets(caretHandleDragging);
  if (!editModeOn || !editCursor || !doc) return;
  const c = editCursor;
  try {
    let raw = null;
    if (c.inTable && c.pathJson && typeof doc.getCursorRectByPath === 'function') {
      raw = doc.getCursorRectByPath(c.sec, c.parentPara, c.pathJson, c.offset);
    } else if (c.inTable && c.cell !== undefined && c.cell !== null && typeof doc.getCursorRectInCell === 'function') {
      raw = doc.getCursorRectInCell(c.sec, c.parentPara, c.ctrl, c.cell, c.cellPara, c.offset);
    } else if (typeof doc.getCursorRect === 'function') {
      raw = doc.getCursorRect(c.sec, c.para, c.offset);
    }
    const r = parseJsonSafe(raw);
    if (!r || !Number.isFinite(r.x) || !Number.isFinite(r.y)) return;
    if (typeof r.pageIndex === 'number' && Number.isFinite(r.pageIndex)) {
      c.pageIdx = r.pageIndex;
    }
    const frame = findPageFrameByIndex(c.pageIdx);
    const svg = frame ? frame.querySelector(':scope > svg') : null;
    if (!frame || !svg) return;
    const vb = svg.viewBox && svg.viewBox.baseVal && svg.viewBox.baseVal.width > 0
      ? svg.viewBox.baseVal
      : { x: 0, y: 0, width: parseFloat(frame.dataset.width) || 595, height: parseFloat(frame.dataset.height) || 842 };
    const { w: engW, h: engH } = getPageEngineSize(c.pageIdx, svg);
    const sx = vb.width / engW;
    const sy = vb.height / engH;
    const rectPx = svg.getBoundingClientRect();
    const caretW = Math.max(1.2, (rectPx.width > 0 ? (2.2 / rectPx.width) * vb.width : 1.8));
    const caretH = Math.max(10, (r.height > 0 ? r.height : 14) * sy);
    const caret = document.createElementNS(SVG_NS, 'rect');
    caret.setAttribute('class', 'eri-caret-rect');
    caret.setAttribute('x', String(vb.x + r.x * sx));
    caret.setAttribute('y', String(vb.y + r.y * sy));
    caret.setAttribute('width', String(caretW));
    caret.setAttribute('height', String(caretH));
    caret.setAttribute('rx', String(caretW * 0.35));
    svg.appendChild(caret);
    if (!editSelection) {
      const fRect = frame.getBoundingClientRect();
      if (fRect.width > 0 && fRect.height > 0 && rectPx.width > 0 && rectPx.height > 0) {
        const px = (rectPx.left - fRect.left) + (r.x / engW) * rectPx.width;
        const py = (rectPx.top - fRect.top) + ((r.y + (r.height > 0 ? r.height : 14)) / engH) * rectPx.height;
        mountCaretHandle(frame, (px / fRect.width) * 100, (py / fRect.height) * 100);
      }
    }
  } catch (err) {
    console.warn('HWP updateCaretPos failed:', err);
  }
}

function handleDirectEditClick(e) {
  if (!editModeOn || !doc || disposed) return;
  if (Date.now() - lastPinchEndedAt < 350 || Date.now() - selJustFinishedAt < 650) return;
  if (e.target && e.target.closest && e.target.closest('.eri-sel-handle, .eri-caret-handle')) return;
  const targetPageEl = e.target && e.target.closest ? e.target.closest('.page, .vslot') : null;
  const frame = targetPageEl && targetPageEl.classList.contains('page')
    ? targetPageEl
    : (targetPageEl ? targetPageEl.querySelector('.page') : host.querySelector('.page'));
  const svg = frame ? frame.querySelector(':scope > svg') : null;
  if (!frame || !svg) return;
  const rect = svg.getBoundingClientRect();
  if (!(rect.width > 0 && rect.height > 0)) return;
  let pIdx = page;
  if (frame.dataset && frame.dataset.page !== undefined) {
    pIdx = Number(frame.dataset.page);
  } else if (targetPageEl && targetPageEl.dataset && targetPageEl.dataset.page !== undefined) {
    pIdx = Number(targetPageEl.dataset.page);
  }
  const { w: engW, h: engH } = getPageEngineSize(pIdx, svg);
  const xEng = ((e.clientX - rect.left) / rect.width) * engW;
  const yEng = ((e.clientY - rect.top) / rect.height) * engH;
  try {
    const hit = hitTestWithEdgeFallback(pIdx, xEng, yEng, engW, engH);
    if (!hit || hit.hit === false) return;
    const sec = Number(hit.sectionIndex ?? hit.sectionIdx ?? 0);
    const hasPath = Array.isArray(hit.cellPath) && hit.cellPath.length > 0;
    const cellVal = hit.cellIndex ?? hit.cellIdx;
    const inTable = Boolean(hasPath || (cellVal !== undefined && cellVal !== null));
    const parentPara = Number(hit.parentParaIndex ?? hit.parentParaIdx ?? hit.paragraphIndex ?? hit.paraIndex ?? 0);
    const para = Number(hit.paragraphIndex ?? hit.paraIndex ?? hit.paraIdx ?? 0);
    const ctrl = Number(hit.controlIndex ?? hit.controlIdx ?? 0);
    const cellPara = Number(hit.cellParaIndex ?? hit.cellParagraphIndex ?? hit.cellParaIdx ?? 0);
    const offset = Math.max(0, Number(hit.charOffset ?? 0));
    editCursor = {
      pageIdx: pIdx,
      sec,
      para,
      parentPara,
      offset,
      inTable,
      pathJson: hasPath ? JSON.stringify(hit.cellPath) : null,
      ctrl,
      cell: cellVal,
      cellPara,
    };
    pendingFormat = {};
    editSpanStart = null;
    editSelection = null;
    removeAllSelRects();
    imeComposing = false;
    imeCompLen = 0;
    ensureEditDom();
    updateCaretPos();
    emitEditState();
    if (editImeEl) {
      resetImeBuffer();
      editImeEl.focus({ preventScroll: true });
      try { editImeEl.setSelectionRange(1, 1); } catch (_) {}
    }
  } catch (err) {
    console.warn('HWP hitTest failed:', err);
  }
}

let editKeyboardInset = 0;

function resetSlideKbShift() {
  if (host) {
    host.dataset.kbShift = '0';
    host.style.marginTop = '';
  }
}

function setKeyboardInset(px) {
  editKeyboardInset = Math.max(0, Number(px) || 0);
  // 자판이 글을 가려도 강제로 위치를 고정/점프하지 않고, 자판이 떴을 때만 원본보다 자판 높이만큼 아래로 더 스크롤할 수 있게 함
  if (vinner) {
    vinner.style.paddingBottom = editKeyboardInset > 0 ? `${editKeyboardInset + 80}px` : '';
  }
  resetSlideKbShift();
  if (editKeyboardInset === 0 && vertical && vhost) {
    const maxTop = Math.max(0, vhost.scrollHeight - vhost.clientHeight);
    if (vhost.scrollTop > maxTop) vhost.scrollTop = maxTop;
    vUpdate();
  }
  return editKeyboardInset;
}

function setEditMode(enabled) {
  slideDropAll();
  editModeOn = Boolean(enabled);
  ensureEditDom();
  if (editModeOn) {
    try {
      if (doc && typeof doc.convertToEditable === 'function') doc.convertToEditable();
    } catch (_) {}
    discardSnapSafe(sessionBaseSnapId);
    sessionBaseSnapId = (doc && typeof doc.saveSnapshot === 'function') ? doc.saveSnapshot() : null;
    clearEditHistory();
    pendingFormat = {};
    editDirty = false;
    if (editImeEl) {
      editImeEl.disabled = false;
      editImeEl.style.display = '';
    }
    document.addEventListener('click', handleDirectEditClick, true);
    document.addEventListener('mousedown', preventEditBlurMouseDown, true);
    document.addEventListener('touchstart', handleSelHandleDocStart, { passive: false, capture: true });
    document.addEventListener('touchstart', handleEditTouchStart, { passive: true, capture: true });
    document.addEventListener('touchmove', handleSelHandleDocMove, { passive: false, capture: true });
    document.addEventListener('touchend', handleSelHandleDocEnd, { passive: true, capture: true });
    document.addEventListener('touchcancel', handleSelHandleDocEnd, { passive: true, capture: true });
    document.addEventListener('touchmove', handleEditTouchMove, { passive: false, capture: true });
    document.addEventListener('touchend', handleEditTouchEnd, { passive: true, capture: true });
    document.addEventListener('touchcancel', handleEditTouchEnd, { passive: true, capture: true });
    emitEditState();
  } else {
    document.removeEventListener('click', handleDirectEditClick, true);
    document.removeEventListener('mousedown', preventEditBlurMouseDown, true);
    document.removeEventListener('touchstart', handleSelHandleDocStart, true);
    document.removeEventListener('touchstart', handleEditTouchStart, true);
    cancelDragRaf();
    stopHwpAutoScroll();
    caretHandleDragging = false;
    selHandleDragging = false;
    document.removeEventListener('touchmove', handleSelHandleDocMove, true);
    document.removeEventListener('touchend', handleSelHandleDocEnd, true);
    document.removeEventListener('touchcancel', handleSelHandleDocEnd, true);
    document.removeEventListener('touchmove', handleEditTouchMove, true);
    document.removeEventListener('touchend', handleEditTouchEnd, true);
    document.removeEventListener('touchcancel', handleEditTouchEnd, true);
    editSelection = null;
    removeAllSelRects();
    flushPendingPaginationNow(true);
    discardSnapSafe(sessionBaseSnapId);
    sessionBaseSnapId = null;
    clearEditHistory();
    pendingFormat = {};
    editCursor = null;
    imeComposing = false;
    imeCompLen = 0;
    removeAllCarets();
    editSpanStart = null;
    if (editImeEl) {
      editImeEl.value = '';
      editImeEl.blur();
      editImeEl.disabled = true;
      editImeEl.style.display = 'none';
    }
    // 편집 종료 시 자판 여백과 스크롤 위치를 원래대로 되돌려 1페이지 문서에 스크롤·스크롤바가 남지 않게 함
    setKeyboardInset(0);
    if (vertical && vhost) {
      if (vinner) vinner.style.paddingBottom = '';
      const maxTop = Math.max(0, vhost.scrollHeight - vhost.clientHeight);
      if (maxTop <= 1 || vhost.scrollTop > maxTop) vhost.scrollTop = Math.min(vhost.scrollTop, maxTop);
      vUpdate();
      emit('scrollMetrics', { top: vhost.scrollTop, height: vhost.scrollHeight, client: vhost.clientHeight, zoom: vZoom, slots: vSlotGeom() });
    }
  }
  return editModeOn;
}

function uint8ToBase64(bytes) {
  let out = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    out += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(out);
}

function exportEditedBytes(preferHwpx) {
  if (!doc || disposed) return { ok: false, dirty: false };
  flushPendingPaginationNow(false);
  if (!editDirty) return { ok: true, dirty: false };
  try {
    let bytes = null;
    let ext = preferHwpx ? 'hwpx' : 'hwp';
    if (preferHwpx) {
      bytes = doc.exportHwpx();
    } else {
      try {
        bytes = doc.exportHwp();
      } catch (_) {
        bytes = doc.exportHwpx();
        ext = 'hwpx';
      }
    }
    if (!bytes || !bytes.length) return { ok: false, dirty: true };
    editDirty = false;
    return { ok: true, dirty: true, ext, base64: uint8ToBase64(bytes) };
  } catch (e) {
    return { ok: false, dirty: true, error: String(e) };
  }
}

window.freaderHwp = { slideBegin, slideMove, slideEnd, slideAuto, setView, resetScrollZoom: vResetZoom, setScrollMarks, setCopyMarks, setScrollMemos, setScrollMemo, visibleSlots: vVisibleSlots, mostVisiblePage: vMostVisible, highlightBoxes: withoutZoom(highlightBoxes), beginDocument, pageSizes, setVertical, scrollToRatio: vScrollToRatio, scrollByPx: (dy) => { if (!vhost) return false; vhost.scrollTop = Math.max(0, Math.min(vhost.scrollHeight - vhost.clientHeight, vhost.scrollTop + (Number(dy) || 0))); vUpdate(); vReportMetrics(); return true; }, appendChunk, openDocument, configure, display, next, previous, progress, highlightSelection: withoutZoom(highlightSelection), destroy,
  search, showSearchResult, clearSearch, headingCandidates, pageText, visibleTextBoxes: withoutZoom(visibleTextBoxes), pageRect: withoutZoom(pageRect), setEditMode, setKeyboardInset, exportEditedBytes, editApplyFormat, editUndo, editRedo, cancelEditSession,
  getState: () => ({ ready: readyReported, page, count, cachedPages: cache.size, cachedBytes, received, spread: options.spread, maxBytes: MAX_BYTES }) };
window.addEventListener('pagehide', destroy, { once: true });

(async () => {
  try {
    engine = await import('./rhwp.js');
    // ArrayBuffer init works even when Android's asset MIME database does not
    // recognize .wasm; it does not depend on instantiateStreaming MIME rules.
    const response = await fetch('./rhwp_bg.wasm');
    if (!response.ok) throw new Error('HWP 엔진 파일을 읽지 못했어요');
    await engine.default({ module_or_path: await response.arrayBuffer() });
    await Promise.all(['400 16px FReaderSans', '700 16px FReaderSans', '400 16px FReaderSerif', '700 16px FReaderSerif', '400 16px FReaderMath'].map(font => document.fonts.load(font)));
    await loadFontAliases(['함초롬돋움', '함초롬바탕', '함초롱돋움', '함초롱바탕', '한컴돋움', '한컴바탕', '맑은 고딕', '돋움', '굴림', '바탕', 'HY신명조', '한양신명조', 'HancomEQN']);
    installFontMeasurement();
    if (!disposed) { readyReported = true; emit('ready', { version: engine.version() }); }
  } catch (error) { fail(error); }
})();
