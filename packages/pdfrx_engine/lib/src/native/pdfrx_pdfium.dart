// ignore_for_file: public_member_api_docs, sort_constructors_first
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium_bindings;
import 'package:rxdart/rxdart.dart';
import 'package:synchronized/extension.dart';

import '../font_environment.dart';
import '../pdf_annotation.dart';
import '../pdf_annotation_editor.dart';
import '../pdf_dark_mode_tone_curve.dart';
import '../pdf_datetime.dart';
import '../pdf_dest.dart';
import '../pdf_document.dart';
import '../pdf_document_event.dart';
import '../pdf_document_save.dart';
import '../pdf_exception.dart';
import '../pdf_font_query.dart';
import '../pdf_hebrew_text_normalizer.dart';
import '../pdf_image.dart';
import '../pdf_link.dart';
import '../pdf_outline_node.dart';
import '../pdf_page.dart';
import '../pdf_page_image_object.dart';
import '../pdf_page_proxies.dart';
import '../pdf_page_status_change.dart';
import '../pdf_permissions.dart';
import '../pdf_point.dart';
import '../pdf_rect.dart';
import '../pdf_structure.dart';
import '../pdf_text.dart';
import '../pdf_text_formatter.dart';
import '../pdfrx.dart';
import '../pdfrx_cooperative_task.dart';
import '../pdfrx_entry_functions.dart';
import '../utils/shuffle_in_place.dart';
import 'pdf_file_cache.dart';
import 'pdf_font_source.dart';
import 'pdfium.dart';
import 'pdfium_file_access.dart';
import 'pdfium_file_write.dart';
import 'worker.dart';
import 'resource_lifetime.dart';

part 'pdfium_structure.dart';

String? _fontCachePath;
List<String> _fontPaths = const [];

bool _initialized = false;
final _initSync = Object();

/// Whether PDFium has been initialized on the caller's isolate.
@visibleForTesting
bool get isPdfiumInitialized => _initialized;

@visibleForTesting
({int bytes, int count}) get activePdfiumRendersForTesting =>
    (bytes: _PdfiumRenderTask._activeBytes, count: _PdfiumRenderTask._activePages.length);

/// Initializes PDFium library.
Future<void> _init() async {
  if (_initialized) return;
  await _initSync.synchronized(() async {
    if (_initialized) return;
    if (Pdfrx.useProcessWidePdfiumGate) {
      pdfium_bindings.PdfiumProcessGate.enable();
    }
    await BackgroundWorker.compute((params) {
      // First Flutter engine in the process owns FPDF_InitLibrary.
      if (!Pdfrx.useProcessWidePdfiumGate || pdfium_bindings.PdfiumProcessGate.claimInit()) {
        pdfium.FPDF_InitLibrary();
      }
    }, null);
    // Set on this isolate, not inside the worker callback: top-level variables are per-isolate.
    _initialized = true;
  });

  if (!Pdfrx.useProcessWidePdfiumGate) {
    await _installFontMapper();
  }
}

Future<void> _deinit() async {
  // Never FPDF_DestroyLibrary when the process-wide gate is on: a pop-out
  // engine dying must not tear down PDFium still used by the main window.
  await BackgroundWorker.stop(
    beforeStop: Pdfrx.useProcessWidePdfiumGate
        ? null
        : () {
            pdfium.FPDF_DestroyLibrary();
            if (_usingFontTrampoline) {
              pdfium_bindings.PdfiumFontTrampoline.uninstall();
              _usingFontTrampoline = false;
            }
            if (_defaultSystemFontInfo != null && _defaultSystemFontInfo != nullptr) {
              pdfium.FPDF_FreeDefaultSystemFontInfo(_defaultSystemFontInfo!);
              _defaultSystemFontInfo = null;
            }
            _fontMapper?.dispose();
            _fontMapper = null;
          },
  );
  _initialized = false;
}

_PdfFontMapper? _fontMapper;
Pointer<pdfium_bindings.FPDF_SYSFONTINFO>? _defaultSystemFontInfo;
bool _usingFontTrampoline = false;

/// Install the system font info in PDFium.
Future<void> _installFontMapper() async {
  await _computeWithIdlePdfium((params) {
    if (_fontMapper != null) {
      return;
    }
    final fontMapper = _PdfFontMapper()..install();
    fontMapper.addFontFiles(fontCachePath: params.fontCachePath, fontPaths: params.fontPaths);
    _fontMapper = fontMapper;

    // PDFium keeps this pointer. Wrap the Dart mapper in the native C trampoline
    // when available so font lookups from non-worker isolates (e.g. inside
    // suspendPdfiumWorkerDuringAction or PdfDocument.useNativeDocumentHandle)
    // fall back to PDFium's default C++ system font info instead of aborting
    // the Dart VM on an isolate-local callback.
    if (pdfium_bindings.PdfiumProcessGate.isNativeAvailable) {
      final fallback = pdfium.FPDF_GetDefaultSystemFontInfo();
      _defaultSystemFontInfo = fallback;
      final trampoline = pdfium_bindings.PdfiumFontTrampoline.install(
        dartFontInfo: fontMapper.sysFontInfo.cast(),
        fallbackFontInfo: fallback.cast(),
      );
      _usingFontTrampoline = true;
      pdfium.FPDF_SetSystemFontInfo(trampoline.cast());
    } else {
      pdfium.FPDF_SetSystemFontInfo(fontMapper.sysFontInfo);
    }
  }, (fontCachePath: _fontCachePath, fontPaths: _fontPaths));
}

/// Reload font files into the current mapper without reinstalling PDFium callbacks.
Future<void> _reloadFontFiles() async {
  await _computeWithIdlePdfium((params) {
    _fontMapper?.addFontFiles(fontCachePath: params.fontCachePath, fontPaths: params.fontPaths);
  }, (fontCachePath: _fontCachePath, fontPaths: _fontPaths));
}

// Only the synchronous PDFium call currently running on this isolate owns this scope.
// Cooperative render tasks restore it between slices, so reports cannot cross documents.
_MissingFonts? _activeMissingFonts;

class _MissingFonts {
  _MissingFonts({this.documentAddress});
  final int? documentAddress;
  int? pageNumber;
  final _fonts = <int?, Map<(String, int, bool, PdfFontCharset, int), PdfFontQuery>>{};

  void add(PdfFontQuery query) {
    (_fonts[pageNumber] ??= {})[(query.face, query.weight, query.isItalic, query.charset, query.pitchFamily)] = query;
  }

  void addAll(_MissingFonts other) {
    for (final entry in other._fonts.entries) {
      (_fonts[entry.key] ??= {}).addAll(entry.value);
    }
  }

  bool get isEmpty => _fonts.isEmpty;

  List<PdfFontQuery> get fonts => List.unmodifiable({for (final fonts in _fonts.values) ...fonts}.values);

  Map<int, List<PdfFontQuery>> get fontsByPage => Map.unmodifiable({
    for (final entry in _fonts.entries)
      if (entry.key != null) entry.key!: List<PdfFontQuery>.unmodifiable(entry.value.values),
  });

  R run<R>(R Function() callback) {
    final previous = _activeMissingFonts;
    _activeMissingFonts = this;
    try {
      return callback();
    } finally {
      _activeMissingFonts = previous;
    }
  }
}

class _WithMissingFonts<R> {
  _WithMissingFonts(this.value, this.missingFonts);
  final R value;
  final _MissingFonts missingFonts;
}

_WithMissingFonts<R> _captureMissingFonts<R>(R Function() callback, {int? documentAddress}) {
  final fonts = _MissingFonts(documentAddress: documentAddress);
  return _WithMissingFonts(fonts.run(callback), fonts);
}

pdfium_bindings.FPDF_PAGE _loadPageForFontReport(pdfium_bindings.FPDF_DOCUMENT document, int pageIndex) {
  _activeMissingFonts?.pageNumber = _activeMissingFonts?.documentAddress == document.address ? pageIndex + 1 : null;
  return pdfium.FPDF_LoadPage(document, pageIndex);
}

class _PdfFontMapper {
  _PdfFontMapper() {
    _sysFontInfo.ref.version = 2;
  }

  final Pointer<pdfium_bindings.FPDF_SYSFONTINFO> _sysFontInfo = calloc<pdfium_bindings.FPDF_SYSFONTINFO>();

  Pointer<pdfium_bindings.FPDF_SYSFONTINFO> get sysFontInfo => _sysFontInfo;

  final _cachedFonts = <String, _CachedFont>{};
  final _mappedFonts = <int, _CachedFont>{};
  final _aliases = <String, String>{};
  final _sources = PdfFontSourceCache();
  var _nextMappedFontHandle = 1;

  late final NativeCallable<
    Pointer<Void> Function(
      Pointer<pdfium_bindings.FPDF_SYSFONTINFO>,
      Int,
      pdfium_bindings.FPDF_BOOL,
      Int,
      Int,
      Pointer<Char>,
      Pointer<pdfium_bindings.FPDF_BOOL>,
    )
  >
  _mapFont;
  late final NativeCallable<
    UnsignedLong Function(
      Pointer<pdfium_bindings.FPDF_SYSFONTINFO>,
      Pointer<Void>,
      UnsignedInt,
      Pointer<UnsignedChar>,
      UnsignedLong,
    )
  >
  _getFontData;
  late final NativeCallable<
    UnsignedLong Function(Pointer<pdfium_bindings.FPDF_SYSFONTINFO>, Pointer<Void>, Pointer<Char>, UnsignedLong)
  >
  _getFaceName;
  late final NativeCallable<Int Function(Pointer<pdfium_bindings.FPDF_SYSFONTINFO>, Pointer<Void>)> _getFontCharset;
  late final NativeCallable<Void Function(Pointer<pdfium_bindings.FPDF_SYSFONTINFO>, Pointer<Void>)> _deleteFont;

  void install() {
    _mapFont =
        NativeCallable<
          Pointer<Void> Function(
            Pointer<pdfium_bindings.FPDF_SYSFONTINFO>,
            Int,
            pdfium_bindings.FPDF_BOOL,
            Int,
            Int,
            Pointer<Char>,
            Pointer<pdfium_bindings.FPDF_BOOL>,
          )
        >.isolateLocal(_mapFontCallback);
    _getFontData =
        NativeCallable<
          UnsignedLong Function(
            Pointer<pdfium_bindings.FPDF_SYSFONTINFO>,
            Pointer<Void>,
            UnsignedInt,
            Pointer<UnsignedChar>,
            UnsignedLong,
          )
        >.isolateLocal(_getFontDataCallback, exceptionalReturn: 0);
    _getFaceName =
        NativeCallable<
          UnsignedLong Function(Pointer<pdfium_bindings.FPDF_SYSFONTINFO>, Pointer<Void>, Pointer<Char>, UnsignedLong)
        >.isolateLocal(_getFaceNameCallback, exceptionalReturn: 0);
    _getFontCharset =
        NativeCallable<Int Function(Pointer<pdfium_bindings.FPDF_SYSFONTINFO>, Pointer<Void>)>.isolateLocal(
          _getFontCharsetCallback,
          exceptionalReturn: 1,
        );
    _deleteFont = NativeCallable<Void Function(Pointer<pdfium_bindings.FPDF_SYSFONTINFO>, Pointer<Void>)>.isolateLocal(
      _deleteFontCallback,
    );

    _sysFontInfo.ref.MapFont = _mapFont.nativeFunction;
    _sysFontInfo.ref.GetFontData = _getFontData.nativeFunction;
    _sysFontInfo.ref.GetFaceName = _getFaceName.nativeFunction;
    _sysFontInfo.ref.GetFontCharset = _getFontCharset.nativeFunction;
    _sysFontInfo.ref.DeleteFont = _deleteFont.nativeFunction;
  }

  void dispose() {
    _mappedFonts.clear();
    _mapFont.close();
    _getFontData.close();
    _getFaceName.close();
    _getFontCharset.close();
    _deleteFont.close();
    calloc.free(_sysFontInfo);
  }

  void addFontFiles({required String? fontCachePath, required List<String> fontPaths}) {
    _sources.prune();
    final cachePath = fontCachePath;
    if (cachePath != null) {
      _addFontFilesFromDirectory(Directory(cachePath), decodeFaceFromFileName: true);
    }
    for (final path in fontPaths) {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.directory) {
        _addFontFilesFromDirectory(Directory(path), decodeFaceFromFileName: false);
      } else if (type == FileSystemEntityType.file) {
        _addFontFile(File(path), decodeFaceFromFileName: false);
      }
    }
  }

  void _addFontFilesFromDirectory(Directory directory, {required bool decodeFaceFromFileName}) {
    if (!directory.existsSync()) {
      return;
    }
    for (final entity in directory.listSync(recursive: true, followLinks: false)) {
      if (entity is File && _isFontFile(entity.path)) {
        _addFontFile(entity, decodeFaceFromFileName: decodeFaceFromFileName);
      }
    }
  }

  bool _isFontFile(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.ttf') || lower.endsWith('.otf') || lower.endsWith('.ttc') || lower.endsWith('.otc');
  }

  void _addFontFile(File file, {required bool decodeFaceFromFileName}) {
    final source = _sources.fromFile(file);
    if (source == null) return;
    final fontNames = source.fontNames;
    final resolvedFace = fontNames.isEmpty ? null : fontNames.first;
    final faceFromFileName = decodeFaceFromFileName ? _decodeFontCacheFileName(file) : null;
    if (faceFromFileName != null) {
      _addCachedFont(_CachedFont(face: faceFromFileName, resolvedFace: resolvedFace, source: source, charset: null));
    }
    for (final fontName in fontNames) {
      _addCachedFont(_CachedFont(face: fontName, resolvedFace: fontName, source: source, charset: null));
    }
  }

  String? _decodeFontCacheFileName(File file) {
    final fileName = file.uri.pathSegments.last;
    final dotIndex = fileName.lastIndexOf('.');
    final encodedName = dotIndex < 0 ? fileName : fileName.substring(0, dotIndex);
    try {
      return utf8.decode(base64Decode(encodedName));
    } catch (_) {
      return null;
    }
  }

  void addFontData({required String face, required Uint8List data, String? resolvedFace}) {
    final font = _CachedFont(face: face, resolvedFace: resolvedFace, source: _sources.fromData(data), charset: null);
    _addCachedFont(font);
  }

  void addFontFile({required String face, required String filePath, String? resolvedFace}) {
    // Register the existing file directly. This path is used for platform
    // fonts, so unlike addFontData it must not write a copy into the app cache.
    final file = File(filePath);
    final source = _sources.fromFile(file);
    if (source == null) return;
    final fontNames = source.fontNames;
    final resolvedFontFace = resolvedFace ?? (fontNames.isEmpty ? null : fontNames.first);
    _addCachedFont(_CachedFont(face: face, resolvedFace: resolvedFontFace, source: source, charset: null));
    for (final fontName in fontNames) {
      _addCachedFont(_CachedFont(face: fontName, resolvedFace: fontName, source: source, charset: null));
    }
  }

  void _addCachedFont(_CachedFont font) {
    final previous = _cachedFonts[font.face];
    if (previous?.face == font.face && previous?.source == font.source && previous?.resolvedFace == font.resolvedFace) {
      font = previous!;
    }
    _cachedFonts[font.face] = font;
    _aliases.remove(font.face);
    final resolvedFace = font.resolvedFace;
    if (resolvedFace != null && resolvedFace != font.face) {
      _aliases[font.face] = resolvedFace;
      _cachedFonts[resolvedFace] = font;
    }
  }

  void clear() {
    _cachedFonts.clear();
    _aliases.clear();
  }

  static final _fontNamesToIgnore = {'Symbol', 'ZapfDingbats'};

  Pointer<Void> _mapFontCallback(
    Pointer<pdfium_bindings.FPDF_SYSFONTINFO> sysFontInfo,
    int weight,
    int italic,
    int charset,
    int pitchFamily,
    Pointer<Char> face,
    Pointer<pdfium_bindings.FPDF_BOOL> bExact,
  ) {
    final faceName = face.cast<Utf8>().toDartString();
    final cachedFont = _cachedFonts[faceName] ?? _cachedFonts[_aliases[faceName]];
    if (cachedFont != null) {
      cachedFont.charset ??= charset;
      if (bExact.address != 0) {
        bExact.value = 1;
      }
      return _createMappedFontHandle(cachedFont);
    }

    if (!_fontNamesToIgnore.contains(faceName)) {
      _activeMissingFonts?.add(
        PdfFontQuery(
          face: faceName,
          weight: weight,
          isItalic: italic != 0,
          charset: PdfFontCharset.fromPdfiumCharsetId(charset),
          pitchFamily: pitchFamily,
        ),
      );
    }
    return nullptr;
  }

  int _getFontDataCallback(
    Pointer<pdfium_bindings.FPDF_SYSFONTINFO> sysFontInfo,
    Pointer<Void> hFont,
    int table,
    Pointer<UnsignedChar> buffer,
    int bufSize,
  ) {
    final font = _mappedFonts[hFont.address];
    if (font == null) {
      return 0;
    }
    final data = table == 0 ? font.data : font.getTableData(table);
    if (data == null) {
      return 0;
    }
    if (buffer.address == 0 || bufSize < data.length) {
      return data.length;
    }
    buffer.cast<Uint8>().asTypedList(data.length).setAll(0, data);
    return data.length;
  }

  int _getFaceNameCallback(
    Pointer<pdfium_bindings.FPDF_SYSFONTINFO> sysFontInfo,
    Pointer<Void> hFont,
    Pointer<Char> buffer,
    int bufSize,
  ) {
    final font = _mappedFonts[hFont.address];
    if (font == null) {
      return 0;
    }
    final nameBytes = utf8.encode(font.resolvedFace ?? font.face);
    final length = nameBytes.length + 1;
    if (buffer.address == 0 || bufSize < length) {
      return length;
    }
    final bytes = buffer.cast<Uint8>().asTypedList(length);
    bytes.setAll(0, nameBytes);
    bytes[nameBytes.length] = 0;
    return length;
  }

  int _getFontCharsetCallback(Pointer<pdfium_bindings.FPDF_SYSFONTINFO> sysFontInfo, Pointer<Void> hFont) {
    final font = _mappedFonts[hFont.address];
    if (font == null) {
      return PdfFontCharset.default_.pdfiumCharsetId;
    }
    return font.charset ?? PdfFontCharset.default_.pdfiumCharsetId;
  }

  void _deleteFontCallback(Pointer<pdfium_bindings.FPDF_SYSFONTINFO> sysFontInfo, Pointer<Void> hFont) {
    final font = _mappedFonts.remove(hFont.address);
    if (font == null) {
      return;
    }
  }

  Pointer<Void> _createMappedFontHandle(_CachedFont font) {
    final handle = _nextMappedFontHandle++;
    _mappedFonts[handle] = font;
    return Pointer<Void>.fromAddress(handle);
  }
}

class _CachedFont {
  _CachedFont({required this.face, required this.source, required this.charset, this.resolvedFace});

  final String face;
  final String? resolvedFace;
  final PdfFontSource source;
  int? charset;

  Uint8List get data => source.fullData;

  Uint8List? getTableData(int table) {
    return source.getTableData(table);
  }
}

/// Result of a PDFium document load attempt executed on the [BackgroundWorker] isolate.
///
/// `doc` is the address of the loaded `FPDF_DOCUMENT` (0 on failure) and `error` is the `FPDF_GetLastError` value
/// captured right after a failed load (0 on success).
typedef _PdfLoadResult = ({int doc, int error, _MissingFonts missingFonts});

/// Maximum number of times [_pdfLoadResult] runs a failing load to obtain a meaningful error code.
const _maxPdfLoadAttemptsForErrorCode = 3;

