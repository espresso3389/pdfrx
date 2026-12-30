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

test('adds, renders, updates in place, round-trips, and removes FreeText with emoji image runs in WASM', async () => {
  const result = await withWasm(`
    const doc = createDoc();
    const emojiPixels = new Uint8Array(4 * 4 * 4);
    for (let i = 0; i < emojiPixels.length; i += 4) {
      emojiPixels[i] = 0;
      emojiPixels[i + 1] = 255;
      emojiPixels[i + 2] = 0;
      emojiPixels[i + 3] = 255;
    }

    const addedFt = await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_FREETEXT,
        rect: [20, 260, 180, 180],
        content: 'Hello 😀',
        fontSize: 16.0,
        textColor: 0xff112233,
        interiorColor: 0xfffff2cc,
        color: 0xffcc0000,
        borderWidth: 2.0,
        textAlign: 'left',
        textVerticalAlign: 'top',
        flags: 4,
        appearanceRuns: [[
          { text: 'Hello ', x: 0, fontFace: null },
          { text: '😀', x: 50, fontFace: null, image: { width: 4, height: 4, scale: 0.25, pixels: emojiPixels } },
        ]],
      },
    });
    const addedSquare = await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_SQUARE,
        rect: [20, 120, 80, 60],
        color: 0xff0000ff,
        borderWidth: 2.0,
        flags: 4,
      },
    });

    const saved = await encodePdf({ docHandle: doc.docHandle, incremental: false, removeSecurity: false });
    const reopened = await loadDocumentFromData({ data: saved.result.data });
    const loaded = (await loadAnnotations({ docHandle: reopened.docHandle, pageIndex: 0 })).annotations;

    const updated = await updateAnnotation({
      docHandle: reopened.docHandle,
      pageIndex: 0,
      index: loaded[0].index,
      annotation: {
        subtype: FPDF_ANNOT_FREETEXT,
        rect: [20, 260, 180, 180],
        content: 'Updated',
        fontSize: 16.0,
        textColor: 0xffffffff,
        interiorColor: 0xff0000ff,
        borderWidth: 0.0,
        textAlign: 'left',
        textVerticalAlign: 'top',
        flags: 4,
      },
    });
    const afterUpdate = (await loadAnnotations({ docHandle: reopened.docHandle, pageIndex: 0 })).annotations;
    const afterRender = await renderPage({
      docHandle: reopened.docHandle,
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
    const pixels = new Uint8Array(afterRender.result.imageData);
    const px = (100 * 200 + 150) * 4;
    const blueBGRA = [pixels[px], pixels[px + 1], pixels[px + 2], pixels[px + 3]];

    const removed = await removeAnnotation({ docHandle: reopened.docHandle, pageIndex: 0, index: loaded[0].index });
    const afterRemove = (await loadAnnotations({ docHandle: reopened.docHandle, pageIndex: 0 })).annotations;
    return {
      addedFtIndex: addedFt.annotation.index,
      addedSquareIndex: addedSquare.annotation.index,
      loaded,
      updated,
      afterUpdate,
      blueBGRA,
      removed,
      afterRemove,
    };
  `);

  assert.equal(result.addedFtIndex, 0);
  assert.equal(result.loaded.length, 2);
  assert.equal(result.loaded[0].subtype, 3);
  assert.equal(result.loaded[0].content, 'Hello 😀');
  assert.equal(result.loaded[0].textColor, 0xff112233);
  assert.equal(result.loaded[0].interiorColor, 0xfffff2cc);
  assert.equal(result.loaded[0].flags, 4);
  assert.equal(result.loaded[1].subtype, 5);
  assert.equal(result.updated.errorKind, 'none');
  assert.equal(result.afterUpdate.length, 2);
  assert.equal(result.afterUpdate[1].index, result.loaded[1].index);
  assert.ok(result.blueBGRA[0] > 200 && result.blueBGRA[2] < 50);
  assert.equal(result.removed.removed, true);
  assert.equal(result.afterRemove.length, 1);
  assert.equal(result.afterRemove[0].subtype, 5);
});

