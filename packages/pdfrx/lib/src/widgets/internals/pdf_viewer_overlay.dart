// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

/// Hit tester for pointer-transparent widgets placed over [PdfViewer].
///
/// This API exists for overlays that need tap-like interactions without taking
/// ownership of the raw pointer stream from the viewer. A normal
/// [GestureDetector] in [PdfViewerParams.pageOverlaysBuilder] or
/// [PdfViewerParams.viewerOverlayBuilder] participates in Flutter's gesture
/// arena. If it wins, [PdfViewer] may no longer receive the same pointer
/// sequence, so built-in panning, pinch zooming, text selection, and link
/// handling can stop working over the overlay.
///
/// [PdfOverlayHitTester] separates the visual overlay from the pointer target:
/// the overlay itself stays pointer-transparent, while [PdfViewer] recognizes
/// its normal gestures first and then dispatches classified interactions to the
/// registered overlay regions. This keeps pan and zoom behavior centralized in
/// the viewer and lets overlays react to tap, double tap, long press, and
/// secondary tap without reimplementing viewer gesture logic.
///
/// Most applications should not call [register] or [unregister] directly. Wrap
/// overlay widgets with [PdfOverlayInteractionRegion], which registers and
/// updates the region automatically. Direct access through [of] is provided for
/// custom overlay infrastructure that needs to manage its own regions.
abstract class PdfOverlayHitTester {
  /// Returns the nearest [PdfOverlayHitTester] provided by [PdfViewer].
  static PdfOverlayHitTester? of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<_PdfOverlayHitTesterScope>()?.hitTester;
  }

  /// Registers an overlay interaction region in global coordinates.
  ///
  /// When multiple regions overlap, later registrations are hit-tested first.
  /// If the top region returns false from its callback, lower regions are tried
  /// before the interaction falls back to links or the viewer itself.
  void register(Object key, Rect globalRect, PdfOverlayInteractionCallbacks callbacks);

  /// Unregisters a previously registered overlay interaction region.
  void unregister(Object key);
}

/// Details for an interaction on a [PdfOverlayInteractionRegion].
///
/// The positions are reported after [PdfViewer] has classified the gesture.
/// [localPosition] is relative to the registered region's current global
/// bounds, not to the PDF page or document coordinate system.
class PdfOverlayInteractionDetails {
  const PdfOverlayInteractionDetails({required this.type, required this.globalPosition, required this.localPosition});

  /// The gesture type recognized by [PdfViewer].
  final PdfViewerGeneralTapType type;

  /// Gesture position in global coordinates.
  final Offset globalPosition;

  /// Gesture position relative to the registered overlay region.
  final Offset localPosition;
}

/// Called when a registered overlay region receives a classified interaction.
///
/// Return true when the interaction was handled. Return false to let lower
/// overlay regions, links, or the viewer handle the same interaction.
typedef PdfOverlayInteractionCallback = bool Function(PdfOverlayInteractionDetails details);

/// Interaction callbacks for a registered overlay region.
///
/// Each callback should return true when it handled the interaction. Returning
/// false lets the event continue to lower registered regions and finally to
/// [PdfViewer]'s built-in handlers. This is useful for full-view overlays that
/// only handle specific areas or for overlays that want to observe an
/// interaction without consuming it.
class PdfOverlayInteractionCallbacks {
  const PdfOverlayInteractionCallbacks({this.onTap, this.onDoubleTap, this.onLongPress, this.onSecondaryTap});

  /// Called for [PdfViewerGeneralTapType.tap].
  final PdfOverlayInteractionCallback? onTap;

  /// Called for [PdfViewerGeneralTapType.doubleTap].
  final PdfOverlayInteractionCallback? onDoubleTap;

  /// Called for [PdfViewerGeneralTapType.longPress].
  final PdfOverlayInteractionCallback? onLongPress;

  /// Called for [PdfViewerGeneralTapType.secondaryTap].
  final PdfOverlayInteractionCallback? onSecondaryTap;

