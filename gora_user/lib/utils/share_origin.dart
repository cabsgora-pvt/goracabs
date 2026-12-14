import 'package:flutter/widgets.dart';

/// Where the share sheet points from: the on-screen box of [context]'s widget.
/// iPadOS shows the sheet as a popover and needs it (without it the sheet
/// does not open, or the app crashes); phones ignore it. Null when the widget
/// has no size yet.
Rect? shareOriginOf(BuildContext context) {
  try {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize && box.size.width > 0 && box.size.height > 0) {
      return box.localToGlobal(Offset.zero) & box.size;
    }
  } catch (_) {}
  return null;
}