/// Runs the PDFium [load] function and captures its outcome as a [_PdfLoadResult].
///
/// PDFium keeps the last error in thread-local storage (Win32 `GetLastError` on Windows), so `FPDF_GetLastError`
/// must be called on the same isolate (OS thread) right after the failed load; reading it from the caller isolate
/// yields an unrelated value. This function therefore has to run inside the [BackgroundWorker] callback.
///
/// Even on the same thread, the Dart VM's FFI transition between the two calls may invoke Win32 APIs (for example
/// TLS access) that reset the thread's last-error to 0. Since 0 (`FPDF_ERR_SUCCESS`) is never a valid outcome of a
/// failed load, the load is simply retried a few times until a meaningful code is obtained.
_PdfLoadResult _pdfLoadResult(pdfium_bindings.FPDF_DOCUMENT Function() load) {
  final fonts = _MissingFonts();
  return fonts.run(() {
    for (var attempt = 0; attempt < _maxPdfLoadAttemptsForErrorCode; attempt++) {
      final doc = load();
      if (doc != nullptr) return (doc: doc.address, error: pdfium_bindings.FPDF_ERR_SUCCESS, missingFonts: fonts);
      final error = pdfium.FPDF_GetLastError();
      if (error != pdfium_bindings.FPDF_ERR_SUCCESS) return (doc: 0, error: error, missingFonts: fonts);
    }
    return (doc: 0, error: pdfium_bindings.FPDF_ERR_UNKNOWN, missingFonts: fonts);
  });
}

class PdfrxEntryFunctionsImpl implements PdfrxEntryFunctions, PdfrxCooperativeTaskRunner {
  PdfrxEntryFunctionsImpl();

  @override
  Future<void> init() => _init();

  @override
  Future<T> suspendPdfiumWorkerDuringAction<T>(FutureOr<T> Function() action) async {
    return await BackgroundWorker.suspendDuringAction(action);
  }

  @override
  Future<R> compute<M, R>(FutureOr<R> Function(M message) callback, M message) async {
    return await BackgroundWorker.compute(callback, message);
  }

  @override
  Future<R> computeCooperativeTask<M, R>(
    BackgroundWorkerTask<R> Function(M message, int? nativeDocumentHandle) createTask,
    M message, {
    PdfDocument? document,
    BackgroundWorkerPriority? priority,
  }) async {
    final pdfiumDocument = switch (document) {
      null => null,
      final _PdfDocumentPdfium document => document,
      _ => throw ArgumentError.value(document, 'document', 'Not a PDFium document'),
    };
    Future<R> compute() async {
      final result = await BackgroundWorker.computeTask(
        (params) => _CooperativeTask(params.createTask(params.message, params.document), params.document),
        (createTask: createTask, message: message, document: pdfiumDocument?.document.address),
        priority: priority,
      );
      pdfiumDocument?._notifyMissingFonts(result.missingFonts);
      return result.value;
    }

    return pdfiumDocument == null ? compute() : pdfiumDocument._lifetime.use(compute);
  }

  @override
  Future<void> stopBackgroundWorker() => changeFontEnvironment(_deinit);

  @override
  Future<PdfDocument> openAsset(
    String name, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async {
    if (Pdfrx.loadAsset == null) {
      throw StateError('Pdfrx.loadAsset is not set. Please set it to load assets.');
    }
    final asset = await Pdfrx.loadAsset!(name);
    return await _openData(
      asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
      'asset:$name',
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: useProgressiveLoading,
      maxSizeToCacheOnMemory: null,
      onDispose: null,
    );
  }

  @override
  Future<PdfDocument> openData(
    Uint8List data, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    String? sourceName,
    bool allowDataOwnershipTransfer = false, // just ignored
    bool useProgressiveLoading = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) => _openData(
    data,
    sourceName ?? _sourceNameFromData(data),
    passwordProvider: passwordProvider,
    firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
    useProgressiveLoading: useProgressiveLoading,
    maxSizeToCacheOnMemory: maxSizeToCacheOnMemory,
    onDispose: onDispose,
  );

  /// Generates a pseudo-unique source name for the given data using its SHA-256 hash.
  ///
  /// This may be sometimes slow for large data, so it's better to provide a meaningful source name when possible.
  static String _sourceNameFromData(Uint8List data) {
    return 'data%${sha256.convert(data)}';
  }

  @override
  Future<PdfDocument> openFile(
    String filePath, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async {
    await _init();
    return _openByFunc(
      (password) async => BackgroundWorker.computeWithArena(
        (arena, params) => _pdfLoadResult(
          () => pdfium.FPDF_LoadDocument(params.filePath.toUtf8(arena), params.password?.toUtf8(arena) ?? nullptr),
        ),
        (filePath: filePath, password: password),
      ),
      sourceName: 'file%$filePath',
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: useProgressiveLoading,
    );
  }

  Future<PdfDocument> _openData(
    Uint8List data,
    String sourceName, {
    required PdfPasswordProvider? passwordProvider,
    required bool firstAttemptByEmptyPassword,
    required bool useProgressiveLoading,
    required int? maxSizeToCacheOnMemory,
    required void Function()? onDispose,
  }) {
    return openCustom(
      read: (buffer, position, size) {
        if (position + size > data.length) {
          size = data.length - position;
          if (size < 0) return -1;
        }
        buffer.setRange(0, size, data, position);
        return size;
      },
      fileSize: data.length,
      sourceName: sourceName,
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: useProgressiveLoading,
      maxSizeToCacheOnMemory: maxSizeToCacheOnMemory,
      onDispose: onDispose,
    );
  }

  @override
  Future<PdfDocument> openCustom({
    required FutureOr<int> Function(Uint8List buffer, int position, int size) read,
    required int fileSize,
    required String sourceName,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) async {
    RangeError.checkNotNegative(fileSize, 'fileSize');
    await _init();

    maxSizeToCacheOnMemory ??= 1024 * 1024; // the default is 1MB

    // If the file size is smaller than the specified size, load the file on memory
    if (fileSize <= maxSizeToCacheOnMemory) {
      final buffer = malloc<Uint8>(fileSize);
      var documentOwnsBuffer = false;
      try {
        final readSize = await read(buffer.asTypedList(fileSize), 0, fileSize);
        if (readSize != fileSize) {
          throw PdfException('Failed to read PDF source: expected $fileSize bytes, received $readSize.');
        }
        return await _openByFunc(
          (password) async {
            final result = await BackgroundWorker.computeWithArena(
              (arena, params) => _pdfLoadResult(
                () => pdfium.FPDF_LoadMemDocument(
                  Pointer<Void>.fromAddress(params.buffer),
                  params.fileSize,
                  params.password?.toUtf8(arena) ?? nullptr,
                ),
              ),
              (buffer: buffer.address, fileSize: fileSize, password: password),
            );
            // Once PDFium opens the document, its initialization/close path owns the backing storage.
            documentOwnsBuffer = result.doc != 0;
            return result;
          },
          sourceName: sourceName,
          passwordProvider: passwordProvider,
          firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
          useProgressiveLoading: useProgressiveLoading,
          disposeCallback: () {
            try {
              onDispose?.call();
            } finally {
              malloc.free(buffer);
            }
          },
        );
      } catch (e) {
        if (!documentOwnsBuffer) malloc.free(buffer);
        rethrow;
      }
    }

    // Otherwise, load the file on demand
    final fa = await PdfiumFileAccess.create(fileSize, read);
    var documentOwnsFileAccess = false;
    try {
      return await _openByFunc(
        (password) async {
          final result = await BackgroundWorker.computeWithArena(
            (arena, params) => _pdfLoadResult(
              () => pdfium.FPDF_LoadCustomDocument(
                Pointer<pdfium_bindings.FPDF_FILEACCESS>.fromAddress(params.fileAccess),
                params.password?.toUtf8(arena) ?? nullptr,
              ),
            ),
            (fileAccess: fa.fileAccess, password: password),
          );
          documentOwnsFileAccess = result.doc != 0;
          return result;
        },
        sourceName: sourceName,
        passwordProvider: passwordProvider,
        firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
        useProgressiveLoading: useProgressiveLoading,
        disposeCallback: () {
          try {
            onDispose?.call();
          } finally {
            fa.dispose();
          }
        },
      );
    } catch (e) {
      if (!documentOwnsFileAccess) fa.dispose();
      rethrow;
    }
  }

  @override
  Future<PdfDocument> openUri(
    Uri uri, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    PdfDownloadProgressCallback? progressCallback,
    bool preferRangeAccess = false,
    Map<String, String>? headers,
    bool withCredentials = false,
    Duration? timeout,
  }) => pdfDocumentFromUri(
    uri,
    passwordProvider: passwordProvider,
    firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
    useProgressiveLoading: useProgressiveLoading,
    progressCallback: progressCallback,
    useRangeAccess: preferRangeAccess,
    headers: headers,
    timeout: timeout,
    entryFunctions: this,
  );

  /// Opens a document by repeatedly calling [openPdfDocument] until it succeeds or a non-password error occurs.
  ///
  /// [openPdfDocument] must run the PDFium load function on the [BackgroundWorker] isolate and return the
  /// [_PdfLoadResult] captured there (see [_pdfLoadResult]); the error code is only meaningful on that isolate.
  static Future<PdfDocument> _openByFunc(
    FutureOr<_PdfLoadResult> Function(String? password) openPdfDocument, {
    required String sourceName,
    required PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    void Function()? disposeCallback,
  }) async {
    for (var i = 0; ; i++) {
      final String? password;
      if (firstAttemptByEmptyPassword && i == 0) {
        password = null;
      } else {
        password = await passwordProvider?.call();
        if (password == null) {
          throw const PdfPasswordException('No password supplied by PasswordProvider.');
        }
      }
      final result = await openPdfDocument(password);
      if (result.doc != 0) {
        return _PdfDocumentPdfium.fromPdfDocument(
          pdfium_bindings.FPDF_DOCUMENT.fromAddress(result.doc),
          initialMissingFonts: result.missingFonts,
          sourceName: sourceName,
          useProgressiveLoading: useProgressiveLoading,
          disposeCallback: disposeCallback,
        );
      }
      if (result.error == pdfium_bindings.FPDF_ERR_PASSWORD) {
        // Missing or wrong password; ask the password provider on the next iteration.
        continue;
      }
      throw PdfException('Failed to load PDF document ${_getPdfiumErrorString(result.error)}.', result.error);
    }
  }

  @override
  Future<PdfDocument> createNew({required String sourceName}) async {
    await _init();
    final doc = await BackgroundWorker.compute((params) {
      return pdfium.FPDF_CreateNewDocument().address;
    }, null);
    return _PdfDocumentPdfium.fromPdfDocument(
      pdfium_bindings.FPDF_DOCUMENT.fromAddress(doc),
      sourceName: sourceName,
      useProgressiveLoading: false,
      disposeCallback: null,
    );
  }

  @override
  Future<PdfDocument> createFromJpegData(
    Uint8List jpegData, {
    required double width,
    required double height,
    required String sourceName,
  }) async {
    await _init();
    final dataBuffer = malloc<Uint8>(jpegData.length);
    try {
      dataBuffer.asTypedList(jpegData.length).setAll(0, jpegData);
      final doc = await BackgroundWorker.computeWithArena(
        (arena, params) {
          final document = pdfium.FPDF_CreateNewDocument();
          final newPage = pdfium.FPDFPage_New(document, 0, params.width, params.height);
          final newPages = arena<pdfium_bindings.FPDF_PAGE>();
          newPages.value = newPage;

          final imageObj = pdfium.FPDFPageObj_NewImageObj(document);

          final fa = _FileAccess.fromDataBuffer(Pointer<Void>.fromAddress(dataBuffer.address), jpegData.length);
          pdfium.FPDFImageObj_LoadJpegFileInline(newPages, 1, imageObj, fa.fileAccess);
          fa.dispose();

          pdfium.FPDFImageObj_SetMatrix(imageObj, params.width, 0, 0, params.height, 0, 0);
          pdfium.FPDFPage_InsertObject(newPage, imageObj); // image is now owned by the page

          pdfium.FPDFPage_GenerateContent(newPage);
          pdfium.FPDF_ClosePage(newPage);
          return document.address;
        },
        (
          dataBuffer: dataBuffer.address,
          dataLength: jpegData.length,
          width: width,
          height: height,
          sourceName: sourceName,
        ),
      );
      return await _PdfDocumentPdfium.fromPdfDocument(
        pdfium_bindings.FPDF_DOCUMENT.fromAddress(doc),
        sourceName: sourceName,
        useProgressiveLoading: false,
        disposeCallback: null,
      );
    } finally {
      malloc.free(dataBuffer);
    }
  }

  /// Formats a PDFium error code (a `FPDF_ERR_*` value) for use in exception messages.
  static String _getPdfiumErrorString(int error) {
    final errStr = _errorMappings[error];
    if (errStr != null) {
      return '($errStr: $error)';
    }
    return '(FPDF_GetLastError=$error)';
  }

  static final _errorMappings = {
    0: 'FPDF_ERR_SUCCESS',
    1: 'FPDF_ERR_UNKNOWN',
    2: 'FPDF_ERR_FILE',
    3: 'FPDF_ERR_FORMAT',
    4: 'FPDF_ERR_PASSWORD',
    5: 'FPDF_ERR_SECURITY',
    6: 'FPDF_ERR_PAGE',
    7: 'FPDF_ERR_XFALOAD',
    8: 'FPDF_ERR_XFALAYOUT',
  };

  @override
  Future<void> configureFontEnvironment({String? fontCachePath, List<String> fontPaths = const []}) =>
      changeFontEnvironment(() async {
        _fontCachePath = fontCachePath;
        _fontPaths = List.unmodifiable(fontPaths);
        if (_initialized) {
          await _reloadFontFiles();
        } else {
          await _init();
        }
      });

  @override
  Future<void> reloadFonts() async {
    await _reloadFontFiles();
  }

  @override
  Future<void> addFontData({required String face, required Uint8List data, String? resolvedFace}) async {
    final fontCachePath = _fontCachePath;
    File? file;
    if (fontCachePath != null) {
      await Directory(fontCachePath).create(recursive: true);
      final name = base64Encode(utf8.encode(face));
      file = File('$fontCachePath/$name.ttf');
      await file.writeAsBytes(data);
    }
    await _computeWithIdlePdfium((params) {
      _fontMapper?.addFontData(face: params.face, data: params.data, resolvedFace: params.resolvedFace);
    }, (face: face, data: data, resolvedFace: resolvedFace));
  }

  @override
  Future<void> addFontFile({required String face, required String filePath, String? resolvedFace}) async {
    await _computeWithIdlePdfium((params) {
      _fontMapper?.addFontFile(face: params.face, filePath: params.filePath, resolvedFace: params.resolvedFace);
    }, (face: face, filePath: filePath, resolvedFace: resolvedFace));
  }

  @override
  Future<void> clearAllFontData() => changeFontEnvironment(() async {
    final fontCachePath = _fontCachePath;
    if (fontCachePath != null) {
      try {
        await Directory(fontCachePath).delete(recursive: true);
      } catch (e) {
        // ignored
      }
    }
    await _computeWithIdlePdfium((params) {
      _fontMapper?.clear();
    }, null);
  });

  @override
  PdfrxBackendType get backendType => PdfrxBackendType.pdfium;
}

extension _FpdfUtf8StringExt on String {
  Pointer<Char> toUtf8(Arena arena) => Pointer.fromAddress(toNativeUtf8(allocator: arena).address);
}

typedef _PageMeasurement = ({int pageIndex, double width, double height, int rotation, double bbLeft, double bbBottom});
typedef _PageMeasurements = ({List<_PageMeasurement> pages, int totalPageCount});

class _PdfDocumentPdfium extends PdfDocument implements PdfPageMetadataLoader, PdfDocumentStreamingSaver {
  final pdfium_bindings.FPDF_DOCUMENT document;
  final void Function()? disposeCallback;
  final int securityHandlerRevision;
  final pdfium_bindings.FPDF_FORMHANDLE formHandle;
  final Pointer<pdfium_bindings.FPDF_FORMFILLINFO> formInfo;
  bool get isDisposed => _lifetime.isClosing;
  bool _documentLoadCompleteNotified = false;
  // Opening a document can produce both a load-complete event and a missing-font event before callers can subscribe.
  // Retain both so late subscribers do not have to race document creation.
  final subject = ReplaySubject<PdfDocumentEvent>(maxSize: 2);
  _MissingFonts? _openingMissingFonts = _MissingFonts();

  @override
  bool get isEncrypted => securityHandlerRevision != -1;
  @override
  final PdfPermissions? permissions;

  @override
  Stream<PdfDocumentEvent> get events => subject.stream;

  _PdfDocumentPdfium._(
    this.document, {
    required super.sourceName,
    required this.securityHandlerRevision,
    required this.permissions,
    required this.formHandle,
    required this.formInfo,
    this.disposeCallback,
  });

  static Future<PdfDocument> fromPdfDocument(
    pdfium_bindings.FPDF_DOCUMENT doc, {
    required String sourceName,
    required bool useProgressiveLoading,
    required void Function()? disposeCallback,
    _MissingFonts? initialMissingFonts,
  }) async {
    if (doc == nullptr) {
      throw const PdfException('Failed to load PDF document.');
    }
    _PdfDocumentPdfium? pdfDoc;
    var formHandleAddress = 0;
    var formInfoAddress = 0;
    try {
      final captured = await BackgroundWorker.computeWithArena(
        (arena, docAddress) => _captureMissingFonts(() {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(docAddress);
          Pointer<pdfium_bindings.FPDF_FORMFILLINFO> formInfo = nullptr;
          pdfium_bindings.FPDF_FORMHANDLE formHandle = nullptr;
          try {
            final permissions = pdfium.FPDF_GetDocPermissions(doc);
            final securityHandlerRevision = pdfium.FPDF_GetSecurityHandlerRevision(doc);

            formInfo = calloc<pdfium_bindings.FPDF_FORMFILLINFO>();
            formInfo.ref.version = 1;
            formHandle = pdfium.FPDFDOC_InitFormFillEnvironment(doc, formInfo);
            return (
              permissions: permissions,
              securityHandlerRevision: securityHandlerRevision,
              formHandle: formHandle.address,
              formInfo: formInfo.address,
            );
          } catch (e) {
            try {
              if (formHandle != nullptr) pdfium.FPDFDOC_ExitFormFillEnvironment(formHandle);
            } finally {
              calloc.free(formInfo);
            }
            rethrow;
          }
        }),
        doc.address,
      );
      final result = captured.value;
      formHandleAddress = result.formHandle;
      formInfoAddress = result.formInfo;

      pdfDoc = _PdfDocumentPdfium._(
        doc,
        sourceName: sourceName,
        securityHandlerRevision: result.securityHandlerRevision,
        permissions: result.securityHandlerRevision != -1
            ? PdfPermissions(result.permissions, result.securityHandlerRevision)
            : null,
        formHandle: pdfium_bindings.FPDF_FORMHANDLE.fromAddress(result.formHandle),
        formInfo: Pointer<pdfium_bindings.FPDF_FORMFILLINFO>.fromAddress(result.formInfo),
        disposeCallback: disposeCallback,
      );

      pdfDoc._openingMissingFonts!.addAll(captured.missingFonts);
      if (initialMissingFonts != null) pdfDoc._openingMissingFonts!.addAll(initialMissingFonts);

      if (useProgressiveLoading) {
        pdfDoc._pages = await pdfDoc._measureFirstPage();
      } else {
        pdfDoc._pages = List.unmodifiable(await pdfDoc._measureAllPagesInChunks());
        pdfDoc._notifyDocumentLoadComplete();
      }
      pdfDoc._nativePageCount = pdfDoc._pages.length;
      // Aggregate all opening chunks into one replayable event without scheduling a global drain job.
      final openingFonts = pdfDoc._openingMissingFonts!;
      pdfDoc._openingMissingFonts = null;
      pdfDoc._notifyMissingFonts(openingFonts);
      return pdfDoc;
    } catch (e) {
      try {
        if (pdfDoc != null) {
          await pdfDoc.dispose();
        } else {
          // Initialization can fail before there is a Dart document to own the native handle.
          await BackgroundWorker.compute(_closeNativeDocument, (
            document: doc.address,
            formHandle: formHandleAddress,
            formInfo: formInfoAddress,
          ));
          disposeCallback?.call();
        }
      } catch (cleanupError, cleanupStack) {
        // Report cleanup failures without replacing the error that prevented the document from opening.
        developer.log(
          'Failed to dispose PDF after initialization failure.',
          name: 'pdfrx',
          error: cleanupError,
          stackTrace: cleanupStack,
        );
      }
      rethrow;
    }
  }

  void _notifyMissingFonts(_MissingFonts fonts) {
    if (isDisposed || fonts.isEmpty) return;
    final opening = _openingMissingFonts;
    if (opening != null) {
      opening.addAll(fonts);
      return;
    }
    subject.add(
      PdfDocumentMissingFontsEvent(
        this,
        fonts.fonts,
        // Native indices do not identify logical slots while pages have unapplied reorder/import/duplicate edits.
        missingFontsByPage: _hasPageEdits ? const {} : fonts.fontsByPage,
      ),
    );
  }

  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
    int? startPageNumber,
  }) async {
    _progressiveLoadCount++;
    try {
      await _loadPagesProgressively(
        onPageLoadProgress: onPageLoadProgress,
        data: data,
        loadUnitDuration: loadUnitDuration,
        startPageNumber: startPageNumber,
      );
    } finally {
      if (--_progressiveLoadCount == 0) {
        _progressiveMeasurements.clear();
        _progressiveNativePageCount = null;
      }
    }
  }

