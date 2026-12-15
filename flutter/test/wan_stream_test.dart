import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/models/wan_stream.dart';

void main() {
  test('an unloaded new route can recover from a congested LAN', () {
    final policy = WanStreamPolicy();
    for (var i=0;i<8;i++) {policy.observe(20,path:1);}
    policy.observe(400,path:1);
    policy.observe(400,path:1);
    expect(policy.observe(400,path:1),isTrue);
    for (var i=0;i<10;i++) {expect(policy.observe(170,path:1),isNull);}
    for (var i=0;i<7;i++) {expect(policy.observe(170,path:2),isNull);}
    expect(policy.observe(170,path:2),isFalse);
  });
  test('known desktop retries even when the outage precedes login', () {
    bool retry(String message, {bool home=true, bool live=false, String type='error'}) =>
        WanStreamPolicy.retryDesktop(type, 'Connection Error', message,
            hadDesktop: live, homeEndpoint: home);
    for (final message in ['远程主机强迫关闭了一个现有的连接。 (os error 10054)',
      'Failed to connect: connection refused (os error 111): Please try later',
      'deadline has elapsed']) {
      expect(retry(message), isTrue);
      expect(retry(message,home:false), isFalse);
      expect(retry(message,home:false,live:true,type:'relay-hint2'), isTrue);
    }
    for(final message in ['Permission denied (os error 13)','Wrong Password',
      'Closed manually by the peer','Peer denied','handshake mismatch']) {
      expect(retry(message),isFalse);
    }
    expect(retry('Timeout',type:'input-2fa'),isFalse);
  });
  test('automatic retries survive successive endpoint and socket failures', () async {
    for(final outage in [1,2,3]) {
      final reserve=await ServerSocket.bind(InternetAddress.loopbackIPv4,0);
      final port=reserve.port;
      await reserve.close();
      ServerSocket? restored;
      var failures=0, delay=1;
      try {
        while (true) {
          try {
            final peer=await Socket.connect(InternetAddress.loopbackIPv4,port);
            try {expect(await peer.first.timeout(const Duration(seconds:2)),[42]);}
            finally {peer.destroy();}
            break;
          } on SocketException catch(e) {
            failures++;
            if(failures>outage) rethrow;
            final reason=failures==1
                ? 'Failed to connect: the target device is offline or does not exist.: Please try later'
                : 'Failed to connect: Connection refused (os error ${e.osError?.errorCode}): Please try later';
            expect(WanStreamPolicy.transient(reason),isTrue);
            await Future<void>.delayed(Duration(seconds:delay));
            delay=WanStreamPolicy.nextDelay(delay);
            if(failures==outage) {
              restored=await ServerSocket.bind(InternetAddress.loopbackIPv4,port);
              restored.listen((s){s.add([42]);s.close();});
            }
          }
        }
        expect(failures,outage);
      } finally {await restored?.close();}
    }
  });
  test('long-haul RTT and isolated spikes do not lower quality', () {
    final policy = WanStreamPolicy();
    final decisions = [175,190,180,182,186,181,179,183,490,185,480,181]
        .map(policy.observe).whereType<bool>().toList();
    expect(decisions, [false]);
  });
  test('sustained congestion and recovery are asymmetric, missing RTT is ignored', () {
    final p = WanStreamPolicy();
    final samples = [50,51,49,220,0,230,240,...List.filled(40,235),...List.filled(8,72)];
    expect(samples.map(p.observe).whereType<bool>().toList(), [true,false]);
    p.reset();
    expect(List.generate(10, (_) => p.observe(240)).whereType<bool>(), [false]);
  });
  test('intermittent mobile spikes reduce load and stable samples restore it', () {
    final policy = WanStreamPolicy();
    // Interleave low-latency replies with the bursts seen on the hotspot.
    final samples = [117, 470, 164, 709, 199, 451, 532, 401, 798];
    expect(samples.map(policy.observe).whereType<bool>().toList(), [true]);
    expect(List.filled(8, 130).map(policy.observe).whereType<bool>().toList(), [false]);
    expect(WanStreamPolicy.smoothFps(true, direct: true), 30);
    expect(WanStreamPolicy.smoothFps(false, direct: true), 60);
    expect(WanStreamPolicy.smoothFps(false, direct: false), 30);
  });
  test('repeatable bandwidth bottlenecks: bounded queue with the live quality policy', () {
    for (final capacity in [3.0, 4.0, 5.0]) {
      double peakQueue(bool adaptive) {
        final p = WanStreamPolicy();
        bool low = false;
        double queued = 0, peak = 0;
        for (int sec=0; sec<80; sec++) {
          final link = sec>=12 && sec<42 ? capacity : 12.0;
          queued = math.max(0.0, queued + (low ? 2.0 : 6.0) - link);
          final queueMs = queued/link*1000;
          peak = math.max(peak,queueMs);
          final next = p.observe(70 + queueMs.round() + sec%5);
          if (adaptive && next != null) low = next;
        }
        return peak;
      }
      final control = peakQueue(false), adapted = peakQueue(true);
      expect(adapted, lessThan(control));
      print('Synthetic link ${capacity}Mbps: peak queue ${control.round()} -> ${adapted.round()}ms');
    }
  });
  test('TCP path with delay, blackouts and recovery reconnects and carries data', () async {
    // A loopback peer with measured application RTT and an actual closed listener.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    final p = WanStreamPolicy();
    final delays = [...List.filled(8,35), 230,245,250,...List.filled(8,38)];
    final changes = <bool>[];
    int n = 0;
    server.listen((peer) {
      peer.listen((data) async {
        await Future<void>.delayed(Duration(milliseconds: delays[n++]));
        peer.add(data);
      }, onDone: peer.destroy);
    });
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    final reader = StreamIterator(socket);
    try {
      for (int i=0;i<delays.length;i++) {
        final clock = Stopwatch()..start();
        socket.add([i]); await socket.flush();
        expect(await reader.moveNext().timeout(const Duration(seconds: 3)), isTrue);
        expect(reader.current, [i]);
        final change = p.observe(clock.elapsedMilliseconds);
        if (change != null) changes.add(change);
      }
      expect(changes, [false,true,false]);
    } finally {
      socket.destroy(); await reader.cancel(); await server.close();
    }
    int delay = 1;
    for (int i=0;i<6;i++) {
      await expectLater(Socket.connect(InternetAddress.loopbackIPv4, port,
        timeout: const Duration(seconds: 2)), throwsA(isA<SocketException>()));
      delay = WanStreamPolicy.nextDelay(delay);
    }
    expect(delay, 8);
    final recovered = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    recovered.listen((peer) {peer.add([42]);peer.close();});
    final again = await Socket.connect(InternetAddress.loopbackIPv4, port);
    try { expect(await again.first.timeout(const Duration(seconds: 2)), [42]); }
    finally { again.destroy(); await recovered.close(); }
  });
  test('retry schedule across short, medium and long outages', () {
    for (final outage in [3, 18, 65, 150]) {
      int now=0, delay=1;
      while (now<outage) {now+=delay;delay=WanStreamPolicy.nextDelay(delay);}
      expect(now-outage, lessThan(8));
    }
    expect(WanStreamPolicy.transient('Connection reset by peer (os error 104)'), isTrue);
    for(final message in ['Wrong Password','Peer denied','Closed manually by the peer','handshake mismatch']){
      expect(WanStreamPolicy.transient(message), isFalse);
    }
  });
}