test('handles /AP colors, clearing interiorColor, /BS /W, FreeText image preservation, and cross-session IDs in WASM', async () => {
  const result = await withWasm(`
    const pdfStr = [
      '%PDF-1.4',
      '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj',
      '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj',
      '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Annots [4 0 R 5 0 R] >> endobj',
      '4 0 obj << /Type /Annot /Subtype /Square /Rect [20 150 120 250] /C [1 0 0] /IC [0 1 0] /CA 0.5 /BS << /W 12 /S /S >> >> endobj',
      '5 0 obj << /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Name /Comment /Contents (Old) >> endobj',
      'trailer << /Root 1 0 R >>',
      '%%EOF',
    ].join('\\n');
    const doc = await loadDocumentFromData({ data: new TextEncoder().encode(pdfStr).buffer });
    documents.push(doc);

    // Render to generate /AP streams.
    await renderPage({
      docHandle: doc.docHandle, pageIndex: 0, x: 0, y: 0, width: 200, height: 300,
      fullWidth: 200, fullHeight: 300, backgroundColor: 0xffffffff, rotation: 0,
      annotationRenderingMode: 2, flags: 0, formHandle: 0,
    });
    const initial = (await loadAnnotations({ docHandle: doc.docHandle, pageIndex: 0 })).annotations;

    // Update square to clear interiorColor and change borderWidth from 12 to 2.
    const updatedSq = await updateAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: initial[0].index,
      annotation: {
        subtype: FPDF_ANNOT_SQUARE,
        rect: initial[0].rect,
        borderWidth: 2.0,
        color: 0xffff0000,
        interiorColor: null,
        flags: 4,
      },
    });
    const afterSqRender = await renderPage({
      docHandle: doc.docHandle, pageIndex: 0, x: 0, y: 0, width: 200, height: 300,
      fullWidth: 200, fullHeight: 300, backgroundColor: 0xffffffff, rotation: 0,
      annotationRenderingMode: 2, flags: 0, formHandle: 0,
    });
    const px = new Uint8Array(afterSqRender.result.imageData);
    const center = (100 * 200 + 70) * 4;
    const centerPixel = [px[center], px[center + 1], px[center + 2], px[center + 3]];

    // Verify FreeText semantic annotation has print flag disabled and preserves image runs across title-only update.
    const emojiPixels = new Uint8Array(4 * 4 * 4);
    for (let i = 0; i < emojiPixels.length; i += 4) {
      emojiPixels[i] = 0; emojiPixels[i + 1] = 255; emojiPixels[i + 2] = 0; emojiPixels[i + 3] = 255;
    }
    const ftDoc = createDoc();
    const addedFt = await addAnnotation({
      docHandle: ftDoc.docHandle,
      pageIndex: 0,
      annotation: {
        subtype: FPDF_ANNOT_FREETEXT,
        rect: [20, 260, 180, 200],
        content: 'Hi 😀',
        fontSize: 16,
        flags: 4,
        appearanceRuns: [[
          { text: 'Hi ', x: 0, fontFace: null },
          { text: '😀', x: 30, fontFace: null, image: { width: 4, height: 4, scale: 0.25, pixels: emojiPixels } },
        ]],
      },
    });
    // Check raw semantic FreeText flags (bit 2 = print must be 0).
    const p = Pdfium.wasmExports.FPDF_LoadPage(ftDoc.docHandle, 0);
    const rawFt = Pdfium.wasmExports.FPDFPage_GetAnnot(p, addedFt.annotation.index);
    const rawSemanticFlags = Pdfium.wasmExports.FPDFAnnot_GetFlags(rawFt);
    Pdfium.wasmExports.FPDFPage_CloseAnnot(rawFt);
    Pdfium.wasmExports.FPDF_ClosePage(p);

    const reopenedFt = await reopen(ftDoc);
    const loadedFt = (await loadAnnotations({ docHandle: reopenedFt.docHandle, pageIndex: 0 })).annotations[0];
    const titleUpdatedFt = await updateAnnotation({
      docHandle: reopenedFt.docHandle,
      pageIndex: 0,
      index: loadedFt.index,
      annotation: { ...loadedFt, title: 'NewAuthor' },
    });
    const imageRunCountAfterTitleUpdate = titleUpdatedFt.annotation.appearanceRuns[0].filter((r) => r.image != null).length;

    return {
      initialSq: initial[0],
      initialNote: initial[1],
      updatedSq: updatedSq.annotation,
      centerPixel,
      rawSemanticFlags,
      imageRunCountAfterTitleUpdate,
    };
  `);

  assert.equal(result.initialSq.color, 0x80ff0000);
  assert.equal(result.initialSq.interiorColor, 0x8000ff00);
  assert.ok(Math.abs(result.initialSq.borderWidth - 12.0) < 0.1);
  assert.equal(result.initialNote.iconName, 'Comment');
  assert.equal(result.updatedSq.interiorColor, null);
  assert.ok(Math.abs(result.updatedSq.borderWidth - 2.0) < 0.1);
  assert.deepEqual(result.centerPixel, [255, 255, 255, 255]);
  assert.equal(result.rawSemanticFlags & 4, 0);
  assert.equal(result.imageRunCountAfterTitleUpdate, 1);
});

