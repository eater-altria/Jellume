import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    TopShelfBridge().register(with: messenger)
    let cloud = FlutterMethodChannel(name: "app.altriayu.jellume/cloud", binaryMessenger: messenger)
    cloud.setMethodCallHandler { call, result in
      Task { @MainActor in CloudBackup.handle(call, result: result) }
    }
    let channel = FlutterMethodChannel(
      name: "app.altriayu.jellume/playback_window",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "configure", let values = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      UIApplication.shared.isIdleTimerDisabled =
        values["active"] as? Bool == true && values["playing"] as? Bool == true
      result(nil)
    }
  }
}
