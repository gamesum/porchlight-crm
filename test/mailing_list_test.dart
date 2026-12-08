import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/mailing_list_screen.dart';

void main() {
  const header = 'Email Address,First Name,Last Name,Address,Phone Number,MEMBER_RATING,OPTIN_TIME\n';

  test('a Mailchimp subscribed file comes in subscribed', () {
    final (rows, bad) = mailingRowsFromCsv('subscribed_members_export_abc.csv',
        '﻿${header}Amy@X.com,Amy,Lee,,,2,2026-01-01\n"bo@x.com","Bo, Jr.",,,,2,\n\n');
    expect(rows, [('amy@x.com', false), ('bo@x.com', false)]);
    expect(bad, 0);
  });

  test('unsubscribed and cleaned files are opt-outs', () {
    expect(mailingRowsFromCsv('unsubscribed_members_export_abc.csv', '${header}cy@x.com,Cy\n').$1, [('cy@x.com', true)]);
    expect(mailingRowsFromCsv('cleaned_members_export_abc.csv', '${header}dee@x.com,Dee\n').$1, [('dee@x.com', true)]);
  });

  test('any CSV with an email column works, bad addresses are counted', () {
    final (rows, bad) = mailingRowsFromCsv('list.csv', 'Name,E-mail\nAmy,amy@x.com\nBo,not an email\nCy,\n');
    expect(rows, [('amy@x.com', false)]);
    expect(bad, 2);
  });

  test('no email column, nothing imported', () {
    expect(mailingRowsFromCsv('x.csv', 'Name,Phone\nAmy,801\n').$1, isEmpty);
  });
}
