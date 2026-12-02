const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

function setup() {
  const context = { self: { location: { href: 'test' } }, console, setTimeout,
    TextEncoder, TextDecoder, Uint8Array, Float32Array, ArrayBuffer,
    onmessage: null, postMessage() {}, fetch() { throw new Error('unexpected fetch'); } };
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(__dirname, '../assets/pdfium_worker.js'), 'utf8'), context);
  vm.runInContext(`
    Pdfium.wasmExports = { FPDF_GetPageCount: () => 1000 };
    let loaded = 0;
    _ensurePageAvailable = async () => {};
    _loadPageMetadata = (docHandle, pageIndex) => {
      loaded++;
      lastMissingFonts['face' + docHandle] = { face: 'face' + docHandle };
      return { pageIndex, isLoaded: true };
    };
    const lifetime = { assertOpen() {} };
  `, context);
  return context;
}

test('interleaved metadata operations retain their own reports, including reload', async () => {
  const context = setup();
  const result = await vm.runInContext(`(async () => {
    const [a, b] = await Promise.all([
      _loadPagesProgressively({docHandle: 1, firstPageIndex: 0, loadedPageIndices: [], loadUnitDuration: 10000}, lifetime),
      _reloadPages({docHandle: 2, pageIndices: [0], currentPagesCount: 1000}, lifetime),
    ]);
    return [Object.keys(a.missingFonts), Object.keys(b.missingFonts)];
  })()`, context);
  assert.deepEqual(JSON.parse(JSON.stringify(result)), [['face1'], ['face2']]);
});

test('metadata yields to messages and cancellation before all 1000 pages', async () => {
  const context = setup();
  const count = await vm.runInContext(`(async () => {
    let cancelled = false;
    const lifetime = { assertOpen() { if (cancelled) throw new Error('cancelled'); } };
    setTimeout(() => { cancelled = true; }, 0);
    try { await _reloadPages({docHandle: 1, currentPagesCount: 1000}, lifetime); }
    catch (error) { if (error.message !== 'cancelled') throw error; }
    return loaded;
  })()`, context);
  assert.ok(count > 0 && count <= 8, `processed ${count} pages before cancellation`);
});

test('same missing face is reported in each synchronous capture without duplicating payloads', () => {
  const context = setup();
  const reports = vm.runInContext(`(() => {
    Pdfium.memory = new WebAssembly.Memory({ initial: 1 });
    Pdfium.wasmExports.malloc = () => 1024;
    const mapper = new PdfFontMapper();
    const face = new Uint8Array(Pdfium.memory.buffer, 100, 100);
    StringUtils.stringToUtf8Bytes('sharedFace', face);
    const a = {}, b = {};
    _captureMissingFonts(a, () => mapper.mapFont(0, 400, 0, 1, 0, 100, 0));
    _captureMissingFonts(b, () => mapper.mapFont(0, 400, 0, 1, 0, 100, 0));
    return [Object.keys(a), Object.keys(b), Object.keys(mapper.cachedFontsByFace).length];
  })()`, context);
  assert.deepEqual(JSON.parse(JSON.stringify(reports)), [['sharedFace'], ['sharedFace'], 0]);
});
