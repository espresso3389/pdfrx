const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const workerSource = fs.readFileSync(path.join(__dirname, '..', 'assets', 'pdfium_worker.js'), 'utf8');
const wasmBytes = fs.readFileSync(path.join(__dirname, '..', 'assets', 'pdfium.wasm'));

function createContext() {
  const context = {
    self: { location: { href: 'test' } },
    console: { log() {}, warn() {}, error() {} },
    TextDecoder,
    TextEncoder,
    Uint8Array,
    Uint16Array,
    Uint32Array,
    Float32Array,
    ArrayBuffer,
    setTimeout,
    clearTimeout,
    onmessage: null,
    postMessage() {},
    fetch() {
      throw new Error('Unexpected fetch');
    },
    wasmBytes,
  };
  vm.createContext(context);
  vm.runInContext(workerSource, context);
  return context;
}

async function withWasm(code) {
  const context = createContext();
  return vm
    .runInContext(
      `(async () => {
    const { instance } = await WebAssembly.instantiate(wasmBytes, { env: emEnv, wasi_snapshot_preview1: wasi });
    Pdfium.initWith(instance.exports);
    Pdfium.wasmExports.FPDF_InitLibrary();
    const documents = [];
    function createDoc(width = 200, height = 300) {
      const doc = createNewDocument();
      documents.push(doc);
      const page = Pdfium.wasmExports.FPDFPage_New(doc.docHandle, 0, width, height);
      Pdfium.wasmExports.FPDF_ClosePage(page);
      return doc;
    }
    async function reopen(doc) {
      const encoded = encodePdf({ docHandle: doc.docHandle }).result.data;
      const reopened = await loadDocumentFromData({ data: encoded });
      documents.push(reopened);
      return reopened;
    }
    try { ${code} } finally {
      for (const doc of documents.reverse()) closeDocument(doc);
      Pdfium.wasmExports.FPDF_DestroyLibrary();
    }
  })()`,
      context,
    )
    .then((result) => JSON.parse(JSON.stringify(result)));
}

test('adds, loads, and persists text markup, sticky note, shape, and multi-stroke ink annotations in WASM', async () => {
  const result = await withWasm(`
    const doc = createDoc();
    await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_HIGHLIGHT,
        rect: [20, 60, 140, 20],
        rects: [[20, 34, 140, 20], [20, 50, 100, 36]],
        color: 0xffffcc00,
        flags: 4,
        title: 'Reviewer',
        content: 'Important highlight',
        subject: 'Review',
        creationDate: 'D:20261230103000Z',
      },
    });
    await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_TEXT,
        rect: [20, 280, 44, 256],
        iconName: 'Comment',
        color: 0xffffd60a,
        flags: 4,
        title: 'Alice',
        content: '日本語コメント',
      },
    });
    await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_SQUARE,
        rect: [20, 220, 90, 160],
        borderWidth: 3.0,
        color: 0x80ff0000,
        interiorColor: 0x8000ff00,
        flags: 4,
      },
    });
    await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_CIRCLE,
        rect: [110, 220, 180, 160],
        borderWidth: 2.0,
        color: 0xff0000ff,
        flags: 4,
      },
    });
    await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_INK,
        rect: [16, 84, 164, 36],
        borderWidth: 4.0,
        color: 0xffcc00cc,
        flags: 4,
        strokes: [
          [[20, 40], [60, 80], [100, 40]],
          [[120, 40], [160, 80]],
        ],
      },
    });
    const reopened = await reopen(doc);
    return (await loadAnnotations({ docHandle: reopened.docHandle, pageIndex: 0 })).annotations;
  `);

  assert.equal(result.length, 5);
  assert.equal(result[0].subtype, 9);
  assert.equal(result[0].rects.length, 2);
  assert.equal(result[0].color, 0xffffcc00);
  assert.equal(result[0].content, 'Important highlight');
  assert.equal(result[0].title, 'Reviewer');

  assert.equal(result[1].subtype, 1);
  assert.equal(result[1].iconName, 'Comment');
  assert.equal(result[1].content, '日本語コメント');

  assert.equal(result[2].subtype, 5);
  assert.equal(result[2].color, 0x80ff0000);
  assert.equal(result[2].interiorColor, 0x8000ff00);
  assert.ok(Math.abs(result[2].borderWidth - 3.0) < 0.05);

  assert.equal(result[3].subtype, 6);
  assert.equal(result[3].interiorColor, null);

  assert.equal(result[4].subtype, 15);
  assert.equal(result[4].strokes.length, 2);
  assert.equal(result[4].strokes[0].length, 3);
  assert.equal(result[4].strokes[1].length, 2);
});

