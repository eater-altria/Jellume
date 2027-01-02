import Foundation
import Network
import dnssd

#if os(iOS) || os(tvOS)
import Flutter
import UIKit
#if os(iOS)
import AVFoundation
#endif
#endif

// Bonjour records are untrusted hints. Pairing and authorization stay in Dart.
private struct ConnectRecord: Equatable {
  let id: String
  let version: Int
  let name: String
  let port: UInt16

  init?(id: String, version: Int, name: String, port: Int) {
    guard (1...128).contains(id.utf8.count), id.utf8.allSatisfy({
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
    }), version > 0, version <= 65535, name.utf16.count <= 64,
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      name.rangeOfCharacter(from: .controlCharacters) == nil,
      let port = UInt16(exactly: port), port > 0 else { return nil }
    self.id = id
    self.version = version
    self.name = name
    self.port = port
  }

  init?(txt: Data, port: Int) {
    guard txt.count <= 1300 else { return nil }
    let fields = NetService.dictionary(fromTXTRecord: txt)
    func value(_ key: String) -> String? {
      fields[key].flatMap { String(data: $0, encoding: .utf8) }
    }
    guard let id = value("id"), let name = value("name"),
          let v = value("v"), let version = Int(v) else { return nil }
    self.init(id: id, version: version, name: name, port: port)
  }

  var txt: Data {
    NetService.data(fromTXTRecord: [
      "id": Data(id.utf8), "name": Data(name.utf8), "v": Data(String(version).utf8)
    ])
  }
}

private struct ConnectEndpoint: Equatable {
  let record: ConnectRecord
  let address: String

  // Match the local HTTP policy and prefer IPv4 on dual-stack networks.
  var priority: Int {
    if let v4 = IPv4Address(address) {
      let bytes = v4.rawValue
      if bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
        (bytes[0] == 192 && bytes[1] == 168) { return 2 }
    } else if let v6 = IPv6Address(address), v6.rawValue[0] & 0xfe == 0xfc {
      return 1
    }
    return 0
  }
}

private struct ConnectRoutes {
  private struct Route: Equatable {
    let primary: ConnectEndpoint
    let addresses: [String]

    var arguments: [String: Any] {
      let record = primary.record
      return ["id": record.id, "version": record.version, "name": record.name,
              "address": primary.address, "addresses": addresses, "port": Int(record.port)]
    }
  }
  private var routes = [String: Route]()

  mutating func refresh(_ candidates: [ConnectEndpoint], emit: (String, [String: Any]) -> Void) {
    var next = [String: Route]()
    let groups = Dictionary(grouping: candidates.filter { $0.priority > 0 }, by: { $0.record.id })
    for (id, endpoints) in groups {
      let old = routes[id]?.primary
      let sorted = endpoints.sorted { a, b in
        if a.priority != b.priority { return a.priority > b.priority }
        if (a == old) != (b == old) { return a == old }
        if a.address != b.address { return a.address < b.address }
        if a.record.port != b.record.port { return a.record.port < b.record.port }
        if a.record.version != b.record.version { return a.record.version < b.record.version }
        return a.record.name < b.record.name
      }
      guard let primary = sorted.first else { continue }
      // A single found event carries one port and protocol version. Never
      // apply these to a conflicting announcement for the same opaque ID.
      var seen = Set<String>()
      let addresses = sorted.compactMap { endpoint -> String? in
        guard endpoint.record.port == primary.record.port,
              endpoint.record.version == primary.record.version,
              seen.insert(endpoint.address).inserted else { return nil }
        return endpoint.address
      }
      next[id] = Route(primary: primary, addresses: addresses)
    }
    for id in routes.keys where next[id] == nil { emit("lost", ["id": id]) }
    for (id, route) in next where routes[id] != route { emit("found", route.arguments) }
    routes = next
  }
}

private func numericAddress(_ address: UnsafePointer<sockaddr>) -> String? {
  guard [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
  var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
  guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer,
                    socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
  return String(cString: buffer)
}

private func localInterfaces() -> [String: UInt32] {
  var list: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&list) == 0, let first = list else { return [:] }
  var interfaces = [String: UInt32]()
  defer { freeifaddrs(first) }
  var cursor = list
  while let entry = cursor?.pointee {
    cursor = entry.ifa_next
    guard let raw = entry.ifa_addr, let ip = numericAddress(raw),
          entry.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP) else { continue }
    let index = if_nametoindex(entry.ifa_name)
    if index != 0 { interfaces[ip] = index }
  }
  return interfaces
}

