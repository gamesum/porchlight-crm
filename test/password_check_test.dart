import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:porchlight/password_check.dart';

void main() {
  test('rules: length, repeats, sequences, own name', () {
    expect(PasswordCheck.rules('short'), contains('at least'));
    expect(PasswordCheck.rules('aaaaaaaaaaaa'), contains('repeated'));
    expect(PasswordCheck.rules('1234567890'), contains('sequence'));
    expect(PasswordCheck.rules('qwertyuiop'), contains('sequence'));
    expect(PasswordCheck.rules('password12'), contains('password'));
    expect(PasswordCheck.rules('shanewardx1', email: 'shaneward@x.com'), isNotNull);
    expect(PasswordCheck.rules('Gutter ladder 42 maple'), isNull);
  });

  test('leak check sends only the 5-character prefix and finds the count', () async {
    // SHA-1("password") = 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8
    late Uri asked;
    final c = MockClient((r) async {
      asked = r.url;
      return http.Response('0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n1E4C9B93F3F0682250B6CF8331B7EE68FD8:9545824\r\nFFFFF00000000000000000000000000000:0', 200);
    });
    expect(await PasswordCheck.timesLeaked('password', client: c), 9545824);
    expect(asked.path, '/range/5BAA6');
    expect(asked.toString(), isNot(contains('1E4C9B93')));
  });

  test('leak check fails open when the service is down', () async {
    final c = MockClient((r) async => http.Response('', 503));
    expect(await PasswordCheck.timesLeaked('anything at all', client: c), 0);
  });
}
