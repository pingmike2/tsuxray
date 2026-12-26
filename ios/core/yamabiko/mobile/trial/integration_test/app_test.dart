// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// The application as it is installed, core and all, on a simulator or a
// phone: it starts the core, fetches a page through the tunnel and stops.
// It needs an exit to talk to, and is told of one when it is built:
//
//	go run ./tool/trialexit -listen 127.0.0.1:15300 -password only-for-this-run
//	flutter test integration_test/app_test.dart -d <device> \
//	    --dart-define=EXIT=127.0.0.1:15300 --dart-define=PASSWORD=only-for-this-run \
//	    --dart-define=PAGE=http://<the page trialexit printed>/ --dart-define=PAGE_BYTES=262144
//
// (A simulator shares its Mac's loopback; a phone needs the exit's address
// on the network.)
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:yamabiko_trial/main.dart';

const exitAt = String.fromEnvironment('EXIT');
const password = String.fromEnvironment('PASSWORD');
const page = String.fromEnvironment('PAGE');
const pageBytes = int.fromEnvironment('PAGE_BYTES');

/// Pumps frames until [finder] finds something, for [limit] at most.
Future<bool> waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration limit = const Duration(seconds: 30),
}) async {
  final until = DateTime.now().add(limit);
  while (DateTime.now().isBefore(until)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isNotEmpty) return true;
  }
  return false;
}

/// What the widget with [key] shows, for a failure's message.
String textOf(WidgetTester tester, String key) {
  final found = find.byKey(Key(key)).evaluate();
  if (found.isEmpty) return '(not on the screen)';
  final widget = found.first.widget;
  if (widget is Text) return widget.data ?? '';
  if (widget is SelectableText) return widget.data ?? '';
  return '';
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the core starts on the device, a page comes through the tunnel, and it stops',
    (tester) async {
      expect(
        exitAt,
        isNotEmpty,
        reason: 'EXIT was not given: see the top of this file',
      );
      await tester.pumpWidget(const TrialApp());

      // The core is in the build, and says which it is.
      expect(
        await waitFor(tester, find.textContaining('wire protocol')),
        isTrue,
        reason:
            'the core did not say its version: ${textOf(tester, 'version')}',
      );

      await tester.enterText(
        find.byKey(const Key('config')),
        'exits = ["test=$exitAt"]\n'
        'password = "$password"\n'
        'socks-listen = "127.0.0.1:1080"\n'
        'window = "none"\n'
        'calibrate = false\n'
        '\n[streams]\ntcp = true\n',
      );
      await tester.ensureVisible(find.byKey(const Key('startstop')));
      await tester.tap(find.byKey(const Key('startstop')));
      expect(
        await waitFor(tester, find.text('listening on 127.0.0.1:1080')),
        isTrue,
        reason:
            'the proxy did not come up: ${textOf(tester, 'status')}\n${textOf(tester, 'log')}',
      );

      await tester.enterText(find.byKey(const Key('url')), page);
      await tester.ensureVisible(find.byKey(const Key('fetch')));
      await tester.tap(find.byKey(const Key('fetch')));
      expect(
        await waitFor(
          tester,
          find.textContaining('HTTP 200, $pageBytes bytes'),
          limit: const Duration(seconds: 60),
        ),
        isTrue,
        reason: 'the page did not come through: ${textOf(tester, 'result')}',
      );

      // Long enough for whoever takes pictures of the screen to have one of
      // the proxy running with a page fetched.
      await tester.pump(const Duration(seconds: 3));

      await tester.ensureVisible(find.byKey(const Key('startstop')));
      await tester.tap(find.byKey(const Key('startstop')));
      expect(
        await waitFor(tester, find.text('stopped')),
        isTrue,
        reason: 'the proxy did not stop: ${textOf(tester, 'status')}',
      );
    },
  );
}
