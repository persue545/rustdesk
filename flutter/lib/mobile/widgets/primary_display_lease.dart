import 'dart:async';
import 'display_datagrams.dart';
import 'dart:io';
import 'dart:math';

import '../../common.dart';
import 'adaptive_route.dart';
import '../../models/platform_model.dart';

/// The host drops inactive owners after 35 seconds. After one missed lease
/// window, ask for ownership again even if the helper lost its state entirely.
class DisplayLeaseHeartbeat {
  DisplayLeaseHeartbeat(this.token);
  final String token;
  Duration _lastAck = Duration.zero;
  bool _confirmed = false;

  String? next(Duration now) {
    if (_confirmed && now - _lastAck >= const Duration(seconds: 36)) {
      _confirmed = false;
      _lastAck = now;
    }
    if (_confirmed) return 'keep';
    return now - _lastAck >= const Duration(seconds: 55) ? null : 'start';
  }

  /// Only the first application of a layout needs a video refresh.
  bool acknowledge(String message, Duration now) {
    if (message == 'applied $token') {
      final refresh = !_confirmed;
      _confirmed = true;
      _lastAck = now;
      return refresh;
    }
    if (_confirmed && message == 'alive $token') _lastAck = now;
    return false;
  }
}

/// Direct IP sessions identify the host without a second pairing database.
class PrimaryDisplayLease {
  PrimaryDisplayLease(String id, this.onFailure) : host = _host(id);
  final String? host;
  final void Function(String) onFailure;
  static String? _host(String id) {
    if (AdaptiveRoute.owns(id)) return configuredHost;
    final match =
        RegExp(r'^(100\.\d+\.\d+\.\d+)(?::21118)?$').firstMatch(id.trim());
    final ip = InternetAddress.tryParse(match?.group(1) ?? '');
    if (ip == null || ip.rawAddress[1] < 64 || ip.rawAddress[1] > 127)
      return null;
    return ip.address;
  }

  static const configuredHost =
      String.fromEnvironment('DISPLAY_HOST');
  static const configuredEndpoint = '$configuredHost:21118';
  static const configuredId = String.fromEnvironment('DISPLAY_PEER_ID');

  static Future<String> preferredRoute(String id) async {
    if (configuredHost.isEmpty || configuredId.isEmpty || id != configuredId) return id;
    try {
      final probe = await Socket.connect(configuredHost, 21118,
          timeout: const Duration(seconds: 2));
      probe.destroy();
      return configuredEndpoint;
    } on SocketException {
      return id;
    } on TimeoutException {
      return id;
    }
  }

  bool? _sessionChoice;
  bool get enabled {
    if (host == null) return false;
    return _sessionChoice ?? host == configuredHost;
  }

  Timer? _timer;
  DisplayDatagrams? _channel;
  String? _token;
  late DisplayLeaseHeartbeat _heartbeat;
  bool _ready = false;
  bool _retryExpired = true;
  bool _closed = false;
  final _elapsed = Stopwatch();

  void firstFrame() {
    _ready = true;
    _retryExpired = true;
    if (!enabled || _closed) return;
    if (_token == null) {
      _open();
    } else {
      _tick();
    }
  }

  void choose(bool value) {
    _sessionChoice = value;
    if (!value) {
      _stop();
      return;
    }
    if (_ready && !_closed && _token == null) _open();
  }

  void _tick() {
    final command = _heartbeat.next(_elapsed.elapsed);
    if (command == null) {
      _fail();
    } else {
      _send(command);
    }
  }

  void _send(String command) {
    if (_token != null) _channel?.send('$command $_token');
  }

  void _open() {
    final random = Random.secure();
    final token = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    _token = token;
    _heartbeat = DisplayLeaseHeartbeat(token);
    _elapsed
      ..reset()
      ..start();
    _channel = DisplayDatagrams(host!, (msg) {
      if (_token != token || _closed) return;
      if (_heartbeat.acknowledge(msg, _elapsed.elapsed)) {
        // The host acknowledges only after querying the active Windows topology.
        _send('keep');
        sessionRefreshVideo(gFFI.sessionId, gFFI.ffiModel.pi);
      }
      if (msg == 'expired $token') {
        if (_retryExpired &&
            !_closed &&
            enabled &&
            !gFFI.ffiModel.waitForFirstImage.value) {
          _retryExpired = false;
          _stop();
          _open();
        } else {
          _fail();
        }
      }
    });
    _send('start');
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (_closed || !_ready || gFFI.ffiModel.waitForFirstImage.value) return;
      _tick();
    });
  }

  void _fail() {
    _stop();
    onFailure('单屏未能保持，电脑将恢复原显示布局');
  }

  void _stop() {
    _send('end');
    _timer?.cancel();
    _timer = null;
    _channel?.close();
    _channel = null;
    _token = null;
    _elapsed
      ..stop()
      ..reset();
  }

  void dispose() {
    _closed = true;
    _stop();
  }
}
