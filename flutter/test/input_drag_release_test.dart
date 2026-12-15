import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Wire extends Fake implements RustdeskImpl {
  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId,
      required String msg,
      dynamic hint}) async {}
}

class _Cursor extends Fake implements CursorModel {
  @override
  bool isPeerControlProtected = false;
  @override
  bool gotMouseControl = true;
}

class _Session extends Fake implements FFI {
  @override
  final String id = '';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late final ffiModel = FfiModel(WeakReference(this));
  @override
  final _Cursor cursorModel = _Cursor();
  @override
  ConnType connType = ConnType.defaultConn;
}

class _Input extends InputModel {
  _Input(_Session session) : super(WeakReference(session));

  @override
  void refreshMousePos() {}

  @override
  Point? handlePointerDevicePos(
    String kind,
    double x,
    double y,
    bool isMove,
    String evtType, {
    bool onExit = false,
    int buttons = kPrimaryMouseButton,
    bool moveCanvas = true,
    bool edgeScroll = false,
  }) =>
      InputModel.getPointInRemoteRect(true, 'Windows', kind, evtType, x, y,
          const Rect.fromLTWH(0, 0, 80, 80),
          buttons: buttons);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  platformFFI.setBindingForTesting(_Wire());
  for (final button in {
    kSecondaryMouseButton: 'right',
    kMiddleMouseButton: 'wheel',
    kBackMouseButton: 'back',
    kForwardMouseButton: 'forward',
  }.entries) {
    test('only a forwarded ${button.value} press releases outside the image',
        () {
      final session = _Session();
      final input = _Input(session);
      addTearDown(input.disposeRelativeMouseMode);
      const outside = Offset(200, 100);
      Map<String, dynamic>? send(String type, Offset offset) => input
          .processEventToPeer({'type': type, 'buttons': button.key}, offset);
      expect(send('mousedown', outside), isNull);
      expect(send('mouseup', outside), isNull);
      expect(send('mousedown', const Offset(20, 20))?['type'], 'down');
      session.cursorModel.isPeerControlProtected = true;
      expect(send('mouseup', outside), {
        'type': 'up',
        'buttons': button.value,
        'x': '0',
        'y': '0',
      });
      expect(send('mouseup', outside), isNull);
    });
  }

  testWidgets('quick consecutive pans each get a start and end',
      (tester) async {
    final events = <String>[];
    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          () => CustomTouchGestureRecognizer(),
          (r) => r
            ..onOneFingerPanStart = ((_) => events.add('start'))
            ..onOneFingerPanEnd = ((_) => events.add('end')),
        ),
      },
      child: const SizedBox.expand(),
    ));
    for (var round = 0; round < 2; round++) {
      final finger = await tester.startGesture(const Offset(40, 40));
      await tester.pump(const Duration(milliseconds: 10));
      await finger.moveBy(const Offset(48, 0));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump(const Duration(milliseconds: 250));
    expect(events, ['start', 'end', 'start', 'end']);
  });

  for (final mode in ['tap', 'drag', 'hold', 'cancel']) {
    testWidgets('shared gesture arena handles a second $mode', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(getMixinGestureDetector(
        onTapUp: (_) => events.add('tap'),
        onDoubleTap: () => events.add('double'),
        onDoubleFinerTap: (_) => events.add('two fingers'),
        onLongPress: () => events.add('long'),
        onHoldDragStart: (_) => events.add('down'),
        onHoldDragEnd: (_) => events.add('up'),
        onHoldDragCancel: () => events.add('cancel'),
        onOneFingerPanStart: (_) => events.add('pan'),
        child: const ColoredBox(color: Color(0xff000000)),
      ));
      const point = Offset(30, 30);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 80));
      final next = await tester.startGesture(point);
      if (mode == 'hold') await tester.pump(const Duration(milliseconds: 350));
      if (mode == 'drag' || mode == 'cancel') {
        await next.moveBy(const Offset(40, 0));
      }
      if (mode == 'cancel') {
        await next.cancel();
      } else {
        await next.up();
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(
          events,
          mode == 'tap'
              ? ['double']
              : ['down', mode == 'cancel' ? 'cancel' : 'up']);
    });
  }

  for (final finish in ['quick tap', 'cancel', 'lift', 'dispose']) {
    testWidgets('hold drag ends exactly once on $finish', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          HoldTapMoveGestureRecognizer: GestureRecognizerFactoryWithHandlers<
              HoldTapMoveGestureRecognizer>(
            () => HoldTapMoveGestureRecognizer(),
            (r) => r
              ..onHoldDragStart = ((_) => events.add('start'))
              ..onHoldDragCancel = (() => events.add('cancel'))
              ..onHoldDragEnd = ((_) => events.add('end')),
          ),
        },
        child: const SizedBox.expand(),
      ));
      const point = Offset(20, 20);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 80));
      final next = await tester.startGesture(point);
      if (finish != 'quick tap') await next.moveBy(const Offset(40, 0));
      if (finish == 'dispose') {
        await tester.pumpWidget(const SizedBox());
        await next.cancel();
      } else if (finish == 'cancel') {
        await next.cancel();
      } else {
        await next.up();
      }
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpWidget(const SizedBox());
      expect(
          events,
          finish == 'quick tap'
              ? isEmpty
              : ['start', finish == 'lift' ? 'end' : 'cancel']);
    });
  }
}
