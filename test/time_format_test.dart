import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/epg.dart';

void main() {
  test('times use a 12-hour clock', () {
    expect(hhmm(DateTime(2026, 1, 1, 0, 5)), '12:05 AM');
    expect(hhmm(DateTime(2026, 1, 1, 9, 30)), '9:30 AM');
    expect(hhmm(DateTime(2026, 1, 1, 12, 0)), '12:00 PM');
    expect(hhmm(DateTime(2026, 1, 1, 22, 45)), '10:45 PM');
  });
}
