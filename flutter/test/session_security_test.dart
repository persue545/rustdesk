import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/mobile/widgets/session_security.dart';

void main() {
  testWidgets('save, reopen, change or cancel, and disable lock', (t) async {
    var lock = false, unlock = false, stored = '';
    await t.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(child: const Text('安全'), onPressed: () {
        showDialog<void>(context: context, builder: (_) => SessionSecurity(
          read: () async => (lock:lock, unlock:unlock, hasPassword:stored.isNotEmpty),
          save: (l,u,p) async {lock=l; unlock=u; if(p!=null) stored=p;},
        ));
      })))));
    Future<void> tap(String text) async {
      await t.tap(find.text(text).last);
      await t.pumpAndSettle();
    }
    await tap('安全');
    await tap('连接时自动解锁');
    expect(t.widget<SwitchListTile>(find.byType(SwitchListTile).first).value,true);
    await tap('保存');
    expect(find.text('请输入这台电脑的 Windows 登录密码'),findsOneWidget);
    await t.enterText(find.byType(TextField),'fixture');
    await tap('保存');
    expect([lock,unlock,stored],[true,true,'fixture']);
    await tap('安全');
    expect(find.text('Windows 登录密码已设置'),findsOneWidget);
    expect(find.byType(TextField),findsNothing);
    await tap('更改');
    await t.enterText(find.byType(TextField),'discard');
    await tap('取消');
    expect(stored,'fixture');
    await tap('安全');
    await tap('断开时锁屏');
    await tap('保存');
    expect([lock,unlock,stored],[false,false,'fixture']);
  });
}