private func interfaceForAddress(_ address: String) -> UInt32? {
  let interfaces = localInterfaces()
  if let index = interfaces[address] { return index }
  guard let v6 = IPv6Address(address) else { return nil }
  return interfaces.first { IPv6Address($0.key) == v6 }?.value
}

// All operations and callbacks run on the main queue. Deallocating the
// DNSServiceRef there cancels callbacks before their context is released.
private final class BonjourQuery {
  var ref: DNSServiceRef?
  var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
  var failure: ((DNSServiceErrorType) -> Void)?
  var browse: ((Bool, UInt32, String) -> Void)?
  var resolve: ((String, Int, Data) -> Void)?
  var address: ((Bool, String) -> Void)?

  static func query(_ pointer: UnsafeMutableRawPointer?) -> BonjourQuery {
    Unmanaged<BonjourQuery>.fromOpaque(pointer!).takeUnretainedValue()
  }

  func start(_ status: DNSServiceErrorType) -> Bool {
    let result = status == 0 && ref != nil ? DNSServiceSetDispatchQueue(ref, .main) : status
    guard result == 0 && ref != nil else {
      failure?(result)
      return false
    }
    return true
  }

  deinit { if let ref { DNSServiceRefDeallocate(ref) } }
}

private final class ConnectBonjour {
  private static let type = "_jellume._tcp"
  private struct Service: Hashable {
    let index: UInt32
    let instance: String
  }
  private final class Peer {
    let resolver = BonjourQuery()
    var host: String?
    var lookup: BonjourQuery?
    var record: ConnectRecord?
    var addresses = Set<String>()
  }

  var emit: ((String, [String: Any]) -> Void)?
  private struct Publication: Equatable {
    let index: UInt32
    let record: ConnectRecord
  }
  private var publisher: (key: Publication, query: BonjourQuery)?
  private var browser: BonjourQuery?
  private var peers = [Service: Peer]()
  private var routes = ConnectRoutes()

  // Only an explicit policy error warrants a local network settings prompt.
  // Keep host names, system messages and raw error details on this device.
  func failed(_ error: DNSServiceErrorType) {
    emit?("discoveryFailed", ["denied": error == kDNSServiceErr_PolicyDenied])
  }

  func advertise(_ args: [String: Any]) -> Bool {
    guard let id = args["id"] as? String, let name = args["name"] as? String,
          let version = args["version"] as? Int, let port = args["port"] as? Int,
          let ip = args["address"] as? String, let index = interfaceForAddress(ip),
          let record = ConnectRecord(id: id, version: version, name: name, port: port)
    else {
      stopAdvertising()
      failed(DNSServiceErrorType(kDNSServiceErr_BadParam))
      return false
    }
    let key = Publication(index: index, record: record)
    if publisher?.key == key { return true }
    stopAdvertising()
    let query = BonjourQuery()
    query.failure = { [weak self] error in
      self?.publisher = nil
      self?.failed(error)
    }
    let txt = record.txt
    let status = txt.withUnsafeBytes { bytes in
      DNSServiceRegister(&query.ref, 0, index, "Jellume-\(id.prefix(48))", Self.type, "local.",
                         nil, record.port.bigEndian, UInt16(txt.count), bytes.baseAddress,
                         { _, _, error, _, _, _, context in
        if error != 0 { BonjourQuery.query(context).failure?(error) }
      }, query.context)
    }
    guard query.start(status) else { return false }
    publisher = (key, query)
    return true
  }

  func stopAdvertising() { publisher = nil }

  func stopDiscovery() {
    browser = nil
    peers.removeAll()
    routes = ConnectRoutes()
  }

  func discover(interface: UInt32 = 0) -> Bool {
    if browser != nil { return true }
    let query = BonjourQuery()
    query.failure = { [weak self] error in
      self?.routes.refresh([]) { [weak self] in self?.emit?($0, $1) }
      self?.stopDiscovery()
      self?.failed(error)
    }
    query.browse = { [weak self] add, index, instance in
      self?.update(Service(index: index, instance: instance), add: add)
    }
    let status = DNSServiceBrowse(&query.ref, 0, interface, Self.type, "local.", {
      _, flags, index, error, name, _, _, context in
      let query = BonjourQuery.query(context)
      guard error == 0, let name, let instance = String(validatingUTF8: name) else {
        query.failure?(error)
        return
      }
      query.browse?(flags & UInt32(kDNSServiceFlagsAdd) != 0, index, instance)
    }, query.context)
    guard query.start(status) else { return false }
    browser = query
    return true
  }

