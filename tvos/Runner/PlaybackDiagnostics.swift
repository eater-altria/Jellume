import AVFoundation
import AVKit
import Flutter
import OSLog
import VideoToolbox
import video_player_tvos

final class PlaybackDiagnostics {
  private weak var plugin: VideoPlayerPlugin?
  private let terminalErrors = NSMapTable<AVPlayerItem, NSError>.weakToStrongObjects()
  private let queue = DispatchQueue(label: "app.altriayu.jellume.avplayer-diagnostics", qos: .utility)
  private let log = Logger(subsystem: "app.altriayu.jellume", category: "AVPlayer")
  private var observer: NSObjectProtocol?
  private var displayOwner: Int64?
  private weak var displayManager: AVDisplayManager?

  init(plugin: VideoPlayerPlugin?) {
    self.plugin = plugin
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func register(with messenger: FlutterBinaryMessenger) {
    // The video_player_tvos plugin observes item.status and normal completion.
    // AVPlayer can also fail during playback without changing item.status.
    observer = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let self, let item = note.object as? AVPlayerItem else { return }
      if let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError {
        self.terminalErrors.setObject(error, forKey: item)
      }
      self.plugin?.jellumeReportFailure(of: item)
    }

    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/tvos_playback", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let id = (call.arguments as? [String: Any])?["playerId"] as? NSNumber
      switch call.method {
      case "capabilities":
        // availableHDRModes distinguishes PQ, HLG and Dolby Vision. The newer
        // eligibleForHDRPlayback Boolean alone cannot make that distinction.
        let modes = AVPlayer.availableHDRModes
        result([
          "hevcHardware": VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
          "hdr10": modes.contains(.hdr10),
          "hlg": modes.contains(.hlg),
          "dolbyVision": modes.contains(.dolbyVision),
        ])
      case "matchDisplay":
        if let id { self.matchDisplay(playerId: id.int64Value) }
        result(nil)
      case "releaseDisplay":
        if let id, self.displayOwner == id.int64Value {
          self.displayOwner = nil
          if let manager = self.displayManager,
             manager.responds(to: #selector(setter: AVDisplayManager.preferredDisplayCriteria)) {
            manager.preferredDisplayCriteria = nil
          }
          self.displayManager = nil
        }
        result(nil)
      case "diagnostics":
        guard let id,
              let player = self.plugin?.jellumePlayer(id: id.int64Value), let item = player.currentItem else {
          result(["available": false])
          return
        }
        let state = Self.snapshot(item: item, player: player, endError: self.terminalErrors.object(forKey: item))
        self.queue.async {
          let snapshot = state.merging(Self.logs(for: item)) { _, value in value }
          if let data = try? JSONSerialization.data(withJSONObject: snapshot, options: .sortedKeys),
             let json = String(data: data, encoding: .utf8) {
            self.log.notice("player=\(id.int64Value) \(json, privacy: .public)")
          }
          DispatchQueue.main.async { result(snapshot) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func matchDisplay(playerId: Int64) {
    guard let item = plugin?.jellumeLayerItem(id: playerId) else { return }
    displayOwner = playerId
    Task { @MainActor [weak self] in
      guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
              .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
            // avDisplayManager is supplied by an AVKit category on UIWindow.
            // A simulator/runtime that lacks it still supports ordinary playback.
            AVDisplayManager.instancesRespond(to: #selector(getter: AVDisplayManager.isDisplayCriteriaMatchingEnabled)),
            window.responds(to: #selector(getter: UIWindow.avDisplayManager)),
            let manager = window.avDisplayManager as AVDisplayManager?,
            manager.responds(to: #selector(setter: AVDisplayManager.preferredDisplayCriteria)),
            manager.isDisplayCriteriaMatchingEnabled,
            let criteria = try? await item.asset.load(.preferredDisplayCriteria),
            let self, self.displayOwner == playerId,
            self.plugin?.jellumePlayer(id: playerId)?.currentItem === item else { return }
      self.displayManager = manager
      manager.preferredDisplayCriteria = criteria
    }
  }

  private static func logs(for item: AVPlayerItem) -> [String: Any] {
    let errorLog = item.errorLog()?.events.suffix(6).map { event in
      ["domain": safeDomain(event.errorDomain), "code": event.errorStatusCode] as [String: Any]
    } ?? []
    let accessLog = item.accessLog()?.events.suffix(3).map { event in
      [
        "requests": event.numberOfMediaRequests, "stalls": event.numberOfStalls,
        "droppedFrames": event.numberOfDroppedVideoFrames, "bytes": event.numberOfBytesTransferred,
        "observedBps": finite(event.observedBitrate), "indicatedBps": finite(event.indicatedBitrate),
        "startupSeconds": finite(event.startupTime),
      ] as [String: Any]
    } ?? []
    return ["errorLog": errorLog, "accessLog": accessLog]
  }

  // Player and item track properties must be read on the player notification
  // queue (main). Only log collection, which AVFoundation may block, runs off it.
  private static func snapshot(item: AVPlayerItem, player: AVPlayer, endError: NSError?) -> [String: Any] {
    var trackLoadError: NSError?
    let trackStatus = item.asset.statusOfValue(forKey: "tracks", error: &trackLoadError)
    var snapshot: [String: Any] = [
      "available": true, "itemStatus": item.status.rawValue, "playerStatus": player.status.rawValue,
      "timeControlStatus": player.timeControlStatus.rawValue, "positionSeconds": finite(item.currentTime().seconds),
      "presentationWidth": finite(Double(item.presentationSize.width)),
      "presentationHeight": finite(Double(item.presentationSize.height)),
      "assetTracksStatus": trackStatus.rawValue,
      "itemError": errorChain(item.error), "playerError": errorChain(player.error),
      "assetTracksError": errorChain(trackLoadError), "failedToPlayToEnd": errorChain(endError),
    ]
    // Do not trigger network loads for diagnostics. Failed and HLS items may
    // expose no tracks. Keep reported server metadata separate from these facts.
    if trackStatus == .loaded || item.status == .readyToPlay {
      snapshot["tracks"] = item.tracks.prefix(12).map { current -> [String: Any] in
        var fields: [String: Any] = ["enabled": current.isEnabled, "currentFps": finite(Double(current.currentVideoFrameRate))]
        guard let track = current.assetTrack else { return fields }
        fields["id"] = track.trackID
        if track.statusOfValue(forKey: "nominalFrameRate", error: nil) == .loaded {
          fields["fps"] = finite(Double(track.nominalFrameRate))
        }
        if track.statusOfValue(forKey: "estimatedDataRate", error: nil) == .loaded {
          fields["estimatedBps"] = finite(Double(track.estimatedDataRate))
        }
        if track.statusOfValue(forKey: "formatDescriptions", error: nil) == .loaded {
          fields["formats"] = (track.formatDescriptions as! [CMFormatDescription]).prefix(3).map(format)
        }
        return fields
      }
    }
    if let asset = item.asset as? AVURLAsset, asset.statusOfValue(forKey: "variants", error: nil) == .loaded {
      snapshot["advertisedVariants"] = asset.variants.prefix(6).map { variant -> [String: Any] in
        var fields: [String: Any] = [:]
        fields["peakBps"] = variant.peakBitRate.map(finite)
        if let video = variant.videoAttributes {
          fields["codecs"] = video.codecTypes.map(fourCC)
          fields["width"] = finite(Double(video.presentationSize.width))
          fields["height"] = finite(Double(video.presentationSize.height))
          fields["fps"] = video.nominalFrameRate.map(finite)
          fields["videoRange"] = [AVVideoRange.pq: "PQ", .hlg: "HLG", .sdr: "SDR"][video.videoRange] ?? "other"
        }
        return fields
      }
    }
    return snapshot
  }

  private static func finite(_ value: Double) -> Double {
    value.isFinite ? value : -1
  }

  private static func errorChain(_ error: Error?) -> [[String: Any]] {
    var next = error as NSError?
    var chain: [[String: Any]] = []
    while let current = next, chain.count < 8 {
      chain.append(["domain": safeDomain(current.domain), "code": current.code])
      next = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return chain
  }

  private static func safeDomain(_ domain: String) -> String {
    switch domain {
    case AVFoundationErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain,
         "CoreMediaErrorDomain", "CoreVideoErrorDomain", "VideoToolboxErrorDomain",
         "kCFErrorDomainCFNetwork", "HTTP", "HTTPErrorDomain":
      return domain
    default: return "other"
    }
  }

  private static func fourCC(_ value: FourCharCode) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return String(format: "%08x", value) }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func format(_ description: CMFormatDescription) -> [String: Any] {
    let type = CMFormatDescriptionGetMediaType(description)
    var fields: [String: Any] = [
      "mediaType": fourCC(type), "codec": fourCC(CMFormatDescriptionGetMediaSubType(description)),
    ]
    if type == kCMMediaType_Audio, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
      fields["channels"] = asbd.mChannelsPerFrame
      fields["sampleRate"] = finite(asbd.mSampleRate)
    }
    guard type == kCMMediaType_Video else { return fields }
    let size = CMVideoFormatDescriptionGetDimensions(description)
    fields["width"] = size.width
    fields["height"] = size.height
    guard let ext = CMFormatDescriptionGetExtensions(description) as NSDictionary? else { return fields }
    for (label, key) in [
      ("primaries", kCVImageBufferColorPrimariesKey), ("transfer", kCVImageBufferTransferFunctionKey),
      ("matrix", kCVImageBufferYCbCrMatrixKey),
    ] {
      if let name = ext[key] as? String {
        let known = ["ITU_R_2020", "ITU_R_709_2", "ITU_R_2100_HLG", "SMPTE_ST_2084_PQ",
                     "P3_D65", "ITU_R_601_4", "SMPTE_C", "sRGB", "Linear", "DCI_P3"]
        fields[label] = known.contains(name) ? name : "other"
      }
    }
    fields["bitsPerComponent"] = ext[kCMFormatDescriptionExtension_BitsPerComponent] as? NSNumber
    fields["masteringDisplayMetadata"] = ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] != nil
    fields["contentLightMetadata"] = ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] != nil
    if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data],
       let config = atoms["dvcC"] ?? atoms["dvvC"] ?? atoms["dvwC"], config.count >= 5 {
      fields["dvProfile"] = config[2] >> 1
      fields["dvLevel"] = ((config[2] & 1) << 5) | (config[3] >> 3)
      fields["dvBaseLayerCompatibility"] = config[4] >> 4
    }
    return fields
  }
}
