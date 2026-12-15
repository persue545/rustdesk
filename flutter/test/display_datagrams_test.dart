import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/widgets/display_datagrams.dart';
import 'package:flutter_hbb/mobile/widgets/privacy_wallpaper.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings extends Fake implements RustdeskImpl {
  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {}
}

Future<void> until(bool Function() done, {int seconds = 3}) async {
  final clock = Stopwatch()..start();
  while (!done() && clock.elapsed.inSeconds < seconds) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final local = InternetAddress.loopbackIPv4;
  test('a failed bind and a lost socket recover on the next heartbeat',
      () async {
    final peer = await RawDatagramSocket.bind(local, 0);
    addTearDown(peer.close);
    final received = <String>[];
    peer.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = peer.receive()!;
      received.add(ascii.decode(d.data));
      peer.send(ascii.encode('ack'), d.address, d.port);
    });
    final replies = <String>[];
    var losses = 0;
    var binds = 0;
    late RawDatagramSocket socket;
    final c = DisplayDatagrams(local.address, replies.add,
        port: peer.port,
        onUnavailable: () => losses++,
        open: () async {
          if (++binds == 1) throw const SocketException('simulated handover');
          return socket = await RawDatagramSocket.bind(local, 0);
        });
    addTearDown(c.close);
    c.send('first');
    await until(() => losses == 1);
    c.send('old');
    c.send('latest');
    await until(() => replies.length == 1);
    socket.close();
    await until(() => losses == 2);
    c.send('recovered');
    await until(() => replies.length == 2);
    expect(received, ['latest', 'recovered']);
    expect(binds, 3);
    c.close();
    c.send('no');
    expect(binds, 3);
  });

  test('closing a pending bind cannot revive a finished session', () async {
    final pending = Completer<RawDatagramSocket>();
    final socket = await RawDatagramSocket.bind(local, 0);
    final closed = socket.firstWhere((e) => e == RawSocketEvent.closed);
    final channel = DisplayDatagrams(local.address, (_) => fail('late reply'),
        open: () => pending.future);
    channel.send('pending');
    channel.close();
    pending.complete(socket);
    await closed.timeout(const Duration(seconds: 2));
  });

  test('lost restore reply cannot block selection or clear a newer cover',
      () async {
    platformFFI.setBindingForTesting(_Settings());
    final peer = await RawDatagramSocket.bind('127.0.0.2', 41689);
    addTearDown(peer.close);
    final wall = PrivacyWallpaper('127.0.0.2', () => true);
    addTearDown(wall.dispose);
    var sends = 0;
    peer.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = peer.receive()!;
      final words = ascii.decode(d.data).split(' ');
      final seq = words.first.split(':')[1];
      void reply(String s) =>
          peer.send(ascii.encode('$s ${words.last}'), d.address, d.port);
      if (words.first.endsWith(':off')) {
        sends++;
      } else if (words.first.endsWith(':black')) {
        reply('shown:$seq:2');
        reply('off:1');
      }
    });
    await wall.choose('off');
    await until(() => !wall.busy.value, seconds: 14);
    expect(wall.indicator.value, PrivacyIndicator.unknown);
    expect(sends, greaterThan(1));
    await wall.choose('black');
    await until(() => wall.confirmedStyle == 'black');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(wall.confirmedStyle, 'black');
  });
}
