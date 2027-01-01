const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const workerSource = fs.readFileSync(path.join(__dirname, '..', 'assets', 'pdfium_worker.js'), 'utf8');
const wasmBytes = fs.readFileSync(path.join(__dirname, '..', 'assets', 'pdfium.wasm'));

function buildAcroFormPdfBytes() {
  const objects = {
    1: '<< /Type /Catalog /Pages 2 0 R /AcroForm 15 0 R >>',
    2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 500] /Resources << /Font << /Helv 4 0 R >> >> /Annots [5 0 R 6 0 R 7 0 R 9 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R] >>',
    4: '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    5: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (fullName) /TU (Full Name) /V (Alice) /Rect [20 440 200 465] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    6: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (locked) /Ff 1 /V (Fixed) /Rect [20 405 200 430] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    7: '<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /Off /AS /Off /Rect [20 370 40 390] /P 3 0 R /AP << /N << /Yes 16 0 R /Off 17 0 R >> >> >>',
    8: '<< /FT /Btn /Ff 32768 /T (color) /V /Red /Kids [9 0 R 10 0 R] >>',
    9: '<< /Type /Annot /Subtype /Widget /Parent 8 0 R /Rect [20 330 40 350] /P 3 0 R /AS /Red /AP << /N << /Red 16 0 R /Off 17 0 R >> >> >>',
    10: '<< /Type /Annot /Subtype /Widget /Parent 8 0 R /Rect [60 330 80 350] /P 3 0 R /AS /Off /AP << /N << /Blue 16 0 R /Off 17 0 R >> >> >>',
    11: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (country) /Opt [(Japan) (USA) (Germany)] /V (Japan) /Rect [20 285 200 310] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    12: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 393216 /T (role) /Opt [(Dev) (PM)] /V (Dev) /Rect [20 245 200 270] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    13: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 2097152 /T (tags) /Opt [(Flutter) (Dart) (PDF)] /Rect [20 160 200 230] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    14: '<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (submit) /Rect [20 120 100 145] /P 3 0 R >>',
    15: '<< /Fields [5 0 R 6 0 R 7 0 R 8 0 R 11 0 R 12 0 R 13 0 R 14 0 R] /NeedAppearances true /DR << /Font << /Helv 4 0 R >> >> /DA (/Helv 12 Tf 0 g) >>',
    16: '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 14 >>\nstream\n0 0 20 20 re f\nendstream',
    17: '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 0 >>\nstream\n\nendstream',
  };
  let out = '%PDF-1.4\n';
  const offsets = {};
  for (let i = 1; i <= 17; i++) {
    offsets[i] = out.length;
    out += `${i} 0 obj\n${objects[i]}\nendobj\n`;
  }
  const xref = out.length;
  out += 'xref\n0 18\n0000000000 65535 f \n';
  for (let i = 1; i <= 17; i++) {
    out += `${String(offsets[i]).padStart(10, '0')} 00000 n \n`;
  }
  out += `trailer\n<< /Size 18 /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  const bytes = new Uint8Array(out.length);
  for (let i = 0; i < out.length; i++) bytes[i] = out.charCodeAt(i);
  return bytes;
}

async function withWasm(code) {
  const context = {
    self: { location: { href: 'test' } },
    console: { log() {}, warn() {}, error() {} },
    TextDecoder,
    TextEncoder,
    Uint8Array,
    Uint16Array,
    Uint32Array,
    Int32Array,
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
    acroFormPdfBytes: buildAcroFormPdfBytes(),
  };
  vm.createContext(context);
  vm.runInContext(workerSource, context);
  return vm.runInContext(
    `(async () => {
      const { instance } = await WebAssembly.instantiate(wasmBytes, { env: emEnv, wasi_snapshot_preview1: wasi });
      Pdfium.initWith(instance.exports);
      Pdfium.wasmExports.FPDF_InitLibrary();
      const documents = [];
      async function openBytes(u8) {
        const doc = await loadDocumentFromData({ data: u8.buffer.slice(u8.byteOffset, u8.byteOffset + u8.byteLength) });
        documents.push(doc);
        return doc;
      }
      try { ${code} } finally {
        for (const doc of documents.reverse()) closeDocument(doc);
        Pdfium.wasmExports.FPDF_DestroyLibrary();
      }
    })()`,
    context,
  );
}

test('loads, edits, validates, and round-trips AcroForm fields in WASM', async () => {
  const result = await withWasm(`
    const doc = await openBytes(acroFormPdfBytes);
    const initial = (await loadFormFields({ docHandle: doc.docHandle, pageIndex: 0 })).fields;

    const uText = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 0, type: FPDF_FORMFIELD_TEXTFIELD, value: 'Bob Smith' },
    });
    const uCheck = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 2, type: FPDF_FORMFIELD_CHECKBOX, isChecked: true },
    });
    const uRadio = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 4, type: FPDF_FORMFIELD_RADIOBUTTON, isChecked: true },
    });
    const uCombo = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 5, type: FPDF_FORMFIELD_COMBOBOX, selectedIndices: [2] },
    });
    const uEditCombo = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 6, type: FPDF_FORMFIELD_COMBOBOX, selectedIndices: [], value: 'Architect' },
    });
    const uList = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 7, type: FPDF_FORMFIELD_LISTBOX, selectedIndices: [0, 2] },
    });

    const errReadOnly = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 1, type: FPDF_FORMFIELD_TEXTFIELD, value: 'Nope' },
    });
    const errPush = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 8, type: FPDF_FORMFIELD_PUSHBUTTON },
    });
    const errMismatch = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 0, type: FPDF_FORMFIELD_CHECKBOX, isChecked: true },
    });
    const errRadioClear = await updateFormField({
      docHandle: doc.docHandle, pageIndex: 0,
      field: { annotationIndex: 4, type: FPDF_FORMFIELD_RADIOBUTTON, isChecked: false },
    });

    const saved = await encodePdf({ docHandle: doc.docHandle, incremental: false, removeSecurity: false });
    const reopened = await loadDocumentFromData({ data: saved.result.data });
    documents.push(reopened);
    const reloaded = (await loadFormFields({ docHandle: reopened.docHandle, pageIndex: 0 })).fields;

    return JSON.stringify({
      formType: doc.formType,
      initial,
      uText, uCheck, uRadio, uCombo, uEditCombo, uList,
      errReadOnly, errPush, errMismatch, errRadioClear,
      reloaded,
    });
  `);

  const parsed = JSON.parse(result);

  assert.equal(parsed.formType, 1);
  assert.equal(parsed.initial.length, 9);
  assert.equal(parsed.initial[2].exportValue, 'Yes');
  assert.equal(parsed.initial[3].exportValue, 'Red');
  assert.equal(parsed.initial[3].isChecked, true);
  assert.equal(parsed.initial[4].exportValue, 'Blue');
  assert.equal(parsed.initial[4].isChecked, false);
  assert.deepEqual(parsed.initial[5].options.map((o) => o.label), ['Japan', 'USA', 'Germany']);
  assert.deepEqual(parsed.initial[5].selectedIndices, [0]);
  assert.deepEqual(parsed.initial[6].options.map((o) => o.label), ['Dev', 'PM']);
  assert.deepEqual(parsed.initial[7].options.map((o) => o.label), ['Flutter', 'Dart', 'PDF']);

  assert.equal(parsed.uText.errorKind, 'none');
  assert.equal(parsed.uText.field.value, 'Bob Smith');
  assert.equal(parsed.uCheck.field.isChecked, true);
  assert.equal(parsed.uRadio.field.isChecked, true);
  assert.deepEqual(parsed.uCombo.field.selectedIndices, [2]);
  assert.equal(parsed.uEditCombo.field.value, 'Architect');
  assert.deepEqual(parsed.uList.field.selectedIndices, [0, 2]);

  assert.equal(parsed.errReadOnly.errorKind, 'readOnly');
  assert.equal(parsed.errPush.errorKind, 'unsupported');
  assert.equal(parsed.errMismatch.errorKind, 'typeMismatch');
  assert.equal(parsed.errRadioClear.errorKind, 'unsupported');

  assert.equal(parsed.reloaded[0].value, 'Bob Smith');
  assert.equal(parsed.reloaded[2].isChecked, true);
  assert.equal(parsed.reloaded[3].isChecked, false);
  assert.equal(parsed.reloaded[4].isChecked, true);
  assert.deepEqual(parsed.reloaded[5].selectedIndices, [2]);
  assert.equal(parsed.reloaded[6].value, 'Architect');
  assert.deepEqual(parsed.reloaded[7].selectedIndices, [0, 2]);
});
