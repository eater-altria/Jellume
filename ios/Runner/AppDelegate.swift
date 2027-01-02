import Flutter
import Network
import UIKit
import UserNotifications
import video_player_avfoundation

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  let scrapeAlerts = ScrapeAlerts()
  private var exportResult: FlutterResult?
  private var batteryStreamHandler: BatteryStreamHandler?
  private let playbackNetworkMonitor = NWPathMonitor()
  private var connect: ConnectBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = scrapeAlerts
    playbackNetworkMonitor.start(queue: DispatchQueue(label: "app.altriayu.jellume.playback_network"))
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    scrapeAlerts.attach(engineBridge.applicationRegistrar.messenger())
    let device = FlutterMethodChannel(name: "app.altriayu.jellume/device",
                                      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    device.setMethodCallHandler { call, result in
      switch call.method {
      case "startCrashRecording":
        result(LocalCrashRecording.start())
      case "appInfo":
        let info = Bundle.main.infoDictionary
        result(["version": info?["CFBundleShortVersionString"] as? String ?? "—",
                "build": info?["CFBundleVersion"] as? String ?? "—"])
      case "openLegalPage":
        guard let raw = call.arguments as? String,
              ["https://jellume.altriayu.uk/privacy", "https://jellume.altriayu.uk/terms"].contains(raw),
              let link = URL(string: raw) else {
          result(false)
          return
        }
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openRepository":
        let link = URL(string: "https://github.com/eater-altria/Jellume")!
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openDiscussion":
        let link = URL(string: "https://t.me/AltriaJellume")!
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openTraktActivation":
        guard let raw = call.arguments as? String, let link = URL(string: raw),
              link.scheme == "https", let host = link.host,
              ["auth.trakt.tv", "trakt.tv", "app.trakt.tv"].contains(host),
              link.user == nil, link.password == nil, link.port == nil else {
          result(false)
          return
        }
        UIApplication.shared.open(link, options: [:]) { result($0) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/poster_export",
                                       binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "save" else { result(FlutterMethodNotImplemented); return }
      guard let self, self.exportResult == nil,
            let args = call.arguments as? [String: Any], let path = args["path"] as? String,
            var viewController = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else {
        result(FlutterError(code: "unavailable", message: nil, details: nil))
        return
      }
      while let presented = viewController.presentedViewController { viewController = presented }
      let picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
      picker.delegate = self
      self.exportResult = result
      viewController.present(picker, animated: true)
    }
    let cloudChannel = FlutterMethodChannel(name: "app.altriayu.jellume/cloud",
                                            binaryMessenger: engineBridge.applicationRegistrar.messenger())
    cloudChannel.setMethodCallHandler { call, result in
      Task { @MainActor in CloudBackup.handle(call, result: result) }
    }
    let networkChannel = FlutterMethodChannel(
      name: "app.altriayu.jellume/playback_network",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    networkChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "activeTransport" else { result(FlutterMethodNotImplemented); return }
      result(self?.activePlaybackTransport())
    }
    let storageChannel = FlutterMethodChannel(name: "app.altriayu.jellume/storage",
                                              binaryMessenger: engineBridge.applicationRegistrar.messenger())
    storageChannel.setMethodCallHandler { call, result in
      if call.method == "fileLibraryDirectory" {
        do {
          let create = (call.arguments as? Bool) == true
          let manager = FileManager.default
          var folder = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: create)
            .appendingPathComponent("JellumeMedia", isDirectory: true)
          if create {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // Include the SQLite journal and any future side files in the
            // exclusion. File paths and local history stay on this device.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
          }
          result(folder.path)
        } catch {
          result(FlutterError(code: "storage", message: nil, details: nil))
        }
        return
      }
      guard call.method == "availableBytes" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String, !path.isEmpty else {
        result(nil)
        return
      }
      do {
        let values = try URL(fileURLWithPath: path).resourceValues(
          forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        )
        if let available = values.volumeAvailableCapacityForImportantUsage {
          result(available)
        } else if let available = values.volumeAvailableCapacity {
          result(Int64(available))
        } else {
          result(nil)
        }
      } catch {
        result(nil)
      }
    }
    let batteryChannel = FlutterEventChannel(name: "app.altriayu.jellume/battery",
                                             binaryMessenger: engineBridge.applicationRegistrar.messenger())
    let batteryHandler = BatteryStreamHandler()
    batteryStreamHandler = batteryHandler
    batteryChannel.setStreamHandler(batteryHandler)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DuoPlaybackWindow") {
      let duoChannel = FlutterMethodChannel(name: "app.altriayu.jellume/duo_playback",
                                            binaryMessenger: registrar.messenger())
      duoChannel.setMethodCallHandler { [weak registrar] call, result in
        switch call.method {
        case "isDuo": result(DuoPlaybackWindow.isDuo)
        case "state": result(DuoPlaybackWindow.state(for: registrar?.viewController))
        default: result(FlutterMethodNotImplemented)
        }
      }
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    connect?.close()
    connect = ConnectBridge(messenger)
    let video = engineBridge.pluginRegistry.valuePublished(byPlugin: "VideoPlayerPlugin") as? VideoPlayerPlugin
    let diagnostics = PlaybackDiagnostics(plugin: video)
    diagnostics.register(with: messenger)
    DolbyMuxPlugin().register(with: messenger, display: diagnostics)
  }

  private func activePlaybackTransport() -> String? {
    let path = playbackNetworkMonitor.currentPath
    guard path.status == .satisfied,
          !path.usesInterfaceType(.wiredEthernet),
          !path.usesInterfaceType(.other) else { return nil }
    let wifi = path.usesInterfaceType(.wifi)
    let cellular = path.usesInterfaceType(.cellular)
    if wifi && !cellular { return "wifi" }
    if cellular && !wifi { return "cellular" }
    return nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    exportResult?(!urls.isEmpty)
    exportResult = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    exportResult?(false)
    exportResult = nil
  }
}

