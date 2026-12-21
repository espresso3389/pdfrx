import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Left and right interactive edge hit-zones for dragging or tapping to curl.
class PdfPageCurlEdgeZones extends StatelessWidget {
  const PdfPageCurlEdgeZones({
    super.key,
    required this.edgeWidth,
    required this.canTurnPrevious,
    required this.canTurnNext,
    required this.tapToTurn,
    required this.onTapPrevious,
    required this.onTapNext,
    required this.onLeftPanStart,
    required this.onRightPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onPanCancel,
  });

  final double edgeWidth;
  final bool canTurnPrevious;
  final bool canTurnNext;
  final bool tapToTurn;
  final VoidCallback onTapPrevious;
  final VoidCallback onTapNext;
  final GestureDragStartCallback onLeftPanStart;
  final GestureDragStartCallback onRightPanStart;
  final GestureDragUpdateCallback onPanUpdate;
  final GestureDragEndCallback onPanEnd;
  final VoidCallback onPanCancel;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: edgeWidth,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.start,
            onTap: tapToTurn && canTurnPrevious ? onTapPrevious : null,
            onPanStart: onLeftPanStart,
            onPanUpdate: onPanUpdate,
            onPanEnd: onPanEnd,
            onPanCancel: onPanCancel,
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: edgeWidth,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.start,
            onTap: tapToTurn && canTurnNext ? onTapNext : null,
            onPanStart: onRightPanStart,
            onPanUpdate: onPanUpdate,
            onPanEnd: onPanEnd,
            onPanCancel: onPanCancel,
          ),
        ),
      ],
    );
  }
}
