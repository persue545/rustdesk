import 'dart:collection';

/// Compare probes to this route's recent unloaded RTT. A distant but steady
/// route should keep its image quality. Ignore telemetry without an RTT.
class WanStreamPolicy {
  final _window = Queue<int>();
  final _recentPressure = Queue<bool>();
  int _good = 0;
  bool? _congested;
  int _path = 0;

  void reset() {
    _window.clear();
    _recentPressure.clear();
    _good = 0;
    _congested = null;
  }

  bool? observe(int rtt, {int path = 0}) {
    // A stable relay can have a much higher baseline than the previous LAN.
    // Do not classify the new path using the old path's delay history.
    if (_path != path) {
      _path = path;
      reset();
    }
    if (rtt <= 0) return null;
    // Keep the baseline through congestion so a long queue cannot masquerade
    // as a recovered link after a fixed number of samples.
    if (_congested != true || rtt < _window.reduce((a, b) => a < b ? a : b)) {
      _window.addLast(rtt);
      if (_window.length > 32) _window.removeFirst();
    }
    final baseline = _window.reduce((a, b) => a < b ? a : b);
    final excess = rtt - baseline;
    // Cellular queues often drain for one probe between bursts.
    _recentPressure.addLast(excess >= 120);
    if (_recentPressure.length > 5) _recentPressure.removeFirst();
    _good = excess <= 45 ? _good + 1 : 0;
    final state = _recentPressure.where((bad) => bad).length >= 3
        ? true : _good >= 8 ? false : null;
    if (state == null || state == _congested) return null;
    _congested = state;
    return state;
  }

  static int nextDelay(int previous) => previous >= 4 ? 8 : previous * 2;
  static int smoothFps(bool congested, {required bool direct}) =>
      congested || !direct ? 30 : 60;
  static int smoothQuality(bool congested) => congested ? 18 : 35;
  static bool retryDesktop(String type, String title, String text,
      {required bool hadDesktop, required bool homeEndpoint}) =>
      (hadDesktop || homeEndpoint) && title == 'Connection Error' &&
      const {'error','relay-hint','relay-hint2'}.contains(type) && transient(text);
  static bool transient(String text) {
    final s = text.toLowerCase().trim()
        .replaceFirst(RegExp(r'[:.]?\s*(?:please try later|请稍后再试)[.!。]?$'), '')
        .replaceFirst(RegExp(r'^failed to connect:\s*'), '').trim()
        .replaceFirst(RegExp(r'[.:]+$'), '');
    // Rust forwards localized socket messages on some platforms. Only match
    // explicit transport errno values at the end of the error chain.
    return RegExp(r'\(os error (?:51|54|60|61|65|101|103|104|110|111|113|10051|10053|10054|10060|10061|10065)\)$').hasMatch(s) ||
      const {'timeout', 'reset by the peer', 'remote desktop is offline',
      'the target device is offline or does not exist',
      'failed to make direct connection to remote desktop',
      'failed to connect via rendezvous server', 'failed to connect to rendezvous server',
      'failed to connect to relay server', 'broken pipe', 'connection closed',
      'connection timed out', 'connection reset by peer', 'network is unreachable',
      'no route to host', 'deadline has elapsed'}.contains(s) ||
      RegExp(r'(?:^|: )(?:broken pipe|connection reset by peer|connection refused|connection timed out|network is unreachable|no route to host|software caused connection abort|deadline has elapsed)(?: \(os error \d+\))?$').hasMatch(s);
  }
}