  /// Keeps each caller's progress callbacks, ordering, and cancellation independent of other consumers.
  Future<void> _loadPagesProgressively<T>({
    required Duration loadUnitDuration,
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    int? startPageNumber,
  }) async {
    var pageSnapshot = _pages;
    var pageOrder = _pageIndicesOrderedFrom(pageSnapshot.length, startPageNumber).iterator;
    var nativePageCount = pageSnapshot.length;
    final pending = <int>[];
    final measured = <int, PdfPage>{};

    void rebaseIfPagesChanged() {
      final current = _pages;
      if (identical(pageSnapshot, current)) return;
      measured.removeWhere((index, _) => index >= current.length || !identical(current[index], pageSnapshot[index]));
      pageSnapshot = current;
      pageOrder = _pageIndicesOrderedFrom(current.length, startPageNumber).iterator;
      nativePageCount = current.length;
      pending.clear();
    }

    for (;;) {
      if (isDisposed) return;
      rebaseIfPagesChanged();

      // Spend the loadUnitDuration budget as a series of short worker tasks rather than one long one. All PDFium
      // calls share a single worker, so a page render queued while pages are being measured would otherwise wait
      // for the whole slice; between chunks the worker drains its queue and renders get through. The measured pages
      // are accumulated locally and published once per budget, so the event cadence is the same as with one task.
      final budget = Stopwatch()..start();
      var dispatched = false;
      do {
        final remaining = loadUnitDuration - budget.elapsed;
        final chunkTimeout = remaining < _measurementChunkDuration ? remaining : _measurementChunkDuration;
        // An elapsed budget still makes progress. Keep the worker message bounded even for very large documents.
        final limit = chunkTimeout <= Duration.zero ? 1 : _measurementChunkPageLimit;
        while (pending.length < limit && pageOrder.moveNext()) {
          final index = pageOrder.current;
          if (index < nativePageCount && !pageSnapshot[index].isLoaded && !measured.containsKey(index)) {
            pending.add(index);
          }
        }
        if (pending.isEmpty) break;
        final measuringSnapshot = pageSnapshot;
        final loaded = await _measurePagesProgressively(
          pageSnapshot: measuringSnapshot,
          pageIndicesToLoad: pending.length <= limit ? pending : pending.sublist(0, limit),
          timeout: chunkTimeout.isNegative ? Duration.zero : chunkTimeout,
        );
        dispatched = true;
        if (isDisposed) return;
        rebaseIfPagesChanged();
        if (identical(measuringSnapshot, pageSnapshot)) nativePageCount = loaded.totalPageCount;
        for (final data in loaded.pages) {
          final index = data.pageIndex;
          // A concurrent reload or page edit may already have replaced this placeholder.
          if (index < pageSnapshot.length && identical(pageSnapshot[index], measuringSnapshot[index])) {
            measured[index] = _measuredPage(data, measured[index - 1] ?? _sizeSourceFor(pageSnapshot, index));
          }
        }
        pending.removeWhere((index) => index >= nativePageCount || measured.containsKey(index));
      } while (budget.elapsed < loadUnitDuration);

      if (!dispatched) {
        if (pageSnapshot.every((page) => page.isLoaded)) _notifyDocumentLoadComplete();
        return;
      }

      if (measured.isNotEmpty) {
        final pages = [...pageSnapshot];
        final changes = <int, PdfPageStatusChange>{};
        for (final index in measured.keys.toList()..sort()) {
          final page = measured[index]!;
          pages[index] = page;
          changes[index + 1] = PdfPageStatusChange.modified(
            page: page,
            isContentChanged: !_samePageSource(pageSnapshot[index], page),
          );
        }
        _publishPages(UnmodifiableListView(pages), changes);
        pageSnapshot = _pages;
        measured.clear();
      }

      if (onPageLoadProgress != null) {
        final loadedPageCount = pageSnapshot.where((page) => page.isLoaded).length;
        final result = await onPageLoadProgress(loadedPageCount, pageSnapshot.length, data);
        if (result == false) {
          if (_pages.every((page) => page.isLoaded)) {
            _notifyDocumentLoadComplete();
          }
          // If the callback returns false, stop loading pages
          return;
        }
      }
    }
  }

  int _progressiveLoadCount = 0;
  int? _progressiveNativePageCount;
  Future<_PageMeasurements>? _progressiveMeasurement;
  final _progressiveMeasurements = Map<PdfPage, _PageMeasurement>.identity();

  /// Shares in-flight and not-yet-published measurements of the same immutable page placeholder.
  ///
  /// Measurement is serialized, but callers do not await each other's progress callbacks. Completed measurements
  /// remain available until published, so a second caller cannot remeasure a page hidden by a longer load budget.
  Future<_PageMeasurements> _measurePagesProgressively({
    required List<PdfPage> pageSnapshot,
    required List<int> pageIndicesToLoad,
    required Duration timeout,
  }) async {
    final timer = Stopwatch()..start();
    for (;;) {
      if (isDisposed) return (pages: const <_PageMeasurement>[], totalPageCount: _pages.length);
      final cached = <_PageMeasurement>[];
      final remaining = <int>[];
      for (final index in pageIndicesToLoad) {
        if (index >= _pages.length || !identical(_pages[index], pageSnapshot[index])) continue;
        final measurement = _progressiveMeasurements[pageSnapshot[index]];
        if (measurement != null) {
          cached.add(measurement);
        } else if (index < (_progressiveNativePageCount ?? pageSnapshot.length)) {
          remaining.add(index);
        }
      }
      if (cached.isNotEmpty || remaining.isEmpty) {
        return (pages: cached, totalPageCount: _progressiveNativePageCount ?? _pages.length);
      }

      final active = _progressiveMeasurement;
      if (active != null) {
        await active;
        continue;
      }

      final remainingTime = timeout - timer.elapsed;
      late final Future<_PageMeasurements> measurement;
      measurement =
          _measurePages(pageIndicesToLoad: remaining, timeout: remainingTime.isNegative ? Duration.zero : remainingTime)
              .then((loaded) {
                if (!isDisposed) {
                  _progressiveNativePageCount = loaded.totalPageCount;
                  for (final result in loaded.pages) {
                    final index = result.pageIndex;
                    if (index < _pages.length && identical(_pages[index], pageSnapshot[index])) {
                      _progressiveMeasurements[pageSnapshot[index]] = result;
                    }
                  }
                }
                return loaded;
              })
              .whenComplete(() {
                if (identical(_progressiveMeasurement, measurement)) _progressiveMeasurement = null;
              });
      _progressiveMeasurement = measurement;
      return await measurement;
    }
  }

  /// Maximum duration of a single page-measurement task sent to the worker by [loadPagesProgressively],
  /// [reloadPages], and a non-progressive open.
  ///
  /// About two pages on a typical desktop: small enough that a render queued behind it waits roughly one page's
  /// worth of measurement, large enough that the per-task worker round-trip stays negligible.
  static const _measurementChunkDuration = Duration(milliseconds: 20);

  /// Bounds the number of candidate indices copied to the isolate per progressive measurement task.
  static const _measurementChunkPageLimit = 1024;

  void _notifyDocumentLoadComplete() {
    if (!isDisposed && !_documentLoadCompleteNotified) {
      _documentLoadCompleteNotified = true;
      subject.add(PdfDocumentLoadCompleteEvent(this));
    }
  }

  /// Visits each page index in order of distance from [startPageNumber] (1-based).
  ///
  /// The order alternates after and before the start page (start, start+1, start-1, start+2, start-2, ...). When
  /// [startPageNumber] is null, the order starts from the first page. Out-of-range values are clamped.
  static Iterable<int> _pageIndicesOrderedFrom(int pageCount, int? startPageNumber) sync* {
    if (pageCount == 0) return;
    final startIndex = ((startPageNumber ?? 1) - 1).clamp(0, pageCount - 1);
    yield startIndex;
    for (var distance = 1; startIndex + distance < pageCount || startIndex - distance >= 0; distance++) {
      if (startIndex + distance < pageCount) yield startIndex + distance;
      if (startIndex - distance >= 0) yield startIndex - distance;
    }
  }

  /// Measures every page in page order, as a series of short worker tasks so that work for other documents (renders
  /// in particular) can run in between.
  Future<List<PdfPage>> _measureAllPagesInChunks() async {
    final pages = <PdfPage>[];
    for (;;) {
      final results = await _measurePages(firstPageIndex: pages.length, timeout: _measurementChunkDuration);
      for (final data in results.pages) {
        pages.add(_measuredPage(data, _sizeSourceFor(pages, data.pageIndex)));
      }
      if (pages.length >= results.totalPageCount) return pages;
    }
  }

  /// Measures the first page and uses its dimensions as placeholders for a progressive open.
  Future<List<PdfPage>> _measureFirstPage() async {
    final results = await _measurePages(maxPageCountToLoadAdditionally: 1);
    if (results.pages.isEmpty) return const [];
    final first = _measuredPage(results.pages.single, null);
    return List.unmodifiable([
      first,
      for (var pageNumber = 2; pageNumber <= results.totalPageCount; pageNumber++)
        _PdfPagePdfium._(
          document: this,
          pageNumber: pageNumber,
          width: first.width,
          height: first.height,
          rotation: first.rotation,
          bbLeft: 0,
          bbBottom: 0,
          isLoaded: false,
        ),
    ]);
  }

