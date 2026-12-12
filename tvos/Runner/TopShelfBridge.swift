import CryptoKit
import Flutter
import Foundation
import ImageIO
import TVServices
import UniformTypeIdentifiers

final class TopShelfBridge {
  private let queue = DispatchQueue(label: "app.altriayu.jellume.top-shelf", qos: .utility)
  private let files = FileManager.default
  private var account: String?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/top_shelf", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      self.queue.async {
        let response = self.handle(call)
        DispatchQueue.main.async { result(response) }
      }
    }
  }

  private func handle(_ call: FlutterMethodCall) -> Any? {
    guard let directory = TopShelfSnapshot.directory() else {
      return FlutterError(code: "app-group-unavailable", message: nil, details: nil)
    }
    do {
      switch call.method {
      case "selectAccount":
        account = call.arguments as? String
        if account == nil || TopShelfSnapshot.read(from: directory)?.account != account {
          if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
          TVTopShelfContentProvider.topShelfContentDidChange()
        }
      case "publish":
        guard let args = call.arguments as? [String: Any],
              let snapshotAccount = args["account"] as? String, snapshotAccount == account,
              let items = args["items"] as? [[String: Any]] else { return nil }
        return try publish(items, for: snapshotAccount, in: directory)
      default:
        return FlutterMethodNotImplemented
      }
      return nil
    } catch {
      return FlutterError(code: "top-shelf-write-failed", message: nil, details: nil)
    }
  }

  private func publish(_ items: [[String: Any]], for account: String, in directory: URL) throws -> [Int] {
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let previous = TopShelfSnapshot.read(from: directory)
    var rejected: [Int] = []
    let entries: [TopShelfSnapshot.Item] = try items.prefix(8).enumerated().compactMap { index, item in
      guard let id = item["id"] as? String, !id.isEmpty,
            let title = item["title"] as? String,
            let bytes = (item["image"] as? FlutterStandardTypedData)?.data else {
        rejected.append(index)
        return nil
      }

      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      let name = "\(digest).jpg"
      let path = directory.appendingPathComponent(name)
      if !files.fileExists(atPath: path.path), try !writeJPEG(bytes, to: path) {
        rejected.append(index)
        return nil
      }
      return TopShelfSnapshot.Item(id: id, title: title, image: name)
    }
    if entries.isEmpty && !items.isEmpty { return rejected }
    if previous?.account == account && previous?.items == entries { return rejected }

    let snapshot = TopShelfSnapshot(account: account, items: entries)
    try JSONEncoder().encode(snapshot).write(to: TopShelfSnapshot.manifest(in: directory), options: .atomic)
    // Keep the previous images readable while the system refreshes its visible shelf.
    let retained = Set(entries.map(\.image) + (previous?.items.map(\.image) ?? []))
    for url in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
      if url.pathExtension == "jpg" && !retained.contains(url.lastPathComponent) {
        try? files.removeItem(at: url)
      }
    }
    TVTopShelfContentProvider.topShelfContentDidChange()
    return rejected
  }

  private func writeJPEG(_ bytes: Data, to path: URL) throws -> Bool {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1920,
    ]
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let data = CFDataCreateMutable(nil, 0),
          let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
      else { return false }
    let quality = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
    CGImageDestinationAddImage(output, image, quality)
    guard CGImageDestinationFinalize(output) else { return false }
    try (data as Data).write(to: path, options: .atomic)
    return true
  }
}
