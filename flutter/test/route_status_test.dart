import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/widgets/route_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('live route changes and a lost reply replaces the last label',
      (tester) async {
    final host = InternetAddress.loopbackIPv4;
    final server = await tester.runAsync(() => RawDatagramSocket.bind(host, 41689));
    addTearDown(() => server!.close());
    String? path = 'v4';
    var requests = 0;
    await tester.runAsync(() async {
      server!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final d = server.receive();
        if (d == null) return;
        requests++;
        if (path == null) return;
        final token = ascii.decode(d.data).split(' ').last;
        server.send(ascii.encode('$path $token'), d.address, d.port);
      });
    });
    await tester.pumpWidget(MaterialApp(home: RouteStatus(host.address,
        (name, value) => Text(value))));
    Future<void> deliver() async {
      for (int i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
    }
    await deliver();
    expect(find.text('IPv4 直连'), findsOneWidget);
    for (final pair in {'v6': 'IPv6 直连', 'relay': '中继'}.entries) {
      path = pair.key;
      await tester.pump(const Duration(seconds: 4));
      await deliver();
      expect(find.text(pair.value), findsOneWidget);
    }
    path = null;
    await tester.pump(const Duration(seconds: 4));
    await deliver();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('未知'), findsOneWidget);
    path = 'v6';
    for (var i=0; i<4; i++) {
      await tester.pump(const Duration(seconds: 4));
      await deliver();
    }
    expect(find.text('IPv6 直连'), findsOneWidget);
    final before = requests;
    path = 'relay';
    await tester.pump(const Duration(seconds: 4));
    await deliver();
    expect(requests, before);
    await tester.pump(const Duration(seconds: 4));
    await deliver();
    expect(find.text('中继'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
