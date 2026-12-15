import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';

/// Query only while the quality monitor is visible. An unanswered query
/// expires the previous path, including after a disconnect or an older host.
class RouteStatus extends StatefulWidget {
  const RouteStatus(this.host, this.row, {super.key});
  final String host;
  final Widget Function(String, String) row;
  @override
  State<RouteStatus> createState() => _RouteStatusState();
}

class _RouteStatusState extends State<RouteStatus> {
  static const labels = {'v4': 'IPv4 直连', 'v6': 'IPv6 直连', 'relay': '中继'};
  static final random = Random.secure();
  Timer? timer;
  RawDatagramSocket? socket;
  String label = '检测中';
  int stableSamples = 0;

  @override
  void initState() {
    super.initState();
    poll();
  }

  Future<void> poll() async {
    var next = '未知';
    try {
      final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      if (!mounted) { udp.close(); return; }
      socket = udp;
      final token = List.generate(16, (_) => random.nextInt(256)
          .toRadixString(16).padLeft(2, '0')).join();
      udp.send(ascii.encode('route $token'), InternetAddress(widget.host), 41689);
      final reply = udp.where((e) => e == RawSocketEvent.read)
          .map((_) => udp.receive())
          .where((d) => d != null && d.address.address == widget.host && d.port == 41689)
          .map((d) => ascii.decode(d!.data, allowInvalid: true).split(' '))
          .firstWhere((p) => p.length == 2 && p.last == token)
          .timeout(const Duration(seconds: 3));
      next = labels[(await reply).first] ?? '未知';
    } on Exception {
      next = '未知';
    } finally {
      socket?.close();
      socket = null;
    }
    if (!mounted) return;
    stableSamples = next == label && next != '未知' ? stableSamples + 1 : 0;
    if (label != next) setState(() => label = next);
    timer = Timer(Duration(seconds: stableSamples >= 3 ? 8 : 4), poll);
  }

  @override
  void dispose() {
    timer?.cancel();
    socket?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.row('连接', label);
}
