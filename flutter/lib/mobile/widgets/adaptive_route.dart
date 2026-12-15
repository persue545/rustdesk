import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Page disposal does not await stop(). A reconnect must still wait for the
// previous client to release the fixed loopback port.
class RouteClient {
  Process? process;
  Future<void> _stopped = Future<void>.value();

  Future<void> stop() {
    final current = process;
    if (current != null) {
      process = null;
      _stopped = _close(current);
    }
    return _stopped;
  }

  static Future<void> _close(Process process) async {
    try {
      await process.stdin.close().timeout(const Duration(seconds: 2));
      await process.exitCode.timeout(const Duration(seconds: 2));
    } catch (_) {
      process.kill();
      await process.exitCode
          .timeout(const Duration(seconds: 2), onTimeout: () => -1);
    }
  }
}

class AdaptiveRoute {
  static const labels = {
    'auto': '自动选路',
    'v4': 'IPv4 直连',
    'v6': 'IPv6 直连',
    'relay': '中继'
  };
  static const localEndpoint = '127.0.0.1:42118';
  static final status = ValueNotifier<String>('检测中');
  static final _session = RouteSession(status);
  static bool owns(String id) => id == localEndpoint && _session.active;
  static int get pathRevision => _session.pathRevision;

  static Future<void> stop() => _session.stop();

  // Treat malformed responses as discovery failures so UDP fallback still runs.
  @visibleForTesting
  static Map<String, dynamic> decodeDirectory(String body) {
    final value = jsonDecode(body);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('线路列表格式错误');
    }
    return value;
  }

  @visibleForTesting
  static Future<List<String>> discoverRoutes(
    String mode, {
    required Future<Map<String, dynamic>> Function() http,
    required Future<Map<String, dynamic>> Function() udp,
  }) async {
    try {
      // The host can return an empty or partial directory while starting.
      return validateRoutes(await http(), mode);
    } on Exception {
      return validateRoutes(await udp(), mode);
    }
  }

  static Future<Map<String, dynamic>> _httpRoutes(String host) async {
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await http.getUrl(Uri.http('$host:41690', '/routes'));
      req.followRedirects = false;
      final res = await req.close().timeout(const Duration(seconds: 3));
      if (res.statusCode != 200) throw const FormatException('线路入口不可用');
      if (res.contentLength > 2048) throw const FormatException('线路列表过大');
      final bytes = await res
          .expand((chunk) => chunk)
          .take(2049)
          .toList()
          .timeout(const Duration(seconds: 2));
      if (bytes.length > 2048) throw const FormatException('线路列表过大');
      return decodeDirectory(utf8.decode(bytes));
    } finally {
      http.close(force: true);
    }
  }

  // The existing display companion already receives private Pad traffic here.
  static Future<Map<String, dynamic>> _udpRoutes(String host) async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      final random = Random.secure();
      final token = List.generate(
              16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
          .join();
      socket.send(ascii.encode('paths $token'), InternetAddress(host), 41689);
      final reply = await socket
          .where((event) => event == RawSocketEvent.read)
          .map((_) => socket.receive())
          .where((d) =>
              d != null &&
              d.address.address == host &&
              d.port == 41689 &&
              d.data.length < 512)
          .map((d) => ascii.decode(d!.data, allowInvalid: true))
          .firstWhere((line) => line.startsWith('$token '))
          .timeout(const Duration(seconds: 2));
      return decodeDirectory(reply.substring(token.length + 1));
    } finally {
      socket.close();
    }
  }

  static List<String> validateRoutes(Map<String, dynamic> routes, String mode) {
    const keys = ['v4', 'v6', 'relay'];
    final addresses = keys.map((k) {
      final ip = InternetAddress.tryParse(routes[k]?.toString() ?? '');
      if (ip == null ||
          ip.type != InternetAddressType.IPv4 ||
          ip.rawAddress[0] != 100 ||
          ip.rawAddress[1] >> 6 != 1) return '-';
      return ip.address;
    }).toList();
    if (addresses.every((ip) => ip == '-') ||
        (mode != 'auto' &&
            (!keys.contains(mode) || addresses[keys.indexOf(mode)] == '-'))) {
      throw const FormatException('电脑端尚未准备好这条线路');
    }
    return addresses;
  }

  static Future<String> start(String host, String mode) =>
      _session.start(() async {
        final addresses = await discoverRoutes(mode,
            http: () => _httpRoutes(host), udp: () => _udpRoutes(host));
        final dir = await const MethodChannel('mChannel')
            .invokeMethod<String>('route_library_dir');
        if (dir == null) throw const FormatException('无法定位线路组件');
        return Process.start('$dir/librouteclient.so', [mode, ...addresses]);
      });
}