  bool handle(PdfOverlayInteractionDetails details) {
    final callback = switch (details.type) {
      PdfViewerGeneralTapType.tap => onTap,
      PdfViewerGeneralTapType.doubleTap => onDoubleTap,
      PdfViewerGeneralTapType.longPress => onLongPress,
      PdfViewerGeneralTapType.secondaryTap => onSecondaryTap,
    };
    if (callback == null) {
      return false;
    }
    return callback(details);
  }
}

class _PdfOverlayHitTestEntry {
  const _PdfOverlayHitTestEntry({required this.globalRect, required this.callbacks});

  final Rect globalRect;
  final PdfOverlayInteractionCallbacks callbacks;
}

class _PdfOverlayHitTesterImpl implements PdfOverlayHitTester {
  final _entries = <Object, _PdfOverlayHitTestEntry>{};

  @override
  void register(Object key, Rect globalRect, PdfOverlayInteractionCallbacks callbacks) {
    _entries.remove(key);
    _entries[key] = _PdfOverlayHitTestEntry(globalRect: globalRect, callbacks: callbacks);
  }

  @override
  void unregister(Object key) {
    _entries.remove(key);
  }

  Iterable<_PdfOverlayHitTestEntry> hitTestAll(Offset globalPosition) sync* {
    for (final entry in _entries.values.toList().reversed) {
      if (entry.globalRect.contains(globalPosition)) {
        yield entry;
      }
    }
  }
}

class _PdfOverlayHitTesterScope extends InheritedWidget {
  const _PdfOverlayHitTesterScope({required this.hitTester, required super.child});

  final PdfOverlayHitTester hitTester;

  @override
  bool updateShouldNotify(_PdfOverlayHitTesterScope oldWidget) => hitTester != oldWidget.hitTester;
}

/// A pointer-transparent overlay region that reports interactions through [PdfOverlayHitTester].
///
/// Use this widget inside [PdfViewerParams.pageOverlaysBuilder] or
/// [PdfViewerParams.viewerOverlayBuilder] when the overlay needs discrete
/// gestures but should not block viewer panning, pinch zooming, wheel zooming,
/// text selection, or link handling.
///
/// The [child] is wrapped with [IgnorePointer]. It is still painted and laid out
/// normally, but it is not a Flutter hit-test target. After layout, this widget
/// registers the child's global bounds with [PdfOverlayHitTester]. When
/// [PdfViewer] later recognizes a matching interaction inside those bounds, the
/// corresponding callback is invoked.
///
/// For lower-level gestures such as custom drag or scale handling, use a normal
/// Flutter gesture widget and explicitly account for the viewer behavior it may
/// intercept.
class PdfOverlayInteractionRegion extends StatefulWidget {
  const PdfOverlayInteractionRegion({
    required this.child,
    this.onTap,
    this.onDoubleTap,
    this.onLongPress,
    this.onSecondaryTap,
    super.key,
  });

  /// Called when the overlay region is tapped.
  final PdfOverlayInteractionCallback? onTap;

  /// Called when the overlay region is double tapped.
  final PdfOverlayInteractionCallback? onDoubleTap;

  /// Called when the overlay region is long pressed.
  final PdfOverlayInteractionCallback? onLongPress;

  /// Called when the overlay region receives a secondary tap.
  final PdfOverlayInteractionCallback? onSecondaryTap;

  /// The visual overlay content.
  final Widget child;

  @override
  State<PdfOverlayInteractionRegion> createState() => _PdfOverlayInteractionRegionState();
}

