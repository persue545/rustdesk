import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/models/android_mouse_release.dart';

void main() {
  test('touch release leaves the physical drag alone', () {
    expect(androidMouseReleases(const PointerUpEvent(kind: PointerDeviceKind.touch), 1), isEmpty);
    expect(androidMouseReleases(const PointerUpEvent(kind: PointerDeviceKind.mouse), 1), [1]);
  });
  test('cancellation releases individual held buttons exactly once', () {
    const cancel = PointerCancelEvent(kind: PointerDeviceKind.mouse);
    expect(androidMouseReleases(cancel, 3), [1, 2]);
    expect(androidMouseReleases(cancel, 0), isEmpty);
  });
}