/// Keep the loopback endpoint owned while a live session's relay process
/// recovers. An initial launch failure still goes to the caller's fallback.
class RouteSession {
  RouteSession(this.status);
  final ValueNotifier<String> status;
  final _client = RouteClient();
  int _generation = 0;
  int _delay = 1;
  Timer? _retry;
  bool _active = false;
  bool get active => _active;
  int pathRevision = 0;
  Future<void> _launching = Future.value();

  Future<void> stop() {
    _generation++;
    _active = false;
    _retry?.cancel();
    _retry = null;
    return Future.wait([_client.stop(), _launching]).then((_) {});
  }

  Future<String> start(Future<Process> Function() launch) async {
    final stopped = stop();
    final generation = _generation;
    await stopped;
    if (generation != _generation) throw const FormatException('线路已取消');
    status.value = '检测中';
    _delay = 1;
    await _launch(generation, launch);
    if (generation != _generation || !_active) {
      throw const FormatException('线路已取消');
    }
    return AdaptiveRoute.localEndpoint;
  }

  Future<void> _launch(int generation, Future<Process> Function() launch) {
    final attempt = _connect(generation, launch);
    _launching = attempt.catchError((Object _) {});
    return attempt;
  }

  Future<void> _connect(
      int generation, Future<Process> Function() launch) async {
    final process = await launch();
    if (generation != _generation) {
      await RouteClient._close(process);
      return;
    }
    _client.process = process;
    final ready = Completer<void>();
    var label = '检测中';
    bool current() =>
        generation == _generation && identical(_client.process, process);
    void lost() {
      if (!ready.isCompleted) {
        ready.completeError(const FormatException('线路没有响应'));
      } else if (current()) {
        _client.stop();
        _schedule(generation, launch);
      }
    }

    process.stderr.drain<void>().catchError((Object _) {});
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (!current()) return;
      if (line.startsWith('path ')) {
        pathRevision++;
        label = AdaptiveRoute.labels[line.substring(5)] ?? '检测中';
        status.value = label;
      } else if (line.startsWith('health ')) {
        status.value = line == 'health timeout' ? '$label · 探测超时' : label;
      } else if (line == 'ready ${AdaptiveRoute.localEndpoint}' &&
          !ready.isCompleted) {
        _active = true;
        _delay = 1;
        ready.complete();
      }
    }, onError: (Object _) => lost(), onDone: lost, cancelOnError: true);
    try {
      await ready.future.timeout(const Duration(seconds: 12));
    } catch (_) {
      if (current()) await _client.stop();
      rethrow;
    }
  }

  void _schedule(int generation, Future<Process> Function() launch) {
    if (generation != _generation || !_active || _retry != null) return;
    status.value = '线路中断，正在重连';
    _retry = Timer(Duration(seconds: _delay), () async {
      _retry = null;
      await _client.stop();
      if (generation != _generation) return;
      try {
        await _launch(generation, launch);
      } catch (_) {
        _schedule(generation, launch);
      }
    });
    _delay = min(8, _delay * 2);
  }
}