  /// Measures pages on the worker in [pageIndicesToLoad] order, skipping indices outside the document.
  /// When that list is null, measures in document order from [firstPageIndex] onward.
  Future<_PageMeasurements> _measurePages({
    List<int>? pageIndicesToLoad,
    int firstPageIndex = 0,
    int? maxPageCountToLoadAdditionally,
    Duration? timeout,
    BackgroundWorkerPriority? priority,
  }) {
    return _computeWithArena(
      (arena, params) {
        final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.docAddress);
        final pageCount = pdfium.FPDF_GetPageCount(doc);
        final indices =
            params.pageIndicesToLoad ??
            Iterable<int>.generate(max(pageCount - params.firstPageIndex, 0), (i) => params.firstPageIndex + i);
        final t = params.timeoutUs != null ? (Stopwatch()..start()) : null;
        final pages = <_PageMeasurement>[];
        for (final i in indices) {
          if (i < 0 || i >= pageCount) continue;
          final page = _loadPageForFontReport(doc, i);
          try {
            final rect = arena<pdfium_bindings.FS_RECTF>();
            pdfium.FPDF_GetPageBoundingBox(page, rect);
            pages.add((
              pageIndex: i,
              width: pdfium.FPDF_GetPageWidthF(page),
              height: pdfium.FPDF_GetPageHeightF(page),
              // FPDF_LoadPage returns NULL for a broken page; FPDFPage_GetRotation(NULL) is -1.
              rotation: page == nullptr ? 0 : pdfium.FPDFPage_GetRotation(page),
              bbLeft: rect.ref.left.toDouble(),
              bbBottom: rect.ref.bottom.toDouble(),
            ));
          } finally {
            pdfium.FPDF_ClosePage(page);
          }
          if (params.maxPageCountToLoadAdditionally != null && pages.length >= params.maxPageCountToLoadAdditionally!) {
            break;
          }
          // The timeout is checked after measuring a page, so every task measures at least one page even when the
          // timeout is zero or already expired; the chunked measurement loops rely on this to guarantee progress.
          if (t != null && t.elapsedMicroseconds > params.timeoutUs!) {
            break;
          }
        }
        return (pages: pages, totalPageCount: pageCount);
      },
      (
        docAddress: document.address,
        pageIndicesToLoad: pageIndicesToLoad,
        firstPageIndex: firstPageIndex,
        maxPageCountToLoadAdditionally: maxPageCountToLoadAdditionally,
        timeoutUs: timeout?.inMicroseconds,
      ),
      priority: priority,
    );
  }

  /// Creates a measured page from the worker's measurement of it.
  ///
  /// A page PDFium cannot load (e.g. a /Kids entry that is not a page) measures as 0x0; it takes the size of
  /// [sizeSource] (or US Letter) so that the document still opens and layout never sees an empty page.
  _PdfPagePdfium _measuredPage(
    ({int pageIndex, double width, double height, int rotation, double bbLeft, double bbBottom}) data,
    PdfPage? sizeSource,
  ) {
    final hasSize = data.width > 0 && data.height > 0;
    return _PdfPagePdfium._(
      document: this,
      pageNumber: data.pageIndex + 1,
      width: hasSize ? data.width : sizeSource?.width ?? 612,
      height: hasSize ? data.height : sizeSource?.height ?? 792,
      rotation: PdfPageRotation.values[data.rotation],
      bbLeft: data.bbLeft,
      bbBottom: data.bbBottom,
      isLoaded: true,
    );
  }

  /// The page before [pageIndex] in [pages], or the last page when [pages] does not reach it yet.
  static PdfPage? _sizeSourceFor(List<PdfPage> pages, int pageIndex) {
    if (pages.isEmpty || pageIndex == 0) return null;
    return pages[min(max(pageIndex - 1, 0), pages.length - 1)];
  }

  final _reloadSync = Object();
  var _pageListRevision = 0;
  var _nativePageCount = 0;
  var _hasPageEdits = false;
  // A native page number can start referring to different content as soon as assembly begins.
  var _assemblyRevision = 0;

  /// Measures logical slots against their original PDFium document and page number.
  Future<void> _measureEditedPages(List<int> requested) async {
    final snapshot = _pages;
    final revision = _pageListRevision;
    final replacements = <int, PdfPage>{};
    final measured = Map<_PdfPagePdfium, PdfPage>.identity();
    for (final number in requested.toSet()) {
      if (number < 1 || number > snapshot.length) {
        throw ArgumentError.value(number, 'pageNumbers', 'Page number is outside the document');
      }
      final page = snapshot[number - 1];
      if (page.isLoaded) continue;
      final source = page.unwrap<_PdfPagePdfium>()!;
      var replacement = measured[source];
      if (replacement == null) {
        final result = await source.document._measurePages(
          pageIndicesToLoad: [source.pageNumber - 1],
          priority: BackgroundWorkerPriority.high,
        );
        if (result.pages.isEmpty) throw StateError('Source page was removed while measuring metadata.');
        replacement = source.document._measuredPage(result.pages.single, source);
        measured[source] = replacement;
      }
      replacements[number - 1] = _replaceMeasuredSource(page, replacement);
    }
    if (replacements.isEmpty) return;
    if (revision != _pageListRevision) throw StateError('Page list changed while measuring metadata; retry.');
    final pages = _pages.toList();
    for (final entry in replacements.entries) {
      if (identical(pages[entry.key], snapshot[entry.key])) pages[entry.key] = entry.value;
    }
    _setPages(pages, isContentChanged: false);
  }

  static PdfPage _replaceMeasuredSource(PdfPage page, PdfPage measured) => switch (page) {
    PdfPageRenumbered() => _replaceMeasuredSource(page.basePage, measured).withPageNumber(page.pageNumber),
    PdfPageRotated() => PdfPageRotated(_replaceMeasuredSource(page.basePage, measured), page.rotation),
    _PdfPagePdfium() => measured,
    _ => throw UnsupportedError('Cannot replace the base page of a custom page proxy.'),
  };

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) => _reloadPages(pageNumbersToReload);

  @override
  Future<void> loadPageMetadata({required List<int> pageNumbers}) => _reloadPages(pageNumbers, metadataOnly: true);

  Future<void> _reloadPages(List<int>? pageNumbers, {bool metadataOnly = false}) {
    // Copy before the first await so later caller mutations cannot change this request.
    final requested = pageNumbers?.toList(growable: false);
    return _lifetime.use(
      () => _reloadSync.synchronized(() async {
        if (metadataOnly && _hasPageEdits) {
          await _measureEditedPages(requested!);
          return;
        }
        final revision = _pageListRevision;
        final pageCount = await _computeWithArena(
          (arena, address) => pdfium.FPDF_GetPageCount(pdfium_bindings.FPDF_DOCUMENT.fromAddress(address)),
          document.address,
          priority: BackgroundWorkerPriority.high,
        );
        if (requested != null) {
          for (final pageNumber in requested) {
            if (pageNumber < 1 || pageNumber > pageCount) {
              throw ArgumentError.value(
                pageNumber,
                metadataOnly ? 'pageNumbers' : 'pageNumbersToReload',
                'Page number is outside the document',
              );
            }
          }
        }

        // A native insertion/removal may shift every slot, including unrequested pages.
        final reloadAll = requested == null || pageCount != _pages.length;
        final indices = reloadAll
            ? null
            : (SplayTreeSet<int>.of(
                requested.where((number) => !metadataOnly || !_pages[number - 1].isLoaded).map((number) => number - 1),
              )).toList();
        if (indices != null && indices.isEmpty) return;

        final measured = <_PageMeasurement>[];
        final count = indices?.length ?? pageCount;
        for (var cursor = 0; cursor < count;) {
          final results = await _measurePages(
            pageIndicesToLoad: indices?.sublist(cursor, min(cursor + _measurementChunkPageLimit, count)),
            firstPageIndex: cursor,
            maxPageCountToLoadAdditionally: _measurementChunkPageLimit,
            timeout: _measurementChunkDuration,
            priority: BackgroundWorkerPriority.high,
          );
          if (results.totalPageCount != pageCount) {
            throw StateError('Native page count changed while reloading pages; retry the reload.');
          }
          measured.addAll(results.pages);
          cursor += results.pages.length;
        }
        final finalPageCount = await _computeWithArena(
          (arena, address) => pdfium.FPDF_GetPageCount(pdfium_bindings.FPDF_DOCUMENT.fromAddress(address)),
          document.address,
          priority: BackgroundWorkerPriority.high,
        );
        if (finalPageCount != pageCount) {
          throw StateError('Native page count changed while reloading pages; retry the reload.');
        }
        if (_pageListRevision != revision) {
          throw StateError('Page list changed while reloading pages; retry the reload.');
        }

        // Preserve unrelated progressive measurements, and publish only once all chunks succeeded.
        final newPages = _pages.take(pageCount).toList();
        for (final data in measured) {
          final page = _measuredPage(data, _sizeSourceFor(newPages, data.pageIndex));
          if (data.pageIndex < newPages.length) {
            newPages[data.pageIndex] = page;
          } else {
            newPages.add(page);
          }
        }
        _setPages(newPages, isContentChanged: !metadataOnly || reloadAll);
        _nativePageCount = pageCount;
        if (reloadAll) _hasPageEdits = false;
      }),
    );
  }

  @override
  List<PdfPage> get pages => _pages;

  @override
  set pages(Iterable<PdfPage> newPages) {
    _setPages(newPages);
    _hasPageEdits =
        _pages.length != _nativePageCount ||
        _pages.any((page) => page is! _PdfPagePdfium || !identical(page.document, this));
  }

  static bool _samePageSource(PdfPage previous, PdfPage next) {
    final oldSource = previous.unwrap<_PdfPagePdfium>();
    final newSource = next.unwrap<_PdfPagePdfium>();
    return oldSource != null &&
        newSource != null &&
        identical(oldSource.document, newSource.document) &&
        oldSource.pageNumber == newSource.pageNumber;
  }

  void _setPages(Iterable<PdfPage> newPages, {bool isContentChanged = true}) {
    final pages = <PdfPage>[];
    final changes = <int, PdfPageStatusChange>{};
    final oldIndexByPage = HashMap<PdfPage, int>.identity();
    for (var i = 0; i < _pages.length; i++) {
      oldIndexByPage[_pages[i]] = i;
    }
    for (final newPage in newPages) {
      if (pages.length < _pages.length) {
        final old = _pages[pages.length];
        if (identical(newPage, old)) {
          pages.add(newPage);
          continue;
        }
      }

      if (newPage.unwrap<_PdfPagePdfium>() == null) {
        throw ArgumentError('Unsupported PdfPage instances found at [${pages.length}]', 'newPages');
      }

      final newPageNumber = pages.length + 1;
      final updated = newPage.withPageNumber(newPageNumber);
      pages.add(updated);

      final oldPageIndex = oldIndexByPage[newPage] ?? -1;
      if (oldPageIndex != -1) {
        changes[newPageNumber] = PdfPageStatusChange.moved(page: updated, oldPageNumber: oldPageIndex + 1);
      } else {
        changes[newPageNumber] = PdfPageStatusChange.modified(
          page: updated,
          isContentChanged:
              isContentChanged || newPageNumber > _pages.length || !_samePageSource(_pages[newPageNumber - 1], updated),
        );
      }
    }

    _pageListRevision++;
    _publishPages(List.unmodifiable(pages), changes);
  }

  /// Publishes an unmodifiable page snapshot and its changes.
  void _publishPages(List<PdfPage> pages, Map<int, PdfPageStatusChange> changes) {
    final pageCountChanged = _pages.length != pages.length;
    _pages = pages;
    _progressiveMeasurements.removeWhere(
      (page, _) => page.pageNumber > pages.length || !identical(pages[page.pageNumber - 1], page),
    );
    if (pageCountChanged) _progressiveNativePageCount = null;
    if (!isDisposed && (changes.isNotEmpty || pageCountChanged)) {
      _documentLoadCompleteNotified = false;
      subject.add(PdfDocumentPageStatusChangedEvent(this, changes: changes));
    }
  }

  /// Don't handle [_pages] directly unless you really understand what you're doing; use [pages] getter/setter instead.
  ///
  /// [pages] automatically keeps consistency and also notifies page changes.
  List<PdfPage> _pages = [];

  @override
  bool isIdenticalDocumentHandle(Object? other) =>
      other is _PdfDocumentPdfium && document.address == other.document.address;

  void _ensureNotDisposed() {
    if (isDisposed) throw StateError('Document is already disposed.');
  }

  final _lifetime = NativeResourceLifetime();

  Future<R> _computeWithArena<M, R>(
    R Function(Arena arena, M message) callback,
    M message, {
    BackgroundWorkerPriority? priority,
    List<int>? idleDocuments,
    int cancellationAddress = 0,
  }) => _lifetime.use(() async {
    // Return the operation's report with its value; never drain another document's worker-global state.
    final result = await BackgroundWorker.computeTask(
      (params) => _PdfiumIdleTask(
        (arena, message) =>
            _captureMissingFonts(() => params.callback(arena, message), documentAddress: params.document),
        params.message,
        params.documents,
        cancellationAddress: params.cancellationAddress,
      ),
      (
        callback: callback,
        message: message,
        documents: idleDocuments ?? [document.address],
        document: document.address,
        cancellationAddress: cancellationAddress,
      ),
      priority: priority,
    );
    _notifyMissingFonts(result.missingFonts);
    return result.value;
  });

  @override
  Future<void> dispose() {
    if (!isDisposed) subject.close();
    _progressiveMeasurements.clear();
    return _lifetime.close(() async {
      await BackgroundWorker.compute(_closeNativeDocument, (
        formHandle: formHandle.address,
        formInfo: formInfo.address,
        document: document.address,
      ));
      disposeCallback?.call();
    });
  }

  static void _closeNativeDocument(({int document, int formHandle, int formInfo}) params) {
    try {
      if (params.formHandle != 0) {
        pdfium.FPDFDOC_ExitFormFillEnvironment(pdfium_bindings.FPDF_FORMHANDLE.fromAddress(params.formHandle));
      }
    } finally {
      calloc.free(Pointer<pdfium_bindings.FPDF_FORMFILLINFO>.fromAddress(params.formInfo));
      pdfium.FPDF_CloseDocument(pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document));
    }
  }

  @override
  Future<List<PdfOutlineNode>> loadOutline() async => isDisposed
      ? <PdfOutlineNode>[]
      : await _computeWithArena((arena, params) {
          final document = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          return _getOutlineNodeSiblings(pdfium.FPDFBookmark_GetFirstChild(document, nullptr), document, arena);
        }, (document: document.address));

  static List<PdfOutlineNode> _getOutlineNodeSiblings(
    pdfium_bindings.FPDF_BOOKMARK bookmark,
    pdfium_bindings.FPDF_DOCUMENT document,
    Arena arena, [
    Set<int>? visited,
  ]) {
    visited ??= <int>{};
    final siblings = <PdfOutlineNode>[];
    // PDFium leaves circular bookmark references to the caller, so stop at an entry that was already visited;
    // otherwise a damaged or malicious outline would loop forever on the shared background worker.
    while (bookmark != nullptr && visited.add(bookmark.address)) {
      final titleBufSize = pdfium.FPDFBookmark_GetTitle(bookmark, nullptr, 0);
      final titleBuf = arena.allocate<Void>(titleBufSize);
      pdfium.FPDFBookmark_GetTitle(bookmark, titleBuf, titleBufSize);
      siblings.add(
        PdfOutlineNode(
          title: titleBuf.cast<Utf16>().toDartString(),
          dest: _pdfDestFromDest(pdfium.FPDFBookmark_GetDest(document, bookmark), document, arena),
          children: _getOutlineNodeSiblings(
            pdfium.FPDFBookmark_GetFirstChild(document, bookmark),
            document,
            arena,
            visited,
          ),
        ),
      );
      bookmark = pdfium.FPDFBookmark_GetNextSibling(document, bookmark);
    }
    return siblings;
  }

  @override
  Future<bool> assemble() async {
    _ensureNotDisposed();
    return await _lifetime.use(() => _DocumentPageArranger.doShufflePagesInPlace(this));
  }

  @override
  Future<Uint8List> encodePdf({bool incremental = false, bool removeSecurity = false}) async {
    _ensureNotDisposed();
    return await _lifetime.use(() => _encodePdf(incremental: incremental, removeSecurity: removeSecurity));
  }

  Future<Uint8List> _encodePdf({required bool incremental, required bool removeSecurity}) async {
    await assemble();
    final byteBuffer = BytesBuilder();
    final bytes = await _computeWithArena((arena, params) {
      int write(Pointer<pdfium_bindings.FPDF_FILEWRITE> pThis, Pointer<Void> pData, int size) {
        byteBuffer.add(Pointer<Uint8>.fromAddress(pData.address).asTypedList(size));
        return 1; // FPDF_FILEWRITE expects a success boolean, including for an empty block.
      }

      final nativeWriteCallable = _NativeFileWriteCallable.isolateLocal(write, exceptionalReturn: 0);
      try {
        final document = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
        final fw = arena<pdfium_bindings.FPDF_FILEWRITE>();
        fw.ref.version = 1;
        fw.ref.WriteBlock = nativeWriteCallable.nativeFunction;
        final int flags;
        if (params.removeSecurity) {
          flags = 3; // FPDF_SAVE_NO_SECURITY(3)
        } else {
          flags = params.incremental ? 1 : 2; // FPDF_INCREMENTAL(1) or FPDF_NO_INCREMENTAL(2)
        }
        if (pdfium.FPDF_SaveAsCopy(document, fw, flags) == 0) return null;
        return byteBuffer.toBytes();
      } finally {
        nativeWriteCallable.close();
      }
    }, (document: document.address, incremental: incremental, removeSecurity: removeSecurity));
    // Report failure on the caller isolate so the public exception type is preserved.
    if (bytes == null) throw const PdfException('Failed to save PDF document.');
    return bytes;
  }

  @override
  Future<int> saveTo(
    PdfDocumentWriteCallback write, {
    bool incremental = false,
    bool removeSecurity = false,
    PdfDocumentSaveCancellationToken? cancellationToken,
  }) async {
    _ensureNotDisposed();
    cancellationToken?.throwIfCancelled();
    Directory? directory;
    RandomAccessFile? spool;
    try {
      final size = await _lifetime.use(() async {
        await assemble();
        cancellationToken?.throwIfCancelled();
        final temp = await Directory.systemTemp.createTemp('pdfrx-save-');
        directory = temp;
        final file = await File('${temp.path}/output.pdf').open(mode: FileMode.write);
        spool = file;
        return _saveToSpool(file, incremental, removeSecurity, cancellationToken);
      });

      final file = spool!;
      await file.setPosition(0);
      var position = 0;
      while (position < size) {
        cancellationToken?.throwIfCancelled();
        final chunk = await file.read(min(pdfDocumentSaveChunkSize, size - position));
        if (chunk.isEmpty) throw const PdfException('Unexpected end of temporary PDF.');
        cancellationToken?.throwIfCancelled();
        final written = await write(chunk, position);
        if (written != chunk.length) {
          throw PdfException('PDF write at $position accepted $written of ${chunk.length} bytes.');
        }
        position += written;
      }
      cancellationToken?.throwIfCancelled();
      return position;
    } finally {
      try {
        await spool?.close();
      } finally {
        await directory?.delete(recursive: true);
      }
    }
  }

  Future<int> _saveToSpool(
    RandomAccessFile file,
    bool incremental,
    bool removeSecurity,
    PdfDocumentSaveCancellationToken? cancellationToken,
  ) async {
    final writer = await PdfiumFileWrite.create((chunk, _) async {
      await file.writeFrom(chunk);
      return chunk.length;
    }, cancellationToken: cancellationToken);
    try {
      cancellationToken?.throwIfCancelled();
      final saved = await _computeWithArena(
        (arena, params) {
          final document = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          final writer = Pointer<pdfium_bindings.FPDF_FILEWRITE>.fromAddress(params.writer);
          // FPDF_SAVE_NO_SECURITY(3) takes precedence over the incremental flag.
          final flags = params.removeSecurity ? 3 : (params.incremental ? 1 : 2);
          return pdfium.FPDF_SaveAsCopy(document, writer, flags) != 0;
        },
        (
          document: document.address,
          writer: writer.fileWrite,
          incremental: incremental,
          removeSecurity: removeSecurity,
        ),
      );
      writer.throwIfFailed();
      cancellationToken?.throwIfCancelled();
      if (!saved) throw const PdfException('Failed to save PDF document.');
      return writer.bytesWritten;
    } finally {
      writer.dispose();
    }
  }

  @override
  Future<T> useNativeDocumentHandle<T>(FutureOr<T> Function(int nativeDocumentHandle) task) async {
    if (isDisposed) {
      throw StateError('Document is already disposed.');
    }
    return await _lifetime.use(
      () => PdfrxEntryFunctions.instance.suspendPdfiumWorkerDuringAction(() {
        return task(document.address);
      }),
    );
  }
}

typedef _NativeFileWriteCallable =
    NativeCallable<Int Function(Pointer<pdfium_bindings.FPDF_FILEWRITE>, Pointer<Void>, UnsignedLong)>;

class _DocumentPageArranger with ShuffleItemsInPlaceMixin {
  /// Shuffle pages in place according to the current order of pages in [document].
  /// Returns true if the pages was modified.
  static Future<bool> doShufflePagesInPlace(_PdfDocumentPdfium document) async {
    document._ensureNotDisposed();
    final sources = <_PdfDocumentPdfium>{};
    final indices = <int>[];
    final rotations = <int?>[];
    final items = <int, ({int document, int pageNumber})>{};
    var modifiedCount = 0;
    for (var i = 0; i < document.pages.length; i++) {
      final page = document.pages[i];
      final pdfiumPage = page.unwrap<_PdfPagePdfium>()!;
      pdfiumPage.document._ensureNotDisposed();
      if (pdfiumPage.document != document) sources.add(pdfiumPage.document);
      // if rotation is different, we need to modify the page
      if (page.rotation.index != pdfiumPage.rotation.index) {
        rotations.add(page.rotation.index);
        modifiedCount++;
      } else {
        rotations.add(null);
      }
      if (page.document != document) {
        // the page is from another document; need to import
        final importId = -(i + 1);
        indices.add(importId);
        items[importId] = (document: pdfiumPage.document.document.address, pageNumber: pdfiumPage.pageNumber);
        modifiedCount++;
      } else {
        indices.add(page.pageNumber - 1);
        if (page.pageNumber - 1 != i) {
          modifiedCount++;
        }
      }
    }
    if (modifiedCount == 0) {
      // No changes
      return false;
    }

    document._assemblyRevision++;
    await NativeResourceLifetime.useAll(
      sources.map((source) => source._lifetime),
      () => document._computeWithArena(
        (arena, params) {
          final arranger = _DocumentPageArranger._(
            pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document),
            params.items,
          );
          arranger.shuffleInPlaceAccordingToIndices(params.indices);

          for (var i = 0; i < params.length; i++) {
            final rotation = params.rotations[i];
            if (rotation == null) continue;
            final page = _loadPageForFontReport(arranger.document, i);
            pdfium.FPDFPage_SetRotation(page, rotation);
            pdfium.FPDF_ClosePage(page);
          }
        },
        (
          document: document.document.address,
          indices: indices,
          rotations: rotations,
          items: items,
          length: document.pages.length,
        ),
        idleDocuments: [document.document.address, for (final source in sources) source.document.address],
      ),
    );
    // Replace source-backed pages with pages of the assembled document before releasing its lifetime protection.
    final assembled = await document._measureAllPagesInChunks();
    document._nativePageCount = assembled.length;
    document.pages = assembled;
    return true;
  }

  _DocumentPageArranger._(this.document, this.items);
  final pdfium_bindings.FPDF_DOCUMENT document;
  final Map<int, ({int document, int pageNumber})> items;

  @override
  int get length => pdfium.FPDF_GetPageCount(document);

  @override
  void move(int fromIndex, int toIndex, int count) {
    using((arena) {
      final pageIndices = arena<Int>(count);
      for (var i = 0; i < count; i++) {
        pageIndices[i] = fromIndex + i;
      }
      pdfium.FPDF_MovePages(document, pageIndices, count, toIndex);
    });
  }

  @override
  void remove(int index, int count) {
    for (var i = count - 1; i >= 0; i--) {
      pdfium.FPDFPage_Delete(document, index + i);
    }
  }

  @override
  void duplicate(int fromIndex, int toIndex, int count) {
    using((arena) {
      final pageIndices = arena<Int>(count);
      for (var i = 0; i < count; i++) {
        pageIndices[i] = fromIndex + i;
      }
      pdfium.FPDF_ImportPagesByIndex(document, document, pageIndices, count, toIndex);
    });
  }

  @override
  void insertNew(int index, int negativeItemIndex) async {
    final page = items[negativeItemIndex]!;
    final src = pdfium_bindings.FPDF_DOCUMENT.fromAddress(page.document);
    using((arena) {
      final pageIndices = arena<Int>();
      pageIndices.value = page.pageNumber - 1;
      pdfium.FPDF_ImportPagesByIndex(document, src, pageIndices, 1, index);
    });
  }
}

