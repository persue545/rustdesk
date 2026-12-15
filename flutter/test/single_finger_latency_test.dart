import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';

Widget _surface({
  required bool guard,
  required GestureDragUpdateCallback update,
  GestureDragStartCallback? start,
}) {
  return RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    gestures: {
      CustomTouchGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
        () => CustomTouchGestureRecognizer(),
        (recognizer) {
          recognizer.guardTwoFingerScroll = guard;
          recognizer.onOneFingerPanStart = start;
          recognizer.onOneFingerPanUpdate = update;
        },
      ),
    },
    child: const SizedBox.expand(),
  );
}

void main() {
  for (final guard in [false, true]) {
    testWidgets('single finger drag latency and distance: guard=$guard', (t) async {
      final updates = <int>[];
      int now = 0;
      double distance = 0;
      await t.pumpWidget(_surface(
        guard: guard,
        update: (details) {
          updates.add(now);
          distance += details.delta.dx;
        },
      ));
      final finger = await t.startGesture(const Offset(50, 50));
      for (now = 4; now <= 180; now += 4) {
        await t.pump(const Duration(milliseconds: 4));
        await finger.moveBy(const Offset(6, 0), timeStamp: Duration(milliseconds: now));
      }
      await finger.up(timeStamp: const Duration(milliseconds: 184));
      await t.pump(const Duration(milliseconds: 250));
      expect(updates.first, guard ? 44 : lessThan(44));
      expect(updates.where((v) => v >= 120).toSet().length, 16);
      expect(distance, 270);
    });
  }

  testWidgets('fast reversals survive early lift and the next drag starts normally', (t) async {
    int starts = 0;
    final deltas = <double>[];
    await t.pumpWidget(_surface(
      guard: true,
      start: (_) => starts++,
      update: (details) => deltas.add(details.delta.dx),
    ));
    for (var i = 0; i < 2; i++) {
      final finger = await t.startGesture(const Offset(80, 80));
      await t.pump(const Duration(milliseconds: 5));
      for (final dx in [8.0, 48.0, -56.0]) {
        await finger.moveBy(Offset(dx, 0));
      }
      await finger.up();
      await t.pump(const Duration(milliseconds: 10));
    }
    await t.pump(const Duration(milliseconds: 250));
    expect(starts, 2);
    expect(deltas, [8, 48, -56, 8, 48, -56]);
  });
}