  private func update(_ service: Service, add: Bool) {
    guard add else {
      peers[service] = nil
      refresh()
      return
    }
    guard peers[service] == nil, peers.count < 64 else { return }
    let peer = Peer()
    let query = peer.resolver
    query.failure = { [weak self] error in
      if error == kDNSServiceErr_PolicyDenied {
        self?.browser?.failure?(error)
      } else {
        self?.update(service, add: false)
      }
    }
    query.resolve = { [weak self, weak peer] host, port, txt in
      guard let self, let peer else { return }
      let record = ConnectRecord(txt: txt, port: port)
      if peer.host == host, peer.lookup != nil, record != nil {
        peer.record = record
        self.refresh()
        return
      }
      peer.host = host
      peer.lookup = nil
      peer.addresses.removeAll()
      peer.record = record
      if peer.record != nil && host.lowercased().hasSuffix(".local.") {
        self.lookup(peer, index: service.index, host: host)
      }
      self.refresh()
    }
    let status = DNSServiceResolve(&query.ref, 0, service.index, service.instance,
                                   Self.type, "local.", {
      _, _, _, error, _, host, port, length, bytes, context in
      let query = BonjourQuery.query(context)
      guard error == 0, let host, let hostname = String(validatingUTF8: host), let bytes else {
        query.failure?(error)
        return
      }
      query.resolve?(hostname, Int(UInt16(bigEndian: port)), Data(bytes: bytes, count: Int(length)))
    }, query.context)
    if query.start(status) { peers[service] = peer }
  }

  private func lookup(_ peer: Peer, index: UInt32, host: String) {
    let query = BonjourQuery()
    query.failure = { [weak self, weak peer] error in
      if error == kDNSServiceErr_PolicyDenied {
        self?.browser?.failure?(error)
        return
      }
      peer?.addresses.removeAll()
      peer?.lookup = nil
      self?.refresh()
    }
    query.address = { [weak self, weak peer] add, ip in
      guard let peer else { return }
      if add {
        if peer.addresses.count < 16 { peer.addresses.insert(ip) }
      } else {
        peer.addresses.remove(ip)
      }
      self?.refresh()
    }
    let families = UInt32(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6)
    let status = DNSServiceGetAddrInfo(&query.ref, 0, index, families, host, {
      _, flags, _, error, _, raw, _, context in
      let query = BonjourQuery.query(context)
      // A missing AAAA record does not invalidate a usable A record.
      if error == kDNSServiceErr_NoSuchRecord { return }
      guard error == 0, let raw, let ip = numericAddress(raw) else {
        query.failure?(error)
        return
      }
      query.address?(flags & UInt32(kDNSServiceFlagsAdd) != 0, ip)
    }, query.context)
    if query.start(status) { peer.lookup = query }
  }

  private func refresh() {
    let endpoints = peers.values.flatMap { peer -> [ConnectEndpoint] in
      guard let record = peer.record else { return [] }
      return peer.addresses.map { ConnectEndpoint(record: record, address: $0) }
    }
    routes.refresh(endpoints) { [weak self] in self?.emit?($0, $1) }
  }
}