class _PdfOverlayInteractionRegionState extends State<PdfOverlayInteractionRegion> {
  final _regionKey = GlobalKey();
  final _registrationKey = Object();
  PdfOverlayHitTester? _hitTester;
  bool _registrationScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final newHitTester = PdfOverlayHitTester.of(context);
    if (!identical(newHitTester, _hitTester)) {
      _hitTester?.unregister(_registrationKey);
      _hitTester = newHitTester;
    }
    _scheduleRegistration();
  }

  @override
  void didUpdateWidget(covariant PdfOverlayInteractionRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleRegistration();
  }

  @override
  void dispose() {
    _hitTester?.unregister(_registrationKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleRegistration();
    return IgnorePointer(
      child: KeyedSubtree(key: _regionKey, child: widget.child),
    );
  }

  void _scheduleRegistration() {
    if (_registrationScheduled) {
      return;
    }
    _registrationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _registrationScheduled = false;
      _register();
    });
  }

  void _register() {
    if (!mounted) {
      return;
    }
    final hitTester = _hitTester;
    final renderBox = _regionKey.currentContext?.findRenderObject();
    if (hitTester == null || renderBox is! RenderBox || !renderBox.hasSize) {
      return;
    }
    final globalRect = renderBox.localToGlobal(Offset.zero) & renderBox.size;
    hitTester.register(
      _registrationKey,
      globalRect,
      PdfOverlayInteractionCallbacks(
        onTap: widget.onTap,
        onDoubleTap: widget.onDoubleTap,
        onLongPress: widget.onLongPress,
        onSecondaryTap: widget.onSecondaryTap,
      ),
    );
  }
}

/// Create a [CustomPainter] from a paint function.
class _CustomPainter extends CustomPainter {
  /// Create a [CustomPainter] from a paint function.
  const _CustomPainter.fromFunctions(this.paintFunction, {this.hitTestFunction});
  final void Function(ui.Canvas canvas, ui.Size size) paintFunction;
  final bool Function(ui.Offset position)? hitTestFunction;
  @override
  void paint(ui.Canvas canvas, ui.Size size) => paintFunction(canvas, size);

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;

  @override
  bool hitTest(ui.Offset position) {
    if (hitTestFunction == null) return false;
    return hitTestFunction!(position);
  }
}

Widget _defaultErrorBannerBuilder(
  BuildContext context,
  Object error,
  StackTrace? stackTrace,
  PdfDocumentRef documentRef,
) {
  return pdfErrorWidget(context, error, stackTrace: stackTrace);
}

/// Handles the link painting and tap handling.
class _CanvasLinkPainter {
  _CanvasLinkPainter(this._state);
  final _PdfViewerState _state;
  late final _loader = PageLinkLoader(
    onLoaded: () {
      if (_state.mounted && _state.widget.params.isVisible && isEnabled) _state._invalidate();
    },
  );
  MouseCursor _cursor = MouseCursor.defer;
  PdfLink? _hoveredLink;
  PdfPage? _hoveredPage;

  bool get isEnabled => _state.widget.params.linkHandlerParams != null;

  MouseCursor get cursor => _cursor;

  bool get isLaidOverPageOverlays =>
      _state.widget.params.linkHandlerParams != null && _state.widget.params.linkHandlerParams!.laidOverPageOverlays;

  bool get isLaidUnderPageOverlays =>
      _state.widget.params.linkHandlerParams != null && !_state.widget.params.linkHandlerParams!.laidOverPageOverlays;

  /// Reset all the internal data.
  void resetAll() {
    _cursor = MouseCursor.defer;
    _hoveredLink = null;
    _hoveredPage = null;
    _loader.clear();
  }

  void resetCursor([VoidCallback? onCursorChanged]) {
    _setHoveredLink(null);
    _setCursor(MouseCursor.defer, onCursorChanged);
  }

  /// Repaints only when a hover color is set; otherwise the hovered link looks like any other.
  void _setHoveredLink(PdfLink? link, [PdfPage? page]) {
    if (identical(link, _hoveredLink)) return;
    _hoveredLink = link;
    _hoveredPage = page;
    if (_state.widget.params.linkHandlerParams?.linkHoverColor != null) {
      _state._invalidate();
    }
  }

  /// Keep only links in the current page extent, including prefetched pages.
  void retainPages(Iterable<PdfPage> pages) {
    _loader.retainPages(isEnabled ? pages : const <PdfPage>[]);
    if (_hoveredPage case final page? when !_loader.containsPage(page)) {
      _hoveredPage = null;
      _hoveredLink = null;
      _cursor = MouseCursor.defer;
    }
  }