test('updates, invalidates appearance stream on render, validates errors, and removes annotations in WASM', async () => {
  const result = await withWasm(`
    const doc = createDoc();
    await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_SQUARE,
        rect: [30, 250, 130, 150],
        borderWidth: 4.0,
        color: 0xffff0000,
        interiorColor: 0xffff0000,
        flags: 4,
        content: 'Initial',
      },
    });
    const beforeRender = await renderPage({
      docHandle: doc.docHandle,
      pageIndex: 0,
      x: 0,
      y: 0,
      width: 200,
      height: 300,
      fullWidth: 200,
      fullHeight: 300,
      backgroundColor: 0xffffffff,
      rotation: 0,
      annotationRenderingMode: 2,
      flags: 0,
      formHandle: 0,
    });
    const beforePixels = new Uint8Array(beforeRender.result.imageData);
    const center = (100 * 200 + 80) * 4;
    const beforeBGRA = [beforePixels[center], beforePixels[center + 1], beforePixels[center + 2], beforePixels[center + 3]];

    const updated = await updateAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: 0,
      annotation: {
        subtype: FPDF_ANNOT_SQUARE,
        rect: [30, 250, 130, 150],
        borderWidth: 4.0,
        color: 0xff0000ff,
        interiorColor: 0xff0000ff,
        flags: 4,
        content: 'Updated',
      },
    });
    const afterRender = await renderPage({
      docHandle: doc.docHandle,
      pageIndex: 0,
      x: 0,
      y: 0,
      width: 200,
      height: 300,
      fullWidth: 200,
      fullHeight: 300,
      backgroundColor: 0xffffffff,
      rotation: 0,
      annotationRenderingMode: 2,
      flags: 0,
      formHandle: 0,
    });
    const afterPixels = new Uint8Array(afterRender.result.imageData);
    const afterBGRA = [afterPixels[center], afterPixels[center + 1], afterPixels[center + 2], afterPixels[center + 3]];

    const mismatch = await updateAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: 0,
      annotation: { subtype: FPDF_ANNOT_TEXT, rect: [10, 20, 30, 10], flags: 4 },
    });
    const outOfRange = await updateAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: 5,
      annotation: { subtype: FPDF_ANNOT_SQUARE, rect: [10, 20, 30, 10], flags: 4 },
    });
    const removeMissing = await removeAnnotation({ docHandle: doc.docHandle, pageIndex: 0, index: 99 });
    const removeOk = await removeAnnotation({ docHandle: doc.docHandle, pageIndex: 0, index: 0 });
    const remaining = (await loadAnnotations({ docHandle: doc.docHandle, pageIndex: 0 })).annotations;
    return { beforeBGRA, afterBGRA, updated, mismatch, outOfRange, removeMissing, removeOk, remaining };
  `);

  // Before: red fill (BGRA: B < 50, R > 200)
  assert.ok(result.beforeBGRA[2] > 200 && result.beforeBGRA[0] < 50);
  // After update: blue fill (BGRA: B > 200, R < 50)
  assert.ok(result.afterBGRA[0] > 200 && result.afterBGRA[2] < 50);
  assert.equal(result.updated.errorKind, 'none');
  assert.equal(result.updated.annotation.content, 'Updated');
  assert.equal(result.mismatch.errorKind, 'subtypeMismatch');
  assert.equal(result.outOfRange.errorKind, 'outOfRange');
  assert.equal(result.removeMissing.removed, false);
  assert.equal(result.removeOk.removed, true);
  assert.equal(result.remaining.length, 0);
});