class _PdfPagePdfium extends PdfPage
    with PdfPageLinkCache
    implements PdfPageSearchTextSource, PdfPageCancelableTextSource, PdfPageStructTreeSource, PdfPageAnnotationEditor {
  @override
  final _PdfDocumentPdfium document;
  @override
  final int pageNumber;
  @override
  final double width;
  @override
  final double height;

  /// Bounding box left
  final double bbLeft;

  /// Bounding box bottom
  final double bbBottom;

  @override
  final PdfPageRotation rotation;

  @override
  final bool isLoaded;

  _PdfPagePdfium._({
    required this.document,
    required this.pageNumber,
    required this.width,
    required this.height,
    required this.rotation,
    required this.bbLeft,
    required this.bbBottom,
    required this.isLoaded,
  }) : _assemblyRevision = document._assemblyRevision;

  final int _assemblyRevision;

  bool get _canReadPageObjects {
    if (document.isDisposed || !isLoaded || _assemblyRevision != document._assemblyRevision) return false;
    final pages = document.pages;
    if (pageNumber <= pages.length && identical(pages[pageNumber - 1].unwrap<_PdfPagePdfium>(), this)) return true;
    // Before assembly, a moved page still reads its original native slot.
    return document._hasPageEdits && pages.any((page) => identical(page.unwrap<_PdfPagePdfium>(), this));
  }

  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode = PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async {
    if (cancellationToken != null && cancellationToken is! PdfPageRenderCancellationTokenPdfium) {
      throw ArgumentError(
        'cancellationToken must be created by PdfPage.createCancellationToken().',
        'cancellationToken',
      );
    }
    final ct = cancellationToken as PdfPageRenderCancellationTokenPdfium?;

    fullWidth ??= this.width;
    fullHeight ??= this.height;
    width ??= fullWidth.toInt();
    height ??= fullHeight.toInt();
    final invert = (flags & PdfPageRenderFlags.invertColors) != 0;
    final dark = (flags & PdfPageRenderFlags.darkMode) != 0 && !invert;
    final curve = dark ? PdfDarkModeToneCurve.current : null;
    final backdrop = backgroundColor ?? curve?.paperColor ?? (invert ? 0xff000000 : 0xffffffff);
    Pointer<Uint8> buffer = nullptr;
    try {
      final bufferAddress = await using((arena) async {
        final cancelFlag = arena<Bool>();
        ct?.attach(cancelFlag);
        try {
          if (cancelFlag.value || document.isDisposed) return _WithMissingFonts(0, _MissingFonts());
          return await document._lifetime.use(
            () => BackgroundWorker.computeTask(
              _PdfiumRenderTask.new,
              (
                document: document.document.address,
                pageNumber: pageNumber,
                x: x,
                y: y,
                width: width!,
                height: height!,
                fullWidth: fullWidth!.toInt(),
                fullHeight: fullHeight!.toInt(),
                backgroundColor: invert ? backdrop ^ 0x00ffffff : backdrop,
                curve: curve,
                preserveVectorArtwork: (flags & PdfPageRenderFlags.preserveVectorArtwork) != 0,
                invert: invert,
                rotation: rotationOverride != null ? ((rotationOverride.index - rotation.index + 4) & 3) : 0,
                annotationRenderingMode: annotationRenderingMode,
                flags: flags & 0xffff, // Ensure flags are within 16-bit range
                premultipliedAlpha: (flags & PdfPageRenderFlags.premultipliedAlpha) != 0,
                formHandle: document.formHandle.address,
                formInfo: document.formInfo.address,
                cancelFlag: cancelFlag.address,
              ),
              priority: switch (priority) {
                PdfPageRenderPriority.high => BackgroundWorkerPriority.high,
                PdfPageRenderPriority.normal => BackgroundWorkerPriority.normal,
                PdfPageRenderPriority.low => BackgroundWorkerPriority.low,
                null =>
                  Zone.current[Pdfrx.backgroundWorkZoneKey] == true
                      ? BackgroundWorkerPriority.low
                      : BackgroundWorkerPriority.high,
              },
            ),
          );
        } finally {
          ct?.detach(cancelFlag);
        }
      });

      document._notifyMissingFonts(bufferAddress.missingFonts);

      if (bufferAddress.value == 0) {
        return null;
      }

      buffer = Pointer<Uint8>.fromAddress(bufferAddress.value);
      if (ct?.isCanceled == true) return null;
      final resultBuffer = buffer;
      buffer = nullptr;

      return _PdfImagePdfium._(width: width, height: height, buffer: resultBuffer);
    } catch (e) {
      return null;
    } finally {
      malloc.free(buffer);
    }
  }

  @override
  PdfPageRenderCancellationTokenPdfium createCancellationToken() => PdfPageRenderCancellationTokenPdfium(this);

  @override
  Future<PdfPageRawText?> loadText() => _loadText((raw) => raw);

  @override
  Future<String?> loadSearchTextUncached() => _loadText(PdfTextFormatter.formatSearchText);

  @override
  Future<PdfPageStructTree?> loadStructTree({PdfStructDetail detail = PdfStructDetail.textAndRects}) async {
    if (!_canReadPageObjects) throw StateError('Page is not available');
    final tree = await document._computeWithArena(_extractPageStructure, (
      document: document.document.address,
      pageNumber: pageNumber,
      detail: detail,
      left: bbLeft,
      bottom: bbBottom,
    ));
    if (!_canReadPageObjects) throw StateError('Page is no longer available');
    return tree;
  }

  @override
  Future<PdfPageRawText?> loadTextWithCancellation(PdfPageRenderCancellationToken cancellationToken) =>
      _loadText((raw) => raw, cancellationToken: cancellationToken);

  Future<T?> _loadText<T>(
    T Function(PdfPageRawText raw) transform, {
    PdfPageRenderCancellationToken? cancellationToken,
  }) async {
    if (document.isDisposed || !isLoaded) return null;
    if (cancellationToken != null && cancellationToken is! PdfPageRenderCancellationTokenPdfium) {
      throw ArgumentError(
        'cancellationToken must be created by PdfPage.createCancellationToken().',
        'cancellationToken',
      );
    }
    final token = cancellationToken as PdfPageRenderCancellationTokenPdfium?;
    if (token != null && !identical(token.page, this)) {
      throw ArgumentError('Cancellation token belongs to another page', 'cancellationToken');
    }
    if (token?.isCanceled == true) return null;
    final flag = token == null ? nullptr.cast<Bool>() : calloc<Bool>();
    token?.attach(flag);
    try {
      return await document._computeWithArena(
        (arena, params) {
          if (params.cancellationAddress != 0 && Pointer<Bool>.fromAddress(params.cancellationAddress).value) {
            return null;
          }
          final doubleSize = sizeOf<Double>();
          final rectBuffer = arena<Double>(4);
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.docHandle);
          final page = _loadPageForFontReport(doc, params.pageNumber - 1);
          final textPage = pdfium.FPDFText_LoadPage(page);
          try {
            final charCount = pdfium.FPDFText_CountChars(textPage);
            final sb = StringBuffer();
            final charRects = <PdfRect>[];
            for (var i = 0; i < charCount; i++) {
              sb.writeCharCode(pdfium.FPDFText_GetUnicode(textPage, i));
              pdfium.FPDFText_GetCharBox(
                textPage,
                i,
                rectBuffer, // L
                rectBuffer.offset(doubleSize * 2), // R
                rectBuffer.offset(doubleSize * 3), // B
                rectBuffer.offset(doubleSize), // T
              );
              charRects.add(_rectFromLTRBBuffer(rectBuffer, params.bbLeft, params.bbBottom));
            }
            final raw = PdfPageRawText(sb.toString(), charRects);
            // On the worker, so the reordering does not cost the UI isolate.
            final normalized = params.normalizeHebrew
                ? PdfHebrewTextNormalizer.normalize(raw, decodeLegacyEncoding: params.decodeLegacyHebrew)
                : raw;
            return params.transform(normalized);
          } finally {
            pdfium.FPDFText_ClosePage(textPage);
            pdfium.FPDF_ClosePage(page);
          }
        },
        (
          docHandle: document.document.address,
          pageNumber: pageNumber,
          bbLeft: bbLeft,
          bbBottom: bbBottom,
          normalizeHebrew: Pdfrx.normalizeHebrewText,
          decodeLegacyHebrew: Pdfrx.decodeLegacyHebrewText,
          transform: transform,
          cancellationAddress: flag.address,
        ),
        cancellationAddress: flag.address,
      );
    } finally {
      token?.detach(flag);
      if (token != null) calloc.free(flag);
    }
  }

  @override
  Future<List<PdfPageImageObject>> loadImages() async {
    if (!_canReadPageObjects) return const [];
    final infos = await document._computeWithArena(_collectImageObjects, (
      docHandle: document.document.address,
      pageNumber: pageNumber,
      bbLeft: bbLeft,
      bbBottom: bbBottom,
    ));
    if (!_canReadPageObjects) return const [];
    return List.unmodifiable([
      for (final info in infos)
        _PdfPageImageObjectPdfium._(
          page: this,
          path: info.path,
          bounds: PdfRect(info.unclippedLeft, info.unclippedTop, info.unclippedRight, info.unclippedBottom),
          clippedBounds: info.clippedEmpty ? null : PdfRect(info.left, info.top, info.right, info.bottom),
          transform: info.transform,
          width: info.width,
          height: info.height,
        ),
    ]);
  }

  /// Maximum nesting of form XObjects visited by [loadImages]; deeper content is ignored.
  static const _maxImageFormDepth = 32;

  static const _infiniteBounds = (
    left: -double.infinity,
    bottom: -double.infinity,
    right: double.infinity,
    top: double.infinity,
  );

  static _BoundsRect _intersectBounds(_BoundsRect a, _BoundsRect b) => (
    left: max(a.left, b.left),
    bottom: max(a.bottom, b.bottom),
    right: min(a.right, b.right),
    top: min(a.top, b.top),
  );

  /// Intersects [clip] with every path in [obj]'s PDFium clip path, transformed through [formMatrices].
  static _BoundsRect _applyClipPath(
    _ImageObjectWalker walker,
    pdfium_bindings.FPDF_PAGEOBJECT obj,
    List<List<double>> formMatrices,
    _BoundsRect clip,
  ) {
    final clipPath = pdfium.FPDFPageObj_GetClipPath(obj);
    if (clipPath == nullptr) return clip;
    final pathCount = pdfium.FPDFClipPath_CountPaths(clipPath);
    if (pathCount <= 0) return clip;
    final px = walker.pointX;
    final py = walker.pointY;
    var result = clip;
    for (var i = 0; i < pathCount; i++) {
      final segCount = pdfium.FPDFClipPath_CountPathSegments(clipPath, i);
      if (segCount <= 0) continue;
      var left = double.infinity, bottom = double.infinity, right = -double.infinity, top = -double.infinity;
      var hasPoint = false;
      for (var j = 0; j < segCount; j++) {
        final seg = pdfium.FPDFClipPath_GetPathSegment(clipPath, i, j);
        if (seg == nullptr || pdfium.FPDFPathSegment_GetPoint(seg, px, py) == 0) continue;
        var x = px.value.toDouble(), y = py.value.toDouble();
        for (final m in formMatrices) {
          (x, y) = (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
        }
        left = min(left, x);
        right = max(right, x);
        bottom = min(bottom, y);
        top = max(top, y);
        hasPoint = true;
      }
      if (hasPoint) {
        result = _intersectBounds(result, (left: left, bottom: bottom, right: right, top: top));
      }
    }
    return result;
  }

  /// Collects the image objects of a page, including the ones inside form XObjects, on the worker isolate.
  static List<_ImageObjectInfo> _collectImageObjects(Arena arena, _ImageObjectsParams params) {
    final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.docHandle);
    final page = pdfium.FPDF_LoadPage(doc, params.pageNumber - 1);
    if (page == nullptr) return const [];
    try {
      final pageRect = arena<pdfium_bindings.FS_RECTF>();
      final initialClip = pdfium.FPDF_GetPageBoundingBox(page, pageRect) != 0
          ? (
              left: pageRect.ref.left.toDouble(),
              bottom: pageRect.ref.bottom.toDouble(),
              right: pageRect.ref.right.toDouble(),
              top: pageRect.ref.top.toDouble(),
            )
          : _infiniteBounds;
      final walker = (
        quad: arena<pdfium_bindings.FS_QUADPOINTSF>(),
        sizes: arena<UnsignedInt>(2),
        matrix: arena<pdfium_bindings.FS_MATRIX>(),
        pointX: arena<Float>(),
        pointY: arena<Float>(),
        infos: <_ImageObjectInfo>[],
      );
      final count = pdfium.FPDFPage_CountObjects(page);
      for (var i = 0; i < count; i++) {
        _collectImageObject(walker, pdfium.FPDFPage_GetObject(page, i), [i], const [], initialClip, params);
      }
      return walker.infos;
    } finally {
      pdfium.FPDF_ClosePage(page);
    }
  }

  /// Visits [obj]. [formMatrices] are the matrices of the enclosing form objects, innermost first.
  static void _collectImageObject(
    _ImageObjectWalker walker,
    pdfium_bindings.FPDF_PAGEOBJECT obj,
    List<int> path,
    List<List<double>> formMatrices,
    _BoundsRect clip,
    _ImageObjectsParams params,
  ) {
    if (obj == nullptr) return;
    switch (pdfium.FPDFPageObj_GetType(obj)) {
      case pdfium_bindings.FPDF_PAGEOBJ_IMAGE:
        final quad = walker.quad;
        final sizes = walker.sizes;
        if (pdfium.FPDFImageObj_GetImagePixelSize(obj, sizes, sizes.offset(sizeOf<UnsignedInt>())) == 0) return;
        if (sizes[0] == 0 || sizes[1] == 0) return;
        if (pdfium.FPDFPageObj_GetRotatedBounds(obj, quad) == 0) return;
        var left = double.infinity, bottom = double.infinity, right = -double.infinity, top = -double.infinity;
        for (final (x0, y0) in [
          (quad.ref.x1, quad.ref.y1),
          (quad.ref.x2, quad.ref.y2),
          (quad.ref.x3, quad.ref.y3),
          (quad.ref.x4, quad.ref.y4),
        ]) {
          var x = x0, y = y0;
          for (final m in formMatrices) {
            (x, y) = (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
          }
          left = min(left, x);
          right = max(right, x);
          bottom = min(bottom, y);
          top = max(top, y);
        }
        List<double>? transform;
        final m = walker.matrix;
        if (pdfium.FPDFPageObj_GetMatrix(obj, m) != 0) {
          var a = m.ref.a.toDouble(), b = m.ref.b.toDouble();
          var c = m.ref.c.toDouble(), d = m.ref.d.toDouble();
          var e = m.ref.e.toDouble(), f = m.ref.f.toDouble();
          for (final fm in formMatrices) {
            (a, b, c, d, e, f) = (
              fm[0] * a + fm[2] * b,
              fm[1] * a + fm[3] * b,
              fm[0] * c + fm[2] * d,
              fm[1] * c + fm[3] * d,
              fm[0] * e + fm[2] * f + fm[4],
              fm[1] * e + fm[3] * f + fm[5],
            );
          }
          transform = [a, b, c, d, e - params.bbLeft, f - params.bbBottom];
        }
        final effectiveClip = _applyClipPath(walker, obj, formMatrices, clip);
        final clipped = _intersectBounds((left: left, bottom: bottom, right: right, top: top), effectiveClip);
        final clippedEmpty = clipped.left >= clipped.right || clipped.bottom >= clipped.top;
        walker.infos.add((
          path: path,
          clippedEmpty: clippedEmpty,
          left: clippedEmpty ? 0 : clipped.left - params.bbLeft,
          top: clippedEmpty ? 0 : clipped.top - params.bbBottom,
          right: clippedEmpty ? 0 : clipped.right - params.bbLeft,
          bottom: clippedEmpty ? 0 : clipped.bottom - params.bbBottom,
          unclippedLeft: left - params.bbLeft,
          unclippedTop: top - params.bbBottom,
          unclippedRight: right - params.bbLeft,
          unclippedBottom: bottom - params.bbBottom,
          transform: transform,
          width: sizes[0],
          height: sizes[1],
        ));
      case pdfium_bindings.FPDF_PAGEOBJ_FORM:
        if (path.length >= _maxImageFormDepth) return;
        final m = walker.matrix;
        if (pdfium.FPDFPageObj_GetMatrix(obj, m) == 0) return;
        final matrix = [m.ref.a, m.ref.b, m.ref.c, m.ref.d, m.ref.e, m.ref.f];
        final formClip = _applyClipPath(walker, obj, formMatrices, clip);
        final count = pdfium.FPDFFormObj_CountObjects(obj);
        for (var i = 0; i < count; i++) {
          _collectImageObject(
            walker,
            pdfium.FPDFFormObj_GetObject(obj, i),
            [...path, i],
            [matrix, ...formMatrices],
            formClip,
            params,
          );
        }
    }
  }

  /// Finds the object [path] points to, or [nullptr] if the page content no longer has it.
  static pdfium_bindings.FPDF_PAGEOBJECT _imageObjectAt(pdfium_bindings.FPDF_PAGE page, List<int> path) {
    var obj = pdfium.FPDFPage_GetObject(page, path.first);
    for (final index in path.skip(1)) {
      if (obj == nullptr || pdfium.FPDFPageObj_GetType(obj) != pdfium_bindings.FPDF_PAGEOBJ_FORM) return nullptr;
      obj = pdfium.FPDFFormObj_GetObject(obj, index);
    }
    return obj;
  }

  /// Decodes an image object at its native resolution on the worker isolate.
  ///
  /// The pixels are copied out tightly packed and the PDFium bitmap is destroyed before returning.
  static _RawImageData? _decodeImageObject(Arena arena, _DecodeImageParams params) {
    final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.docHandle);
    final page = pdfium.FPDF_LoadPage(doc, params.pageNumber - 1);
    if (page == nullptr) return null;
    try {
      final obj = _imageObjectAt(page, params.path);
      if (obj == nullptr || pdfium.FPDFPageObj_GetType(obj) != pdfium_bindings.FPDF_PAGEOBJ_IMAGE) return null;
      final sizes = arena<UnsignedInt>(2);
      if (pdfium.FPDFImageObj_GetImagePixelSize(obj, sizes, sizes.offset(sizeOf<UnsignedInt>())) == 0 ||
          sizes[0] != params.width ||
          sizes[1] != params.height) {
        return null; // The page content changed.
      }
      final bitmap = pdfium.FPDFImageObj_GetBitmap(obj);
      if (bitmap == nullptr) return null;
      try {
        final format = switch (pdfium.FPDFBitmap_GetFormat(bitmap)) {
          pdfium_bindings.FPDFBitmap_Gray => PdfPixelFormat.gray,
          pdfium_bindings.FPDFBitmap_BGR => PdfPixelFormat.bgr,
          pdfium_bindings.FPDFBitmap_BGRx => PdfPixelFormat.bgrx,
          pdfium_bindings.FPDFBitmap_BGRA => PdfPixelFormat.bgra,
          pdfium_bindings.FPDFBitmap_BGRA_Premul => PdfPixelFormat.bgraPremul,
          _ => null,
        };
        final width = pdfium.FPDFBitmap_GetWidth(bitmap);
        final height = pdfium.FPDFBitmap_GetHeight(bitmap);
        final stride = pdfium.FPDFBitmap_GetStride(bitmap);
        final buffer = pdfium.FPDFBitmap_GetBuffer(bitmap);
        if (format == null || buffer == nullptr || width <= 0 || height <= 0) return null;
        final rowBytes = width * format.bytesPerPixel;
        if (stride < rowBytes) return null;
        final source = buffer.cast<Uint8>().asTypedList(stride * height);
        final pixels = Uint8List(rowBytes * height);
        for (var y = 0; y < height; y++) {
          pixels.setRange(y * rowBytes, (y + 1) * rowBytes, source, y * stride);
        }
        return (width: width, height: height, format: format, pixels: pixels);
      } finally {
        pdfium.FPDFBitmap_Destroy(bitmap);
      }
    } finally {
      pdfium.FPDF_ClosePage(page);
    }
  }

  @override
  Future<List<PdfLink>> loadLinksUncached(bool enableAutoLinkDetection) async {
    if (document.isDisposed || !isLoaded) return [];
    final links = await _loadAnnotLinks();
    if (enableAutoLinkDetection) {
      links.addAll(await _loadWebLinks());
    }
    return List.unmodifiable(links);
  }

  Future<List<PdfLink>> _loadWebLinks() async => document.isDisposed
      ? []
      : await document._computeWithArena((arena, params) {
          pdfium_bindings.FPDF_PAGE page = nullptr;
          pdfium_bindings.FPDF_TEXTPAGE textPage = nullptr;
          pdfium_bindings.FPDF_PAGELINK linkPage = nullptr;
          try {
            final document = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
            page = _loadPageForFontReport(document, params.pageNumber - 1);
            textPage = pdfium.FPDFText_LoadPage(page);
            if (textPage == nullptr) return [];
            linkPage = pdfium.FPDFLink_LoadWebLinks(textPage);
            if (linkPage == nullptr) return [];

            final doubleSize = sizeOf<Double>();
            final rectBuffer = arena<Double>(4);
            return List.generate(pdfium.FPDFLink_CountWebLinks(linkPage), (index) {
              final rects = List.generate(pdfium.FPDFLink_CountRects(linkPage, index), (rectIndex) {
                pdfium.FPDFLink_GetRect(
                  linkPage,
                  index,
                  rectIndex,
                  rectBuffer,
                  rectBuffer.offset(doubleSize),
                  rectBuffer.offset(doubleSize * 2),
                  rectBuffer.offset(doubleSize * 3),
                );
                return _rectFromLTRBBuffer(rectBuffer, params.bbLeft, params.bbBottom);
              });
              return PdfLink(rects, url: Uri.tryParse(_getLinkUrl(linkPage, index, arena)));
            });
          } finally {
            pdfium.FPDFLink_CloseWebLinks(linkPage);
            pdfium.FPDFText_ClosePage(textPage);
            pdfium.FPDF_ClosePage(page);
          }
        }, (document: document.document.address, pageNumber: pageNumber, bbLeft: bbLeft, bbBottom: bbBottom));

  static String _getLinkUrl(pdfium_bindings.FPDF_PAGELINK linkPage, int linkIndex, Arena arena) {
    final urlLength = pdfium.FPDFLink_GetURL(linkPage, linkIndex, nullptr, 0);
    final urlBuffer = arena<UnsignedShort>(urlLength);
    pdfium.FPDFLink_GetURL(linkPage, linkIndex, urlBuffer, urlLength);
    return urlBuffer.cast<Utf16>().toDartString();
  }

  static String? _getAnnotField(String fieldName, pdfium_bindings.FPDF_ANNOTATION annot, Arena arena) {
    final length = pdfium.FPDFAnnot_GetStringValue(
      annot,
      fieldName.toNativeUtf8(allocator: arena).cast<Char>(),
      nullptr,
      0,
    );
    if (length <= 0) return null;

    final buffer = arena.allocate<UnsignedShort>(length);
    pdfium.FPDFAnnot_GetStringValue(annot, fieldName.toNativeUtf8(allocator: arena).cast<Char>(), buffer, length);
    final value = buffer.cast<Utf16>().toDartString();
    return value.isEmpty ? null : value;
  }

  static PdfAnnotation? _getAnnotationContent(pdfium_bindings.FPDF_ANNOTATION annot, Arena arena) {
    final title = _getAnnotField('T', annot, arena);
    final content = _getAnnotField('Contents', annot, arena);
    final modDate = _getAnnotField('M', annot, arena);
    final creationDate = _getAnnotField('CreationDate', annot, arena);
    final subject = _getAnnotField('Subj', annot, arena);
    if (title == null && content == null && modDate == null && creationDate == null && subject == null) {
      return null;
    }

    return PdfAnnotation(
      title: title,
      content: content,
      modificationDate: PdfDateTime.fromPdfDateString(modDate),
      creationDate: PdfDateTime.fromPdfDateString(creationDate),
      subject: subject,
    );
  }

  Future<List<PdfLink>> _loadAnnotLinks() async => document.isDisposed
      ? []
      : await document._computeWithArena((arena, params) {
          final document = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          final page = _loadPageForFontReport(document, params.pageNumber - 1);
          try {
            final count = pdfium.FPDFPage_GetAnnotCount(page);
            final rectf = arena<pdfium_bindings.FS_RECTF>();
            final links = <PdfLink>[];
            for (var i = 0; i < count; i++) {
              final annot = pdfium.FPDFPage_GetAnnot(page, i);
              pdfium.FPDFAnnot_GetRect(annot, rectf);
              final r = rectf.ref;
              final rect = PdfRect(
                r.left,
                r.top > r.bottom ? r.top : r.bottom,
                r.right,
                r.top > r.bottom ? r.bottom : r.top,
              ).translate(-params.bbLeft, -params.bbBottom);

              final annotation = _getAnnotationContent(annot, arena);

              final dest = _processAnnotDest(annot, document, arena);
              if (dest != nullptr) {
                links.add(PdfLink([rect], dest: _pdfDestFromDest(dest, document, arena), annotation: annotation));
              } else {
                final uri = _processAnnotLink(annot, document, arena);
                if (uri != null || annotation != null) {
                  links.add(PdfLink([rect], url: uri, annotation: annotation));
                }
              }
              pdfium.FPDFPage_CloseAnnot(annot);
            }
            return links;
          } finally {
            pdfium.FPDF_ClosePage(page);
          }
        }, (document: document.document.address, pageNumber: pageNumber, bbLeft: bbLeft, bbBottom: bbBottom));

  static pdfium_bindings.FPDF_DEST _processAnnotDest(
    pdfium_bindings.FPDF_ANNOTATION annot,
    pdfium_bindings.FPDF_DOCUMENT document,
    Arena arena,
  ) {
    final link = pdfium.FPDFAnnot_GetLink(annot);

    // firstly check the direct dest
    final dest = pdfium.FPDFLink_GetDest(document, link);
    if (dest != nullptr) return dest;

    final action = pdfium.FPDFLink_GetAction(link);
    if (action == nullptr) return nullptr;
    switch (pdfium.FPDFAction_GetType(action)) {
      case pdfium_bindings.PDFACTION_GOTO:
        return pdfium.FPDFAction_GetDest(document, action);
      default:
        return nullptr;
    }
  }

  static Uri? _processAnnotLink(
    pdfium_bindings.FPDF_ANNOTATION annot,
    pdfium_bindings.FPDF_DOCUMENT document,
    Arena arena,
  ) {
    final link = pdfium.FPDFAnnot_GetLink(annot);
    final action = pdfium.FPDFLink_GetAction(link);
    if (action == nullptr) return null;
    switch (pdfium.FPDFAction_GetType(action)) {
      case pdfium_bindings.PDFACTION_URI:
        final size = pdfium.FPDFAction_GetURIPath(document, action, nullptr, 0);
        final buffer = arena.allocate<Utf8>(size);
        pdfium.FPDFAction_GetURIPath(document, action, buffer.cast<Void>(), size);
        try {
          final newBuffer = buffer.toDartString();
          return Uri.tryParse(newBuffer);
        } catch (e) {
          return null;
        }
      default:
        return null;
    }
  }

  @override
  Future<int?> addShapeAnnotation({
    required PdfShapeAnnotationType type,
    required PdfRect rect,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    int? fillColor,
    String? note,
  }) async {
    if (document.isDisposed || !isLoaded) return null;
    final left = (rect.left < rect.right ? rect.left : rect.right) + bbLeft;
    final right = (rect.left < rect.right ? rect.right : rect.left) + bbLeft;
    final bottom = (rect.bottom < rect.top ? rect.bottom : rect.top) + bbBottom;
    final top = (rect.bottom < rect.top ? rect.top : rect.bottom) + bbBottom;
    final subtype = type == PdfShapeAnnotationType.oval
        ? pdfium_bindings.FPDF_ANNOT_CIRCLE
        : pdfium_bindings.FPDF_ANNOT_SQUARE;

    return await document._computeWithArena(
      (arena, params) {
        pdfium_bindings.FPDF_PAGE page = nullptr;
        pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
        try {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          page = _loadPageForFontReport(doc, params.pageNumber - 1);
          if (page == nullptr) return null;
          final fc = params.fillColor;
          if (fc != null) {
            annot = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
            if (annot == nullptr) return null;
            final pad = params.strokeWidth.clamp(1.0, 24.0);
            final rectPtr = arena<pdfium_bindings.FS_RECTF>();
            rectPtr.ref
              ..left = params.left - pad
              ..top = params.top + pad
              ..right = params.right + pad
              ..bottom = params.bottom - pad;
            pdfium.FPDFAnnot_SetRect(annot, rectPtr);

            final path = pdfium.FPDFPageObj_CreateNewPath(params.left, params.bottom);
            if (path == nullptr) return null;
            if (params.isOval) {
              final cx = (params.left + params.right) / 2;
              final cy = (params.bottom + params.top) / 2;
              final rx = (params.right - params.left) / 2;
              final ry = (params.top - params.bottom) / 2;
              const k = 0.5522847498;
              final ox = rx * k;
              final oy = ry * k;
              pdfium.FPDFPath_MoveTo(path, cx, params.top);
              pdfium.FPDFPath_BezierTo(path, cx + ox, params.top, params.right, cy + oy, params.right, cy);
              pdfium.FPDFPath_BezierTo(path, params.right, cy - oy, cx + ox, params.bottom, cx, params.bottom);
              pdfium.FPDFPath_BezierTo(path, cx - ox, params.bottom, params.left, cy - oy, params.left, cy);
              pdfium.FPDFPath_BezierTo(path, params.left, cy + oy, cx - ox, params.top, cx, params.top);
            } else {
              pdfium.FPDFPath_LineTo(path, params.right, params.bottom);
              pdfium.FPDFPath_LineTo(path, params.right, params.top);
              pdfium.FPDFPath_LineTo(path, params.left, params.top);
            }
            pdfium.FPDFPath_Close(path);
            pdfium.FPDFPath_SetDrawMode(path, pdfium_bindings.FPDF_FILLMODE_WINDING, 1);
            pdfium.FPDFPageObj_SetStrokeWidth(path, params.strokeWidth);
            pdfium.FPDFPageObj_SetStrokeColor(
              path,
              (params.color >> 16) & 0xFF,
              (params.color >> 8) & 0xFF,
              params.color & 0xFF,
              (params.color >> 24) & 0xFF,
            );
            pdfium.FPDFPageObj_SetFillColor(path, (fc >> 16) & 0xFF, (fc >> 8) & 0xFF, fc & 0xFF, (fc >> 24) & 0xFF);
            pdfium.FPDFAnnot_AppendObject(annot, path);
          } else {
            annot = pdfium.FPDFPage_CreateAnnot(page, params.subtype);
            if (annot == nullptr) return null;
            final rectPtr = arena<pdfium_bindings.FS_RECTF>();
            rectPtr.ref
              ..left = params.left
              ..top = params.top
              ..right = params.right
              ..bottom = params.bottom;
            pdfium.FPDFAnnot_SetRect(annot, rectPtr);
            pdfium.FPDFAnnot_SetBorder(annot, 0.0, 0.0, params.strokeWidth);
            pdfium.FPDFAnnot_SetColor(
              annot,
              pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
              (params.color >> 16) & 0xFF,
              (params.color >> 8) & 0xFF,
              params.color & 0xFF,
              (params.color >> 24) & 0xFF,
            );
          }
          if (params.note case final noteText? when noteText.isNotEmpty) {
            pdfium.FPDFAnnot_SetStringValue(
              annot,
              'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
              noteText.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
            );
          }
          return pdfium.FPDFPage_GetAnnotCount(page) - 1;
        } finally {
          if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
          if (page != nullptr) pdfium.FPDF_ClosePage(page);
        }
      },
      (
        document: document.document.address,
        pageNumber: pageNumber,
        subtype: subtype,
        isOval: type == PdfShapeAnnotationType.oval,
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        strokeWidth: strokeWidth,
        color: color,
        fillColor: fillColor,
        note: note,
      ),
    );
  }

  @override
  Future<int?> addLineAnnotation({
    required PdfPoint start,
    required PdfPoint end,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) => addInkStrokeAnnotation(points: [start, end], color: color, strokeWidth: strokeWidth, note: note);

  @override
  Future<int?> addInkStrokeAnnotation({
    required List<PdfPoint> points,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) async {
    if (document.isDisposed || !isLoaded || points.length < 2) return null;
    final xs = [for (final p in points) p.x + bbLeft];
    final ys = [for (final p in points) p.y + bbBottom];
    final pad = (strokeWidth * 0.75).clamp(4.0, 48.0);
    final left = xs.reduce(min) - pad;
    final right = xs.reduce(max) + pad;
    final bottom = ys.reduce(min) - pad;
    final top = ys.reduce(max) + pad;

    return await document._computeWithArena(
      (arena, params) {
        pdfium_bindings.FPDF_PAGE page = nullptr;
        pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
        try {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          page = _loadPageForFontReport(doc, params.pageNumber - 1);
          if (page == nullptr) return null;
          annot = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
          if (annot == nullptr) return null;
          final rectPtr = arena<pdfium_bindings.FS_RECTF>();
          rectPtr.ref
            ..left = params.left
            ..top = params.top
            ..right = params.right
            ..bottom = params.bottom;
          pdfium.FPDFAnnot_SetRect(annot, rectPtr);

          final path = pdfium.FPDFPageObj_CreateNewPath(params.xs[0], params.ys[0]);
          if (path == nullptr) return null;
          for (var i = 1; i < params.xs.length; i++) {
            pdfium.FPDFPath_LineTo(path, params.xs[i], params.ys[i]);
          }
          pdfium.FPDFPath_SetDrawMode(path, pdfium_bindings.FPDF_FILLMODE_NONE, 1);
          pdfium.FPDFPageObj_SetStrokeWidth(path, params.strokeWidth);
          pdfium.FPDFPageObj_SetLineCap(path, 1);
          pdfium.FPDFPageObj_SetLineJoin(path, 1);
          pdfium.FPDFPageObj_SetStrokeColor(
            path,
            (params.color >> 16) & 0xFF,
            (params.color >> 8) & 0xFF,
            params.color & 0xFF,
            (params.color >> 24) & 0xFF,
          );
          pdfium.FPDFAnnot_AppendObject(annot, path);
          pdfium.FPDFAnnot_SetStringValue(
            annot,
            'Subj'.toNativeUtf8(allocator: arena).cast<Char>(),
            'chintok_ink'.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
          );
          if (params.note case final noteText? when noteText.isNotEmpty) {
            pdfium.FPDFAnnot_SetStringValue(
              annot,
              'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
              noteText.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
            );
          }
          return pdfium.FPDFPage_GetAnnotCount(page) - 1;
        } finally {
          if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
          if (page != nullptr) pdfium.FPDF_ClosePage(page);
        }
      },
      (
        document: document.document.address,
        pageNumber: pageNumber,
        xs: xs,
        ys: ys,
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        strokeWidth: strokeWidth,
        color: color,
        note: note,
      ),
    );
  }

  @override
  Future<int?> addPathAnnotation({
    required List<PdfPoint> points,
    bool closed = true,
    int color = 0xFFFF2D20,
    int? fillColor,
    double strokeWidth = 2.0,
    String? note,
  }) async {
    if (document.isDisposed || !isLoaded || points.length < 2) return null;
    final xs = [for (final p in points) p.x + bbLeft];
    final ys = [for (final p in points) p.y + bbBottom];
    final pad = (strokeWidth * 1.5).clamp(4.0, 32.0);
    final left = xs.reduce(min) - pad;
    final right = xs.reduce(max) + pad;
    final bottom = ys.reduce(min) - pad;
    final top = ys.reduce(max) + pad;

    return await document._computeWithArena(
      (arena, params) {
        pdfium_bindings.FPDF_PAGE page = nullptr;
        pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
        try {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          page = _loadPageForFontReport(doc, params.pageNumber - 1);
          if (page == nullptr) return null;
          annot = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
          if (annot == nullptr) return null;
          final rectPtr = arena<pdfium_bindings.FS_RECTF>();
          rectPtr.ref
            ..left = params.left
            ..top = params.top
            ..right = params.right
            ..bottom = params.bottom;
          pdfium.FPDFAnnot_SetRect(annot, rectPtr);

          final path = pdfium.FPDFPageObj_CreateNewPath(params.xs[0], params.ys[0]);
          if (path == nullptr) return null;
          for (var i = 1; i < params.xs.length; i++) {
            pdfium.FPDFPath_LineTo(path, params.xs[i], params.ys[i]);
          }
          if (params.closed) pdfium.FPDFPath_Close(path);
          pdfium.FPDFPath_SetDrawMode(
            path,
            params.fillColor != null ? pdfium_bindings.FPDF_FILLMODE_WINDING : pdfium_bindings.FPDF_FILLMODE_NONE,
            1,
          );
          pdfium.FPDFPageObj_SetStrokeWidth(path, params.strokeWidth);
          pdfium.FPDFPageObj_SetLineCap(path, 1);
          pdfium.FPDFPageObj_SetLineJoin(path, 1);
          pdfium.FPDFPageObj_SetStrokeColor(
            path,
            (params.color >> 16) & 0xFF,
            (params.color >> 8) & 0xFF,
            params.color & 0xFF,
            (params.color >> 24) & 0xFF,
          );
          if (params.fillColor case final fc?) {
            pdfium.FPDFPageObj_SetFillColor(path, (fc >> 16) & 0xFF, (fc >> 8) & 0xFF, fc & 0xFF, (fc >> 24) & 0xFF);
          }
          pdfium.FPDFAnnot_AppendObject(annot, path);
          if (params.note case final noteText? when noteText.isNotEmpty) {
            pdfium.FPDFAnnot_SetStringValue(
              annot,
              'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
              noteText.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
            );
          }
          return pdfium.FPDFPage_GetAnnotCount(page) - 1;
        } finally {
          if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
          if (page != nullptr) pdfium.FPDF_ClosePage(page);
        }
      },
      (
        document: document.document.address,
        pageNumber: pageNumber,
        xs: xs,
        ys: ys,
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        closed: closed,
        strokeWidth: strokeWidth,
        color: color,
        fillColor: fillColor,
        note: note,
      ),
    );
  }

  @override
  Future<int?> addTextMarkupAnnotation({
    required PdfTextMarkupAnnotationType type,
    required List<PdfRect> rects,
    int color = 0xFFFF8C00,
    String? note,
  }) async {
    if (document.isDisposed || !isLoaded || rects.isEmpty) return null;
    final lefts = <double>[];
    final tops = <double>[];
    final rights = <double>[];
    final bottoms = <double>[];
    var minL = double.infinity;
    var maxT = double.negativeInfinity;
    var maxR = double.negativeInfinity;
    var minB = double.infinity;
    for (final r in rects) {
      final l = (r.left < r.right ? r.left : r.right) + bbLeft;
      final ri = (r.left < r.right ? r.right : r.left) + bbLeft;
      final b = (r.bottom < r.top ? r.bottom : r.top) + bbBottom;
      final t = (r.bottom < r.top ? r.top : r.bottom) + bbBottom;
      lefts.add(l);
      tops.add(t);
      rights.add(ri);
      bottoms.add(b);
      if (l < minL) minL = l;
      if (t > maxT) maxT = t;
      if (ri > maxR) maxR = ri;
      if (b < minB) minB = b;
    }
    final subtype = switch (type) {
      PdfTextMarkupAnnotationType.highlight => pdfium_bindings.FPDF_ANNOT_HIGHLIGHT,
      PdfTextMarkupAnnotationType.underline => pdfium_bindings.FPDF_ANNOT_UNDERLINE,
      PdfTextMarkupAnnotationType.strikethrough => pdfium_bindings.FPDF_ANNOT_STRIKEOUT,
      PdfTextMarkupAnnotationType.squiggly => pdfium_bindings.FPDF_ANNOT_SQUIGGLY,
    };

    return await document._computeWithArena(
      (arena, params) {
        pdfium_bindings.FPDF_PAGE page = nullptr;
        pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
        try {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          page = _loadPageForFontReport(doc, params.pageNumber - 1);
          if (page == nullptr) return null;
          annot = pdfium.FPDFPage_CreateAnnot(page, params.subtype);
          if (annot == nullptr) return null;

          final rectPtr = arena<pdfium_bindings.FS_RECTF>();
          rectPtr.ref
            ..left = params.minL
            ..top = params.maxT
            ..right = params.maxR
            ..bottom = params.minB;
          pdfium.FPDFAnnot_SetRect(annot, rectPtr);

          final quad = arena<pdfium_bindings.FS_QUADPOINTSF>();
          for (var i = 0; i < params.lefts.length; i++) {
            final l = params.lefts[i];
            final t = params.tops[i];
            final r = params.rights[i];
            final b = params.bottoms[i];
            quad.ref
              ..x1 = l
              ..y1 = t
              ..x2 = r
              ..y2 = t
              ..x3 = l
              ..y3 = b
              ..x4 = r
              ..y4 = b;
            pdfium.FPDFAnnot_AppendAttachmentPoints(annot, quad);
          }

          final a = (params.color >>> 24) & 0xFF;
          final cr = (params.color >>> 16) & 0xFF;
          final cg = (params.color >>> 8) & 0xFF;
          final cb = params.color & 0xFF;
          pdfium.FPDFAnnot_SetColor(
            annot,
            pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
            cr,
            cg,
            cb,
            a,
          );

          if (params.note case final noteText? when noteText.isNotEmpty) {
            pdfium.FPDFAnnot_SetStringValue(
              annot,
              'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
              noteText.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
            );
          }
          return pdfium.FPDFPage_GetAnnotCount(page) - 1;
        } finally {
          if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
          if (page != nullptr) pdfium.FPDF_ClosePage(page);
        }
      },
      (
        document: document.document.address,
        pageNumber: pageNumber,
        subtype: subtype,
        lefts: lefts,
        tops: tops,
        rights: rights,
        bottoms: bottoms,
        minL: minL,
        maxT: maxT,
        maxR: maxR,
        minB: minB,
        color: color,
        note: note,
      ),
    );
  }

  @override
  Future<int?> addStickyNoteAnnotation({
    required PdfRect rect,
    int color = 0xFFFF8C00,
    String? note,
    PdfPoint? cardOffset,
  }) async {
    if (document.isDisposed || !isLoaded) return null;
    final left = (rect.left < rect.right ? rect.left : rect.right) + bbLeft;
    final right = (rect.left < rect.right ? rect.right : rect.left) + bbLeft;
    final bottom = (rect.bottom < rect.top ? rect.bottom : rect.top) + bbBottom;
    final top = (rect.bottom < rect.top ? rect.top : rect.bottom) + bbBottom;
    final dxStr = cardOffset == null ? '' : cardOffset.x.toStringAsFixed(2);
    final dyStr = cardOffset == null ? '' : cardOffset.y.toStringAsFixed(2);
    final subj = 'chintok_note:$dxStr,$dyStr,${color.toRadixString(16)}';

    return await document._computeWithArena(
      (arena, params) {
        pdfium_bindings.FPDF_PAGE page = nullptr;
        pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
        try {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          page = _loadPageForFontReport(doc, params.pageNumber - 1);
          if (page == nullptr) return null;
          annot = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
          if (annot == nullptr) return null;
          final rectPtr = arena<pdfium_bindings.FS_RECTF>();
          rectPtr.ref
            ..left = params.left
            ..top = params.top
            ..right = params.right
            ..bottom = params.bottom;
          pdfium.FPDFAnnot_SetRect(annot, rectPtr);

          final l = params.left + 1.5;
          final r = params.right - 1.5;
          final b = params.bottom + 1.5;
          final t = params.top - 1.5;
          final w = r - l;
          final h = t - b;
          final bodyBottom = b + h * 0.24;
          final cr = (params.color >> 16) & 0xFF;
          final cg = (params.color >> 8) & 0xFF;
          final cb = params.color & 0xFF;

          final bubble = pdfium.FPDFPageObj_CreateNewPath(l + 2.5, t);
          if (bubble != nullptr) {
            pdfium.FPDFPath_LineTo(bubble, r - 2.5, t);
            pdfium.FPDFPath_LineTo(bubble, r, t - 2.5);
            pdfium.FPDFPath_LineTo(bubble, r, bodyBottom + 2.5);
            pdfium.FPDFPath_LineTo(bubble, r - 2.5, bodyBottom);
            pdfium.FPDFPath_LineTo(bubble, l + w * 0.42, bodyBottom);
            pdfium.FPDFPath_LineTo(bubble, l + w * 0.22, b);
            pdfium.FPDFPath_LineTo(bubble, l + w * 0.24, bodyBottom);
            pdfium.FPDFPath_LineTo(bubble, l + 2.5, bodyBottom);
            pdfium.FPDFPath_LineTo(bubble, l, bodyBottom + 2.5);
            pdfium.FPDFPath_LineTo(bubble, l, t - 2.5);
            pdfium.FPDFPath_Close(bubble);
            pdfium.FPDFPath_SetDrawMode(bubble, pdfium_bindings.FPDF_FILLMODE_WINDING, 1);
            pdfium.FPDFPageObj_SetFillColor(bubble, cr, cg, cb, 255);
            pdfium.FPDFPageObj_SetStrokeColor(bubble, 35, 35, 38, 255);
            pdfium.FPDFPageObj_SetStrokeWidth(bubble, 1.1);
            pdfium.FPDFPageObj_SetLineJoin(bubble, 1);
            pdfium.FPDFAnnot_AppendObject(annot, bubble);
          }

          final lx = l + w * 0.22;
          final rx = r - w * 0.22;
          if (rx > lx) {
            for (final f in const [0.24, 0.40, 0.56]) {
              final y = t - h * f;
              final endX = f == 0.56 ? lx + (rx - lx) * 0.65 : rx;
              final line = pdfium.FPDFPageObj_CreateNewPath(lx, y);
              if (line != nullptr) {
                pdfium.FPDFPath_LineTo(line, endX, y);
                pdfium.FPDFPath_SetDrawMode(line, pdfium_bindings.FPDF_FILLMODE_NONE, 1);
                pdfium.FPDFPageObj_SetStrokeColor(line, 35, 35, 38, 255);
                pdfium.FPDFPageObj_SetStrokeWidth(line, 1.0);
                pdfium.FPDFPageObj_SetLineCap(line, 1);
                pdfium.FPDFAnnot_AppendObject(annot, line);
              }
            }
          }

          pdfium.FPDFAnnot_SetStringValue(
            annot,
            'Subj'.toNativeUtf8(allocator: arena).cast<Char>(),
            params.subj.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
          );
          if (params.note case final noteText? when noteText.isNotEmpty) {
            pdfium.FPDFAnnot_SetStringValue(
              annot,
              'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
              noteText.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
            );
          }
          return pdfium.FPDFPage_GetAnnotCount(page) - 1;
        } finally {
          if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
          if (page != nullptr) pdfium.FPDF_ClosePage(page);
        }
      },
      (
        document: document.document.address,
        pageNumber: pageNumber,
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        color: color,
        note: note,
        subj: subj,
      ),
    );
  }

  List<String> _wrapTextBoxLines(String text, double maxWidth, double fontSize) {
    final charW = (fontSize * 0.54).clamp(2.0, 200.0);
    final maxChars = (maxWidth / charW).floor().clamp(1, 2000);
    final lines = <String>[];
    for (final para in text.split('\n')) {
      if (para.isEmpty) {
        lines.add('');
        continue;
      }
      var current = '';
      for (final word in para.split(' ')) {
        if (current.isEmpty) {
          if (word.length <= maxChars) {
            current = word;
          } else {
            for (var i = 0; i < word.length; i += maxChars) {
              final chunk = word.substring(i, min(i + maxChars, word.length));
              if (i + maxChars < word.length) {
                lines.add(chunk);
              } else {
                current = chunk;
              }
            }
          }
        } else if (current.length + 1 + word.length <= maxChars) {
          current = '$current $word';
        } else {
          lines.add(current);
          current = word;
        }
      }
      if (current.isNotEmpty) lines.add(current);
    }
    return lines.isEmpty ? [''] : lines;
  }

  @override
  Future<int?> addTextBoxAnnotation({
    required PdfRect rect,
    required String text,
    int color = 0xFF1C1C1E,
    double fontSize = 14.0,
    double rotationDegrees = 0.0,
  }) async {
    if (document.isDisposed || !isLoaded) return null;
    final l = rect.left < rect.right ? rect.left : rect.right;
    final r = rect.left > rect.right ? rect.left : rect.right;
    final b = rect.bottom < rect.top ? rect.bottom : rect.top;
    final t = rect.bottom > rect.top ? rect.bottom : rect.top;
    final w = (r - l).abs();
    final h = (t - b).abs();
    final lines = _wrapTextBoxLines(text, (w - 8.0).clamp(16.0, w), fontSize);
    final colorHex = color.toRadixString(16).padLeft(8, '0');
    final subj =
        'chintok_text:${fontSize.toStringAsFixed(1)},${rotationDegrees.toStringAsFixed(1)},${w.toStringAsFixed(1)},${h.toStringAsFixed(1)},$colorHex';

    return await document._computeWithArena(
      (arena, params) {
        pdfium_bindings.FPDF_PAGE page = nullptr;
        pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
        try {
          final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
          page = pdfium.FPDF_LoadPage(doc, params.pageNumber - 1);
          if (page == nullptr) return null;
          annot = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
          if (annot == nullptr) return null;

          final rad = -params.rotationDegrees * pi / 180.0;
          final cosA = cos(rad);
          final sinA = sin(rad);
          final cx = (params.left + params.right) / 2.0;
          final cy = (params.bottom + params.top) / 2.0;

          // Compute rotated bounding rect so PDFium does not clip rotated text.
          final corners = [
            (params.left, params.bottom),
            (params.right, params.bottom),
            (params.right, params.top),
            (params.left, params.top),
          ];
          var minX = double.infinity;
          var maxX = -double.infinity;
          var minY = double.infinity;
          var maxY = -double.infinity;
          for (final (px, py) in corners) {
            final dx = px - cx;
            final dy = py - cy;
            final rx = cx + dx * cosA - dy * sinA;
            final ry = cy + dx * sinA + dy * cosA;
            if (rx < minX) minX = rx;
            if (rx > maxX) maxX = rx;
            if (ry < minY) minY = ry;
            if (ry > maxY) maxY = ry;
          }
          final rectPtr = arena<pdfium_bindings.FS_RECTF>();
          rectPtr.ref.left = minX;
          rectPtr.ref.top = maxY;
          rectPtr.ref.right = maxX;
          rectPtr.ref.bottom = minY;
          pdfium.FPDFAnnot_SetRect(annot, rectPtr);

          final ca = (params.color >> 24) & 0xFF;
          final cr = (params.color >> 16) & 0xFF;
          final cg = (params.color >> 8) & 0xFF;
          final cb = params.color & 0xFF;
          final lineH = params.fontSize * 1.25;
          final fontPtr = 'Helvetica'.toNativeUtf8(allocator: arena).cast<Char>();

          for (var i = 0; i < params.lines.length; i++) {
            final line = params.lines[i];
            if (line.isEmpty) continue;
            final lx = params.left + 4.0;
            final ly = params.top - 4.0 - params.fontSize * 0.9 - i * lineH;
            if (ly < params.bottom - params.fontSize) break;
            final textObj = pdfium.FPDFPageObj_NewTextObj(doc, fontPtr, params.fontSize);
            if (textObj == nullptr) continue;
            pdfium.FPDFText_SetText(textObj, line.toNativeUtf16(allocator: arena).cast<UnsignedShort>());
            pdfium.FPDFPageObj_SetFillColor(textObj, cr, cg, cb, ca);
            final dx = lx - cx;
            final dy = ly - cy;
            final rx = cx + dx * cosA - dy * sinA;
            final ry = cy + dx * sinA + dy * cosA;
            pdfium.FPDFPageObj_Transform(textObj, cosA, sinA, -sinA, cosA, rx, ry);
            pdfium.FPDFAnnot_AppendObject(annot, textObj);
          }

          pdfium.FPDFAnnot_SetStringValue(
            annot,
            'Subj'.toNativeUtf8(allocator: arena).cast<Char>(),
            params.subj.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
          );
          pdfium.FPDFAnnot_SetStringValue(
            annot,
            'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
            params.text.toNativeUtf16(allocator: arena).cast<UnsignedShort>(),
          );
          return pdfium.FPDFPage_GetAnnotCount(page) - 1;
        } finally {
          if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
          if (page != nullptr) pdfium.FPDF_ClosePage(page);
        }
      },
      (
        document: document.document.address,
        pageNumber: pageNumber,
        left: l + bbLeft,
        top: t + bbBottom,
        right: r + bbLeft,
        bottom: b + bbBottom,
        color: color,
        fontSize: fontSize,
        rotationDegrees: rotationDegrees,
        lines: lines,
        text: text,
        subj: subj,
      ),
    );
  }

  @override
  Future<List<PdfEditableAnnotation>> loadEditableAnnotations() async {
    if (document.isDisposed || !isLoaded) return const [];
    return await document._computeWithArena((arena, params) {
      pdfium_bindings.FPDF_PAGE page = nullptr;
      try {
        final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
        page = _loadPageForFontReport(doc, params.pageNumber - 1);
        if (page == nullptr) return const <PdfEditableAnnotation>[];
        final count = pdfium.FPDFPage_GetAnnotCount(page);
        final rectPtr = arena<pdfium_bindings.FS_RECTF>();
        final r = arena<UnsignedInt>();
        final g = arena<UnsignedInt>();
        final b = arena<UnsignedInt>();
        final a = arena<UnsignedInt>();
        final hr = arena<Float>();
        final vr = arena<Float>();
        final bw = arena<Float>();
        final result = <PdfEditableAnnotation>[];

        for (var i = 0; i < count; i++) {
          final annot = pdfium.FPDFPage_GetAnnot(page, i);
          if (annot == nullptr) continue;
          try {
            final sub = pdfium.FPDFAnnot_GetSubtype(annot);
            final subjStr = _getAnnotField('Subj', annot, arena);
            final isStampInk = sub == pdfium_bindings.FPDF_ANNOT_STAMP && subjStr == 'chintok_ink';
            final isStampNote =
                sub == pdfium_bindings.FPDF_ANNOT_STAMP && (subjStr?.startsWith('chintok_note:') ?? false);
            final isStampText =
                sub == pdfium_bindings.FPDF_ANNOT_STAMP && (subjStr?.startsWith('chintok_text:') ?? false);
            final editableSub = switch (sub) {
              pdfium_bindings.FPDF_ANNOT_SQUARE => PdfEditableAnnotSubtype.rectangle,
              pdfium_bindings.FPDF_ANNOT_CIRCLE => PdfEditableAnnotSubtype.oval,
              pdfium_bindings.FPDF_ANNOT_INK => PdfEditableAnnotSubtype.ink,
              pdfium_bindings.FPDF_ANNOT_STAMP =>
                isStampNote
                    ? PdfEditableAnnotSubtype.stickyNote
                    : (isStampText
                          ? PdfEditableAnnotSubtype.freeText
                          : (isStampInk ? PdfEditableAnnotSubtype.ink : PdfEditableAnnotSubtype.rectangle)),
              pdfium_bindings.FPDF_ANNOT_HIGHLIGHT => PdfEditableAnnotSubtype.highlight,
              pdfium_bindings.FPDF_ANNOT_UNDERLINE => PdfEditableAnnotSubtype.underline,
              pdfium_bindings.FPDF_ANNOT_STRIKEOUT => PdfEditableAnnotSubtype.strikethrough,
              pdfium_bindings.FPDF_ANNOT_SQUIGGLY => PdfEditableAnnotSubtype.squiggly,
              pdfium_bindings.FPDF_ANNOT_TEXT => PdfEditableAnnotSubtype.stickyNote,
              _ => null,
            };
            if (editableSub == null) continue;
            if (pdfium.FPDFAnnot_GetRect(annot, rectPtr) == 0) continue;
            final pdfRect = PdfRect(
              rectPtr.ref.left - params.bbLeft,
              rectPtr.ref.top - params.bbBottom,
              rectPtr.ref.right - params.bbLeft,
              rectPtr.ref.bottom - params.bbBottom,
            );
            var color = 0xFFFF2D20;
            final gotAnnotColor =
                pdfium.FPDFAnnot_GetColor(
                  annot,
                  pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
                  r,
                  g,
                  b,
                  a,
                ) !=
                0;
            if (gotAnnotColor) {
              color = ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
            } else if (pdfium.FPDFAnnot_GetObjectCount(annot) > 0) {
              final obj = pdfium.FPDFAnnot_GetObject(annot, 0);
              if (obj != nullptr) {
                final preferFill =
                    sub == pdfium_bindings.FPDF_ANNOT_HIGHLIGHT || sub == pdfium_bindings.FPDF_ANNOT_TEXT;
                final ok = preferFill
                    ? (pdfium.FPDFPageObj_GetFillColor(obj, r, g, b, a) != 0 ||
                          pdfium.FPDFPageObj_GetStrokeColor(obj, r, g, b, a) != 0)
                    : (pdfium.FPDFPageObj_GetStrokeColor(obj, r, g, b, a) != 0 ||
                          pdfium.FPDFPageObj_GetFillColor(obj, r, g, b, a) != 0);
                if (ok) {
                  color =
                      ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
                }
              }
            }
            int? fillColor;
            if (sub == pdfium_bindings.FPDF_ANNOT_STAMP && pdfium.FPDFAnnot_GetObjectCount(annot) > 0) {
              final obj = pdfium.FPDFAnnot_GetObject(annot, 0);
              if (obj != nullptr) {
                if (pdfium.FPDFPageObj_GetStrokeColor(obj, r, g, b, a) != 0) {
                  color =
                      ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
                }
                if (pdfium.FPDFPageObj_GetFillColor(obj, r, g, b, a) != 0 && (a.value & 0xFF) > 0) {
                  fillColor =
                      ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
                }
              }
            } else if (pdfium.FPDFAnnot_GetColor(
                      annot,
                      pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor,
                      r,
                      g,
                      b,
                      a,
                    ) !=
                    0 &&
                (a.value & 0xFF) > 0) {
              fillColor =
                  ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
            }
            var strokeWidth = 2.0;
            if (sub == pdfium_bindings.FPDF_ANNOT_STAMP && pdfium.FPDFAnnot_GetObjectCount(annot) > 0) {
              final obj = pdfium.FPDFAnnot_GetObject(annot, 0);
              if (obj != nullptr && pdfium.FPDFPageObj_GetStrokeWidth(obj, bw) != 0 && bw.value > 0) {
                strokeWidth = bw.value;
              }
            } else if (pdfium.FPDFAnnot_GetBorder(annot, hr, vr, bw) != 0 && bw.value > 0) {
              strokeWidth = bw.value;
            }
            final inkPts = <PdfPoint>[];
            if (editableSub == PdfEditableAnnotSubtype.ink) {
              if (sub == pdfium_bindings.FPDF_ANNOT_STAMP && pdfium.FPDFAnnot_GetObjectCount(annot) > 0) {
                final obj = pdfium.FPDFAnnot_GetObject(annot, 0);
                if (obj != nullptr) {
                  final segCount = pdfium.FPDFPath_CountSegments(obj);
                  final px = arena<Float>();
                  final py = arena<Float>();
                  for (var k = 0; k < segCount; k++) {
                    final seg = pdfium.FPDFPath_GetPathSegment(obj, k);
                    if (seg != nullptr && pdfium.FPDFPathSegment_GetPoint(seg, px, py) != 0) {
                      inkPts.add(PdfPoint(px.value - params.bbLeft, py.value - params.bbBottom));
                    }
                  }
                }
              } else if (pdfium.FPDFAnnot_GetInkListCount(annot) > 0) {
                final ptCount = pdfium.FPDFAnnot_GetInkListPath(annot, 0, nullptr, 0);
                if (ptCount > 0) {
                  final ptsPtr = arena<pdfium_bindings.FS_POINTF>(ptCount);
                  pdfium.FPDFAnnot_GetInkListPath(annot, 0, ptsPtr, ptCount);
                  for (var k = 0; k < ptCount; k++) {
                    inkPts.add(PdfPoint(ptsPtr[k].x - params.bbLeft, ptsPtr[k].y - params.bbBottom));
                  }
                }
              }
            }
            final quadRects = <PdfRect>[];
            if ((editableSub == PdfEditableAnnotSubtype.highlight ||
                    editableSub == PdfEditableAnnotSubtype.underline ||
                    editableSub == PdfEditableAnnotSubtype.strikethrough ||
                    editableSub == PdfEditableAnnotSubtype.squiggly) &&
                pdfium.FPDFAnnot_HasAttachmentPoints(annot) != 0) {
              final qCount = pdfium.FPDFAnnot_CountAttachmentPoints(annot);
              final quadPtr = arena<pdfium_bindings.FS_QUADPOINTSF>();
              for (var q = 0; q < qCount; q++) {
                if (pdfium.FPDFAnnot_GetAttachmentPoints(annot, q, quadPtr) != 0) {
                  final qr = quadPtr.ref;
                  final xs = [qr.x1, qr.x2, qr.x3, qr.x4];
                  final ys = [qr.y1, qr.y2, qr.y3, qr.y4];
                  var minX = xs.first;
                  var maxX = xs.first;
                  var minY = ys.first;
                  var maxY = ys.first;
                  for (final x in xs) {
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                  }
                  for (final y in ys) {
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                  }
                  quadRects.add(
                    PdfRect(minX - params.bbLeft, maxY - params.bbBottom, maxX - params.bbLeft, minY - params.bbBottom),
                  );
                }
              }
            }
            PdfPoint? cardOffset;
            if (editableSub == PdfEditableAnnotSubtype.stickyNote &&
                subjStr != null &&
                subjStr.startsWith('chintok_note:')) {
              final parts = subjStr.substring('chintok_note:'.length).split(',');
              if (parts.length >= 2) {
                final dx = double.tryParse(parts[0]);
                final dy = double.tryParse(parts[1]);
                if (dx != null && dy != null) cardOffset = PdfPoint(dx, dy);
              }
              if (parts.length >= 3) {
                final parsedColor = int.tryParse(parts[2], radix: 16);
                if (parsedColor != null) color = parsedColor;
              }
            }
            var fontSize = 14.0;
            var rotationDegrees = 0.0;
            var finalRect = pdfRect;
            if (editableSub == PdfEditableAnnotSubtype.freeText &&
                subjStr != null &&
                subjStr.startsWith('chintok_text:')) {
              final parts = subjStr.substring('chintok_text:'.length).split(',');
              if (parts.isNotEmpty) {
                fontSize = double.tryParse(parts[0]) ?? 14.0;
              }
              if (parts.length >= 2) {
                rotationDegrees = double.tryParse(parts[1]) ?? 0.0;
              }
              if (parts.length >= 4) {
                final w = double.tryParse(parts[2]);
                final h = double.tryParse(parts[3]);
                if (w != null && h != null) {
                  final cx = (pdfRect.left + pdfRect.right) / 2.0;
                  final cy = (pdfRect.bottom + pdfRect.top) / 2.0;
                  finalRect = PdfRect(cx - w / 2.0, cy + h / 2.0, cx + w / 2.0, cy - h / 2.0);
                }
              }
              if (parts.length >= 5) {
                final parsedColor = int.tryParse(parts[4], radix: 16);
                if (parsedColor != null) color = parsedColor;
              }
            }
            result.add(
              PdfEditableAnnotation(
                annotIndex: i,
                pageNumber: params.pageNumber,
                subtype: editableSub,
                rect: finalRect,
                color: color,
                strokeWidth: strokeWidth,
                fillColor: fillColor,
                note: _getAnnotField('Contents', annot, arena),
                inkPoints: inkPts,
                quadRects: quadRects,
                cardOffset: cardOffset,
                fontSize: fontSize,
                rotationDegrees: rotationDegrees,
              ),
            );
          } finally {
            pdfium.FPDFPage_CloseAnnot(annot);
          }
        }
        return result;
      } finally {
        if (page != nullptr) pdfium.FPDF_ClosePage(page);
      }
    }, (document: document.document.address, pageNumber: pageNumber, bbLeft: bbLeft, bbBottom: bbBottom));
  }

  @override
  Future<bool> removeAnnotation(int annotIndex) async {
    if (document.isDisposed || !isLoaded || annotIndex < 0) return false;
    return await document._computeWithArena((arena, params) {
      pdfium_bindings.FPDF_PAGE page = nullptr;
      try {
        final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
        page = _loadPageForFontReport(doc, params.pageNumber - 1);
        if (page == nullptr) return false;
        return pdfium.FPDFPage_RemoveAnnot(page, params.annotIndex) != 0;
      } finally {
        if (page != nullptr) pdfium.FPDF_ClosePage(page);
      }
    }, (document: document.document.address, pageNumber: pageNumber, annotIndex: annotIndex));
  }

  static PdfRect _rectFromLTRBBuffer(Pointer<Double> buffer, double bbLeft, double bbBottom) {
    final left = buffer[0] - bbLeft;
    final top = buffer[1] - bbBottom;
    final right = buffer[2] - bbLeft;
    final bottom = buffer[3] - bbBottom;
    return PdfRect(left, top, right, bottom);
  }
}

typedef _ImageObjectsParams = ({int docHandle, int pageNumber, double bbLeft, double bbBottom});

typedef _BoundsRect = ({double left, double bottom, double right, double top});

typedef _ImageObjectInfo = ({
  List<int> path,
  bool clippedEmpty,
  double left,
  double top,
  double right,
  double bottom,
  double unclippedLeft,
  double unclippedTop,
  double unclippedRight,
  double unclippedBottom,
  List<double>? transform,
  int width,
  int height,
});

typedef _ImageObjectWalker = ({
  Pointer<pdfium_bindings.FS_QUADPOINTSF> quad,
  Pointer<UnsignedInt> sizes,
  Pointer<pdfium_bindings.FS_MATRIX> matrix,
  Pointer<Float> pointX,
  Pointer<Float> pointY,
  List<_ImageObjectInfo> infos,
});

typedef _DecodeImageParams = ({int docHandle, int pageNumber, List<int> path, int width, int height});

typedef _RawImageData = ({int width, int height, PdfPixelFormat format, Uint8List pixels});

/// [PdfPageImageObject] of the PDFium backend.
///
/// The object is identified by its index path (through nested form objects) because the native page is loaded and
/// closed for every worker call.
class _PdfPageImageObjectPdfium implements PdfPageImageObject {
  _PdfPageImageObjectPdfium._({
    required this.page,
    required this.path,
    required this.bounds,
    required this.clippedBounds,
    required this.transform,
    required this.width,
    required this.height,
  });

  @override
  final _PdfPagePdfium page;

  /// Index of the object in the page, followed by its index in each enclosing form object.
  final List<int> path;

  @override
  final PdfRect bounds;

  final PdfRect? clippedBounds;
  final List<double>? transform;

  @override
  late final PdfPageClippedImage? clipped = clippedBounds == null
      ? null
      : PdfPageClippedImage.fromPlacement(image: this, bounds: clippedBounds!, transform: transform);

  @override
  final int width;

  @override
  final int height;

  @override
  Future<PdfRawImage?> loadImage() async {
    final document = page.document;
    if (!page._canReadPageObjects) return null;
    final data = await document._computeWithArena(_PdfPagePdfium._decodeImageObject, (
      docHandle: document.document.address,
      pageNumber: page.pageNumber,
      path: path,
      width: width,
      height: height,
    ));
    if (data == null || !page._canReadPageObjects) return null;
    return PdfRawImage.create(data.pixels, width: data.width, height: data.height, format: data.format);
  }
}

typedef _PdfiumRenderParams = ({
  PdfDarkModeToneCurve? curve,
  bool preserveVectorArtwork,
  bool invert,
  int document,
  int pageNumber,
  int x,
  int y,
  int width,
  int height,
  int fullWidth,
  int fullHeight,
  int backgroundColor,
  int rotation,
  PdfAnnotationRenderingMode annotationRenderingMode,
  int flags,
  bool premultipliedAlpha,
  int formHandle,
  int formInfo,
  int cancelFlag,
});

Future<R> _computeWithIdlePdfium<M, R>(R Function(M message) callback, M message) => BackgroundWorker.computeTask(
  (params) => _PdfiumIdleTask((arena, message) => params.callback(message), params.message, null),
  (callback: callback, message: message),
);

class _PdfiumIdleTask<M, R> extends BackgroundWorkerTask<R> {
  _PdfiumIdleTask(this.callback, this.message, this.documents, {this.cancellationAddress = 0});
  final R Function(Arena arena, M message) callback;
  final M message;
  final List<int>? documents;
  final int cancellationAddress;
  late R _result;

  @override
  bool get isCanceled => cancellationAddress != 0 && Pointer<Bool>.fromAddress(cancellationAddress).value;

  @override
  bool get isReady => isCanceled || !_PdfiumRenderTask._activePages.any((page) => documents?.contains(page.$1) ?? true);

  @override
  bool run() {
    _result = using((arena) => callback(arena, message));
    return true;
  }

  @override
  R get result => _result;

  @override
  void dispose() {}
}

/// Runs a caller's task only while no progressive render is paused on its document (or on any document).
class _CooperativeTask<R> extends BackgroundWorkerTask<_WithMissingFonts<R>> {
  _CooperativeTask(this._task, this._document) : _missingFonts = _MissingFonts(documentAddress: _document);
  final BackgroundWorkerTask<R> _task;
  final int? _document;
  final _MissingFonts _missingFonts;

  bool get _isDocumentIdle => !_PdfiumRenderTask._activePages.any((page) => _document == null || page.$1 == _document);

  @override
  bool get isCanceled => _isDocumentIdle && _task.isCanceled;

  @override
  bool get isReady => _isDocumentIdle && (_task.isCanceled || _task.isReady);

  @override
  bool run() => _missingFonts.run(_task.run);

  @override
  _WithMissingFonts<R> get result => _WithMissingFonts(_task.result, _missingFonts);

  @override
  void dispose() => _missingFonts.run(_task.dispose);
}

class _PdfiumRenderTask extends BackgroundWorkerTask<_WithMissingFonts<int>> {
  _PdfiumRenderTask(this.params) : _missingFonts = _MissingFonts(documentAddress: params.document);
  final _PdfiumRenderParams params;
  final _MissingFonts _missingFonts;
  static const _maxActiveBytes = 64 * 1024 * 1024;
  static const _maxActiveTasks = 4;
  static final _activePages = <(int, int)>{};
  static var _activeBytes = 0;

  int get _bytes => params.width * params.height * 4;
  (int, int) get _pageKey => (params.document, params.pageNumber);
  final _slice = Stopwatch();
  Pointer<Uint8> _buffer = nullptr;
  pdfium_bindings.FPDF_BITMAP _bitmap = nullptr;
  pdfium_bindings.FPDF_PAGE _page = nullptr;
  Pointer<pdfium_bindings.IFSDK_PAUSE> _pause = nullptr;
  NativeCallable<Int Function(Pointer<pdfium_bindings.IFSDK_PAUSE>)>? _pauseCallback;
  var _admitted = false;
  var _renderStarted = false;
  var _renderComplete = false;
  var _convertedBytes = 0;
  var _result = 0;

  @override
  bool get isCanceled => Pointer<Bool>.fromAddress(params.cancelFlag).value;

  @override
  bool get isReady =>
      isCanceled ||
      _admitted ||
      (!_activePages.contains(_pageKey) &&
          _activePages.length < _maxActiveTasks &&
          (_activeBytes == 0 || _activeBytes + _bytes <= _maxActiveBytes));

  @override
  bool run() => _missingFonts.run(_run);

  bool _run() {
    if (isCanceled) return true;
    if (_renderComplete) return _finishRendering();
    if (!_admitted) {
      _activePages.add(_pageKey);
      _activeBytes += _bytes;
      _admitted = true;
      _buffer = malloc<Uint8>(_bytes);
      _bitmap = pdfium.FPDFBitmap_CreateEx(
        params.width,
        params.height,
        pdfium_bindings.FPDFBitmap_BGRA,
        _buffer.cast(),
        params.width * 4,
      );
      if (_bitmap == nullptr) throw PdfException('FPDFBitmap_CreateEx(${params.width}, ${params.height}) failed.');
      _page = _loadPageForFontReport(pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document), params.pageNumber - 1);
      if (_page == nullptr) throw PdfException('FPDF_LoadPage(${params.pageNumber}) failed.');
      if (isCanceled) return true;
      final curve = params.curve;
      if (curve != null) _applyToneCurve(curve);
      if (isCanceled) return true;
      pdfium.FPDFBitmap_FillRect(_bitmap, 0, 0, params.width, params.height, params.backgroundColor);
      _pause = calloc<pdfium_bindings.IFSDK_PAUSE>();
      _pauseCallback = NativeCallable<Int Function(Pointer<pdfium_bindings.IFSDK_PAUSE>)>.isolateLocal(
        (Pointer<pdfium_bindings.IFSDK_PAUSE> _) => isCanceled || _slice.elapsedMilliseconds >= 8 ? 1 : 0,
        exceptionalReturn: 1,
      );
      _pause.ref
        ..version = 1
        ..NeedToPauseNow = _pauseCallback!.nativeFunction;
    }

    // PDFium decides where pauses are possible; parsing and individual objects may exceed the requested slice.
    _slice
      ..reset()
      ..start();
    final int status;
    if (!_renderStarted) {
      _renderStarted = true;
      final flags =
          params.flags |
          (params.annotationRenderingMode != PdfAnnotationRenderingMode.none ? pdfium_bindings.FPDF_ANNOT : 0);
      status = pdfium.FPDF_RenderPageBitmap_Start(
        _bitmap,
        _page,
        -params.x,
        -params.y,
        params.fullWidth,
        params.fullHeight,
        params.rotation,
        flags,
        _pause,
      );
    } else {
      status = pdfium.FPDF_RenderPage_Continue(_page, _pause);
    }
    _slice.stop();
    if (isCanceled) return true;
    if (status == pdfium_bindings.FPDF_RENDER_TOBECONTINUED) return false;
    if (status != pdfium_bindings.FPDF_RENDER_DONE) {
      throw PdfException('PDFium progressive rendering failed ($status).');
    }

    pdfium.FPDF_RenderPage_Close(_page);
    _renderStarted = false;
    if (params.formHandle != 0 && params.annotationRenderingMode == PdfAnnotationRenderingMode.annotationAndForms) {
      pdfium.FPDF_FFLDraw(
        pdfium_bindings.FPDF_FORMHANDLE.fromAddress(params.formHandle),
        _bitmap,
        _page,
        -params.x,
        -params.y,
        params.fullWidth,
        params.fullHeight,
        params.rotation,
        params.flags,
      );
    }
    if (isCanceled) return true;
    _renderComplete = true;
    return _finishRendering();
  }

  // Each render loads its own page handle and closes it without generating or saving content.
  void _applyToneCurve(PdfDarkModeToneCurve curve) => using((arena) {
    final rgba = arena<UnsignedInt>(4);
    final objects = [
      for (var i = 0, n = pdfium.FPDFPage_CountObjects(_page); i < n; i++) pdfium.FPDFPage_GetObject(_page, i),
    ];
    final visited = <int>{};
    while (objects.isNotEmpty && !isCanceled) {
      final object = objects.removeLast();
      if (object == nullptr || !visited.add(object.address)) continue;
      final type = pdfium.FPDFPageObj_GetType(object);
      if (type == pdfium_bindings.FPDF_PAGEOBJ_FORM) {
        // A Form XObject is a grouped drawing. With vector artwork preservation
        // enabled, keep the group intact, including its vector labels.
        if (params.preserveVectorArtwork) continue;
        for (var i = 0, n = pdfium.FPDFFormObj_CountObjects(object); i < n; i++) {
          objects.add(pdfium.FPDFFormObj_GetObject(object, i));
        }
      } else if (type == pdfium_bindings.FPDF_PAGEOBJ_PATH || type == pdfium_bindings.FPDF_PAGEOBJ_TEXT) {
        for (final stroke in [false, true]) {
          final read = stroke ? pdfium.FPDFPageObj_GetStrokeColor : pdfium.FPDFPageObj_GetFillColor;
          if (read(object, rgba, rgba + 1, rgba + 2, rgba + 3) == 0) continue;
          final color = curve.transformRgb(rgba[0], rgba[1], rgba[2]);
          final write = stroke ? pdfium.FPDFPageObj_SetStrokeColor : pdfium.FPDFPageObj_SetFillColor;
          write(object, color >> 16, (color >> 8) & 255, color & 255, rgba[3]);
        }
      }
    }
  });

  bool _finishRendering() {
    if (isCanceled) return true;
    if (params.premultipliedAlpha || params.invert) {
      // Check cancellation in bounded chunks, and yield after a short time slice without scheduling every chunk.
      const bytesPerChunk = 64 * 1024 * 4;
      final pixels = _buffer;
      final length = _bytes;
      _slice
        ..reset()
        ..start();
      do {
        final end = min(_convertedBytes + bytesPerChunk, length);
        for (var i = _convertedBytes; i < end; i += 4) {
          if (params.invert) {
            pixels[i] ^= 255;
            pixels[i + 1] ^= 255;
            pixels[i + 2] ^= 255;
          }
          if (!params.premultipliedAlpha) continue;
          final alpha = pixels[i + 3];
          pixels[i] = pixels[i] * alpha ~/ 255;
          pixels[i + 1] = pixels[i + 1] * alpha ~/ 255;
          pixels[i + 2] = pixels[i + 2] * alpha ~/ 255;
        }
        _convertedBytes = end;
        if (isCanceled) return true;
      } while (_convertedBytes < length && _slice.elapsedMicroseconds < 4000);
      _slice.stop();
      if (_convertedBytes < length) return false;
    }
    _result = _buffer.address;
    _buffer = nullptr;
    return true;
  }

  @override
  _WithMissingFonts<int> get result => _WithMissingFonts(_result, _missingFonts);

  @override
  void dispose() => _missingFonts.run(_dispose);

  void _dispose() {
    if (_renderStarted) pdfium.FPDF_RenderPage_Close(_page);
    if (_page != nullptr) pdfium.FPDF_ClosePage(_page);
    if (_bitmap != nullptr) pdfium.FPDFBitmap_Destroy(_bitmap);
    _pauseCallback?.close();
    calloc.free(_pause);
    malloc.free(_buffer);
    if (_admitted) {
      _activePages.remove(_pageKey);
      _activeBytes -= _bytes;
    }
  }
}

