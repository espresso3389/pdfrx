import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as bindings;
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:pdfrx_engine/src/native/pdfium.dart' as native;
import 'package:pdfrx_engine/src/native/pdfrx_pdfium.dart' show activePdfiumRendersForTesting;
import 'package:pdfrx_engine/src/native/worker.dart' show BackgroundWorker;
import 'package:test/test.dart';

import 'utils.dart';

void main() {
  setUp(() => pdfrxInitialize(tmpPath: tmpRoot.path));

  PdfrxCooperativeTaskRunner runner() => PdfrxEntryFunctions.instance as PdfrxCooperativeTaskRunner;

  Future<void> waitUntilRenderPaused() async {
    // Renders are low priority, so each high-priority probe runs before the render starts or between its slices.
    for (var i = 0; i < 100; i++) {
      final active = await BackgroundWorker.compute(
        (_) => activePdfiumRendersForTesting.count,
        null,
        priority: BackgroundWorkerPriority.high,
      );
      if (active == 1) return;
    }
    fail('the render did not pause');
  }

  test('a task never runs between slices of a paused render on its document', () async {
    final document = await PdfDocument.openData(buildBlankPdf(1, contentPathSegments: 12000));
    addTearDown(document.dispose);
    final rendering = document.pages.first.render(width: 1200, height: 1800, priority: PdfPageRenderPriority.low);
    await waitUntilRenderPaused();
    final activeRenders = await runner().computeCooperativeTask(
      _ActiveRenderProbe.new,
      3,
      document: document,
      priority: BackgroundWorkerPriority.high,
    );
    expect(activeRenders, [0, 0, 0]);
    final image = await rendering;
    expect(image, isNotNull);
    image?.dispose();
  });

  test('a task without a document waits for every paused render', () async {
    final document = await PdfDocument.openData(buildBlankPdf(1, contentPathSegments: 12000));
    addTearDown(document.dispose);
    final rendering = document.pages.first.render(width: 1200, height: 1800, priority: PdfPageRenderPriority.low);
    await waitUntilRenderPaused();
    expect(await runner().computeCooperativeTask(_ActiveRenderProbe.new, 1, priority: BackgroundWorkerPriority.high), [
      0,
    ]);
    (await rendering)?.dispose();
  });

  test('a paused render of another document does not hold the task', () async {
    final rendered = await PdfDocument.openData(buildBlankPdf(1, contentPathSegments: 12000));
    final other = await PdfDocument.openData(buildBlankPdf(1));
    addTearDown(rendered.dispose);
    addTearDown(other.dispose);
    final rendering = rendered.pages.first.render(width: 1200, height: 1800, priority: PdfPageRenderPriority.low);
    await waitUntilRenderPaused();
    expect(
      await runner().computeCooperativeTask(
        _ActiveRenderProbe.new,
        1,
        document: other,
        priority: BackgroundWorkerPriority.high,
      ),
      [1],
    );
    (await rendering)?.dispose();
  });

  test('priority orders queued tasks', () async {
    late Future<int> low;
    late Future<int> high;
    await BackgroundWorker.suspendDuringAction(() {
      low = runner().computeCooperativeTask(_OrderProbe.new, null, priority: BackgroundWorkerPriority.low);
      high = runner().computeCooperativeTask(_OrderProbe.new, null, priority: BackgroundWorkerPriority.high);
    });
    expect(await high, lessThan(await low));
  });

  test('a task that never becomes ready fails and the next task still runs', () async {
    await expectLater(
      runner().computeCooperativeTask(_NeverReadyTask.new, null),
      throwsA(isA<Exception>().having((e) => e.toString(), 'error', contains('runnable resource owner'))),
    );
    expect(await runner().computeCooperativeTask(_ActiveRenderProbe.new, 1), [0]);
  });

  test('the task receives the native handle of its document', () async {
    final document = await PdfDocument.openData(buildBlankPdf(3));
    addTearDown(document.dispose);
    expect(await runner().computeCooperativeTask(_PageCountProbe.new, null, document: document), 3);
    expect(await runner().computeCooperativeTask(_PageCountProbe.new, null), -1);
  });

  test('disposing the document waits for a task that is waiting for a paused render', () async {
    final document = await PdfDocument.openData(buildBlankPdf(1, contentPathSegments: 12000));
    final rendering = document.pages.first.render(width: 1200, height: 1800, priority: PdfPageRenderPriority.low);
    await waitUntilRenderPaused();
    final task = runner().computeCooperativeTask(
      _ActiveRenderProbe.new,
      2,
      document: document,
      priority: BackgroundWorkerPriority.high,
    );
    var disposed = false;
    final disposing = document.dispose().then((_) => disposed = true);
    expect(await task, [0, 0]);
    (await rendering)?.dispose();
    await disposing.timeout(const Duration(seconds: 10));
    expect(disposed, isTrue);
  });

  test('the document stays open until a queued task completes', () async {
    final document = await PdfDocument.openData(buildBlankPdf(2));
    final order = <String>[];
    late Future<void> task;
    late Future<void> disposing;
    await BackgroundWorker.suspendDuringAction(() {
      task = runner()
          .computeCooperativeTask(_PageCountProbe.new, null, document: document, priority: BackgroundWorkerPriority.low)
          .then((count) => order.add('task: $count'));
      disposing = document.dispose().then((_) => order.add('disposed'));
    });
    await Future.wait([task, disposing]);
    expect(order, ['task: 2', 'disposed']);
  });

  test('a task canceled while waiting for a paused render is drained after the render', () async {
    final document = await PdfDocument.openData(buildBlankPdf(1, contentPathSegments: 12000));
    addTearDown(document.dispose);
    final canceled = calloc<Bool>();
    addTearDown(() => calloc.free(canceled));
    final rendering = document.pages.first.render(width: 1200, height: 1800, priority: PdfPageRenderPriority.low);
    await waitUntilRenderPaused();
    final task = runner().computeCooperativeTask(
      _CancelableProbe.new,
      canceled.address,
      document: document,
      priority: BackgroundWorkerPriority.high,
    );
    canceled.value = true;
    expect(await task, (canceled: true, activeRenders: 0));
    (await rendering)?.dispose();
  });

  test('a document from another backend is rejected', () async {
    expect(
      () => runner().computeCooperativeTask(_ActiveRenderProbe.new, 1, document: _ForeignDocument()),
      throwsArgumentError,
    );
  });
}