test('persists /NM name and atomically replaces annotations across subtypes in WASM', async () => {
  const result = await withWasm(`
    const doc = createDoc();
    const added = await addAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      annotation: {
        name: 'wasm-annot-1',
        subtype: FPDF_ANNOT_SQUARE,
        rect: [20, 260, 160, 200],
        color: 0xffff0000,
        borderWidth: 2.0,
        flags: 4,
      },
    });
    const replacedFt = await replaceAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: added.annotation.index,
      annotation: {
        name: 'wasm-annot-1',
        subtype: FPDF_ANNOT_FREETEXT,
        rect: [20, 260, 160, 200],
        content: 'Converted to FreeText',
        fontSize: 14,
        color: 0xffff0000,
        borderWidth: 2.0,
        flags: 4,
      },
    });
    const afterFt = (await loadAnnotations({ docHandle: doc.docHandle, pageIndex: 0 })).annotations;
    const replacedCircle = await replaceAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: replacedFt.annotation.index,
      annotation: {
        name: 'wasm-annot-1',
        subtype: FPDF_ANNOT_CIRCLE,
        rect: [20, 260, 160, 200],
        color: 0xff0000ff,
        borderWidth: 2.0,
        flags: 4,
      },
    });
    const afterCircle = (await loadAnnotations({ docHandle: doc.docHandle, pageIndex: 0 })).annotations;
    const p = Pdfium.wasmExports.FPDF_LoadPage(doc.docHandle, 0);
    const rawCountAfterCircle = Pdfium.wasmExports.FPDFPage_GetAnnotCount(p);
    Pdfium.wasmExports.FPDF_ClosePage(p);
    const outOfRange = await replaceAnnotation({
      docHandle: doc.docHandle,
      pageIndex: 0,
      index: 99,
      annotation: {
        subtype: FPDF_ANNOT_SQUARE,
        rect: [10, 20, 30, 10],
        flags: 4,
      },
    });
    return {
      addedName: added.annotation.name,
      replacedFt,
      afterFtCount: afterFt.length,
      replacedCircle,
      afterCircleCount: afterCircle.length,
      rawCountAfterCircle,
      outOfRange,
    };
  `);

  assert.equal(result.addedName, 'wasm-annot-1');
  assert.equal(result.replacedFt.errorKind, 'none');
  assert.equal(result.replacedFt.annotation.name, 'wasm-annot-1');
  assert.equal(result.replacedFt.annotation.subtype, 3); // FPDF_ANNOT_FREETEXT
  assert.equal(result.afterFtCount, 1);
  assert.equal(result.replacedCircle.errorKind, 'none');
  assert.equal(result.replacedCircle.annotation.name, 'wasm-annot-1');
  assert.equal(result.replacedCircle.annotation.subtype, 6); // FPDF_ANNOT_CIRCLE
  assert.equal(result.afterCircleCount, 1);
  assert.equal(result.rawCountAfterCircle, 1); // companion stamp was also removed
  assert.equal(result.outOfRange.errorKind, 'outOfRange');
});