class PdfPageRenderCancellationTokenPdfium extends PdfPageRenderCancellationToken {
  PdfPageRenderCancellationTokenPdfium(this.page);
  final PdfPage page;
  final _cancelFlags = <Pointer<Bool>>{};
  bool _canceled = false;

  @override
  bool get isCanceled => _canceled;

  void attach(Pointer<Bool> pointer) {
    _cancelFlags.add(pointer);
    if (_canceled) {
      pointer.value = true;
    }
  }

  void detach(Pointer<Bool> pointer) {
    _cancelFlags.remove(pointer);
  }

  @override
  Future<void> cancel() async {
    _canceled = true;
    for (final flag in _cancelFlags) {
      flag.value = true;
    }
  }
}

class _PdfImagePdfium extends PdfImage {
  @override
  final int width;
  @override
  final int height;
  @override
  Uint8List get pixels => _buffer.asTypedList(width * height * 4);

  final Pointer<Uint8> _buffer;

  _PdfImagePdfium._({required this.width, required this.height, required this._buffer});

  @override
  void dispose() {
    malloc.free(_buffer);
  }
}

extension _PointerExt<T extends NativeType> on Pointer<T> {
  Pointer<T> offset(int offsetInBytes) => Pointer.fromAddress(address + offsetInBytes);
}