#if os(iOS) || os(tvOS)
final class ConnectBridge: NSObject {
  private let channel: FlutterMethodChannel
  private let bonjour = ConnectBonjour()
  private var monitor: NWPathMonitor?
  private struct NetworkSnapshot: Equatable {
    let path: NWPath
    // A DHCP renewal may change the local address without changing the route.
    let interfaces = localInterfaces()
  }
  private var lastPath: NetworkSnapshot?
  private var pendingChange: DispatchWorkItem?
  private var discovering = false
  private var watchingNetwork = false
  private var advertisement: [String: Any]?
  private var suspended = false
  #if os(iOS)
  private var scanResult: FlutterResult?
  private weak var scanner: ConnectScanner?
  #endif

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "app.altriayu.jellume/connect", binaryMessenger: messenger)
    super.init()
    suspended = UIApplication.shared.applicationState == .background
    bonjour.emit = { [weak self] method, args in
      self?.channel.invokeMethod(method, arguments: args)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "deviceName":
        result(UIDevice.current.name)
        return
      case "watchNetwork":
        self.watchingNetwork = true
      case "stopWatchingNetwork":
        self.watchingNetwork = false
      case "discover":
        self.discovering = true
        if !self.suspended { _ = self.bonjour.discover() }
      case "stopDiscovery":
        self.discovering = false
        self.bonjour.stopDiscovery()
      case "advertise":
        self.advertisement = call.arguments as? [String: Any]
        if !self.suspended { _ = self.bonjour.advertise(self.advertisement ?? [:]) }
      case "stopAdvertising":
        self.advertisement = nil
        self.bonjour.stopAdvertising()
      #if os(iOS)
      case "scan":
        self.scan(result)
        return
      #endif
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      self.updateMonitor()
      result(nil)
    }
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(suspend),
                       name: UIApplication.didEnterBackgroundNotification, object: nil)
    center.addObserver(self, selector: #selector(resume),
                       name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  private func updateMonitor() {
    guard !suspended, watchingNetwork || discovering || advertisement != nil else {
      pendingChange?.cancel()
      pendingChange = nil
      monitor?.cancel()
      monitor = nil
      lastPath = nil
      return
    }
    guard monitor == nil else { return }
    let current = NWPathMonitor()
    monitor = current
    current.pathUpdateHandler = { [weak self, weak current] path in
      guard let self, let current, self.monitor === current else { return }
      guard self.lastPath != nil else {
        self.lastPath = NetworkSnapshot(path: path)
        return
      }
      self.pendingChange?.cancel()
      let change = DispatchWorkItem { [weak self, weak current] in
        guard let self, let current, self.monitor === current else { return }
        self.pendingChange = nil
        let snapshot = NetworkSnapshot(path: path)
        guard self.lastPath != snapshot else { return }
        self.lastPath = snapshot
        self.channel.invokeMethod("networkChanged", arguments: [:])
        // Dart drops its nearby cache on path changes, so replay even
        // unchanged advertisements through a fresh browse operation.
        if self.discovering {
          self.bonjour.stopDiscovery()
          _ = self.bonjour.discover()
        }
      }
      self.pendingChange = change
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: change)
    }
    current.start(queue: .main)
  }

  @objc private func suspend() {
    suspended = true
    updateMonitor()
    bonjour.stopDiscovery()
    bonjour.stopAdvertising()
    #if os(iOS)
    if let scanner { scanner.cancel() } else { completeScan(nil) }
    #endif
  }

  @objc private func resume() {
    #if os(iOS)
    presentScannerIfReady()
    #endif
    guard suspended else { return }
    suspended = false
    updateMonitor()
    guard monitor != nil else { return }
    if discovering { _ = bonjour.discover() }
    if let advertisement { _ = bonjour.advertise(advertisement) }
    channel.invokeMethod("networkChanged", arguments: [:])
  }

  func close() {
    NotificationCenter.default.removeObserver(self)
    channel.setMethodCallHandler(nil)
    suspend()
  }

  #if os(iOS)
  private var scanID: UUID?
  private var cameraReady = false

  private func completeScan(_ value: Any?) {
    let result = scanResult
    scanResult = nil
    cameraReady = false
    scanID = nil
    scanner = nil
    result?(value)
  }

  private func scan(_ result: @escaping FlutterResult) {
    guard !suspended else { result(nil); return }
    guard scanResult == nil else {
      result(FlutterError(code: "busy", message: nil, details: nil))
      return
    }
    let id = UUID()
    scanID = id
    scanResult = result
    AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
      DispatchQueue.main.async {
        guard let self, self.scanID == id else { return }
        guard granted else {
          self.completeScan(FlutterError(code: "camera", message: nil, details: nil))
          return
        }
        self.cameraReady = true
        self.presentScannerIfReady()
      }
    }
  }

  // The permission callback can run before the system alert has resigned.
  private func presentScannerIfReady() {
    guard cameraReady, let id = scanID, UIApplication.shared.applicationState == .active else { return }
    cameraReady = false
    guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController,
          root.presentedViewController == nil, root.viewIfLoaded?.window != nil else {
      completeScan(FlutterError(code: "camera", message: nil, details: nil))
      return
    }
    let controller = ConnectScanner()
    controller.modalPresentationStyle = .fullScreen
    controller.completion = { [weak self] value in
      guard self?.scanID == id else { return }
      self?.completeScan(value)
    }
    scanner = controller
    root.present(controller, animated: true)
  }
  #endif
}

