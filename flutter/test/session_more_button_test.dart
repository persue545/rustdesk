import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/mobile/widgets/session_more_button.dart';

void main() {
  for (final size in [const Size(450, 900), const Size(1100, 700)]) {
    testWidgets('scrolled toolbar anchors more menu at its visible button on $size', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var opened = 0;
      var selected = 0;
      await t.pumpWidget(MaterialApp(home: Scaffold(bottomNavigationBar:
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
          SizedBox(width: size.width + 200),
          SessionMoreButton(onOpened: () => opened++, items: (_) => [
            PopupMenuItem<VoidCallback>(value: () => selected++, child: const Text('Action')),
          ]),
          const SizedBox(width: 30),
        ])))));
      final icon = find.byIcon(Icons.more_vert);
      await t.drag(find.byType(SingleChildScrollView), const Offset(-500, 0));
      await t.pumpAndSettle();
      final anchor = t.getRect(icon);
      await t.tap(icon);
      await t.pumpAndSettle();
      final menu = t.getRect(find.byType(PopupMenuItem<VoidCallback>));
      expect(menu.left, lessThan(anchor.center.dx));
      expect(menu.right, greaterThan(anchor.center.dx));
      expect(menu.bottom, greaterThan(size.height - 80));
      expect(opened, 1);
      await t.tap(find.text('Action'));
      await t.pumpAndSettle();
      expect(selected, 1);
      expect(find.text('Action'), findsNothing);
    });
  }
}
