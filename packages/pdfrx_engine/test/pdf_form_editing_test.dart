import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart';
// ignore: implementation_imports
import 'package:pdfrx_engine/src/pdf_page_proxies.dart';
import 'package:test/test.dart';

/// Builds a minimal single-page PDF with an AcroForm containing TextField,
/// read-only TextField, CheckBox, 2-option RadioButton group, ComboBox,
/// editable ComboBox, multi-select ListBox, and PushButton widgets.
Uint8List _buildAcroFormPdf() {
  final objects = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R /AcroForm 15 0 R >>',
    2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 500] /Resources << /Font << /Helv 4 0 R >> >> /Annots [5 0 R 6 0 R 7 0 R 9 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R] >>',
    4: '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    // 5: TextField "fullName"
    5: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (fullName) /TU (Full Name) /V (Alice) /Rect [20 440 200 465] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    // 6: Read-only TextField "locked"
    6: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (locked) /Ff 1 /V (Fixed) /Rect [20 405 200 430] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    // 7: CheckBox "agree"
    7: '<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /Off /AS /Off /Rect [20 370 40 390] /P 3 0 R /AP << /N << /Yes 16 0 R /Off 17 0 R >> >> >>',
    // 8: RadioButton parent "color" (Ff 32768 = Radio)
    8: '<< /FT /Btn /Ff 32768 /T (color) /V /Red /Kids [9 0 R 10 0 R] >>',
    // 9: RadioButton child "Red"
    9: '<< /Type /Annot /Subtype /Widget /Parent 8 0 R /Rect [20 330 40 350] /P 3 0 R /AS /Red /AP << /N << /Red 16 0 R /Off 17 0 R >> >> >>',
    // 10: RadioButton child "Blue"
    10: '<< /Type /Annot /Subtype /Widget /Parent 8 0 R /Rect [60 330 80 350] /P 3 0 R /AS /Off /AP << /N << /Blue 16 0 R /Off 17 0 R >> >> >>',
    // 11: ComboBox "country" (Ff 131072 = Combo)
    11: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (country) /Opt [(Japan) (USA) (Germany)] /V (Japan) /Rect [20 285 200 310] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    // 12: Editable ComboBox "role" (Ff 393216 = Combo + Edit)
    12: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 393216 /T (role) /Opt [(Dev) (PM)] /V (Dev) /Rect [20 245 200 270] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    // 13: Multi-select ListBox "tags" (Ff 2097152 = MultiSelect)
    13: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 2097152 /T (tags) /Opt [(Flutter) (Dart) (PDF)] /Rect [20 160 200 230] /P 3 0 R /DA (/Helv 12 Tf 0 g) >>',
    // 14: PushButton "submit" (Ff 65536 = Pushbutton)
    14: '<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (submit) /Rect [20 120 100 145] /P 3 0 R >>',
    // 15: AcroForm dictionary
    15: '<< /Fields [5 0 R 6 0 R 7 0 R 8 0 R 11 0 R 12 0 R 13 0 R 14 0 R] /NeedAppearances true /DR << /Font << /Helv 4 0 R >> >> /DA (/Helv 12 Tf 0 g) >>',
    // 16 & 17: Minimal appearance XObjects for checkbox/radio
    16: '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 14 >>\nstream\n0 0 20 20 re f\nendstream',
    17: '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 0 >>\nstream\n\nendstream',
  };

  final buf = StringBuffer('%PDF-1.4\n');
  final offsets = <int, int>{};
  final maxObj = objects.keys.reduce((a, b) => a > b ? a : b);
  for (var i = 1; i <= maxObj; i++) {
    offsets[i] = buf.length;
    buf.write('$i 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefOffset = buf.length;
  buf.write('xref\n0 ${maxObj + 1}\n');
  buf.write('0000000000 65535 f \n');
  for (var i = 1; i <= maxObj; i++) {
    buf.write('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
  }
  buf.write('trailer\n<< /Size ${maxObj + 1} /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(buf.toString().codeUnits);
}

Uint8List _buildBlankPdf() {
  final objects = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R >>',
    2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>',
  };
  final buf = StringBuffer('%PDF-1.4\n');
  final offsets = <int, int>{};
  for (var i = 1; i <= 3; i++) {
    offsets[i] = buf.length;
    buf.write('$i 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefOffset = buf.length;
  buf.write('xref\n0 4\n0000000000 65535 f \n');
  for (var i = 1; i <= 3; i++) {
    buf.write('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
  }
  buf.write('trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(buf.toString().codeUnits);
}

void main() {
  setUpAll(() async {
    await pdfrxInitialize();
  });

  final opened = <PdfDocument>[];
  Future<PdfDocument> open(Uint8List bytes) async {
    final doc = await PdfDocument.openData(bytes);
    opened.add(doc);
    return doc;
  }

  tearDown(() async {
    while (opened.isNotEmpty) {
      await opened.removeLast().dispose();
    }
  });

  test('reports PdfFormType.none on blank PDF and PdfFormType.acroForm on AcroForm PDF', () async {
    final blank = await open(_buildBlankPdf());
    expect(blank.formType, PdfFormType.none);
    expect(blank.pages.first.supportsFormEditing, isTrue);
    expect(await blank.pages.first.loadFormFields(), isEmpty);

    final formDoc = await open(_buildAcroFormPdf());
    expect(formDoc.formType, PdfFormType.acroForm);
    final fields = await formDoc.pages.first.loadFormFields();
    expect(fields, hasLength(9));

    final fullName = fields[0] as PdfTextFormField;
    expect(fullName.name, 'fullName');
    expect(fullName.alternateName, 'Full Name');
    expect(fullName.value, 'Alice');
    expect(fullName.isReadOnly, isFalse);

    final locked = fields[1] as PdfTextFormField;
    expect(locked.name, 'locked');
    expect(locked.isReadOnly, isTrue);

    final agree = fields[2] as PdfCheckBoxFormField;
    expect(agree.name, 'agree');
    expect(agree.isChecked, isFalse);
    expect(agree.exportValue, 'Yes');

    final radioRed = fields[3] as PdfRadioButtonFormField;
    final radioBlue = fields[4] as PdfRadioButtonFormField;
    expect(radioRed.name, 'color');
    expect(radioRed.exportValue, 'Red');
    expect(radioRed.isChecked, isTrue);
    expect(radioRed.controlCount, 2);
    expect(radioBlue.name, 'color');
    expect(radioBlue.exportValue, 'Blue');
    expect(radioBlue.isChecked, isFalse);

    final country = fields[5] as PdfComboBoxFormField;
    expect(country.name, 'country');
    expect(country.isEditable, isFalse);
    expect(country.options.map((o) => o.label), ['Japan', 'USA', 'Germany']);
    expect(country.selectedIndices, [0]);

    final role = fields[6] as PdfComboBoxFormField;
    expect(role.name, 'role');
    expect(role.isEditable, isTrue);

    final tags = fields[7] as PdfListBoxFormField;
    expect(tags.name, 'tags');
    expect(tags.isMultiSelect, isTrue);
    expect(tags.options.map((o) => o.label), ['Flutter', 'Dart', 'PDF']);

    expect(fields[8], isA<PdfPushButtonFormField>());
  });

  test('updates all editable form field types, persists via encodePdf, and supports batchUpdates', () async {
    final doc = await open(_buildAcroFormPdf());
    final page = doc.pages.first;
    final initial = await page.loadFormFields();

    final events = <PdfDocumentPageStatusChangedEvent>[];
    final sub = doc.events.listen((e) {
      if (e is PdfDocumentPageStatusChangedEvent) events.add(e);
    });
    await Future<void>.delayed(Duration.zero);
    events.clear();

    await doc.batchUpdates(() async {
      final updatedName = await page.updateFormField((initial[0] as PdfTextFormField).copyWith(value: 'Bob Smith'));
      expect((updatedName as PdfTextFormField).value, 'Bob Smith');

      final updatedAgree = await page.updateFormField((initial[2] as PdfCheckBoxFormField).copyWith(isChecked: true));
      expect((updatedAgree as PdfCheckBoxFormField).isChecked, isTrue);

      final updatedRadio = await page.updateFormField(
        (initial[4] as PdfRadioButtonFormField).copyWith(isChecked: true),
      );
      expect((updatedRadio as PdfRadioButtonFormField).isChecked, isTrue);

      final updatedCountry = await page.updateFormField(
        (initial[5] as PdfComboBoxFormField).copyWith(selectedIndices: const [2]),
      );
      expect((updatedCountry as PdfComboBoxFormField).selectedIndices, [2]);

      final updatedRole = await page.updateFormField(
        (initial[6] as PdfComboBoxFormField).copyWith(selectedIndices: const [], value: 'Architect'),
      );
      expect((updatedRole as PdfComboBoxFormField).value, 'Architect');

      final updatedTags = await page.updateFormField(
        (initial[7] as PdfListBoxFormField).copyWith(selectedIndices: const [0, 2]),
      );
      expect((updatedTags as PdfListBoxFormField).selectedIndices, [0, 2]);
    });

    await Future<void>.delayed(Duration.zero);
    expect(doc.hasUnsavedChanges, isTrue);
    expect(events, hasLength(1));
    final change = events.single.changes[1] as PdfPageStatusModified;
    expect(change.isContentChanged, isTrue);
    expect(change.isTextChanged, isFalse);
    await sub.cancel();

    // Save and reopen to verify all form field edits persist cleanly.
    final savedBytes = await doc.encodePdf();
    final reopened = await open(savedBytes);
    final reloaded = await reopened.pages.first.loadFormFields();
    expect((reloaded[0] as PdfTextFormField).value, 'Bob Smith');
    expect((reloaded[2] as PdfCheckBoxFormField).isChecked, isTrue);
    expect((reloaded[3] as PdfRadioButtonFormField).isChecked, isFalse);
    expect((reloaded[4] as PdfRadioButtonFormField).isChecked, isTrue);
    expect((reloaded[5] as PdfComboBoxFormField).selectedIndices, [2]);
    expect((reloaded[6] as PdfComboBoxFormField).value, 'Architect');
    expect((reloaded[7] as PdfListBoxFormField).selectedIndices, [0, 2]);

    // Check proxy forwarding through PdfPageRenumbered.
    final renumbered = PdfPageRenumbered(reopened.pages.first, pageNumber: 2);
    expect(renumbered.supportsFormEditing, isTrue);
    final cleared = await renumbered.updateFormField((reloaded[2] as PdfCheckBoxFormField).copyWith(isChecked: false));
    expect((cleared as PdfCheckBoxFormField).isChecked, isFalse);
  });

  test('validates errors on read-only, non-editable, mismatched, and out-of-range form fields', () async {
    final doc = await open(_buildAcroFormPdf());
    final page = doc.pages.first;
    final fields = await page.loadFormFields();

    // Read-only text field
    await expectLater(
      page.updateFormField((fields[1] as PdfTextFormField).copyWith(value: 'Hack')),
      throwsUnsupportedError,
    );
    // Push button
    await expectLater(page.updateFormField(fields[8]), throwsUnsupportedError);
    // Out-of-range annotation index
    await expectLater(
      page.updateFormField(const PdfTextFormField(annotationIndex: 99, name: 'x', rect: PdfRect.empty, value: 'v')),
      throwsRangeError,
    );
    // Field type mismatch (passing CheckBox for a TextField index)
    await expectLater(
      page.updateFormField(
        const PdfCheckBoxFormField(annotationIndex: 0, name: 'fullName', rect: PdfRect.empty, isChecked: true),
      ),
      throwsArgumentError,
    );
    // Non-editable combo box with custom text (copyWith(value: ...) clears selectedIndices automatically)
    await expectLater(
      page.updateFormField((fields[5] as PdfComboBoxFormField).copyWith(value: 'Custom')),
      throwsArgumentError,
    );
    // Editable combo box with copyWith(value: ...) only (without explicit selectedIndices)
    final roleCustom = await page.updateFormField((fields[6] as PdfComboBoxFormField).copyWith(value: 'Lead'));
    expect((roleCustom as PdfComboBoxFormField).value, 'Lead');
    // Radio button deselect that PDFium cannot clear throws UnsupportedError instead of silent no-op
    await expectLater(
      page.updateFormField((fields[3] as PdfRadioButtonFormField).copyWith(isChecked: false)),
      throwsUnsupportedError,
    );
    // Option index out of range
    await expectLater(
      page.updateFormField((fields[5] as PdfComboBoxFormField).copyWith(selectedIndices: const [99])),
      throwsRangeError,
    );
  });
}
