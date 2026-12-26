// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/report.dart';

void main() {
  test('a configuration is shown without its password, keys or addresses', () {
    const config = '''
# a comment about 192.0.2.44 stays a comment, less the address
exits = ["home=192.0.2.1:15300", "other=[2001:db8::7]:15300"]
password = "not for anyone"
  Password="spaced and capitalised"
socks-listen = "127.0.0.1:1080"
server = "exit.example.net:443"

[socks-keys]
phone = "c2VjcmV0IGtleQ=="

[subscription]
url = "https://example.net/sub?token=abc"

[streams]
tcp = true
''';
    final shown = redactConfig(config);
    for (final secret in [
      'not for anyone',
      'spaced and capitalised',
      'c2VjcmV0',
      '192.0.2.1',
      '192.0.2.44',
      '2001:db8',
      'exit.example.net',
      'token=abc',
    ]) {
      expect(shown, isNot(contains(secret)), reason: secret);
    }
    // What says how it is set up stays.
    expect(shown, contains('exits = "(left out)"'));
    expect(shown, contains('password = "(left out)"'));
    expect(shown, contains('socks-listen = "a.b.c.d:1080"'));
    expect(shown, contains('[streams]'));
    expect(shown, contains('tcp = true'));
    expect(shown.split('\n').length, config.split('\n').length);
  });

  test('addresses are masked wherever they stand', () {
    expect(
      maskAddresses('exit 203.0.113.9:15300 silent 5s; next [2001:db8::1]:443'),
      'exit a.b.c.d:15300 silent 5s; next [address]:443',
    );
    expect(
      maskAddresses('1.0.0-rc.2.5 took 12.5 ms'),
      '1.0.0-rc.2.5 took 12.5 ms',
    );
  });

  test('a report holds the versions, the status and the end of the log', () {
    final log = [for (var i = 0; i < 300; i++) 'line $i from 198.51.100.$i'];
    final report = buildReport(
      core: 'yamabiko 1.0.0-rc.2.5 (wire protocol 1)',
      device: 'ios Version 18.1',
      status: 'listening on 127.0.0.1:1080',
      lastFetch: 'HTTP 200, 1256 bytes in 310 ms (0.03 Mbit/s)',
      config: 'password = "x"\nexits = ["a=192.0.2.1:1"]\n',
      log: log,
    );
    expect(report, contains('core: yamabiko 1.0.0-rc.2.5'));
    expect(report, contains('device: ios Version 18.1'));
    expect(report, contains('last fetch: HTTP 200'));
    expect(report, contains('line 299 from a.b.c.d'));
    expect(report, isNot(contains('line 179 ')));
    expect(report, contains('line 180 '));
    expect(report, isNot(contains('198.51.100')));
    expect(report, isNot(contains('"x"')));
  });
}
