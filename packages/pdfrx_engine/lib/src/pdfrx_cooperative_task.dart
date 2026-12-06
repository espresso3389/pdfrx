/// @docImport 'pdf_document_event.dart';
/// @docImport 'pdfrx.dart';
/// @docImport 'pdfrx_entry_functions.dart';
library;

import 'pdf_document.dart';

/// Scheduling priority of work on the native PDFium worker.
///
/// Each native PDFium backend schedules its work through a worker isolate, so a long run of background work
/// (text extraction, outline parsing, document loading, ...) can delay latency-sensitive work such as rendering the
/// pages currently on screen. The worker keeps one queue per priority and always picks the pending item of the highest
/// priority; items of the same priority run in FIFO order.
enum BackgroundWorkerPriority {
  /// Latency-sensitive work (page rendering, on-demand measurement of visible pages).
  high,

  /// Everything else. This is the default outside [Pdfrx.runAsBackgroundWork].
  normal,

  /// Background work that should wait for everything else; the default inside [Pdfrx.runAsBackgroundWork].
  low,
}

/// A synchronous native task that yields between units of work.
///
/// Instances are created and retained on the worker isolate. Native calls belong in [run] and [dispose], which run on
/// the PDFium worker and participate in the process gate when enabled. Readiness must depend only on resources released by
/// another queued task; the caller's future fails once no queued work can run.
abstract class BackgroundWorkerTask<R> {
  /// Whether this task can acquire its resources or resume its existing work.
  bool get isReady => true;

  /// Canceled tasks are drained first so their resources can be released promptly.
  bool get isCanceled => false;

  /// Runs one synchronous step; returns true when [result] is available.
  bool run();

  /// The completed result, which must be sendable between isolates.
  R get result;

  /// Releases task-owned native resources after completion or failure.
  void dispose();
}

/// Implemented by [PdfrxEntryFunctions] backends that can run a [BackgroundWorkerTask] on their PDFium worker.
///
/// Only the native PDFium backend implements it; check `PdfrxEntryFunctions.instance is PdfrxCooperativeTaskRunner`
/// and fall back to [PdfrxEntryFunctions.compute] or another path elsewhere.
abstract interface class PdfrxCooperativeTaskRunner {
  /// Runs the task created by `createTask(message, nativeDocumentHandle)` on the worker, yielding to other work between
  /// steps.
  ///
  /// [createTask] and [message] are sent to the worker isolate, so they must be sendable: pass a top-level or static
  /// function or a constructor tear-off, not a closure that captures a [PdfDocument]. [createTask] must only construct
  /// Dart state; acquire native resources in the first [BackgroundWorkerTask.run].
  ///
  /// When [document] is given, `nativeDocumentHandle` is its native handle (an `FPDF_DOCUMENT` address), valid until
  /// the task completes because [document] stays open until then; otherwise it is null. A step does not start, and a
  /// canceled task is not drained, while a progressive page render is paused on [document]. Other work, including
  /// renders of [document], may run between steps, so a step must not leave a PDFium operation on the document
  /// unfinished. The handle is borrowed. Do not close it, retain it after completion, or use native handles in
  /// the factory or scheduling getters. A task whose [BackgroundWorkerTask.isReady] stays false keeps [document] open, and its disposal
  /// waiting, until no other queued work can run.
  ///
  /// Without [document], the task waits until no page render of any document is paused, which may take long while
  /// pages keep rendering (for example during scrolling); pass [document] when the task works on one.
  ///
  /// Fonts PDFium cannot find while the task's steps and disposal run, including fonts of other documents the task
  /// opens, are reported to [document] in one [PdfDocumentMissingFontsEvent] without page numbers once the task
  /// completes successfully. Nothing is reported without [document] or when the task fails.
  ///
  /// [priority] defaults to [BackgroundWorkerPriority.low] inside [Pdfrx.runAsBackgroundWork] and
  /// [BackgroundWorkerPriority.normal] elsewhere. Do not await this from inside
  /// [PdfDocument.useNativeDocumentHandle] or [PdfrxEntryFunctions.suspendPdfiumWorkerDuringAction]: the worker is
  /// suspended there, so the call would never complete.
  Future<R> computeCooperativeTask<M, R>(
    BackgroundWorkerTask<R> Function(M message, int? nativeDocumentHandle) createTask,
    M message, {
    PdfDocument? document,
    BackgroundWorkerPriority? priority,
  });
}
