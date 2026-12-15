import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:uuid/uuid.dart';

class _Session extends Fake implements FFI {
  @override
  final String id = '';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late final ffiModel = FfiModel(WeakReference(this));
  @override
  ConnType connType = ConnType.defaultConn;
}

class _Wire extends Fake implements RustdeskImpl {
  Completer<void>? shiftGate;
  bool failNextWheel = false;
  final messages = <Map<String, dynamic>>[];
  @override
  Future<void> sessionInputKey({required SessionID sessionId, required String name,
      required bool down, required bool press, required bool alt, required bool ctrl,
      required bool shift, required bool command, dynamic hint}) async {
    messages.add({'key':name, 'down':down});
    if (down && shiftGate != null) await shiftGate!.future;
  }
  @override
  Future<void> sessionSendMouse({required SessionID sessionId, required String msg, dynamic hint}) async {
    if (failNextWheel) {
      failNextWheel = false;
      throw StateError('simulated transport failure');
    }
    messages.add(jsonDecode(msg));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows horizontal compatibility sends ordered Shift+wheel and releases it', () async {
    final wire = _Wire();
    platformFFI.setBindingForTesting(wire);
    final session = _Session();
    session.ffiModel.pi.platform = 'Windows';
    final model = InputModel(WeakReference(session))..remoteWheelFocused = true;
    for (final ticks in [-1, 1]) {
      model.onAndroidRemoteWheel(ticks, horizontal: true);
      await Future<void>.delayed(Duration.zero);
      expect(wire.messages, [
        {'key':'VK_SHIFT','down':true},
        {'type':'wheel','x':'0','y':ticks.toString(),'shift':'true'},
        {'key':'VK_SHIFT','down':false},
      ]);
      wire.messages.clear();
    }
    model.horizontalWheelCompatibility = false;
    model.onAndroidRemoteWheel(1, horizontal: true);
    expect(wire.messages.single, {'type':'wheel','x':'1','y':'0'});
    model.disposeRelativeMouseMode();
  });
  group('Windows synthetic Shift ordering', () {
    late _Wire wire;
    late _Session session;
    late InputModel model;
    setUp(() {
      wire = _Wire();
      platformFFI.setBindingForTesting(wire);
      session = _Session();
      session.ffiModel.pi.platform = 'Windows';
      model = InputModel(WeakReference(session))..remoteWheelFocused = true;
    });
    tearDown(() => model.disposeRelativeMouseMode());

    const down = {'key': 'VK_SHIFT', 'down': true};
    const up = {'key': 'VK_SHIFT', 'down': false};
    const vertical = {'type': 'wheel', 'x': '0', 'y': '-1'};
    const horizontal = {...vertical, 'shift': 'true'};

    test('vertical movement waits for a pending horizontal release', () async {
      final gate = wire.shiftGate = Completer<void>();
      model.onAndroidRemoteWheel(-1, horizontal: true);
      await Future<void>.delayed(Duration.zero);
      model.onAndroidRemoteWheel(-1);
      expect(wire.messages, [down]);
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(wire.messages, [down, horizontal, up, vertical]);
    });

    test('brief focus loss discards pending input but releases Shift', () async {
      final gate = wire.shiftGate = Completer<void>();
      model.onAndroidRemoteWheel(-2, horizontal: true);
      await Future<void>.delayed(Duration.zero);
      model.onAndroidRemoteWheel(-1);
      model.remoteWheelFocused = false;
      model.remoteWheelFocused = true;
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(wire.messages, [down, up]);
      model.onAndroidRemoteWheel(-1);
      expect(wire.messages, [down, up, vertical]);
    });

    test('transport failure releases Shift and unblocks future input', () async {
      wire.failNextWheel = true;
      model.onAndroidRemoteWheel(-1, horizontal: true);
      model.onAndroidRemoteWheel(-1);
      await Future<void>.delayed(Duration.zero);
      expect(wire.messages, [down, up, vertical]);
    });

    test('physical Shift is never released by the wheel', () async {
      model.shift = true;
      model.onAndroidRemoteWheel(-1, horizontal: true);
      await Future<void>.delayed(Duration.zero);
      expect(wire.messages, [horizontal]);
    });
  });
  test('wheel stream contains only signed wheel notches and stops on focus loss', () {
    final wire = _Wire();
    platformFFI.setBindingForTesting(wire);
    final session = _Session();
    final model = InputModel(WeakReference(session));
    model.onAndroidRemoteWheel(1);
    expect(wire.messages, isEmpty);
    model.remoteWheelFocused = true;
    for (var i = 0; i < 100; i++) {
      for (final ticks in [2, -2]) {
        model.onAndroidRemoteWheel(ticks);
        expect(wire.messages, List.filled(2, {'type':'wheel','x':'0','y':ticks.sign.toString()}));
        wire.messages.clear();
        model.onAndroidRemoteWheel(ticks, horizontal: true);
        expect(wire.messages, List.filled(2, {'type':'wheel','x':ticks.sign.toString(),'y':'0'}));
        wire.messages.clear();
      }
    }
    model.onAndroidRemoteWheel(0);
    session.connType = ConnType.viewCamera;
    model.onAndroidRemoteWheel(2);
    session.connType = ConnType.defaultConn;
    model.remoteWheelFocused = false;
    model.onAndroidRemoteWheel(-2);
    expect(wire.messages, isEmpty);
    model.disposeRelativeMouseMode();
  });
}
