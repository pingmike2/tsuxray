// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/main.dart';

import 'fake_core.dart';

/// The screens the application is laid out for, in points, with the insets
/// their notch and home indicator take.
class Screen {
  const Screen(
    this.name,
    this.size, {
    this.top = 0,
    this.bottom = 0,
    this.side = 0,
  });
  final String name;
  final Size size;
  final double top, bottom, side;
}

const screens = [
  Screen('a 4-inch phone', Size(320, 568), top: 20),
  Screen('a 4.7-inch phone', Size(375, 667), top: 20),
  Screen('a 6.1-inch phone', Size(393, 852), top: 59, bottom: 34),
  Screen('a 6.7-inch phone', Size(430, 932), top: 59, bottom: 34),
  Screen('a 6.1-inch phone on its side', Size(852, 393), bottom: 21, side: 59),
  Screen('an 11-inch tablet', Size(820, 1180), top: 24, bottom: 20),
  Screen('an 11-inch tablet on its side', Size(1180, 820), top: 24, bottom: 20),
];

/// Lays the application out on [screen] at [scale] times the text size, with
/// a proxy that is running and a log with long lines in it.
Future<FakeCore> layOut(
  WidgetTester tester,
  Screen screen, {
  double scale = 1,
  Locale locale = const Locale('en'),
  bool dark = false,
}) async {
  const ratio = 3.0;
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = screen.size * ratio;
  tester.view.padding = FakeViewPadding(
    top: screen.top * ratio,
    bottom: screen.bottom * ratio,
    left: screen.side * ratio,
    right: screen.side * ratio,
  );
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  tester.platformDispatcher.localeTestValue = locale;
  tester.platformDispatcher.localesTestValue = [locale];
  tester.platformDispatcher.platformBrightnessTestValue = dark
      ? Brightness.dark
      : Brightness.light;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);

  final core = FakeCore()..install();
  FakeClipboard().install();
  core.logs = [
    for (var i = 0; i < 40; i++)
      '2026/12/16 21:04:${10 + i} yamabiko: exit home answered after ${200 + i} ms, the tunnel is up and the stream layer has its first round trip',
  ].join('\n');
  await tester.pumpWidget(const TrialApp());
  await tester.pump(const Duration(milliseconds: 100));
  await tester.ensureVisible(find.byKey(const Key('startstop')));
  await tester.tap(find.byKey(const Key('startstop')));
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(seconds: 1));
  return core;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final screen in screens) {
    for (final scale in [1.0, 1.5]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets(
          'fits ${screen.name}, text at $scale, in ${locale.languageCode}',
          (tester) async {
            final core = await layOut(
              tester,
              screen,
              scale: scale,
              locale: locale,
              dark: scale > 1,
            );
            // Nothing overflows: a row too wide for the screen, or a column
            // too tall, is reported as an exception.
            expect(tester.takeException(), isNull);
            expect(core.running, isTrue);

            // Everything that is pressed can be brought on the screen and
            // pressed, and is large enough for a finger.
            for (final key in ['startstop', 'fetch', 'clearlog', 'report']) {
              final target = find.byKey(Key(key));
              await tester.ensureVisible(target);
              await tester.pump();
              final box = tester.getRect(target);
              expect(
                box.height,
                greaterThanOrEqualTo(44),
                reason: '$key is ${box.height} points high',
              );
              expect(
                box.left,
                greaterThanOrEqualTo(screen.side),
                reason: '$key is under the notch',
              );
              expect(
                box.right,
                lessThanOrEqualTo(screen.size.width - screen.side),
                reason: '$key runs off the screen',
              );
            }
            await tester.tap(find.byKey(const Key('clearlog')));
            await tester.pump();
            expect(tester.takeException(), isNull);

            // On a wide screen the log stands beside the rest, to its full
            // height; on a narrow one below it.
            final log = tester.getRect(find.byKey(const Key('log')));
            await tester.ensureVisible(find.byKey(const Key('config')));
            await tester.pump();
            final config = tester.getRect(find.byKey(const Key('config')));
            if (screen.size.width >= wideFrom) {
              expect(log.left, greaterThan(config.right));
            } else {
              expect(log.left, lessThan(config.right));
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets('a long reason for not starting wraps instead of running off', (
    tester,
  ) async {
    final core = FakeCore()..install();
    core.refuse = 'yamabiko.toml: exits: "home=exit.example.net:15300": the name did not resolve, and no other exit is configured to fall back on';
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(320, 568) * 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const TrialApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('startstop')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    final status = tester.getRect(find.byKey(const Key('status')));
    expect(status.right, lessThanOrEqualTo(320));
    expect(status.height, greaterThan(40)); // more than one line
  });
}
