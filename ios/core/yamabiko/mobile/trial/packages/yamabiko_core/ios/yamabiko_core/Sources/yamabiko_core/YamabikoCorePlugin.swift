// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Flutter
import UIKit
import Yamabiko

/// The method channel's other end: each call goes to the function of the same
/// name in the Go framework (package mobile, bound by gomobile as Yamabiko).
public class YamabikoCorePlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "yamabiko_core", binaryMessenger: registrar.messenger())
    let instance = YamabikoCorePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      guard let config = call.arguments as? String else {
        result(FlutterError(code: "arguments", message: "start takes the configuration as a string", details: nil))
        return
      }
      // Start waits for the tunnel to come up, twenty seconds at most: not on
      // the main thread.
      DispatchQueue.global(qos: .userInitiated).async {
        var error: NSError?
        let started = MobileStart(config, &error)
        DispatchQueue.main.async {
          if started {
            result(nil)
          } else {
            result(FlutterError(code: "start", message: error?.localizedDescription ?? "the proxy did not start", details: nil))
          }
        }
      }
    case "stop":
      DispatchQueue.global(qos: .userInitiated).async {
        MobileStop()
        DispatchQueue.main.async { result(nil) }
      }
    case "running":
      result(MobileRunning())
    case "listening":
      result(MobileListening())
    case "lastError":
      result(MobileLastError())
    case "logs":
      result(MobileLogs())
    case "version":
      result(MobileVersion())
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