@MainActor
private enum DuoPlaybackWindow {
  static let isDuo: Bool = {
    guard #available(iOS 27.1, *) else { return false }
    #if targetEnvironment(simulator)
    return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
    #else
    var system = utsname()
    uname(&system)
    let model = withUnsafeBytes(of: &system.machine) { bytes in
      String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return model == "iPhone19,4"
    #endif
  }()

  static func state(for controller: UIViewController?) -> [String: Bool]? {
    guard isDuo,
          let controller,
          let scene = controller.viewIfLoaded?.window?.windowScene else { return nil }
    // The scene's physical display is independent of the app's Split View
    // size, Display Zoom and interface orientation.
    let pixels = scene.screen.nativeBounds.size
    let inner = min(pixels.width, pixels.height) == 2007 &&
                max(pixels.width, pixels.height) == 2853
    return [
      "inner": inner,
      // UIKit exposes the controller's native policy for auto-hiding the home
      // indicator. Read both preferences so transient system bars don't toggle
      // the action, including during a system gesture or a window transition.
      "fullscreen": controller.prefersStatusBarHidden && controller.prefersHomeIndicatorAutoHidden,
    ]
  }
}

private final class BatteryStreamHandler: NSObject, FlutterStreamHandler {
  private var eventSink: FlutterEventSink?
  private var observers: [NSObjectProtocol] = []
  private var previousMonitoringState: Bool?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stopMonitoring()
    eventSink = events
    let device = UIDevice.current
    previousMonitoringState = device.isBatteryMonitoringEnabled
    device.isBatteryMonitoringEnabled = true

    let center = NotificationCenter.default
    let emit: (Notification) -> Void = { [weak self] _ in
      guard let self, let sink = self.eventSink else { return }
      sink(self.currentSnapshot())
    }
    observers = [
      center.addObserver(
        forName: UIDevice.batteryLevelDidChangeNotification,
        object: nil,
        queue: .main,
        using: emit
      ),
      center.addObserver(
        forName: UIDevice.batteryStateDidChangeNotification,
        object: nil,
        queue: .main,
        using: emit
      ),
    ]
    events(currentSnapshot())
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stopMonitoring()
    return nil
  }

  deinit {
    stopMonitoring()
  }

  private func stopMonitoring() {
    let center = NotificationCenter.default
    for observer in observers {
      center.removeObserver(observer)
    }
    observers.removeAll()
    eventSink = nil
    if let previous = previousMonitoringState {
      UIDevice.current.isBatteryMonitoringEnabled = previous
      previousMonitoringState = nil
    }
  }

  private func currentSnapshot() -> [String: Any]? {
    let device = UIDevice.current
    let rawLevel = device.batteryLevel
    guard rawLevel >= 0 else { return nil }
    let percent = min(100, max(0, Int((rawLevel * 100.0).rounded())))
    let state = device.batteryState
    let charging = state == .charging || state == .full
    return [
      "level": percent,
      "charging": charging,
    ]
  }
}