/// Records how many progressive renders are active at each of its [steps].
class _ActiveRenderProbe extends BackgroundWorkerTask<List<int>> {
  _ActiveRenderProbe(this.steps, int? _);
  final int steps;
  final _seen = <int>[];

  @override
  bool run() {
    _seen.add(activePdfiumRendersForTesting.count);
    return _seen.length >= steps;
  }

  @override
  List<int> get result => _seen;

  @override
  void dispose() {}
}

class _OrderProbe extends BackgroundWorkerTask<int> {
  _OrderProbe(Object? _, int? _);
  static var _counter = 0;
  late int _order;

  @override
  bool run() {
    _order = ++_counter;
    return true;
  }

  @override
  int get result => _order;

  @override
  void dispose() {}
}

class _NeverReadyTask extends BackgroundWorkerTask<int> {
  _NeverReadyTask(Object? _, int? _);

  @override
  bool get isReady => false;

  @override
  bool run() => throw StateError('must not run');

  @override
  int get result => 0;

  @override
  void dispose() {}
}

class _PageCountProbe extends BackgroundWorkerTask<int> {
  _PageCountProbe(Object? _, this.handle);
  final int? handle;
  var _count = -1;

  @override
  bool run() {
    if (handle != null) _count = native.pdfium.FPDF_GetPageCount(bindings.FPDF_DOCUMENT.fromAddress(handle!));
    return true;
  }

  @override
  int get result => _count;

  @override
  void dispose() {}
}

/// Reports whether it was canceled and how many renders were active when it ran.
class _CancelableProbe extends BackgroundWorkerTask<({bool canceled, int activeRenders})> {
  _CancelableProbe(this.cancelAddress, int? _);
  final int cancelAddress;
  late ({bool canceled, int activeRenders}) _result;

  @override
  bool get isCanceled => Pointer<Bool>.fromAddress(cancelAddress).value;

  @override
  bool run() {
    _result = (canceled: isCanceled, activeRenders: activePdfiumRendersForTesting.count);
    return true;
  }

  @override
  ({bool canceled, int activeRenders}) get result => _result;

  @override
  void dispose() {}
}

class _ForeignDocument implements PdfDocument {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
