import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_coregraphics/pdfrx_coregraphics.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pdfrx_coregraphics');
  final calls = <MethodCall>[];
  Map<Object?, Object?>? stored;
  PlatformException? error;
  Completer<Object?>? pending;
  late PdfDocument document;

  setUp(() async {
    calls.clear();
    stored = null;
    error = null;
    pending = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args = call.arguments as Map?;
          switch (call.method) {
            case 'openDocument':
              return {
                'handle': 5,
                'pages': [
                  {'width': 600, 'height': 800, 'rotation': 0},
                ],
              };
            case 'addAnnotation':
            case 'updateAnnotation':
            case 'replaceAnnotation':
              if (error != null) throw error!;
              if (pending != null) return pending!.future;
              stored = {...args!['annotation'] as Map, 'index': 0};
              return stored;
            case 'loadAnnotations':
              return [?stored];
            case 'removeAnnotation':
              final removed = args!['index'] == 0 && stored != null;
              if (removed) stored = null;
              return removed;
            case 'encodePdf':
              return Uint8List.fromList([37, 80, 68, 70]);
          }
          return null;
        });
    document = await PdfrxCoreGraphicsEntryFunctions().openFile('fixture.pdf');
  });
  tearDown(() async {
    await document.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  const shape = PdfShapeAnnotation(
    shapeType: PdfShapeAnnotationType.square,
    rect: PdfRect(10, 80, 60, 20),
    color: 0xffff0000,
    interiorColor: 0xff00ff00,
    content: '日本語',
    borderWidth: 3,
  );

  test(
    'CRUD round trips model and emits content changes only on success',
    () async {
      final page = document.pages.single;
      expect(page.supportsAnnotationEditing, isTrue);
      expect(document.hasUnsavedChanges, isFalse);
      final events = <PdfDocumentPageStatusChangedEvent>[];
      final subscription = document.events
          .where((e) => e is PdfDocumentPageStatusChangedEvent)
          .cast<PdfDocumentPageStatusChangedEvent>()
          .listen(events.add);
      addTearDown(subscription.cancel);
      final added = await page.addAnnotation(shape);
      expect(document.hasUnsavedChanges, isTrue);
      expect(added.index, 0);
      expect(added.rect, shape.rect);
      expect((added as PdfShapeAnnotation).interiorColor, shape.interiorColor);
      expect(added.content, shape.content);
      expect(await page.loadAnnotations(), [added]);
      await page.updateAnnotation(0, shape);
      final replaced = await page.replaceAnnotation(
        0,
        PdfFreeTextAnnotation(
          name: 'cg-annot-1',
          rect: shape.rect,
          content: 'Converted',
        ),
      );
      expect(replaced, isA<PdfFreeTextAnnotation>());
      expect(replaced.name, 'cg-annot-1');
      expect(await page.removeAnnotation(-1), isFalse);
      expect(await page.removeAnnotation(0), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(4));
      expect(
        events.every(
          (e) => (e.changes[1]! as PdfPageStatusModified).isContentChanged,
        ),
        isTrue,
      );
      expect(await document.encodePdf(), [37, 80, 68, 70]);
    },
  );

  test(
    'all editable subtypes and metadata round trip the platform codec',
    () async {
      final annotations = <PdfAnnotation>[
        for (final type in PdfTextMarkupType.values.where(
          (t) => t != PdfTextMarkupType.squiggly,
        ))
          PdfTextMarkupAnnotation(
            markupType: type,
            rects: [const PdfRect(20, 50, 80, 30)],
            title: 'author',
          ),
        const PdfTextAnnotation(
          rect: PdfRect(1, 20, 10, 2),
          iconName: 'Comment',
        ),
        PdfFreeTextAnnotation(
          rect: const PdfRect(10, 120, 200, 80),
          content: 'Free text',
          fontSize: 14,
          fontFace: 'Helvetica',
          textColor: 0xff112233,
          interiorColor: 0xfffff2cc,
          borderWidth: 1,
          textAlign: PdfTextAlignment.center,
        ),
        shape,
        PdfInkAnnotation(
          strokes: [
            [const PdfPoint(10, 20), const PdfPoint(40, 50)],
          ],
          borderWidth: 4,
        ),
      ];
      for (final annotation in annotations) {
        final result = await document.pages.single.addAnnotation(annotation);
        expect(result.runtimeType, annotation.runtimeType);
        expect(result.subtype, annotation.subtype);
        expect(result.rect, annotation.rect);
        expect(result.title, annotation.title);
        if (result is PdfInkAnnotation) {
          expect(result.strokes, (annotation as PdfInkAnnotation).strokes);
        }
        if (result is PdfTextMarkupAnnotation) {
          expect(result.rects, (annotation as PdfTextMarkupAnnotation).rects);
        }
      }
      stored = {
        'index': 4,
        'subtype': 'link',
        'rect': [0.0, 10.0, 10.0, 0.0],
      };
      expect(
        (await document.pages.single.loadAnnotations()).single,
        isA<PdfUnknownAnnotation>(),
      );
    },
  );

  test('unsupported edits and platform failures map to API errors', () async {
    final page = document.pages.single;
    await expectLater(
      page.addAnnotation(const PdfUnknownAnnotation()),
      throwsUnsupportedError,
    );
    await expectLater(
      page.addAnnotation(PdfInkAnnotation(strokes: [])),
      throwsArgumentError,
    );
    await expectLater(
      page.addAnnotation(
        PdfTextMarkupAnnotation(
          markupType: PdfTextMarkupType.squiggly,
          rects: [const PdfRect(0, 20, 40, 0)],
        ),
      ),
      throwsUnsupportedError,
    );
    for (final annotation in [
      const PdfTextAnnotation(rect: PdfRect(0, 20, 20, 0), color: 0x80ff0000),
      const PdfTextAnnotation(rect: PdfRect(0, 20, 20, 0), subject: 'subject'),
      const PdfTextAnnotation(
        rect: PdfRect(0, 20, 20, 0),
        creationDate: PdfDateTime('D:20261230'),
      ),
      PdfFreeTextAnnotation(
        rect: const PdfRect(0, 40, 100, 0),
        textColor: 0x80000000,
      ),
      PdfFreeTextAnnotation(
        rect: const PdfRect(0, 40, 100, 0),
        interiorColor: 0x80ffff00,
      ),
    ]) {
      await expectLater(page.addAnnotation(annotation), throwsUnsupportedError);
    }
    await expectLater(
      page.addAnnotation(
        PdfFreeTextAnnotation(rect: const PdfRect(0, 40, 100, 0), fontSize: 0),
      ),
      throwsArgumentError,
    );
    error = PlatformException(code: 'annotation-index', message: 'bad index');
    await expectLater(page.updateAnnotation(4, shape), throwsRangeError);
    error = PlatformException(
      code: 'annotation-argument',
      message: 'subtype mismatch',
    );
    await expectLater(page.updateAnnotation(0, shape), throwsArgumentError);
    await expectLater(
      document.encodePdf(incremental: true),
      throwsUnsupportedError,
    );
    document.pages = [];
    await expectLater(document.encodePdf(), throwsUnsupportedError);
  });

  test('disposal during mutation produces no stale result', () async {
    final page = document.pages.single;
    pending = Completer<Object?>();
    final mutation = page.addAnnotation(shape);
    final expectation = expectLater(mutation, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    await document.dispose();
    pending!.complete({
      'index': 0,
      'subtype': 'square',
      'rect': [10.0, 80.0, 60.0, 20.0],
    });
    await expectation;
    await expectLater(page.loadAnnotations(), throwsStateError);
    await expectLater(document.encodePdf(), throwsStateError);
  });

  test(
    'batchUpdates coalesces multiple annotation edits into one event',
    () async {
      final page = document.pages.single;
      final events = <PdfDocumentPageStatusChangedEvent>[];
      final sub = document.events.listen((event) {
        if (event is PdfDocumentPageStatusChangedEvent) events.add(event);
      });
      await Future<void>.delayed(Duration.zero);
      events.clear();

      await document.batchUpdates(() async {
        await page.addAnnotation(shape);
        await page.addAnnotation(
          const PdfTextAnnotation(
            rect: PdfRect(10, 50, 34, 26),
            content: 'note',
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(events, isEmpty);
      });
      await Future<void>.delayed(Duration.zero);

      expect(events, hasLength(1));
      expect(events.single.changes.keys, [1]);
      final change = events.single.changes[1] as PdfPageStatusModified;
      expect(change.isContentChanged, isTrue);
      expect(change.isTextChanged, isFalse);

      await sub.cancel();
    },
  );
}
