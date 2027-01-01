import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx_extras/annotations.dart';

class _FakePdfDocument extends PdfDocument {
  _FakePdfDocument(this._pages) : super(sourceName: 'fake.pdf');

  final List<_FakePdfPage> _pages;

  @override
  List<PdfPage> get pages => _pages;

  @override
  bool get isEncrypted => false;

  @override
  PdfPermissions? get permissions => null;

  @override
  Future<void> dispose() async {}

  @override
  bool isIdenticalDocumentHandle(Object? other) => identical(this, other);

  @override
  Stream<PdfDocumentEvent> get events => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePdfPage extends PdfPage implements PdfPageAnnotationEditor {
  _FakePdfPage({
    required this.pageNumber,
    required this.width,
    required this.height,
    required List<PdfAnnotation> initialAnnotations,
    this.rotation = PdfPageRotation.none,
  }) : _annotations = [for (var i = 0; i < initialAnnotations.length; i++) _withIndex(initialAnnotations[i], i)];

  late _FakePdfDocument _document;
  final List<PdfAnnotation> _annotations;

  @override
  PdfDocument get document => _document;

  @override
  final int pageNumber;

  @override
  final double width;

  @override
  final double height;

  @override
  final PdfPageRotation rotation;

  @override
  bool get isLoaded => true;

  @override
  Future<List<PdfAnnotation>> loadAnnotations() async => [
    for (var i = 0; i < _annotations.length; i++) _withIndex(_annotations[i], i),
  ];

  @override
  Future<PdfAnnotation> addAnnotation(PdfAnnotation annotation) async {
    final stored = _withIndex(annotation, _annotations.length);
    _annotations.add(stored);
    return stored;
  }

  @override
  Future<PdfAnnotation> updateAnnotation(int index, PdfAnnotation annotation) async {
    final stored = _withIndex(annotation, index);
    _annotations[index] = stored;
    return stored;
  }

  @override
  Future<PdfAnnotation> replaceAnnotation(int index, PdfAnnotation annotation) async {
    final stored = _withIndex(annotation, index);
    _annotations[index] = stored;
    return stored;
  }

  @override
  Future<bool> removeAnnotation(int index) async {
    if (index < 0 || index >= _annotations.length) return false;
    _annotations.removeAt(index);
    for (var i = 0; i < _annotations.length; i++) {
      _annotations[i] = _withIndex(_annotations[i], i);
    }
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  static PdfAnnotation _withIndex(PdfAnnotation a, int index) => switch (a) {
    PdfShapeAnnotation() => PdfShapeAnnotation(
      index: index,
      name: a.name,
      shapeType: a.shapeType,
      rect: a.rect,
      color: a.color,
      interiorColor: a.interiorColor,
      borderWidth: a.borderWidth,
      flags: a.flags,
      title: a.title,
      content: a.content,
      subject: a.subject,
    ),
    PdfFreeTextAnnotation() => a.copyWith(index: index),
    PdfTextAnnotation() => PdfTextAnnotation(
      index: index,
      name: a.name,
      rect: a.rect,
      color: a.color,
      flags: a.flags,
      title: a.title,
      content: a.content,
      subject: a.subject,
      iconName: a.iconName,
    ),
    _ => a,
  };
}

_FakePdfDocument _makeDoc(_FakePdfPage page) {
  final doc = _FakePdfDocument([page]);
  page._document = doc;
  return doc;
}

void main() {
  test('unnamed annotations preserve identities across delete, undo, and redo', () async {
    const rectA = PdfRect(10, 100, 60, 50);
    const rectB = PdfRect(200, 300, 260, 240);
    final page = _FakePdfPage(
      pageNumber: 1,
      width: 600,
      height: 800,
      initialAnnotations: const [
        PdfShapeAnnotation(shapeType: PdfShapeAnnotationType.square, rect: rectA, content: 'A'),
        PdfShapeAnnotation(shapeType: PdfShapeAnnotationType.square, rect: rectB, content: 'B'),
      ],
    );
    final doc = _makeDoc(page);
    final controller = AnnotationEditorController()..attachDocument(doc);
    addTearDown(controller.dispose);

    await controller.ensurePageLoaded(1);
    final initial = controller.annotationsForPage(1);
    expect(initial, hasLength(2));
    final idA = initial[0].objectId;
    final idB = initial[1].objectId;
    expect(idA, isNot(idB));

    // Delete A; B must keep idB rather than inheriting idA.
    await controller.deleteObjects(1, {idA});
    final afterDelete = controller.annotationsForPage(1);
    expect(afterDelete, hasLength(1));
    expect(afterDelete.single.objectId, idB);
    expect(afterDelete.single.annotation.rect, rectB);

    // Undo; A must be restored with idA while B keeps idB.
    await controller.undo();
    final afterUndo = controller.annotationsForPage(1);
    expect(afterUndo, hasLength(2));
    expect(controller.findByObjectId(1, idA)?.annotation.rect, rectA);
    expect(controller.findByObjectId(1, idB)?.annotation.rect, rectB);

    // Redo; A must be deleted again while B remains untouched.
    await controller.redo();
    final afterRedo = controller.annotationsForPage(1);
    expect(afterRedo, hasLength(1));
    expect(afterRedo.single.objectId, idB);
    expect(afterRedo.single.annotation.rect, rectB);
  });

  testWidgets('overlay converts rotated page coordinates for hit-testing', (tester) async {
    // Unrotated PDF page is 600x800; rotated 90 deg clockwise -> displayed size 800x600.
    const annotRect = PdfRect(40, 720, 160, 620);
    final page = _FakePdfPage(
      pageNumber: 1,
      width: 800,
      height: 600,
      rotation: PdfPageRotation.clockwise90,
      initialAnnotations: const [
        PdfShapeAnnotation(shapeType: PdfShapeAnnotationType.square, rect: annotRect, interiorColor: 0xFF4CAF50),
      ],
    );
    final doc = _makeDoc(page);
    final controller = AnnotationEditorController()
      ..attachDocument(doc)
      ..setToolbarOpen(true)
      ..setTool(AnnotationTool.objectSelect);
    addTearDown(controller.dispose);
    await controller.ensurePageLoaded(1);
    final id = controller.annotationsForPage(1).single.objectId;

    const pageSize = Size(400, 300);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: pageSize,
              child: AnnotationPageOverlay(
                page: page,
                pageRect: Offset.zero & pageSize,
                controller: controller,
                onEditNoteDialog: (_, _) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Tapping the unrotated naive coordinate should NOT hit the annotation.
    final unrotatedNaiveCenter = Offset(
      (annotRect.left + annotRect.right) / 2 * (pageSize.width / page.width),
      (page.height - (annotRect.top + annotRect.bottom) / 2) * (pageSize.height / page.height),
    );
    await tester.tapAt(unrotatedNaiveCenter);
    await tester.pump();
    expect(controller.selectedObjectIds, isEmpty);

    // Tapping the rotation-aware local center MUST select the annotation.
    final rotatedCenter = annotRect.toRect(page: page, scaledPageSize: pageSize).center;
    await tester.tapAt(rotatedCenter);
    await tester.pump();
    expect(controller.selectedObjectIds, {id});
  });

  testWidgets('multi-selection stays intact on drag and collapses only on tap', (tester) async {
    const rectA = PdfRect(40, 260, 140, 180);
    const rectB = PdfRect(220, 260, 320, 180);
    final page = _FakePdfPage(
      pageNumber: 1,
      width: 400,
      height: 300,
      initialAnnotations: const [
        PdfShapeAnnotation(shapeType: PdfShapeAnnotationType.square, rect: rectA),
        PdfShapeAnnotation(shapeType: PdfShapeAnnotationType.square, rect: rectB),
      ],
    );
    final doc = _makeDoc(page);
    final controller = AnnotationEditorController()
      ..attachDocument(doc)
      ..setToolbarOpen(true)
      ..setTool(AnnotationTool.objectSelect);
    addTearDown(controller.dispose);
    await controller.ensurePageLoaded(1);
    final items = controller.annotationsForPage(1);
    final idA = items[0].objectId;
    final idB = items[1].objectId;
    controller.setSelection(1, {idA, idB});

    const pageSize = Size(400, 300);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: pageSize,
              child: AnnotationPageOverlay(
                page: page,
                pageRect: Offset.zero & pageSize,
                controller: controller,
                onEditNoteDialog: (_, _) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Dragging A while {A, B} are selected must move BOTH A and B.
    final centerA = rectA.toRect(page: page, scaledPageSize: pageSize).center;
    final gesture = await tester.startGesture(centerA);
    await tester.pump();
    await gesture.moveBy(const Offset(30, 20));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(controller.selectedObjectIds, {idA, idB});
    final movedA = controller.findByObjectId(1, idA)!.annotation.rect!;
    final movedB = controller.findByObjectId(1, idB)!.annotation.rect!;
    expect(movedA.left, closeTo(rectA.left + 30, 0.5));
    expect(movedB.left, closeTo(rectB.left + 30, 0.5));

    // A plain tap on A (without dragging) collapses the multi-selection to {idA}.
    final movedCenterA = movedA.toRect(page: page, scaledPageSize: pageSize).center;
    await tester.tapAt(movedCenterA);
    await tester.pump();
    expect(controller.selectedObjectIds, {idA});
  });
}
