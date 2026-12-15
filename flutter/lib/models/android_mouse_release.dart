import 'package:flutter/gestures.dart';

/// A physical release can arrive after a finger has taken over the canvas.
/// Android can cancel several held buttons in a single pointer event.
Iterable<int> androidMouseReleases(PointerEvent event, int held) sync* {
  if (event.kind != PointerDeviceKind.mouse ||
      !(event is PointerUpEvent || event is PointerCancelEvent)) return;
  while (held > 0) {
    final button = held & -held;
    yield button;
    held &= ~button;
  }
}