#if os(iOS)
final class ConnectScanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  var completion: ((Any?) -> Void)?
  private let session = AVCaptureSession()
  private let worker = DispatchQueue(label: "app.altriayu.jellume.qr")
  private lazy var preview = AVCaptureVideoPreviewLayer(session: session)

  private let shade = CAShapeLayer()
  private let corners = CAShapeLayer()
  private let instructions = UIScrollView()
  private let heading = UILabel()
  private let guide = UILabel()
  private let cancelButton = UIButton(type: .system)
  private var target = CGRect.zero

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    view.accessibilityViewIsModal = true
    preview.videoGravity = .resizeAspectFill
    view.layer.addSublayer(preview)
    shade.fillRule = .evenOdd
    shade.fillColor = UIColor.black.withAlphaComponent(0.68).cgColor
    view.layer.addSublayer(shade)
    corners.fillColor = nil
    corners.strokeColor = UIColor.white.cgColor
    corners.lineWidth = 4
    corners.lineCap = .round
    corners.lineJoin = .round
    view.layer.addSublayer(corners)

    instructions.contentInsetAdjustmentBehavior = .never
    instructions.indicatorStyle = .white
    view.addSubview(instructions)
    heading.text = "Jellume Connect"
    heading.font = .preferredFont(forTextStyle: .title2)
    heading.accessibilityTraits.insert(.header)
    guide.text = NSLocalizedString("connect.scan.guide", comment: "How to pair with the TV")
    guide.font = .preferredFont(forTextStyle: .body)
    for label in [heading, guide] {
      label.textColor = .white
      label.textAlignment = .center
      label.numberOfLines = 0
      label.adjustsFontForContentSizeCategory = true
      instructions.addSubview(label)
    }

    var style = UIButton.Configuration.filled()
    style.title = NSLocalizedString("connect.scan.cancel", comment: "Cancel QR scanning")
    style.baseBackgroundColor = .white
    style.baseForegroundColor = .black
    style.cornerStyle = .capsule
    style.titleLineBreakMode = .byCharWrapping
    style.titleAlignment = .center
    style.image = UIImage(systemName: "xmark")
    style.imagePadding = 10
    style.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
    cancelButton.configuration = style
    cancelButton.maximumContentSizeCategory = .accessibilityMedium
    cancelButton.accessibilityLabel = style.title
    cancelButton.addTarget(self, action: #selector(cancel), for: .primaryActionTriggered)
    view.addSubview(cancelButton)
    NotificationCenter.default.addObserver(self, selector: #selector(failed),
      name: .AVCaptureSessionRuntimeError, object: session)
  }

  override func accessibilityPerformEscape() -> Bool {
    cancel()
    return true
  }

  private func layoutScanner() {
    let safe = view.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 16, dy: 12)
    guard safe.width > 0, safe.height > 0 else { return }
    let wide = safe.width > safe.height
    let column = min(440, wide ? safe.width * 0.42 : safe.width)
    let center = wide ? safe.minX + column / 2 : safe.midX
    let buttonSize = cancelButton.sizeThatFits(CGSize(width: column, height: .greatestFiniteMagnitude))
    let buttonHeight = max(56, buttonSize.height)
    let buttonWidth = min(column, max(180, buttonSize.width))
    cancelButton.frame = CGRect(x: center - buttonWidth / 2, y: safe.maxY - buttonHeight,
                                width: buttonWidth, height: buttonHeight).integral

    // Keep the action reachable even when accessibility text needs scrolling.
    let available = max(0, cancelButton.frame.minY - safe.minY - 16)
    let textSize = CGSize(width: column, height: .greatestFiniteMagnitude)
    heading.frame = CGRect(x: 0, y: 0, width: column, height: ceil(heading.sizeThatFits(textSize).height))
    guide.frame = CGRect(x: 0, y: heading.frame.maxY + 8, width: column,
                         height: ceil(guide.sizeThatFits(textSize).height))
    let height = min(guide.frame.maxY, wide ? available : available * 0.38)
    let area = wide
      ? CGRect(x: safe.minX + column + 24, y: safe.minY,
               width: safe.width - column - 24, height: safe.height)
      : CGRect(x: safe.minX, y: safe.minY + height + 20, width: safe.width,
               height: max(0, available - height - 20))
    let side = max(0, min(420, area.width, area.height))
    target = CGRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
    let top = wide ? safe.minY + (available - height) / 2 : safe.minY + (target.minY - safe.minY - height) / 2
    instructions.frame = CGRect(x: center - column / 2, y: top, width: column, height: height)
    instructions.contentSize = CGSize(width: column, height: guide.frame.maxY)

    let radius = min(24, side / 6)
    let mask = UIBezierPath(rect: view.bounds)
    mask.append(UIBezierPath(roundedRect: target, cornerRadius: radius))
    shade.path = mask.cgPath
    let brackets = UIBezierPath()
    for i in 0..<4 {
      let corner = UIBezierPath()
      corner.move(to: CGPoint(x: -side / 2, y: -side / 2 + radius * 2))
      corner.addArc(withCenter: CGPoint(x: -side / 2 + radius, y: -side / 2 + radius),
                    radius: radius, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
      corner.addLine(to: CGPoint(x: -side / 2 + radius * 2, y: -side / 2))
      corner.apply(CGAffineTransform(translationX: target.midX, y: target.midY)
        .rotated(by: CGFloat(i) * .pi / 2))
      brackets.append(corner)
    }
    corners.path = brackets.cgPath
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    preview.frame = view.bounds
    shade.frame = view.bounds
    corners.frame = view.bounds
    layoutScanner()
    guard let scene = view.window?.windowScene else { return }
    let orientation: UIInterfaceOrientation
    if #available(iOS 26, *) {
      orientation = scene.effectiveGeometry.interfaceOrientation
    } else {
      orientation = scene.interfaceOrientation
    }
    if #available(iOS 17, *) {
      let angle: CGFloat
      switch orientation {
      case .landscapeLeft: angle = 180
      case .landscapeRight: angle = 0
      case .portraitUpsideDown: angle = 270
      default: angle = 90
      }
      if preview.connection?.isVideoRotationAngleSupported(angle) == true {
        preview.connection?.videoRotationAngle = angle
      }
    } else if let value = AVCaptureVideoOrientation(rawValue: orientation.rawValue) {
      preview.connection?.videoOrientation = value
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard completion != nil, session.inputs.isEmpty else { return }
    UIAccessibility.post(notification: .screenChanged, argument: heading)
    worker.async { [weak self, session] in
      session.automaticallyConfiguresApplicationAudioSession = false
      let output = AVCaptureMetadataOutput()
      guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
            let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
      else { self?.failed(); return }
      session.addInput(input)
      guard session.canAddOutput(output) else { self?.failed(); return }
      session.addOutput(output)
      guard output.availableMetadataObjectTypes.contains(.qr) else { self?.failed(); return }
      output.setMetadataObjectsDelegate(self, queue: .main)
      output.metadataObjectTypes = [.qr]
      session.startRunning()
      guard session.isRunning else { self?.failed(); return }
      // The preview connection may have been nil during initial layout.
      DispatchQueue.main.async { [weak self] in self?.viewIfLoaded?.setNeedsLayout() }
    }
  }

  func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                      from connection: AVCaptureConnection) {
    guard completion != nil, !target.isEmpty,
          view.window?.windowScene?.activationState == .foregroundActive else { return }
    for case let code as AVMetadataMachineReadableCodeObject in objects {
      guard code.type == .qr, let text = code.stringValue, !text.isEmpty,
            let bounds = preview.transformedMetadataObject(for: code)?.bounds,
            target.contains(CGPoint(x: bounds.midX, y: bounds.midY)) else { continue }
      finish(text)
      return
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    cancel()
  }

  @objc func cancel() { finish(nil) }

  @objc private nonisolated func failed() {
    DispatchQueue.main.async { [weak self] in
      self?.finish(FlutterError(code: "camera", message: nil, details: nil))
    }
  }

  private func finish(_ value: Any?) {
    guard let completion else { return }
    self.completion = nil
    NotificationCenter.default.removeObserver(self)
    worker.async { [session] in session.stopRunning() }
    if presentingViewController != nil && !isBeingDismissed {
      dismiss(animated: UIApplication.shared.applicationState == .active) { completion(value) }
    } else {
      completion(value)
    }
  }
}
#endif
#endif
