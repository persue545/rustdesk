import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';

void main() {
  for (final guard in [false, true]) {
    for (final delay in [24, 60, 95, 160]) {
      testWidgets('late second finger: guard=$guard, delay=$delay ms', (tester) async {
        int cursor = 0, canvas = 0;
        await tester.pumpWidget(RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            CustomTouchGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
                () => CustomTouchGestureRecognizer(),
                (r) { r
                  ..guardTwoFingerScroll = guard
                  ..onOneFingerPanStart = ((_) => cursor++)
                  ..onOneFingerPanUpdate = ((_) => cursor++)
                  ..onTwoFingerScaleUpdate = ((_) => canvas++); }),
          },
          child: const SizedBox.expand(),
        ));
        final first = await tester.startGesture(const Offset(100,100));
        await tester.pump(const Duration(milliseconds: 8));
        await first.moveBy(const Offset(36, 4));
        await first.moveBy(const Offset(24, 2));
        await first.moveBy(const Offset(18, 1));
        await tester.pump(Duration(milliseconds: delay - 8));
        // The Android bridge sends ACTION_CANCEL to Flutter on the second down.
        await first.cancel();
        await tester.pump(const Duration(milliseconds: 250));
        expect(cursor, guard && delay < 100 ? equals(0) : greaterThan(0));
        expect(canvas, 0);
      });
    }
  }
}