PdfDest? _pdfDestFromDest(pdfium_bindings.FPDF_DEST dest, pdfium_bindings.FPDF_DOCUMENT document, Arena arena) {
  if (dest == nullptr) return null;
  final pul = arena<UnsignedLong>();
  final values = arena<pdfium_bindings.FS_FLOAT>(4);
  final pageIndex = pdfium.FPDFDest_GetDestPageIndex(document, dest);
  final type = pdfium.FPDFDest_GetView(dest, pul, values);
  if (type != 0) {
    return PdfDest(pageIndex + 1, PdfDestCommand.values[type], List.generate(pul.value, (index) => values[index]));
  }
  return null;
}

/// Native callable type for `FPDF_FILEACCESS.m_GetBlock`
typedef _NativeFileReadCallable =
    NativeCallable<
      Int Function(Pointer<Void> param, UnsignedLong position, Pointer<UnsignedChar> pBuf, UnsignedLong size)
    >;

/// Manages `FPDF_FILEACCESS` structure and its associated native callable.
class _FileAccess {
  _FileAccess._(this.fileAccess, this._nativeReadCallable);

  final Pointer<pdfium_bindings.FPDF_FILEACCESS> fileAccess;
  final _NativeFileReadCallable? _nativeReadCallable;

  static _FileAccess fromDataBuffer(Pointer<Void> bufferPtr, int length) {
    _NativeFileReadCallable? nativeReadCallable;
    Pointer<pdfium_bindings.FPDF_FILEACCESS>? fileAccessToRelease;
    try {
      final fileAccess = fileAccessToRelease = malloc<pdfium_bindings.FPDF_FILEACCESS>();
      fileAccess.ref.m_FileLen = length;

      nativeReadCallable = _NativeFileReadCallable.isolateLocal((
        Pointer<Void> param,
        int position,
        Pointer<UnsignedChar> pBuf,
        int size,
      ) {
        final dataPtr = bufferPtr.offset(position);
        final toCopy = min(size, length - position);
        if (toCopy <= 0) {
          return 0;
        }
        pBuf.cast<Uint8>().asTypedList(toCopy).setAll(0, dataPtr.cast<Uint8>().asTypedList(toCopy));
        return toCopy;
      }, exceptionalReturn: 0);

      fileAccess.ref.m_GetBlock = nativeReadCallable.nativeFunction;
      final result = _FileAccess._(fileAccess, nativeReadCallable);
      nativeReadCallable = null;
      fileAccessToRelease = null;
      return result;
    } catch (e) {
      rethrow;
    } finally {
      nativeReadCallable?.close();
      if (fileAccessToRelease != null) {
        malloc.free(fileAccessToRelease);
      }
    }
  }

  void dispose() {
    malloc.free(fileAccess);
    _nativeReadCallable?.close();
  }
}
