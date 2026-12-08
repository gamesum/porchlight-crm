import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/jobs.dart';
import 'package:porchlight/schedule.dart';
import 'package:porchlight/screens/up_next.dart';

void main() {
  final now = DateTime(2026, 11, 19, 10);
  Appt appt(String id, DateTime at, {ApptStatus status = ApptStatus.booked}) => Appt(
        id: id,
        date: '2026-11-19',
        slot: at.hour * 60,
        seat: 0,
        startAt: at,
        endAt: at.add(const Duration(hours: 1)),
        setterId: 'me',
        setterName: 'Me',
        closerId: '',
        closerName: '',
        details: ApptDetails(customer: 'Cust $id'),
        status: status,
      );
  Job job(String id, DateTime at, {DateTime? started, bool done = false}) => Job(
        id: id,
        customerId: 'c$id',
        customerName: 'Job $id',
        startAt: at,
        crew: ['me'],
        hours: 2,
        startedAt: started,
        status: done ? JobStatus.done : JobStatus.scheduled,
      );

  test('next is the soonest open appointment or job; last is the latest needing wrap-up', () {
    final p = pickUpNext(
      now: now,
      appts: [
        appt('later', DateTime(2026, 11, 19, 15)),
        appt('past', DateTime(2026, 11, 18, 14)), // no outcome yet
        appt('closed', DateTime(2026, 11, 19, 8), status: ApptStatus.sold),
      ],
      jobs: [job('soon', DateTime(2026, 11, 19, 13)), job('old', DateTime(2026, 11, 10, 9))],
    );
    expect(p.next?.job?.id, 'soon');
    expect(p.last?.appt?.id, 'past', reason: 'a job 9 days ago is past the 3-day window');
  });

  test('a job in progress is Now, ahead of anything upcoming', () {
    final p = pickUpNext(
      now: now,
      appts: [appt('a', DateTime(2026, 11, 19, 11))],
      jobs: [job('going', DateTime(2026, 11, 19, 8), started: DateTime(2026, 11, 19, 8, 5))],
    );
    expect(p.next?.job?.id, 'going');
  });

  test('nothing open: nothing shown', () {
    final p = pickUpNext(now: now, appts: const [], jobs: [job('d', DateTime(2026, 11, 19, 8), done: true)]);
    expect(p.next, isNull);
    expect(p.last, isNull);
  });
}