final class ScrapeAlerts: NSObject, UNUserNotificationCenterDelegate {
  private let center = UNUserNotificationCenter.current()
  private let prefix = "jellume.scrape."
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: String?
  private var lastTap: (String, Date)?
  private var background = UIBackgroundTaskIdentifier.invalid
  private var run: String?
  private var requesting = false
  private var deferred = [String: UNNotificationRequest]()
  private var posting = [String: Int]()
  private var cleared = Set<String>()

  func attach(_ messenger: FlutterBinaryMessenger) {
    expire()
    ready = false
    channel?.setMethodCallHandler(nil)
    let bridge = FlutterMethodChannel(name: "app.altriayu.jellume/scrape", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(false); return }
      if call.method == "initialize" {
        self.ready = true
        result(self.pending)
        self.pending = nil
        return
      }
      guard let args = call.arguments as? [String: Any], let id = args["id"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let identifier = self.prefix + id
      let token = args["run"] as? String
      switch call.method {
      case "begin":
        guard let token else { result(false); return }
        self.end()
        self.remove(identifier)
        self.run = token
        self.background = UIApplication.shared.beginBackgroundTask(withName: "Media scan") { [weak self] in
          guard let self, self.run == token else { return }
          self.expire()
        }
        self.authorize()
        result(self.background != .invalid)
      case "progress":
        // UIKit grants finite execution time. Do not enqueue periodic banners.
        result(nil)
      case "finish", "clear":
        if self.run == token { self.end() }
        if call.method == "clear" {
          self.remove(identifier)
        } else {
          let content = UNMutableNotificationContent()
          content.title = args["title"] as? String ?? ""
          content.body = args["body"] as? String ?? ""
          let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
          if self.requesting {
            self.deferred[identifier] = request
          } else {
            self.post(request)
          }
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func authorize() {
    guard !requesting, UIApplication.shared.applicationState == .active else { return }
    requesting = true
    center.requestAuthorization(options: [.alert]) { [weak self] allowed, _ in
      DispatchQueue.main.async {
        guard let self else { return }
        self.requesting = false
        if allowed {
          for request in self.deferred.values {
            self.post(request)
          }
        }
        self.deferred.removeAll()
      }
    }
  }

  // Adding a local notification is asynchronous. A deletion that raced an
  // unfinished add must also clear the result once the system accepts it.
  private func post(_ request: UNNotificationRequest) {
    let identifier = request.identifier
    posting[identifier, default: 0] += 1
    cleared.remove(identifier)
    center.add(request) { [weak self] error in
      DispatchQueue.main.async {
        guard let self else { return }
        if error == nil && self.cleared.contains(identifier) {
          self.clearSystemNotice(identifier)
        }
        let remaining = (self.posting[identifier] ?? 1) - 1
        if remaining > 0 {
          self.posting[identifier] = remaining
        } else {
          self.posting.removeValue(forKey: identifier)
          self.cleared.remove(identifier)
        }
      }
    }
  }

  private func remove(_ identifier: String) {
    if let pending, prefix + pending == identifier { self.pending = nil }
    deferred.removeValue(forKey: identifier)
    if posting[identifier] != nil { cleared.insert(identifier) }
    clearSystemNotice(identifier)
  }

  private func clearSystemNotice(_ identifier: String) {
    center.removePendingNotificationRequests(withIdentifiers: [identifier])
    center.removeDeliveredNotifications(withIdentifiers: [identifier])
  }

  private func end() {
    run = nil
    let handle = background
    background = .invalid
    if handle != .invalid { UIApplication.shared.endBackgroundTask(handle) }
  }

  func expire() {
    guard let token = run else { return }
    channel?.invokeMethod("expired", arguments: token)
    end()
  }

  func open(_ response: UNNotificationResponse) {
    let notice = response.notification
    let identifier = notice.request.identifier
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          identifier.hasPrefix(prefix), identifier.count > prefix.count else { return }
    if let lastTap, lastTap.0 == identifier, lastTap.1 == notice.date { return }
    lastTap = (identifier, notice.date)
    let id = String(identifier.dropFirst(prefix.count))
    if ready {
      channel?.invokeMethod("open", arguments: id)
    } else {
      pending = id
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    DispatchQueue.main.async {
      self.open(response)
      completionHandler()
    }
  }
}
