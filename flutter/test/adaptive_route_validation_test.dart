import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/mobile/widgets/adaptive_route.dart';

class _Input extends Fake implements IOSink {
  int closes = 0;

  @override
  Future<void> close() async {
    closes++;
  }
}

class _ClientProcess extends Fake implements Process {
  @override
  final _Input stdin = _Input();
  final exitSignal = Completer<int>();
  int kills = 0;

  @override
  Future<int> get exitCode => exitSignal.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    return true;
  }
}

class _RoutedProcess extends _ClientProcess {
  final output = StreamController<List<int>>();
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  void ready(String path) =>
      output.add(utf8.encode('path $path\nready 127.0.0.1:42118\n'));
  void end() {
    exitSignal.complete(0);
    output.close();
  }
}

void main() {
  testWidgets(
      'a crashed router retries discovery, then resumes on the new route',
      (tester) async {
    final session = RouteSession(ValueNotifier(''));
    final first = _RoutedProcess()..ready('v4');
    final next = _RoutedProcess()..ready('relay');
    var count = 0;
    final start = session.start(() async {
      count++;
      if (count == 2) throw const SocketException('no network');
      return count == 1 ? first : next;
    });
    await tester.pump();
    expect(await start, AdaptiveRoute.localEndpoint);
    first.output.add(utf8.encode('health timeout\nhealth ok\n'));
    await tester.pump();
    expect(session.pathRevision, 1);
    first.end();
    await tester.pump();
    expect(session.active, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(count, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(count, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(session.pathRevision, 2);
    expect(session.status.value, AdaptiveRoute.labels['relay']);
    next.end();
    await tester.pump();
    await session.stop();
    await tester.pump(const Duration(seconds: 10));
    expect(count, 3);
    expect(session.active, isFalse);
  });
  testWidgets('initial failure leaves fallback in control', (tester) async {
    final session = RouteSession(ValueNotifier(''));
    var count = 0;
    final check = expectLater(session.start(() async {
      count++;
      throw const FormatException();
    }), throwsFormatException);
    await tester.pump();
    await check;
    await tester.pump(const Duration(seconds: 20));
    expect(count, 1);
    expect(session.active, isFalse);
  });
  testWidgets('late launch after disposal cannot occupy the local port',
      (tester) async {
    final session = RouteSession(ValueNotifier(''));
    final pending = Completer<Process>();
    final check =
        expectLater(session.start(() => pending.future), throwsFormatException);
    await tester.pump();
    final stopped = session.stop();
    final late = _RoutedProcess()..end();
    pending.complete(late);
    await tester.pump();
    await stopped;
    await check;
    expect(late.stdin.closes, 1);
    expect(session.active, isFalse);
  });

  test('a quick reconnect waits for the previous route client to exit',
      () async {
    final old = _ClientProcess();
    final client = RouteClient()..process = old;
    final disposing = client.stop();
    expect(client.process, isNull);
    var resumed = false;
    final reconnect = client.stop().then((_) => resumed = true);
    await Future<void>.delayed(Duration.zero);
    expect(resumed, isFalse);
    expect(old.stdin.closes, 1);
    old.exitSignal.complete(0);
    await disposing;
    await reconnect;
    expect(resumed, isTrue);
  });

  testWidgets('a forced shutdown still waits for the exit signal',
      (tester) async {
    final old = _ClientProcess();
    final client = RouteClient()..process = old;
    var stopped = false;
    final done = client.stop().then((_) => stopped = true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(old.kills, 1);
    expect(stopped, isFalse);
    old.exitSignal.complete(1);
    await tester.pump();
    await done;
    expect(stopped, isTrue);
  });

  test('a usable HTTP directory skips UDP discovery', () async {
    final result = await AdaptiveRoute.discoverRoutes('auto',
        http: () async => {'v4': '100.64.0.1'},
        udp: () async => fail('unexpected UDP retry'));
    expect(result, ['100.64.0.1', '-', '-']);
  });

  test(
      'an incomplete directory or HTTP timeout retries the selected route once',
      () async {
    for (final mode in ['auto', 'relay']) {
      for (final body in [
        '{}',
        '{"v4":"192.168.1.1"}',
        'null',
        'timeout',
        if (mode == 'relay') '{"v4":"100.64.0.1"}'
      ]) {
        var retries = 0;
        final result = await AdaptiveRoute.discoverRoutes(mode, http: () async {
          if (body == 'timeout') throw TimeoutException('timeout');
          return AdaptiveRoute.decodeDirectory(body);
        }, udp: () async {
          retries++;
          return {'relay': '100.64.0.2'};
        });
        expect(retries, 1);
        expect(result, ['-', '-', '100.64.0.2']);
      }
    }
  });

  test('UDP fallback cannot override a manual route or accept a LAN address',
      () async {
    await expectLater(
        AdaptiveRoute.discoverRoutes('relay',
            http: () async => {},
            udp: () async => {'v4': '100.64.0.1', 'relay': '192.168.1.2'}),
        throwsFormatException);
  });

  test('malformed route responses remain recoverable discovery errors', () {
    for (final body in ['null', '[]', '42', '{']) {
      expect(() => AdaptiveRoute.decodeDirectory(body), throwsFormatException);
    }
    expect(AdaptiveRoute.decodeDirectory('{"relay":"100.64.0.1"}'),
        {'relay': '100.64.0.1'});
  });
  test('only valid, available routes can be selected', () {
    const routes = {
      'v4': '100.64.0.1',
      'v6': '192.168.1.2',
      'relay': '100.127.0.1'
    };
    for (final mode in ['auto', 'v4', 'relay']) {
      expect(AdaptiveRoute.validateRoutes(routes, mode),
          ['100.64.0.1', '-', '100.127.0.1']);
    }
    for (final mode in ['v6', 'unknown']) {
      expect(() => AdaptiveRoute.validateRoutes(routes, mode),
          throwsFormatException);
    }
    expect(
        () => AdaptiveRoute.validateRoutes({}, 'auto'), throwsFormatException);
  });
}
