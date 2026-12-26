// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A core that the test plays: it records the calls and answers as told.
class FakeCore {
  final calls = <String>[];
  final configs = <String>[];
  bool running = false;
  String? refuse;
  String logs = '';
  String lastError = '';

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    switch (call.method) {
      case 'start':
        if (refuse != null) {
          throw PlatformException(code: 'start', message: refuse);
        }
        configs.add(call.arguments as String);
        running = true;
        return null;
      case 'stop':
        running = false;
        return null;
      case 'running':
        return running;
      case 'listening':
        return running ? '127.0.0.1:1080' : '';
      case 'lastError':
        return lastError;
      case 'logs':
        final out = logs;
        logs = '';
        return out;
      case 'version':
        return 'yamabiko test (wire protocol 1; fec neon)';
    }
    return null;
  }

  /// Puts this core behind the plugin's channel, and empties what the
  /// application keeps between runs.
  void install() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('yamabiko_core'), handle);
  }
}

/// What the application put on the clipboard, and what a paste gets from it.
class FakeClipboard {
  String text = '';

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          switch (call.method) {
            case 'Clipboard.setData':
              text = (call.arguments as Map)['text'] as String;
              return null;
            case 'Clipboard.getData':
              return {'text': text};
          }
          return null;
        });
  }
}
