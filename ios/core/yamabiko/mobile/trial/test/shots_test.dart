// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Pictures of the screen at the sizes it is laid out for, to look at: not a
// check. Run with the folder to put them in,
//
//	flutter test test/shots_test.dart --update-goldens --dart-define=SHOTS=/some/folder
//
// and with FONT, CJK_FONT and ICONS naming font files, the text and the icons
// are drawn in them (the test font draws every letter as a box).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/main.dart';

import 'layout_test.dart' show Screen, layOut, screens;

const folder = String.fromEnvironment('SHOTS');
const font = String.fromEnvironment('FONT');
const cjkFont = String.fromEnvironment('CJK_FONT');
const icons = String.fromEnvironment('ICONS');

Future<void> loadFont(String family, String path) async {
  if (path.isEmpty || !File(path).existsSync()) return;
  final loader = FontLoader(family)
    ..addFont(File(path).readAsBytes().then((b) => ByteData.view(b.buffer)));
  await loader.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (folder.isEmpty) {
    test(
      'pictures of the screen (not asked for)',
      () {},
      skip: 'SHOTS is not set',
    );
    return;
  }
  setUpAll(() async {
    for (final family in ['Roboto', 'Menlo', '.SF UI Text', '.SF UI Display']) {
      await loadFont(family, font);
    }
    await loadFont('Courier New', cjkFont);
    await loadFont('MaterialIcons', icons);
  });
  var n = 0;
  for (final (Screen screen, double scale, Locale locale, bool dark) in [
    (screens[0], 1.0, const Locale('en'), false),
    (screens[2], 1.0, const Locale('en'), false),
    (screens[2], 1.0, const Locale('zh'), true),
    (screens[3], 1.5, const Locale('en'), false),
    (screens[4], 1.0, const Locale('en'), false),
    (screens[6], 1.0, const Locale('en'), true),
  ]) {
    final name =
        '${++n}-${screen.name.replaceAll(' ', '-')}-${locale.languageCode}-${scale}x${dark ? '-dark' : ''}';
    testWidgets('picture: $name', (tester) async {
      await layOut(tester, screen, scale: scale, locale: locale, dark: dark);
      await tester.ensureVisible(find.byKey(const Key('status')));
      await tester.pump();
      await expectLater(
        find.byType(TrialApp),
        matchesGoldenFile('$folder/$name.png'),
      );
    });
  }
}
