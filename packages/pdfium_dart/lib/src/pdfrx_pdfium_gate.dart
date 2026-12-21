import 'dart:ffi';

const _gateAssetId = 'package:pdfium_dart/src/pdfrx_pdfium_gate.dart';

@Native<Void Function()>(
  symbol: 'pdfrx_pdfium_gate_enable',
  assetId: _gateAssetId,
)
external void _enable();

@Native<Int32 Function()>(
  symbol: 'pdfrx_pdfium_gate_is_enabled',
  assetId: _gateAssetId,
)
external int _isEnabled();

@Native<Void Function()>(
  symbol: 'pdfrx_pdfium_gate_acquire',
  assetId: _gateAssetId,
)
external void _acquire();

@Native<Void Function()>(
  symbol: 'pdfrx_pdfium_gate_release',
  assetId: _gateAssetId,
)
external void _release();

@Native<Int32 Function()>(
  symbol: 'pdfrx_pdfium_gate_claim_init',
  assetId: _gateAssetId,
)
external int _claimInit();

@Native<Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>(
  symbol: 'pdfrx_font_trampoline_install',
  assetId: _gateAssetId,
)
external Pointer<Void> _fontTrampolineInstall(
  Pointer<Void> dartFontInfo,
  Pointer<Void> fallbackFontInfo,
);

@Native<Void Function()>(
  symbol: 'pdfrx_font_trampoline_uninstall',
  assetId: _gateAssetId,
)
external void _fontTrampolineUninstall();

@Native<Void Function()>(
  symbol: 'pdfrx_font_trampoline_enter_worker',
  assetId: _gateAssetId,
)
external void _fontTrampolineEnterWorker();

@Native<Void Function()>(
  symbol: 'pdfrx_font_trampoline_leave_worker',
  assetId: _gateAssetId,
)
external void _fontTrampolineLeaveWorker();

/// Process-wide native coordinator for PDFium.
///
/// Each Flutter engine has its own Dart isolates, but this library's statics
/// live in a single loaded module per OS process. Enable it from every engine
/// before initializing PDFium when using `desktop_multi_window`.
abstract final class PdfiumProcessGate {
  /// Turns on process-wide locking. Throws if the native gate library is missing.
  static void enable() {
    try {
      _enable();
    } on ArgumentError catch (error) {
      throw StateError(
        'The process-wide PDFium gate is enabled but the pdfrx_pdfium_gate '
        'native asset is missing: $error',
      );
    }
  }

  /// True when the native gate asset can be resolved in this isolate.
  static bool get isNativeAvailable {
    try {
      _isEnabled();
      return true;
    } on ArgumentError {
      return false;
    }
  }

  /// Waits until no other engine is inside a PDFium call.
  static void acquire() => _acquire();

  /// Allows another engine to enter PDFium.
  static void release() => _release();

  /// Caller must hold [acquire]. True for the first claim in this process.
  static bool claimInit() => _claimInit() != 0;
}

/// Native C trampoline for PDFium's `FPDF_SYSFONTINFO` callbacks.
///
/// Routes font callbacks invoked on the active background worker thread to
/// `pdfrx`'s `NativeCallable.isolateLocal` font mapper, and safely falls back
/// to PDFium's default C++ `FPDF_SYSFONTINFO` on all other threads/isolates
/// (such as inside `suspendPdfiumWorkerDuringAction` or
/// `PdfDocument.useNativeDocumentHandle`).
abstract final class PdfiumFontTrampoline {
  /// Installs the native trampoline wrapping [dartFontInfo] with optional
  /// [fallbackFontInfo] (from `FPDF_GetDefaultSystemFontInfo`), returning the
  /// `FPDF_SYSFONTINFO*` pointer to pass to `FPDF_SetSystemFontInfo`.
  static Pointer<Void> install({
    required Pointer<Void> dartFontInfo,
    Pointer<Void>? fallbackFontInfo,
  }) => _fontTrampolineInstall(dartFontInfo, fallbackFontInfo ?? nullptr);

  /// Clears trampoline pointers and drains any deferred Dart font deletions.
  static void uninstall() => _fontTrampolineUninstall();

  /// Marks the current OS thread as the active background worker thread.
  static void enterWorker() => _fontTrampolineEnterWorker();

  /// Unmarks the current OS thread as the active background worker thread.
  static void leaveWorker() => _fontTrampolineLeaveWorker();
}
