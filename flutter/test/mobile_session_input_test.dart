import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/android_wheel.dart';

class RecordingInput extends Fake implements InputModel {
  final keys = <LogicalKeyboardKey>[];
  @override
  KeyEventResult handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent) keys.add(event.logicalKey);
    return KeyEventResult.handled;
  }
}

void main() {
  test('interleaved opposite wheel samples retain independent motion', () {
    final wheel = AndroidWheel();
    for (var round = 0; round < 100; round++) {
      final time = Duration(milliseconds: round * 10);
      for (var i = 1; i <= 4; i++) {
        expect(wheel.consume(1, const Offset(0, .25), time).dy, i == 4 ? 1 : 0);
        expect(wheel.consume(2, const Offset(0, -.25), time).dy, i == 4 ? -1 : 0);
      }
    }
    wheel.consume(1, const Offset(0, .75), const Duration(seconds: 1));
    expect(wheel.consume(1, const Offset(0, .5), const Duration(seconds: 2)), Offset.zero);
    wheel.clear();
    expect(wheel.consume(1, const Offset(0, .5), const Duration(seconds: 2)), Offset.zero);
  });
  testWidgets('newly mounted remote key scope accepts physical typing without tapping',
      (tester) async {
    final input = RecordingInput();
    final node = FocusNode();
    final ready = ValueNotifier(false);
    await tester.pumpWidget(MaterialApp(home: ValueListenableBuilder<bool>(
      valueListenable: ready,
      builder: (_, connected, __) => connected
          ? RawKeyFocusScope(focusNode: node, inputModel: input, child: const SizedBox.expand())
          : const SizedBox.expand(),
    )));
    ready.value = true;
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    for (final key in [LogicalKeyboardKey.keyP, LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyD]) {
      await tester.sendKeyEvent(key);
    }
    expect(input.keys, [LogicalKeyboardKey.keyP, LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyD]);
    await tester.pumpWidget(const SizedBox());
    ready.dispose();
    node.dispose();
  });
}
