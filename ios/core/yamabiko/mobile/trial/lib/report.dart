// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// What someone trying the application sends with an issue: the versions,
// what happened, the configuration and the end of the log -- without the
// password, the keys or any address, since issues are public.

final _secretKey = RegExp(
  r'^(\s*)([\w.\-]*(password|psk|key)[\w.\-]*)(\s*=).*$',
  caseSensitive: false,
);
final _addressKey = RegExp(
  r'^(\s*)(exits|server|nodes|subscription\.url|url)(\s*=).*$',
  caseSensitive: false,
);
final _table = RegExp(r'^\s*\[+\s*([^\]]*?)\s*\]+');
final _secretWord = RegExp(r'password|psk|key', caseSensitive: false);
final _value = RegExp(r'^(\s*)([^#=\s][^=]*?)(\s*=).*$');
final _ipv4 = RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b');
final _ipv6 = RegExp(
  r'\[[0-9a-fA-F:.]{3,}\]|\b(?:[0-9a-fA-F]{1,4}:){3,}[0-9a-fA-F:]*\b',
);

/// The configuration with what must not be shown left out: the values of the
/// password and of any key (a table of keys whole), and where the exits are.
String redactConfig(String config) {
  var secretTable = false;
  return config
      .split('\n')
      .map((line) {
        final table = _table.firstMatch(line);
        if (table != null) {
          secretTable = _secretWord.hasMatch(table[1]!);
          return line;
        }
        final value = _value.firstMatch(line);
        if (value != null && secretTable) {
          return '${value[1]}${value[2]}${value[3]} "(left out)"';
        }
        var m = _secretKey.firstMatch(line);
        if (m != null) return '${m[1]}${m[2]}${m[4]} "(left out)"';
        m = _addressKey.firstMatch(line);
        if (m != null) return '${m[1]}${m[2]}${m[3]} "(left out)"';
        return maskAddresses(line);
      })
      .join('\n');
}

/// Text with every IP address in it replaced.
String maskAddresses(String text) =>
    text.replaceAll(_ipv6, '[address]').replaceAll(_ipv4, 'a.b.c.d');

/// The report, as text to paste into an issue.
String buildReport({
  required String core,
  required String device,
  required String status,
  required String lastFetch,
  required String config,
  required List<String> log,
  int logLines = 120,
}) {
  final tail = log.length > logLines ? log.sublist(log.length - logLines) : log;
  return [
    'yamabiko trial report',
    'core: ${core.isEmpty ? '(not loaded)' : core}',
    'device: $device',
    'status: ${maskAddresses(status)}',
    'last fetch: ${lastFetch.isEmpty ? '(none)' : maskAddresses(lastFetch)}',
    '',
    'configuration (password, keys and addresses left out):',
    redactConfig(config.trimRight()),
    '',
    'log (last ${tail.length} lines, addresses masked):',
    ...tail.map(maskAddresses),
  ].join('\n');
}
