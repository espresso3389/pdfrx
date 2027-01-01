import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_coregraphics/pdfrx_coregraphics.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pdfrx_coregraphics');
  final calls = <MethodCall>[];
  late List<Map<String, Object?>> storedFields;
  PlatformException? error;
  late PdfDocument document;

  setUp(() async {
    calls.clear();
    error = null;
    storedFields = [
      {
        'annotationIndex': 0,
        'type': 'textField',
        'name': 'fullName',
        'alternateName': 'Full Name',
        'rect': [20.0, 465.0, 200.0, 440.0],
        'flags': 0,
        'controlIndex': 0,
        'controlCount': 1,
        'value': 'Alice',
      },
      {
        'annotationIndex': 1,
        'type': 'checkBox',
        'name': 'agree',
        'rect': [20.0, 390.0, 40.0, 370.0],
        'flags': 0,
        'controlIndex': 0,
        'controlCount': 1,
        'isChecked': false,
        'exportValue': 'Yes',
      },
      {
        'annotationIndex': 2,
        'type': 'comboBox',
        'name': 'country',
        'rect': [20.0, 310.0, 200.0, 285.0],
        'flags': PdfFormFieldFlags.choiceCombo,
        'controlIndex': 0,
        'controlCount': 1,
        'options': [
          {'index': 0, 'label': 'Japan', 'isSelected': true},
          {'index': 1, 'label': 'USA', 'isSelected': false},
        ],
        'selectedIndices': [0],
        'value': 'Japan',
      },
      {
        'annotationIndex': 3,
        'type': 'pushButton',
        'name': 'submit',
        'rect': [20.0, 145.0, 100.0, 120.0],
        'flags': 1 << 16,
        'controlIndex': 0,
        'controlCount': 1,
      },
    ];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args = call.arguments as Map?;
          switch (call.method) {
            case 'openDocument':
              return {
                'handle': 7,
                'formType': 'acroForm',
                'pages': [
                  {'width': 400, 'height': 500, 'rotation': 0},
                ],
              };
            case 'loadFormFields':
              return storedFields;
            case 'updateFormField':
              if (error != null) throw error!;
              final req = (args!['field'] as Map).cast<String, Object?>();
              final idx = req['annotationIndex'] as int;
              final existing = storedFields.firstWhere(
                (f) => f['annotationIndex'] == idx,
              );
              if (req['type'] == 'textField') {
                existing['value'] = req['value'];
              } else if (req['type'] == 'checkBox') {
                existing['isChecked'] = req['isChecked'];
              } else if (req['type'] == 'comboBox') {
                final sel = (req['selectedIndices'] as List).cast<int>();
                existing['selectedIndices'] = sel;
                final opts = (existing['options'] as List)
                    .cast<Map<String, Object?>>();
                for (final o in opts) {
                  o['isSelected'] = sel.contains(o['index']);
                }
                if (sel.isNotEmpty) {
                  existing['value'] = opts[sel.first]['label'];
                }
              }
              return existing;
          }
          return null;
        });

    document = await PdfrxCoreGraphicsEntryFunctions().openFile('form.pdf');
  });

  tearDown(() async {
    await document.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('reports formType, loads fields, updates values, and emits content change events', () async {
    expect(document.formType, PdfFormType.acroForm);
    final page = document.pages.single;
    expect(page.supportsFormEditing, isTrue);
    expect(document.hasUnsavedChanges, isFalse);

    final fields = await page.loadFormFields();
    expect(fields, hasLength(4));
    expect((fields[0] as PdfTextFormField).value, 'Alice');
    expect((fields[1] as PdfCheckBoxFormField).exportValue, 'Yes');
    expect((fields[2] as PdfComboBoxFormField).selectedIndices, [0]);
    expect(fields[3], isA<PdfPushButtonFormField>());

    final events = <PdfDocumentPageStatusChangedEvent>[];
    final sub = document.events
        .where((e) => e is PdfDocumentPageStatusChangedEvent)
        .cast<PdfDocumentPageStatusChangedEvent>()
        .listen(events.add);
    addTearDown(sub.cancel);

    await document.batchUpdates(() async {
      final updatedText = await page.updateFormField(
        (fields[0] as PdfTextFormField).copyWith(value: 'Bob'),
      );
      expect((updatedText as PdfTextFormField).value, 'Bob');

      final updatedCheck = await page.updateFormField(
        (fields[1] as PdfCheckBoxFormField).copyWith(isChecked: true),
      );
      expect((updatedCheck as PdfCheckBoxFormField).isChecked, isTrue);

      final updatedCombo = await page.updateFormField(
        (fields[2] as PdfComboBoxFormField).copyWith(selectedIndices: [1]),
      );
      expect((updatedCombo as PdfComboBoxFormField).selectedIndices, [1]);
    });

    await Future<void>.delayed(Duration.zero);
    expect(document.hasUnsavedChanges, isTrue);
    expect(events, hasLength(1));
    final change = events.single.changes[1]! as PdfPageStatusModified;
    expect(change.isContentChanged, isTrue);
    expect(change.isTextChanged, isFalse);
  });

  test('validates client-side and platform-side form errors', () async {
    final page = document.pages.single;
    final fields = await page.loadFormFields();

    await expectLater(
      page.updateFormField(fields[3]),
      throwsA(isA<UnsupportedError>()),
    );

    error = PlatformException(code: 'form-readonly', message: 'Read-only');
    await expectLater(
      page.updateFormField(
        (fields[0] as PdfTextFormField).copyWith(value: 'X'),
      ),
      throwsA(isA<UnsupportedError>()),
    );

    error = PlatformException(code: 'form-index', message: 'Out of range');
    await expectLater(
      page.updateFormField(
        (fields[0] as PdfTextFormField).copyWith(value: 'X'),
      ),
      throwsA(isA<RangeError>()),
    );

    error = PlatformException(code: 'form-argument', message: 'Mismatch');
    await expectLater(
      page.updateFormField(
        (fields[0] as PdfTextFormField).copyWith(value: 'X'),
      ),
      throwsA(isA<ArgumentError>()),
    );
  });
}
