// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/main.dart';
import 'package:yamabiko_trial/strings.dart';

import 'fake_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeCore core;
  late FakeClipboard clipboard;

  setUp(() {
    core = FakeCore()..install();
    clipboard = FakeClipboard()..install();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const TrialApp());
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.tap(find.byKey(Key(key)));
    await tester.pump(const Duration(milliseconds: 100));
  }

  // The application leaves the front and comes back, by the states iOS takes
  // it through.
  Future<void> leaveAndReturn(WidgetTester tester) async {
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets(
    'starts the core with the configuration on the screen, shows where it listens, and stops it',
    (tester) async {
      await open(tester);
      expect(find.textContaining('fec neon'), findsOneWidget);
      expect(find.text('stopped'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('config')),
        'exits = ["x=192.0.2.9:1"]\nsocks-listen = "127.0.0.1:1080"\n',
      );
      core.logs = 'yamabiko: tunnel up';
      await tapKey(tester, 'startstop');
      await tester.pump(
        const Duration(seconds: 1),
      ); // the next look at the core
      expect(core.configs.single, contains('192.0.2.9'));
      expect(find.text('listening on 127.0.0.1:1080'), findsOneWidget);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.textContaining('tunnel up'), findsOneWidget);
      final saved = await SharedPreferences.getInstance();
      expect(saved.getString('config'), contains('192.0.2.9'));

      await tapKey(tester, 'startstop');
      await tester.pump(const Duration(seconds: 1));
      expect(core.calls, contains('stop'));
      expect(find.text('Start'), findsOneWidget);
      expect(find.text('stopped'), findsOneWidget);
    },
  );

  testWidgets('says why the core did not start', (tester) async {
    core.refuse = 'password required';
    await open(tester);
    await tapKey(tester, 'startstop');
    expect(find.text('did not start: password required'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    // And goes on saying it: the next looks at the core, which is not
    // running, do not take it for stopped by hand.
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('did not start: password required'), findsOneWidget);
  });

  testWidgets('says that a proxy which was running ended, and why', (
    tester,
  ) async {
    await open(tester);
    await tapKey(tester, 'startstop');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('listening on 127.0.0.1:1080'), findsOneWidget);
    core.running = false;
    core.lastError = 'every exit was silent';
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('ended: every exit was silent'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
  });

  testWidgets(
    'starts a proxy again that was running when the application left the front',
    (tester) async {
      await open(tester);
      await tapKey(tester, 'startstop');
      await tester.pump(const Duration(seconds: 1));
      core.calls.clear();

      await leaveAndReturn(tester);
      await tester.pump(const Duration(milliseconds: 100));
      final order = core.calls.where((c) => c == 'stop' || c == 'start');
      expect(order, ['stop', 'start']);
      expect(core.configs.length, 2);
      expect(core.configs[1], core.configs[0]);
      expect(find.textContaining('started again'), findsOneWidget);

      // A glance away -- the control centre pulled down -- is not leaving.
      core.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 20));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 100));
      expect(core.calls, isNot(contains('stop')));

      // One that was stopped stays stopped.
      await tapKey(tester, 'startstop');
      core.calls.clear();
      await leaveAndReturn(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(core.calls, isNot(contains('start')));
    },
  );

  testWidgets(
    'copies a report for an issue with the password and the addresses left out',
    (tester) async {
      await open(tester);
      await tester.enterText(
        find.byKey(const Key('config')),
        'exits = ["x=192.0.2.9:15300"]\npassword = "a secret"\nsocks-listen = "127.0.0.1:1080"\n',
      );
      core.logs = 'yamabiko: tunnel up to 192.0.2.9:15300';
      await tapKey(tester, 'startstop');
      await tester.pump(const Duration(seconds: 1));
      await tapKey(tester, 'report');
      expect(clipboard.text, contains('yamabiko test (wire protocol 1'));
      expect(clipboard.text, contains('tunnel up to a.b.c.d:15300'));
      expect(clipboard.text, contains('socks-listen'));
      expect(clipboard.text, isNot(contains('a secret')));
      expect(clipboard.text, isNot(contains('192.0.2.9')));
      expect(find.textContaining('Report copied'), findsOneWidget);
    },
  );

  testWidgets('pastes a configuration, and puts the example back', (
    tester,
  ) async {
    await open(tester);
    clipboard.text = 'exits = ["pasted=192.0.2.7:1"]\n';
    await tapKey(tester, 'paste');
    expect(find.textContaining('pasted=192.0.2.7'), findsOneWidget);
    await tapKey(tester, 'example');
    expect(find.textContaining('pasted='), findsNothing);
    expect(find.textContaining('exit=192.0.2.1:15300'), findsOneWidget);
  });

  testWidgets('speaks Chinese on a phone set to Chinese', (tester) async {
    tester.platformDispatcher.localeTestValue = const Locale('zh', 'CN');
    tester.platformDispatcher.localesTestValue = const [Locale('zh', 'CN')];
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await open(tester);
    expect(find.text('启动'), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
    await tapKey(tester, 'startstop');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('监听 127.0.0.1:1080'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
  });

  test('the two languages say the same things', () {
    // Each has every string; a status of the one names what the other names.
    expect(describeIdentity(Strings.en), isNot(describeIdentity(Strings.zh)));
    expect(Strings.zh.listeningOn('x'), contains('x'));
    expect(Strings.zh.didNotStart('y'), contains('y'));
    expect(Strings.zh.ended('z'), contains('z'));
    expect(Strings.zh.failed('w'), contains('w'));
  });
}
