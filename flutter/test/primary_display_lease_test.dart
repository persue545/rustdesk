import 'package:flutter_hbb/mobile/widgets/primary_display_lease.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Duration at(int seconds) => Duration(seconds: seconds);

  test('valid heartbeats prevent repeated starts or extra video refreshes', () {
    final lease = DisplayLeaseHeartbeat('id');
    expect(lease.next(at(0)), 'start');
    expect(lease.acknowledge('applied id', at(1)), isTrue);
    expect(lease.acknowledge('applied id', at(2)), isFalse);
    for (var t = 3; t <= 180; t += 3) {
      expect(lease.next(at(t)), 'keep');
      expect(lease.acknowledge('alive id', at(t)), isFalse);
    }
  });

  test('lost host state renegotiates after 36 seconds without a valid reply', () {
    final lease = DisplayLeaseHeartbeat('id');
    lease.acknowledge('applied id', at(1));
    lease.acknowledge('alive id', at(10));
    lease.acknowledge('alive unrelated', at(44));
    expect(lease.next(at(45)), 'keep');
    expect(lease.next(at(46)), 'start');
    expect(lease.acknowledge('alive id', at(47)), isFalse);
    expect(lease.next(at(49)), 'start');
    expect(lease.acknowledge('applied id', at(50)), isTrue);
    expect(lease.next(at(51)), 'keep');
  });

  test('both initial startup and renegotiation have bounded retries', () {
    final lease = DisplayLeaseHeartbeat('id');
    lease.acknowledge('applied unrelated', at(2));
    expect(lease.next(at(55)), isNull);
    final restarted = DisplayLeaseHeartbeat('id');
    restarted.acknowledge('applied id', at(1));
    expect(restarted.next(at(37)), 'start');
    expect(restarted.next(at(91)), 'start');
    expect(restarted.next(at(92)), isNull);
  });
}
