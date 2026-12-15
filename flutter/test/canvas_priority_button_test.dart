import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/widgets/canvas_priority_button.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'the existing gesture tile toggles priority and restores it on reopen',
      (tester) async {
    bool saved = false;
    Widget panel() => MaterialApp(
          home: CanvasPriorityButton(
            preference: (value) async => saved = value ?? saved,
            child: const Text('移动画布'),
          ),
        );
    bool? toggled() => tester
        .widgetList<Semantics>(find.byType(Semantics))
        .singleWhere((w) => w.properties.toggled != null)
        .properties
        .toggled;

    await tester.pumpWidget(panel());
    await tester.pumpAndSettle();
    expect(toggled(), false);
    await tester.tap(find.text('移动画布'));
    await tester.pumpAndSettle();
    expect(toggled(), true);
    expect(saved, true);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(panel());
    await tester.pumpAndSettle();
    expect(toggled(), true);
    await tester.tap(find.text('移动画布'));
    await tester.pumpAndSettle();
    expect(saved, false);
    expect(toggled(), false);
  });
}
