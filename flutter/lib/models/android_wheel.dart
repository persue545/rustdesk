import 'dart:ui';

/// Android may deliver more than one fractional wheel sample per frame.
class AndroidWheel {
  final _pending = <int, ({Offset delta, Duration time})>{};
  static const _gap = Duration(milliseconds: 150);

  Offset consume(int device, Offset delta, Duration time) {
    _pending.removeWhere((_, sample) => time < sample.time || time - sample.time > _gap);
    final previous = _pending.remove(device);
    if (delta.dx.abs() >= 1 || delta.dy.abs() >= 1) return delta;
    final total = delta + (previous?.delta ?? Offset.zero);
    final whole = Offset(total.dx.truncateToDouble(), total.dy.truncateToDouble());
    final rest = total - whole;
    if (rest != Offset.zero) _pending[device] = (delta: rest, time: time);
    return whole;
  }

  void clear() => _pending.clear();
}
