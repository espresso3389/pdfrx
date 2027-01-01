import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';

import 'annotation_canvas_overlay.dart';
import 'annotation_editor_controller.dart';
import 'annotation_toolbar.dart';
import 'annotations_view.dart';
import 'document_info_view.dart';
import 'form_editor_controller.dart';
import 'form_field_overlay.dart';
import 'google_fonts_resolver.dart';
import 'markers_view.dart';
import 'outline_view.dart';
import 'password_dialog.dart';
import 'pdf_io_helper.dart';
import 'search_view.dart';
import 'thumbnails_view.dart';
import 'viewer_theme.dart';

void main(List<String> args) {
  runApp(MyApp(fileOrUri: args.isNotEmpty ? args[0] : null));
}

class MyApp extends StatefulWidget {
  const MyApp({this.fileOrUri, super.key});

  final String? fileOrUri;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  ThemeMode _themeMode = ThemeMode.system;

  void _toggleTheme(BuildContext context) {
    final isCurrentlyDark =
        _themeMode == ThemeMode.dark ||
        (_themeMode == ThemeMode.system && MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    setState(() {
      _themeMode = isCurrentlyDark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'pdfrx Showcase Viewer',
      debugShowCheckedModeBanner: false,
      theme: ViewerTheme.light(),
      darkTheme: ViewerTheme.dark(),
      themeMode: _themeMode,
      home: Builder(
        builder: (context) => MainPage(fileOrUri: widget.fileOrUri, onToggleTheme: () => _toggleTheme(context)),
      ),
    );
  }
}

class MainPage extends StatefulWidget {
  const MainPage({this.fileOrUri, this.onToggleTheme, super.key});

  final String? fileOrUri;
  final VoidCallback? onToggleTheme;

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> with WidgetsBindingObserver {
  final documentRef = ValueNotifier<PdfDocumentRef?>(null);
  final controller = PdfViewerController();
  final showLeftPane = ValueNotifier<bool>(false);
  final outline = ValueNotifier<List<PdfOutlineNode>?>(null);
  final textSearcher = ValueNotifier<PdfTextSearcher?>(null);
  final _markers = <int, List<Marker>>{};
  final _fontManager = PdfFontManager.platform(resolvers: [CompositeGoogleFontsResolver()]);
  final _auxiliaryDocuments = <PdfDocument>[];
  final _pageInputController = TextEditingController(text: '1');
  late final _pageInputFocusNode = FocusNode(
    onKeyEvent: (node, event) {
      if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
        _cancelEditingPageNumber();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );

  List<PdfPageTextRange>? _textSelections;
  int _currentPageNumber = 1;
  int _pageCount = 0;
  double _currentZoom = 1.0;
  bool _isModified = false;
  bool _isBusy = false;
  bool _isEditingPageNumber = false;
  int _openCounter = 0;
  var _zoomFitMode = _ZoomFitMode.fitPage;

  // Layout & viewing preferences
  var _pageMode = _PageMode.continuous;
  var _paged = false;
  var _needCoverPage = true;
  var _isRightToLeft = false;

  // PDF dark mode preferences (PdfDarkModeSettings)
  var _pdfDarkMode = false;
  var _darkExcludeImages = true;
  var _darkPreserveVectorArtwork = false;
  var _darkTonePreset = DarkModeTonePreset.inverted;

  late final AnnotationEditorController _annotationController = AnnotationEditorController(
    onDocumentMutated: _markDocumentEdited,
    fontManager: _fontManager,
  );

  late final FormEditorController _formController = FormEditorController(
    onDocumentMutated: _markDocumentEdited,
    onValidationError: (message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));
    },
    onButtonAction: _handleFormButtonAction,
  );

  void _handleFormButtonAction(PdfFormActionResult result) {
    if (!mounted) return;
    if (result.uri != null) {
      unawaited(navigateToUrl(result.uri!));
      return;
    }
    if (result.dest != null && controller.isReady) {
      unawaited(controller.goToDest(result.dest));
      return;
    }
    if (result.namedAction != null && controller.isReady) {
      switch (result.namedAction) {
        case 'NextPage':
          if (_currentPageNumber < _pageCount) {
            unawaited(controller.goToPage(pageNumber: _currentPageNumber + 1));
          }
          return;
        case 'PrevPage':
          if (_currentPageNumber > 1) {
            unawaited(controller.goToPage(pageNumber: _currentPageNumber - 1));
          }
          return;
        case 'FirstPage':
          unawaited(controller.goToPage(pageNumber: 1));
          return;
        case 'LastPage':
          if (_pageCount > 0) {
            unawaited(controller.goToPage(pageNumber: _pageCount));
          }
          return;
      }
    }
    if (!result.didModifyForm) {
      final missing = _formController.findMissingRequiredFieldNames();
      final msg = missing.isNotEmpty
          ? 'Required field(s) missing: ${missing.join(', ')}'
          : 'All required fields are filled. Remote form submission is disabled.';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
    }
  }

  void _update() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onControllerChanged() {
    if (!mounted || !controller.isReady) return;
    final zoom = controller.currentZoom;
    final count = controller.pageCount;
    final page = controller.pageNumber ?? _currentPageNumber;
    if ((zoom - _currentZoom).abs() > 0.005 || count != _pageCount || page != _currentPageNumber) {
      setState(() {
        _currentZoom = zoom;
        _pageCount = count;
        _currentPageNumber = page;
      });
      _syncPageInputText();
    }
  }

  void _syncPageInputText() {
    if (_pageInputFocusNode.hasFocus) return;
    final text = _pageCount > 0 ? '$_currentPageNumber' : '';
    if (_pageInputController.text != text) {
      _pageInputController.text = text;
    }
  }

  void _onPageInputFocusChanged() {
    if (_pageInputFocusNode.hasFocus) {
      _pageInputController.selection = TextSelection(baseOffset: 0, extentOffset: _pageInputController.text.length);
    } else if (_isEditingPageNumber && mounted) {
      setState(() => _isEditingPageNumber = false);
      _syncPageInputText();
    }
  }

  void _startEditingPageNumber() {
    if (!controller.isReady || _pageCount <= 0) return;
    _pageInputController.text = '$_currentPageNumber';
    setState(() => _isEditingPageNumber = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isEditingPageNumber) {
        _pageInputFocusNode.requestFocus();
      }
    });
  }

