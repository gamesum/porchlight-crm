import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/legal.dart';
import 'package:porchlight/models.dart';
import 'package:porchlight/schedule.dart';

void main() {
  group('DayHours', () {
    test('45-minute blocks from the first start to the last, inclusive', () {
      final h = DayHours(date: '2026-10-03', start: 10 * 60, last: 19 * 60, step: 45);
      expect(h.slots.first, 600);
      expect(h.slots.last, 1140);
      expect(h.slots.length, 13);
      expect(h.slots.map(fmtMinutes).take(3), ['10:00 AM', '10:45 AM', '11:30 AM']);
    });

    test('a last start that is off the grid stops at the block before it', () {
      final h = DayHours(date: '2026-10-03', start: 600, last: 720, step: 45);
      expect(h.slots, [600, 645, 690]); // 735 would pass 720
    });

    test('closed blocks are not bookable', () {
      final h = DayHours(date: '2026-10-03', start: 600, last: 690, step: 45, closed: {645});
      expect(h.openSlots, [600, 690]);
      expect(h.fits(645), isFalse);
      expect(h.fits(600), isTrue);
      expect(h.fits(610), isFalse); // off the grid
      expect(h.fits(735), isFalse); // after the last start
    });

    test('block start maps to local time on that day', () {
      final h = DayHours(date: '2026-10-03', start: 1020);
      expect(h.at(1020), DateTime(2026, 10, 3, 17));
    });

    test('copyTo keeps the hours but starts as a draft', () {
      final h = DayHours(date: '2026-10-03', start: 540, last: 900, step: 60, seats: 3, closed: {600}, published: true);
      final c = h.copyTo('2026-10-04');
      expect(c.date, '2026-10-04');
      expect([c.start, c.last, c.step, c.seats], [540, 900, 60, 3]);
      expect(c.closed, {600});
      expect(c.published, isFalse);
    });

    test('JSON round trip', () {
      final h = DayHours(date: '2026-10-03', start: 600, last: 1140, seats: 2, closed: {645, 690}, published: true);
      final back = DayHours.fromJson(h.toJson());
      expect(back.slots, h.slots);
      expect(back.closed, h.closed);
      expect(back.seats, 2);
      expect(back.published, isTrue);
    });
  });

  test('the slot lock id matches what the rules rebuild', () {
    // firestore.rules: d.date + '_' + string(d.slot) + '_' + string(d.seat)
    expect(lockId('2026-10-03', 600, 0), '2026-10-03_600_0');
  });

  test('dayKey and dayOf agree', () {
    final d = DateTime(2026, 1, 5);
    expect(dayKey(d), '2026-01-05');
    expect(dayOf('2026-01-05'), d);
  });

  test('a lead remembers its booking', () {
    final l = Lead(first: 'Pat', apptAt: DateTime(2026, 10, 3, 17), apptId: 'abc');
    final back = Lead.fromJson(l.toJson());
    expect(back.apptId, 'abc');
    // Older leads without a booking do not grow an empty key the rules would see.
    expect(Lead(first: 'x').toJson().containsKey('apptId'), isFalse);
  });

  test('legal markdown renders headings, bullets and paragraphs', () {
    final w = markdownBlocks('# Title\n\nSome **bold** text\nwrapped.\n\n- one\n- two\n\n## Next');
    expect(w.length, 5);
  });
}