  /// Release the page data and invalidate a pending result for the old page.
  void releaseLinksForPage(int pageNumber) {
    _loader.invalidate(pageNumber);
    if (_hoveredPage?.pageNumber == pageNumber) {
      _hoveredPage = null;
      _hoveredLink = null;
      _cursor = MouseCursor.defer;
    }
  }

  List<PdfLink>? _ensureLinksLoaded(PdfPage page) {
    if (!isEnabled || !_state.mounted || !_state.widget.params.isVisible) return null;
    return _loader.getOrLoad(
      page,
      enableAutoLinkDetection: _state.widget.params.linkHandlerParams?.enableAutoLinkDetection ?? true,
    );
  }

  ({PdfPage page, PdfLink link})? _findLinkAtPosition(Offset position) {
    final hitResult = _state._getPdfPageHitTestResult(position, useDocumentLayoutCoordinates: false);
    if (hitResult == null) return null;
    final links = _ensureLinksLoaded(hitResult.page);
    if (links == null) return null;
    for (final link in links) {
      for (final rect in link.rects) {
        if (rect.containsPoint(hitResult.offset)) {
          return (page: hitResult.page, link: link);
        }
      }
    }
    return null;
  }

  bool _handleLinkTap(Offset tapPosition) {
    _state._requestFocus();
    resetCursor();
    final link = _findLinkAtPosition(tapPosition)?.link;
    if (link != null) {
      final onLinkTap = _state.widget.params.linkHandlerParams?.onLinkTap;
      if (onLinkTap != null) {
        onLinkTap(link);
        return true;
      }
    }
    return false;
  }

  void handleHover(Offset position, [VoidCallback? onCursorChanged]) {
    if (!isEnabled) {
      resetCursor(onCursorChanged);
      return;
    }
    final hit = _findLinkAtPosition(position);
    _setHoveredLink(hit?.link, hit?.page);
    _setCursor(hit == null ? MouseCursor.defer : SystemMouseCursors.click, onCursorChanged);
  }

  void _setCursor(MouseCursor cursor, [VoidCallback? onCursorChanged]) {
    if (cursor == _cursor) {
      return;
    }
    _cursor = cursor;
    if (onCursorChanged != null) {
      onCursorChanged();
    } else {
      _state._invalidate();
    }
  }

  /// Creates a pointer-transparent interaction region for handling link taps.
  Widget linkHandlingOverlay(Size size) {
    return StatefulBuilder(
      builder: (context, setState) {
        return MouseRegion(
          cursor: cursor,
          hitTestBehavior: HitTestBehavior.translucent,
          opaque: false,
          onHover: (event) => handleHover(event.localPosition, () => setState(() {})),
          onExit: (_) => resetCursor(() => setState(() {})),
          child: PdfOverlayInteractionRegion(
            onTap: (details) => _handleLinkTap(details.localPosition),
            child: SizedBox(width: size.width, height: size.height),
          ),
        );
      },
    );
  }

  /// Paints the link highlights.
  void paintLinkHighlights(Canvas canvas, Rect pageRect, PdfPage page) {
    final links = _ensureLinksLoaded(page);
    if (links == null) return;

    final customPainter = _state.widget.params.linkHandlerParams?.customPainter;

    if (customPainter != null) {
      customPainter.call(canvas, pageRect, page, links);
      return;
    }

    final params = _state.widget.params.linkHandlerParams;
    final linkColor = params?.linkColor ?? Colors.blue.withAlpha(50);
    final hoverColor = params?.linkHoverColor ?? linkColor;
    for (final link in links) {
      final color = identical(link, _hoveredLink) ? hoverColor : linkColor;
      if (color.a == 0) continue;
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.fill;
      for (final rect in link.rects) {
        final rectLink = rect.toRectInDocument(page: page, pageRect: pageRect);
        canvas.drawRect(rectLink, paint);
      }
    }
  }
}
