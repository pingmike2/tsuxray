// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import 'package:flutter/services.dart';

/// yamabiko's proxy mode, running inside the application: the calls of the Go
/// package `mobile`, one for one.
class YamabikoCore {
  static const MethodChannel _channel = MethodChannel('yamabiko_core');

  /// Starts the proxy the configuration describes (yamabiko's TOML with
  /// `socks-listen` set) and completes when it is listening. Throws a
  /// [PlatformException] whose message says why when it could not start.
  static Future<void> start(String config) =>
      _channel.invokeMethod<void>('start', config);

  /// Stops the proxy and completes when it has ended.
  static Future<void> stop() => _channel.invokeMethod<void>('stop');

  /// Whether a proxy is running.
  static Future<bool> running() async =>
      await _channel.invokeMethod<bool>('running') ?? false;

  /// The address the proxy listens on (SOCKS5 and HTTP CONNECT), or nothing.
  static Future<String> listening() async =>
      await _channel.invokeMethod<String>('listening') ?? '';

  /// Why the proxy last ended by itself, or nothing.
  static Future<String> lastError() async =>
      await _channel.invokeMethod<String>('lastError') ?? '';

  /// What the client has logged since the last call, a line each.
  static Future<String> logs() async =>
      await _channel.invokeMethod<String>('logs') ?? '';

  /// The release, the wire protocol and what does the error correction's
  /// arithmetic on this processor.
  static Future<String> version() async =>
      await _channel.invokeMethod<String>('version') ?? '';
}