  void _cancelEditingPageNumber() {
    if (_isEditingPageNumber && mounted) {
      setState(() => _isEditingPageNumber = false);
    }
    _pageInputFocusNode.unfocus();
    _syncPageInputText();
    if (controller.isReady) {
      controller.requestFocus();
    }
  }

  void _submitPageInput(String value) {
    final parsed = int.tryParse(value.trim());
    if (parsed != null && parsed >= 1 && parsed <= _pageCount && controller.isReady) {
      controller.goToPage(pageNumber: parsed);
    }
    _cancelEditingPageNumber();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    controller.addListener(_onControllerChanged);
    _annotationController.addListener(_update);
    _formController.addListener(_update);
    _pageInputFocusNode.addListener(_onPageInputFocusChanged);
    // Open sidebar by default on wider screens.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && MediaQuery.sizeOf(context).width >= 960) {
        showLeftPane.value = true;
      }
    });
    openInitialFile();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    controller.removeListener(_onControllerChanged);
    _annotationController.removeListener(_update);
    _annotationController.dispose();
    _formController.removeListener(_update);
    _formController.dispose();
    _pageInputFocusNode.removeListener(_onPageInputFocusChanged);
    _pageInputFocusNode.dispose();
    _pageInputController.dispose();
    _disposeAuxiliaryDocuments();
    WidgetsBinding.instance.removeObserver(this);
    textSearcher.value?.dispose();
    textSearcher.dispose();
    showLeftPane.dispose();
    outline.dispose();
    documentRef.dispose();
    super.dispose();
  }

  bool get _isTextInputFocused {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    final ctx = focus.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.altLeft || key == LogicalKeyboardKey.altRight) {
      _annotationController.setAltPressed(event is KeyDownEvent || event is KeyRepeatEvent);
      return false;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (_isTextInputFocused || _annotationController.inlineEditing != null || _formController.isTextEditing) {
      return false;
    }
    final mod = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if (mod && !_annotationController.toolbarOpen && _formController.hasForm) {
      if (key == LogicalKeyboardKey.keyZ) {
        if (HardwareKeyboard.instance.isShiftPressed) {
          if (_formController.canRedo) {
            unawaited(_formController.redo());
            return true;
          }
        } else if (_formController.canUndo) {
          unawaited(_formController.undo());
          return true;
        }
      } else if (key == LogicalKeyboardKey.keyY && _formController.canRedo) {
        unawaited(_formController.redo());
        return true;
      }
    }
    if (!_annotationController.supportsEditing) return false;

    if (mod) {
      if (key == LogicalKeyboardKey.keyZ) {
        if (HardwareKeyboard.instance.isShiftPressed) {
          if (_annotationController.canRedo) {
            unawaited(_annotationController.redo());
            return true;
          }
        } else if (_annotationController.canUndo) {
          unawaited(_annotationController.undo());
          return true;
        }
      } else if (key == LogicalKeyboardKey.keyY && _annotationController.canRedo) {
        unawaited(_annotationController.redo());
        return true;
      } else if (key == LogicalKeyboardKey.keyA &&
          _annotationController.toolbarOpen &&
          _annotationController.hasSelection) {
        final p = _annotationController.selectionPageNumber ?? _currentPageNumber;
        _annotationController.selectAllOnPage(p);
        return true;
      } else if (event is KeyDownEvent && _annotationController.toolbarOpen) {
        if (key == LogicalKeyboardKey.keyC && _annotationController.canCopy) {
          _annotationController.copySelected();
          return true;
        } else if (key == LogicalKeyboardKey.keyX && _annotationController.canCut) {
          unawaited(_annotationController.cutSelected());
          return true;
        } else if (key == LogicalKeyboardKey.keyV && _annotationController.canPaste) {
          final targetPage = _annotationController.selectionPageNumber ?? _currentPageNumber;
          unawaited(_annotationController.pasteAnnotations(targetPage));
          return true;
        } else if (key == LogicalKeyboardKey.keyD) {
          if (_annotationController.canRepeatDuplicate) {
            unawaited(_annotationController.repeatDuplicate());
            return true;
          } else if (_annotationController.hasSelection) {
            unawaited(_annotationController.duplicateSelected());
            return true;
          }
        }
      }
    }

    if (!_annotationController.toolbarOpen) {
      if (key == LogicalKeyboardKey.escape && _annotationController.activeNotePopup != null) {
        _annotationController.closeNotePopup();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.escape) {
      if (_annotationController.hasLivePreview) {
        _annotationController.cancelLivePreview();
      } else if (_annotationController.hasSelection) {
        _annotationController.clearSelection();
      } else if (_annotationController.isDrawingTool) {
        _annotationController.setTool(AnnotationTool.objectSelect);
      } else {
        _annotationController.setToolbarOpen(false);
      }
      return true;
    }

    if (!_annotationController.hasSelection) return false;
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      unawaited(_annotationController.deleteSelected());
      return true;
    }
    final step = HardwareKeyboard.instance.isShiftPressed ? 10.0 : 1.0;
    if (key == LogicalKeyboardKey.arrowLeft) {
      unawaited(_annotationController.nudgeSelected(-step, 0));
      return true;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      unawaited(_annotationController.nudgeSelected(step, 0));
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      unawaited(_annotationController.nudgeSelected(0, step));
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      unawaited(_annotationController.nudgeSelected(0, -step));
      return true;
    }

    // Direct keyboard typing on a single selected Rectangle or FreeText starts inline editing (matching pdfrx_web).
    if (!mod &&
        !HardwareKeyboard.instance.isAltPressed &&
        _annotationController.selectedObjectIds.length == 1 &&
        event.character != null &&
        event.character!.isNotEmpty &&
        event.character!.runes.first >= 0x20) {
      final p = _annotationController.selectionPageNumber;
      final id = _annotationController.selectedObjectIds.first;
      if (p != null) {
        final item = _annotationController.findByObjectId(p, id);
        final a = item?.annotation;
        if (a is PdfShapeAnnotation && a.shapeType == PdfShapeAnnotationType.square) {
          _annotationController.beginInlineEdit(p, id, initialText: event.character);
          return true;
        }
      }
    }
    return false;
  }

  void _disposeAuxiliaryDocuments() {
    for (final doc in _auxiliaryDocuments) {
      unawaited(doc.dispose());
    }
    _auxiliaryDocuments.clear();
  }

  bool get _isHorizontalLayout => _pageMode == _PageMode.horizontal;

  PdfDarkModeSettings? get _darkModeSettings => _pdfDarkMode
      ? PdfDarkModeSettings(
          excludeImages: _darkExcludeImages,
          preserveVectorArtwork: _darkPreserveVectorArtwork,
          toneCurve: _darkTonePreset.curve,
        )
      : null;

  PdfPageLayoutStrategy get _layoutStrategy => switch (_pageMode) {
    _PageMode.continuous => SequentialPagesLayout(fitMode: _paged ? PdfFitMode.fit : PdfFitMode.none),
    _PageMode.horizontal => SequentialPagesLayout(
      scrollDirection: Axis.horizontal,
      fitMode: _paged ? PdfFitMode.fit : PdfFitMode.none,
    ),
    _PageMode.facing => FacingPagesLayout(
      coverPage: _needCoverPage,
      rightToLeft: _isRightToLeft,
      fitMode: _paged ? PdfFitMode.fit : PdfFitMode.none,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isCompact = MediaQuery.sizeOf(context).width < 720;
    final isDarkApp = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(56),
        child: Container(
          decoration: BoxDecoration(
            color: colorScheme.surface,
            border: Border(bottom: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.55))),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: ValueListenableBuilder(
                valueListenable: documentRef,
                builder: (context, docRef, _) {
                  final hasDoc = docRef != null;
                  return Row(
                    children: [
                      ValueListenableBuilder(
                        valueListenable: showLeftPane,
                        builder: (context, open, _) => IconButton(
                          tooltip: open ? 'Hide sidebar' : 'Show sidebar',
                          icon: Icon(open ? Icons.menu_open : Icons.menu),
                          onPressed: () => showLeftPane.value = !open,
                        ),
                      ),
                      if (!isCompact) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.picture_as_pdf_rounded, size: 15, color: colorScheme.onPrimaryContainer),
                              const SizedBox(width: 5),
                              Text(
                                'pdfrx',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colorScheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                _fileName(docRef?.key.sourceName) ?? 'No document loaded',
                                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (_isModified) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.amber.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: Colors.amber.withValues(alpha: 0.6)),
                                ),
                                child: Text(
                                  'Modified',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: isDarkApp ? Colors.amber.shade200 : Colors.amber.shade900,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 10,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (_isBusy)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                        ),
                      _buildOpenMenu(isCompact: isCompact),
                      const SizedBox(width: 4),
                      if (hasDoc && _formController.hasForm && !_annotationController.toolbarOpen) ...[
                        IconButton(
                          tooltip: _formController.highlightFields
                              ? 'Hide form field highlights'
                              : 'Highlight form fields',
                          style: _formController.highlightFields
                              ? IconButton.styleFrom(
                                  backgroundColor: colorScheme.secondaryContainer,
                                  foregroundColor: colorScheme.onSecondaryContainer,
                                )
                              : null,
                          onPressed: _formController.toggleHighlightFields,
                          icon: const Icon(Icons.dynamic_form_outlined, size: 20),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (hasDoc && _annotationController.supportsEditing) ...[
                        IconButton(
                          tooltip: _annotationController.toolbarOpen ? 'Close annotation toolbar' : 'Annotate PDF',
                          style: _annotationController.toolbarOpen
                              ? IconButton.styleFrom(
                                  backgroundColor: colorScheme.primaryContainer,
                                  foregroundColor: colorScheme.onPrimaryContainer,
                                )
                              : null,
                          onPressed: _annotationController.toggleToolbar,
                          icon: const Icon(Icons.draw_outlined, size: 20),
                        ),
                        const SizedBox(width: 4),
                      ],
                      _buildEditSaveMenu(enabled: hasDoc && !_isBusy, isCompact: isCompact),
                      const SizedBox(width: 4),
                      _buildDarkModeMenu(enabled: hasDoc),
                      _buildPageModeMenu(enabled: hasDoc),
                      IconButton(
                        tooltip: isDarkApp ? 'Switch to light app theme' : 'Switch to dark app theme',
                        onPressed: widget.onToggleTheme,
                        icon: Icon(isDarkApp ? Icons.light_mode_outlined : Icons.dark_mode_outlined, size: 20),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
      body: ValueListenableBuilder(
        valueListenable: showLeftPane,
        builder: (context, isLeftPaneShown, _) {
          final sidebar = _buildSidebar(context);
          final viewerArea = Expanded(
            child: Column(
              children: [
                if (_annotationController.toolbarOpen && _annotationController.supportsEditing)
                  AnnotationTopToolbar(
                    controller: _annotationController,
                    onPaste: () {
                      final targetPage = _annotationController.selectionPageNumber ?? _currentPageNumber;
                      unawaited(_annotationController.pasteAnnotations(targetPage));
                    },
                  ),
                Expanded(
                  child: Stack(
                    children: [
                      _buildViewerCanvas(context),
                      _buildFloatingBottomHud(context, isCompact: isCompact),
                      if (isCompact && isLeftPaneShown) ...[
                        Positioned.fill(
                          child: GestureDetector(
                            onTap: () => showLeftPane.value = false,
                            child: ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
                          ),
                        ),
                        Positioned(
                          top: 0,
                          bottom: 0,
                          left: 0,
                          width: 310,
                          child: Material(elevation: 12, color: colorScheme.surface, child: sidebar),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          );

          if (isCompact) {
            return Row(children: [viewerArea]);
          }

          return Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                width: isLeftPaneShown ? 320 : 0,
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  border: isLeftPaneShown
                      ? Border(right: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.55)))
                      : null,
                ),
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: 320,
                    maxWidth: 320,
                    child: isLeftPaneShown ? sidebar : const SizedBox.shrink(),
                  ),
                ),
              ),
              viewerArea,
            ],
          );
        },
      ),
    );
  }

  Widget _buildSidebar(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: 6,
      child: Column(
        children: [
          Container(
            color: colorScheme.surface,
            child: TabBar(
              isScrollable: false,
              labelPadding: EdgeInsets.zero,
              indicatorSize: TabBarIndicatorSize.tab,
              labelStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              unselectedLabelStyle: const TextStyle(fontSize: 11),
              tabs: const [
                Tab(icon: Icon(Icons.layers_outlined, size: 18), text: 'Pages', height: 50),
                Tab(icon: Icon(Icons.search, size: 18), text: 'Search', height: 50),
                Tab(icon: Icon(Icons.menu_book_outlined, size: 18), text: 'TOC', height: 50),
                Tab(icon: Icon(Icons.bookmark_border, size: 18), text: 'Marks', height: 50),
                Tab(icon: Icon(Icons.draw_outlined, size: 18), text: 'Annots', height: 50),
                Tab(icon: Icon(Icons.info_outline, size: 18), text: 'Info', height: 50),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                ValueListenableBuilder(
                  valueListenable: documentRef,
                  builder: (context, docRef, _) => ThumbnailsView(
                    documentRef: docRef,
                    controller: controller,
                    currentPageNumber: _currentPageNumber,
                    darkMode: _darkModeSettings,
                    isModified: _isModified,
                    isBusy: _isBusy,
                    onPagesEdited: _markDocumentEdited,
                    onImportPdf: _importPdfPages,
                    onImportJpeg: _importJpegPages,
                    onSavePdf: _saveCurrentPdf,
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: textSearcher,
                  builder: (context, searcher, _) {
                    if (searcher == null) {
                      return const Center(child: Text('Open a PDF to search'));
                    }
                    return TextSearchView(textSearcher: searcher);
                  },
                ),
                ValueListenableBuilder(
                  valueListenable: outline,
                  builder: (context, nodes, _) => OutlineView(outline: nodes, controller: controller),
                ),
                MarkersView(
                  markers: _markers.values.expand((e) => e).toList(),
                  onTap: (marker) {
                    if (!controller.isReady) return;
                    final rect = controller.calcRectForRectInsidePage(
                      pageNumber: marker.range.pageNumber,
                      rect: marker.range.bounds,
                    );
                    controller.ensureVisible(rect);
                  },
                  onDeleteTap: (marker) {
                    _markers[marker.range.pageNumber]?.remove(marker);
                    setState(() {});
                  },
                ),
                AnnotationsView(
                  controller: _annotationController,
                  viewerController: controller,
                  currentPageNumber: _currentPageNumber,
                ),
                ValueListenableBuilder(
                  valueListenable: documentRef,
                  builder: (context, docRef, _) => DocumentInfoView(
                    documentRef: docRef,
                    controller: controller,
                    currentPageNumber: _currentPageNumber,
                    isModified: _isModified,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewerCanvas(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final canvasBg = ViewerTheme.canvasColor(context, pdfDarkMode: _pdfDarkMode);

    return ValueListenableBuilder(
      valueListenable: documentRef,
      builder: (context, docRef, _) {
        if (docRef == null) {
          return ColoredBox(
            color: canvasBg,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.picture_as_pdf_outlined, size: 56, color: colorScheme.primary.withValues(alpha: 0.7)),
                    const SizedBox(height: 12),
                    Text('Open a PDF to explore pdfrx', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: () => openFile(),
                          icon: const Icon(Icons.folder_open, size: 18),
                          label: const Text('Open PDF'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => openUri(),
                          icon: const Icon(Icons.link, size: 18),
                          label: const Text('Open URL'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return PdfViewer(
          docRef,
          controller: controller,
          fontManager: _fontManager,
          params: PdfViewerParams(
            backgroundColor: canvasBg,
            darkMode: _darkModeSettings,
            onKey: (params, key, isRealKeyPress) =>
                (_annotationController.inlineEditing != null || _formController.isTextEditing || _isTextInputFocused)
                ? false
                : null,
            annotationRenderingMode: _annotationController.interactiveRenderingActive
                ? PdfAnnotationRenderingMode.none
                : PdfAnnotationRenderingMode.annotationAndForms,
            panEnabled: !_annotationController.capturesPrimaryDrag,
            layoutStrategy: _layoutStrategy,
            paging: _paged ? const PdfPaging() : null,
            scrollHorizontallyByMouseWheel: _isHorizontalLayout,
            pageAnchor: _isHorizontalLayout ? PdfPageAnchor.left : PdfPageAnchor.top,
            pageAnchorEnd: _isHorizontalLayout ? PdfPageAnchor.right : PdfPageAnchor.bottom,
            pageDropShadow: BoxShadow(
              color: Colors.black.withValues(alpha: _pdfDarkMode ? 0.45 : 0.16),
              blurRadius: 12,
              spreadRadius: 1,
              offset: const Offset(0, 3),
            ),
            textSelectionParams: PdfTextSelectionParams(
              enabled: _annotationController.allowsTextSelection,
              onTextSelectionChange: (textSelection) async {
                final selections = await textSelection.getSelectedTextRanges();
                if (mounted) {
                  setState(() => _textSelections = selections.isEmpty ? null : selections);
                }
              },
            ),
            pageOverlaysBuilder: (context, pageRect, page) => [
              AnnotationPageOverlay(
                page: page,
                pageRect: pageRect,
                controller: _annotationController,
                onEditNoteDialog: (pageNumber, objectId) => showNoteEditDialog(
                  context,
                  controller: _annotationController,
                  pageNumber: pageNumber,
                  objectId: objectId,
                ),
              ),
              if (!_annotationController.toolbarOpen && _formController.hasForm)
                FormFieldPageOverlay(page: page, pageRect: pageRect, controller: _formController),
            ],
            errorBannerBuilder: (context, error, stackTrace, documentRef) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline, size: 40, color: colorScheme.error),
                    const SizedBox(height: 8),
                    Text('Could not render document', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text('$error', textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ),
            viewerOverlayBuilder: (context, size, handleLinkTap) => [
              if (!_annotationController.toolbarOpen)
                PdfOverlayInteractionRegion(
                  onDoubleTap: (details) {
                    if (controller.isReady) {
                      controller.zoomUp(loop: true);
                      return true;
                    }
                    return false;
                  },
                  child: SizedBox(width: size.width, height: size.height),
                ),
              AnnotationFloatingPropertyBar(
                controller: _annotationController,
                viewerController: controller,
                viewportSize: size,
                onEditNoteDialog: (pageNumber, objectId) => showNoteEditDialog(
                  context,
                  controller: _annotationController,
                  pageNumber: pageNumber,
                  objectId: objectId,
                ),
              ),
              AnnotationTextSelectionBar(
                controller: _annotationController,
                viewerController: controller,
                viewportSize: size,
                textSelections: _textSelections,
                onCopyText: () => unawaited(controller.textSelectionDelegate.copyTextSelection()),
              ),
              AnnotationNotePopupCard(
                controller: _annotationController,
                viewerController: controller,
                viewportSize: size,
              ),
              PdfViewerScrollThumb(
                controller: controller,
                orientation: ScrollbarOrientation.right,
                thumbSize: const Size(44, 26),
                thumbBuilder: (context, thumbSize, pageNumber, controller) => Container(
                  decoration: BoxDecoration(
                    color: colorScheme.inverseSurface.withValues(alpha: 0.85),
                    borderRadius: const BorderRadius.horizontal(left: Radius.circular(13)),
                  ),
                  child: _isHorizontalLayout
                      ? null
                      : Center(
                          child: Text(
                            controller.currentPageRange?.label ?? '',
                            style: TextStyle(
                              color: colorScheme.onInverseSurface,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                ),
              ),
            ],
            loadingBannerBuilder: (context, bytesDownloaded, totalBytes) => Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                decoration: BoxDecoration(
                  color: colorScheme.surface.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(value: totalBytes != null ? bytesDownloaded / totalBytes : null),
                    const SizedBox(height: 10),
                    Text(
                      totalBytes != null
                          ? 'Loading ${(bytesDownloaded * 100 / totalBytes).toStringAsFixed(0)}%…'
                          : 'Loading PDF…',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            linkHandlerParams: _annotationController.interactiveRenderingActive
                ? null
                : PdfLinkHandlerParams(
                    customPainter: (canvas, pageRect, page, links) {
                      final paint = Paint()
                        ..color = Colors.blue.withAlpha(50)
                        ..style = PaintingStyle.fill;
                      for (final link in links) {
                        if (link.url == null && link.dest == null) continue;
                        for (final rect in link.rects) {
                          canvas.drawRect(rect.toRectInDocument(page: page, pageRect: pageRect), paint);
                        }
                      }
                    },
                    onLinkTap: (link) {
                      if (link.url != null) {
                        navigateToUrl(link.url!);
                      } else if (link.dest != null) {
                        controller.goToDest(link.dest);
                      }
                    },
                  ),
            pagePaintCallbacks: [
              if (textSearcher.value != null) textSearcher.value!.pageTextMatchPaintCallback,
              _paintMarkers,
              _paintDarkModePageBorder,
            ],
            onPageChanged: (pageNumber) {
              if (pageNumber != null && pageNumber != _currentPageNumber && mounted) {
                setState(() => _currentPageNumber = pageNumber);
                _syncPageInputText();
              }
            },
            onDocumentChanged: (document) async {
              _annotationController.attachDocument(document);
              _formController.attachDocument(document);
              if (document == null) {
                textSearcher.value?.dispose();
                textSearcher.value = null;
                outline.value = null;
                _textSelections = null;
                _markers.clear();
              }
            },
            onViewerReady: (document, controller) async {
              _annotationController.attachDocument(document);
              _formController.attachDocument(document);
              outline.value = await document.loadOutline();
              textSearcher.value?.dispose();
              textSearcher.value = PdfTextSearcher(controller)..addListener(_update);
              if (mounted) {
                setState(() {
                  _pageCount = document.pages.length;
                  _currentPageNumber = controller.pageNumber ?? 1;
                  _currentZoom = controller.currentZoom;
                });
              }
              controller.requestFocus();
            },
          ),
        );
      },
    );
  }

  Widget _buildFloatingBottomHud(BuildContext context, {required bool isCompact}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isReady = controller.isReady && _pageCount > 0;
    final hasSelection = _textSelections != null && _textSelections!.isNotEmpty;

    return Positioned(
      left: 12,
      right: 12,
      bottom: 16,
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: colorScheme.surface.withValues(alpha: theme.brightness == Brightness.dark ? 0.84 : 0.88),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.65)),
                boxShadow: [
                  BoxShadow(color: Colors.black.withValues(alpha: 0.14), blurRadius: 18, offset: const Offset(0, 6)),
                ],
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Previous page',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.chevron_left, size: 20),
                      onPressed: isReady && _currentPageNumber > 1
                          ? () => controller.goToPage(pageNumber: _currentPageNumber - 1)
                          : null,
                    ),
                    if (_isEditingPageNumber)
                      Container(
                        width: 48,
                        height: 28,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colorScheme.primary, width: 1.5),
                        ),
                        child: TextField(
                          controller: _pageInputController,
                          focusNode: _pageInputFocusNode,
                          autofocus: true,
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          textInputAction: TextInputAction.go,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          onSubmitted: _submitPageInput,
                          onTapOutside: (_) => _cancelEditingPageNumber(),
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontFeatures: const [ui.FontFeature.tabularFigures()],
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                          ),
                          decoration: const InputDecoration.collapsed(hintText: ''),
                        ),
                      )
                    else
                      Tooltip(
                        message: 'Click to enter page number',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: isReady ? _startEditingPageNumber : null,
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 28),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHigh.withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              isReady ? '$_currentPageNumber' : '—',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontFeatures: const [ui.FontFeature.tabularFigures()],
                                fontWeight: FontWeight.w700,
                                height: 1.0,
                              ),
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(left: 5, right: 2),
                      child: Text(
                        isReady ? '/ $_pageCount' : '/ —',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontFeatures: const [ui.FontFeature.tabularFigures()],
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Next page',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.chevron_right, size: 20),
                      onPressed: isReady && _currentPageNumber < _pageCount
                          ? () => controller.goToPage(pageNumber: _currentPageNumber + 1)
                          : null,
                    ),
                    _hudDivider(colorScheme),
                    IconButton(
                      tooltip: 'Zoom out',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.remove, size: 18),
                      onPressed: isReady ? () => controller.zoomDown() : null,
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: isReady ? () => controller.setZoom(controller.centerPosition, 1.0) : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Text(
                          '${(_currentZoom * 100).round()}%',
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontFeatures: const [ui.FontFeature.tabularFigures()],
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Zoom in',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.add, size: 18),
                      onPressed: isReady ? () => controller.zoomUp() : null,
                    ),
                    _buildZoomFitToggleButton(context, isReady: isReady, isCompact: isCompact),
                    if (!isCompact || hasSelection) ...[
                      _hudDivider(colorScheme),
                      for (final swatch in const [
                        (Color(0xFFFACC15), 'Yellow'),
                        (Color(0xFF4ADE80), 'Green'),
                        (Color(0xFFF472B6), 'Pink'),
                        (Color(0xFF60A5FA), 'Blue'),
                      ])
                        Tooltip(
                          message: hasSelection ? 'Highlight selection (${swatch.$2})' : 'Select text to highlight',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: hasSelection ? () => _addCurrentSelectionToMarkers(swatch.$1) : null,
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 180),
                                opacity: hasSelection ? 1.0 : 0.35,
                                child: Container(
                                  width: 15,
                                  height: 15,
                                  decoration: BoxDecoration(
                                    color: swatch.$1,
                                    shape: BoxShape.circle,
                                    border: Border.all(color: colorScheme.onSurface.withValues(alpha: 0.25), width: 1),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hudDivider(ColorScheme colorScheme) {
    return Container(
      width: 1,
      height: 18,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      color: colorScheme.outlineVariant.withValues(alpha: 0.65),
    );
  }

  Widget _buildOpenMenu({required bool isCompact}) {
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.folder_open, size: 18),
          onPressed: () => openFile(),
          child: const Text('Open PDF File…'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.link, size: 18),
          onPressed: () => openUri(),
          child: const Text('Open from URL…'),
        ),
        const Divider(),
        MenuItemButton(
          leadingIcon: const Icon(Icons.auto_stories_outlined, size: 18),
          onPressed: () => _openDocumentRef(PdfDocumentRefAsset('assets/hello.pdf', useProgressiveLoading: true)),
          child: const Text('Sample: hello.pdf'),
        ),
      ],
      builder: (context, menuController, _) {
        if (isCompact) {
          return IconButton(
            tooltip: 'Open document',
            onPressed: () => menuController.isOpen ? menuController.close() : menuController.open(),
            icon: const Icon(Icons.folder_open, size: 20),
          );
        }
        return FilledButton.tonalIcon(
          onPressed: () => menuController.isOpen ? menuController.close() : menuController.open(),
          icon: const Icon(Icons.folder_open, size: 17),
          label: const Text('Open'),
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        );
      },
    );
  }

  Widget _buildEditSaveMenu({required bool enabled, required bool isCompact}) {
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.rotate_right, size: 18),
          onPressed: enabled ? _rotateCurrentPageCW : null,
          child: const Text('Rotate current page 90° CW'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.note_add_outlined, size: 18),
          onPressed: enabled ? _importPdfPages : null,
          child: const Text('Append another PDF…'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
          onPressed: enabled ? _importJpegPages : null,
          child: const Text('Add JPEG image as page…'),
        ),
        const Divider(),
        MenuItemButton(
          leadingIcon: const Icon(Icons.save_alt, size: 18),
          onPressed: enabled ? _saveCurrentPdf : null,
          child: Text(_isModified ? 'Save edited PDF…' : 'Save copy as PDF…'),
        ),
      ],
      builder: (context, menuController, _) {
        if (isCompact) {
          return IconButton(
            tooltip: 'Edit & Save PDF',
            onPressed: enabled ? () => menuController.isOpen ? menuController.close() : menuController.open() : null,
            icon: Badge(isLabelVisible: _isModified, smallSize: 7, child: const Icon(Icons.edit_document, size: 20)),
          );
        }
        return FilledButton.icon(
          onPressed: enabled ? () => menuController.isOpen ? menuController.close() : menuController.open() : null,
          icon: Icon(_isModified ? Icons.save_alt : Icons.edit_document, size: 17),
          label: Text(_isModified ? 'Save / Edit' : 'Edit & Save'),
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        );
      },
    );
  }

  Widget _buildDarkModeMenu({required bool enabled}) {
    return MenuAnchor(
      menuChildren: [
        CheckboxMenuButton(
          value: _pdfDarkMode,
          onChanged: (value) => setState(() => _pdfDarkMode = value ?? false),
          closeOnActivate: false,
          child: const Text('Enable PDF dark mode'),
        ),
        const Divider(),
        CheckboxMenuButton(
          value: _darkExcludeImages,
          onChanged: _pdfDarkMode ? (value) => setState(() => _darkExcludeImages = value ?? true) : null,
          closeOnActivate: false,
          child: const Text('Preserve raster images'),
        ),
        CheckboxMenuButton(
          value: _darkPreserveVectorArtwork,
          onChanged: _pdfDarkMode && _darkExcludeImages
              ? (value) => setState(() => _darkPreserveVectorArtwork = value ?? false)
              : null,
          closeOnActivate: false,
          child: const Text('Preserve vector artwork (Form XObjects)'),
        ),
        const Divider(),
        for (final preset in DarkModeTonePreset.values)
          RadioMenuButton<DarkModeTonePreset>(
            value: preset,
            groupValue: _darkTonePreset,
            onChanged: _pdfDarkMode && _darkExcludeImages ? (value) => setState(() => _darkTonePreset = value!) : null,
            closeOnActivate: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(preset.label),
                Text(preset.description, style: const TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
          ),
      ],
      builder: (context, menuController, _) => IconButton(
        tooltip: 'PDF dark mode settings',
        onPressed: !enabled ? null : () => menuController.isOpen ? menuController.close() : menuController.open(),
        icon: Badge(
          isLabelVisible: _pdfDarkMode,
          smallSize: 7,
          child: Icon(_pdfDarkMode ? Icons.contrast : Icons.contrast_outlined, size: 20),
        ),
      ),
    );
  }

  Widget _buildPageModeMenu({required bool enabled}) {
    return MenuAnchor(
      menuChildren: [
        for (final mode in _PageMode.values)
          RadioMenuButton<_PageMode>(
            value: mode,
            groupValue: _pageMode,
            onChanged: (value) => setState(() => _pageMode = value!),
            closeOnActivate: false,
            child: Text(mode.label),
          ),
        const Divider(),
        CheckboxMenuButton(
          value: _needCoverPage,
          onChanged: _pageMode == _PageMode.facing ? (value) => setState(() => _needCoverPage = value!) : null,
          closeOnActivate: false,
          child: const Text('Cover page'),
        ),
        CheckboxMenuButton(
          value: _isRightToLeft,
          onChanged: _pageMode == _PageMode.facing ? (value) => setState(() => _isRightToLeft = value!) : null,
          closeOnActivate: false,
          child: const Text('Right-to-left'),
        ),
        const Divider(),
        CheckboxMenuButton(
          value: _paged,
          onChanged: (value) => setState(() => _paged = value!),
          closeOnActivate: false,
          child: const Text('One page at a time'),
        ),
      ],
      builder: (context, menuController, _) => IconButton(
        tooltip: 'Page layout',
        onPressed: !enabled ? null : () => menuController.isOpen ? menuController.close() : menuController.open(),
        icon: Icon(_pageMode.icon, size: 20),
      ),
    );
  }

  void _markDocumentEdited() {
    if (!mounted) return;
    setState(() {
      _isModified = true;
      if (controller.isReady) {
        _pageCount = controller.pageCount;
      }
    });
  }

  Future<void> _rotateCurrentPageCW() async {
    if (!controller.isReady) return;
    await controller.useDocument((doc) {
      final idx = (_currentPageNumber - 1).clamp(0, doc.pages.length - 1);
      final updated = doc.pages.toList();
      updated[idx] = updated[idx].rotatedCW90();
      doc.pages = updated;
    });
    _markDocumentEdited();
  }

  Future<void> _importPdfPages() async {
    if (!controller.isReady) return;
    final files = await fs.openFiles(
      acceptedTypeGroups: const [
        fs.XTypeGroup(
          label: 'PDF files',
          extensions: ['pdf'],
          mimeTypes: ['application/pdf'],
          uniformTypeIdentifiers: ['com.adobe.pdf'],
        ),
      ],
    );
    if (files.isEmpty || !mounted) return;

    setState(() => _isBusy = true);
    try {
      var addedCount = 0;
      await controller.useDocument((doc) async {
        final updated = doc.pages.toList();
        for (final file in files) {
          final bytes = await file.readAsBytes();
          final imported = await PdfDocument.openData(
            bytes,
            sourceName: 'import-${++_openCounter}/${file.name}',
            passwordProvider: () => mounted ? passwordDialog(context) : Future.value(null),
          );
          _auxiliaryDocuments.add(imported);
          updated.addAll(imported.pages);
          addedCount += imported.pages.length;
        }
        doc.pages = updated;
      });
      _markDocumentEdited();
      if (mounted) {
        _showToast('Appended $addedCount page${addedCount == 1 ? '' : 's'} from ${files.length} PDF(s)');
      }
    } catch (e) {
      if (mounted) _showToast('Failed to import PDF: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _importJpegPages() async {
    if (!controller.isReady) return;
    final files = await fs.openFiles(
      acceptedTypeGroups: const [
        fs.XTypeGroup(
          label: 'JPEG images',
          extensions: ['jpg', 'jpeg'],
          mimeTypes: ['image/jpeg'],
          uniformTypeIdentifiers: ['public.jpeg'],
        ),
      ],
    );
    if (files.isEmpty || !mounted) return;

    setState(() => _isBusy = true);
    try {
      var addedCount = 0;
      await controller.useDocument((doc) async {
        final updated = doc.pages.toList();
        for (final file in files) {
          final bytes = await file.readAsBytes();
          final imageDoc = await createPdfDocumentFromJpeg(bytes, sourceName: 'jpeg-${++_openCounter}/${file.name}');
          _auxiliaryDocuments.add(imageDoc);
          updated.addAll(imageDoc.pages);
          addedCount += imageDoc.pages.length;
        }
        doc.pages = updated;
      });
      _markDocumentEdited();
      if (mounted) {
        _showToast('Added $addedCount JPEG page${addedCount == 1 ? '' : 's'}');
      }
    } catch (e) {
      if (mounted) _showToast('Failed to import JPEG: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _saveCurrentPdf() async {
    if (!controller.isReady) return;
    setState(() => _isBusy = true);
    try {
      final bytes = await controller.useDocument((doc) => doc.encodePdf());
      if (bytes == null || !mounted) return;

      final baseName = _fileName(documentRef.value?.key.sourceName) ?? 'document.pdf';
      final suggested = baseName.toLowerCase().endsWith('.pdf')
          ? '${baseName.substring(0, baseName.length - 4)}-edited.pdf'
          : '$baseName-edited.pdf';

      final result = await savePdfBytes(bytes, suggestedName: suggested);
      if (!mounted) return;
      if (result.saved) {
        setState(() => _isModified = false);
        _showToast(kIsWeb ? 'Downloaded ${result.location}' : 'Saved PDF to ${result.location}');
      }
    } catch (e) {
      if (mounted) _showToast('Could not save PDF: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  List<_ZoomFitMode> get _availableZoomFitModes => _pageMode == _PageMode.facing
      ? const [_ZoomFitMode.fitPage, _ZoomFitMode.fitShortEdge, _ZoomFitMode.fitSpread]
      : const [_ZoomFitMode.fitPage, _ZoomFitMode.fitShortEdge];

  _ZoomFitMode get _effectiveZoomFitMode {
    final modes = _availableZoomFitModes;
    return modes.contains(_zoomFitMode) ? _zoomFitMode : modes.first;
  }

  Widget _buildZoomFitToggleButton(BuildContext context, {required bool isReady, required bool isCompact}) {
    final current = _effectiveZoomFitMode;
    final modes = _availableZoomFitModes;
    final next = modes[(modes.indexOf(current) + 1) % modes.length];
    final tooltip = 'Zoom: ${current.label} (click for ${next.label})';

    if (isCompact) {
      return IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        icon: Icon(current.icon, size: 19),
        onPressed: isReady ? _cycleZoomFitMode : null,
      );
    }

    return Tooltip(
      message: tooltip,
      child: TextButton.icon(
        onPressed: isReady ? _cycleZoomFitMode : null,
        icon: Icon(current.icon, size: 16),
        label: Text(current.shortLabel),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          textStyle: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Future<void> _cycleZoomFitMode() async {
    if (!controller.isReady || _pageCount <= 0) return;
    final modes = _availableZoomFitModes;
    final currentIndex = modes.indexOf(_effectiveZoomFitMode);
    final nextMode = modes[(currentIndex + 1) % modes.length];
    setState(() => _zoomFitMode = nextMode);
    await _applyZoomFitMode(nextMode);
  }

  Future<void> _applyZoomFitMode(_ZoomFitMode mode) async {
    if (!controller.isReady) return;
    final pageLayouts = controller.layout.pageLayouts;
    if (pageLayouts.isEmpty) return;

    final pageIndex = (_currentPageNumber - 1).clamp(0, pageLayouts.length - 1);
    final pageRect = pageLayouts[pageIndex];
    final viewSize = controller.viewSize;
    const padding = 16.0;
    final availW = math.max(1.0, viewSize.width - padding);
    final availH = math.max(1.0, viewSize.height - padding);

    double targetZoom;
    Offset targetCenter = pageRect.center;

    switch (mode) {
      case _ZoomFitMode.fitPage:
        // Fit the page's longer relative axis so the entire page fits inside the viewport.
        targetZoom = math.min(availW / pageRect.width, availH / pageRect.height);
      case _ZoomFitMode.fitShortEdge:
        // Fit the page's shorter relative axis so the page fills the viewport along that edge.
        targetZoom = math.max(availW / pageRect.width, availH / pageRect.height);
      case _ZoomFitMode.fitSpread:
        // Fit the full facing spread (union of pages on the same row).
        var spreadRect = pageRect;
        for (final other in pageLayouts) {
          if ((other.top - pageRect.top).abs() < 4.0) {
            spreadRect = spreadRect.expandToInclude(other);
          }
        }
        targetZoom = controller.alternativeFitScale ?? math.min(availW / spreadRect.width, availH / spreadRect.height);
        targetCenter = spreadRect.center;
    }

    targetZoom = targetZoom.clamp(controller.minScale, controller.maxScale);
    await controller.setZoom(targetCenter, targetZoom);
  }

  void _showToast(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: isError ? Theme.of(context).colorScheme.error : null),
    );
  }

  void _paintMarkers(Canvas canvas, Rect pageRect, PdfPage page) {
    final markers = _markers[page.pageNumber];
    if (markers == null) return;
    for (final marker in markers) {
      final paint = Paint()
        ..color = marker.color.withAlpha(105)
        ..style = PaintingStyle.fill;
      canvas.drawRect(marker.range.bounds.toRectInDocument(page: page, pageRect: pageRect), paint);
    }
  }

  void _paintDarkModePageBorder(Canvas canvas, Rect pageRect, PdfPage page) {
    if (!_pdfDarkMode) return;
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawRect(pageRect.deflate(0.5), paint);
  }

  void _addCurrentSelectionToMarkers(Color color) {
    if (controller.isReady && _textSelections != null) {
      for (final selectedText in _textSelections!) {
        _markers.putIfAbsent(selectedText.pageNumber, () => []).add(Marker(color, selectedText));
      }
      setState(() {});
    }
  }

  Future<void> navigateToUrl(Uri url) async {
    if (await shouldOpenUrl(context, url)) {
      await launchUrl(url);
    }
  }

  Future<bool> shouldOpenUrl(BuildContext context, Uri url) async {
    final result = await showDialog<bool?>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Navigate to URL?'),
        content: SelectionArea(
          child: Text.rich(
            TextSpan(
              children: [
                const TextSpan(text: 'Do you want to navigate to the following location?\n\n'),
                TextSpan(
                  text: url.toString(),
                  style: TextStyle(color: Theme.of(context).colorScheme.primary),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Open')),
        ],
      ),
    );
    return result ?? false;
  }

  void _openDocumentRef(PdfDocumentRef nextRef) {
    _disposeAuxiliaryDocuments();
    setState(() {
      _isModified = false;
      _currentPageNumber = 1;
      _pageCount = 0;
      _textSelections = null;
      _markers.clear();
    });
    documentRef.value = nextRef;
  }

  Future<void> openInitialFile({bool useProgressiveLoading = true}) async {
    if (widget.fileOrUri != null) {
      final fileOrUri = widget.fileOrUri!;
      if (fileOrUri.startsWith('https://') || fileOrUri.startsWith('http://')) {
        _openDocumentRef(
          PdfDocumentRefUri(
            Uri.parse(fileOrUri),
            passwordProvider: () => passwordDialog(context),
            useProgressiveLoading: useProgressiveLoading,
          ),
        );
        return;
      } else {
        _openDocumentRef(
          PdfDocumentRefFile(
            fileOrUri,
            passwordProvider: () => passwordDialog(context),
            useProgressiveLoading: useProgressiveLoading,
          ),
        );
        return;
      }
    }
    _openDocumentRef(PdfDocumentRefAsset('assets/hello.pdf', useProgressiveLoading: useProgressiveLoading));
  }

  Future<void> openFile({bool useProgressiveLoading = true}) async {
    final file = await fs.openFile(
      acceptedTypeGroups: const [
        fs.XTypeGroup(
          label: 'PDF files',
          extensions: ['pdf'],
          mimeTypes: ['application/pdf'],
          uniformTypeIdentifiers: ['com.adobe.pdf'],
        ),
      ],
    );
    if (file == null) return;
    if (kIsWeb) {
      final bytes = await file.readAsBytes();
      _openDocumentRef(
        PdfDocumentRefData(
          bytes,
          sourceName: 'web-open-file%${++_openCounter}/${file.name}',
          passwordProvider: () => passwordDialog(context),
          useProgressiveLoading: useProgressiveLoading,
        ),
      );
    } else {
      _openDocumentRef(
        PdfDocumentRefFile(
          file.path,
          passwordProvider: () => passwordDialog(context),
          useProgressiveLoading: useProgressiveLoading,
        ),
      );
    }
  }

  Future<void> openUri({bool useProgressiveLoading = true}) async {
    final textController = TextEditingController(
      text: 'https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf',
    );
    final result = await showDialog<String?>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Open PDF from URL'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (kIsWeb)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Note: On Web, the target server must allow CORS.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
                ),
              ),
            TextField(
              controller: textController,
              decoration: const InputDecoration(hintText: 'https://example.com/file.pdf', labelText: 'PDF URL'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(textController.text.trim()),
            child: const Text('Open'),
          ),
        ],
      ),
    );
    textController.dispose();
    if (result == null || result.isEmpty) return;
    final uri = Uri.tryParse(result);
    if (uri == null) return;
    _openDocumentRef(
      PdfDocumentRefUri(
        uri,
        passwordProvider: () => passwordDialog(context),
        useProgressiveLoading: useProgressiveLoading,
      ),
    );
  }

  static String? _fileName(String? path) {
    if (path == null) return null;
    final cleaned = path.replaceFirst('web-open-file%', '');
    final parts = cleaned.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? cleaned : parts.last;
  }
}

enum _PageMode {
  continuous('Continuous', Icons.view_agenda_outlined),
  horizontal('Horizontal', Icons.view_week_outlined),
  facing('Facing pages', Icons.menu_book_outlined);

  const _PageMode(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum _ZoomFitMode {
  fitPage('Fit page (long edge)', 'Fit Page', Icons.fit_screen_outlined),
  fitShortEdge('Fill viewport (short edge)', 'Fit Edge', Icons.aspect_ratio),
  fitSpread('Fit spread (facing pages)', 'Fit Spread', Icons.auto_stories_outlined);

  const _ZoomFitMode(this.label, this.shortLabel, this.icon);
  final String label;
  final String shortLabel;
  final IconData icon;
}
