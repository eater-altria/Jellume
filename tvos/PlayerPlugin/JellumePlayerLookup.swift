import AVFoundation

// Built into the pinned video_player_tvos pod. Keep its registry access in one
// place so an upstream change is caught by the compiler.
extension VideoPlayerPlugin {
  public func jellumePlayer(id: Int64) -> AVPlayer? {
    playersByIdentifier[id]?.player
  }

  public func jellumeLayerItem(id: Int64) -> AVPlayerItem? {
    guard let owner = playersByIdentifier[id], !(owner is FVPTextureBasedVideoPlayer),
          let item = owner.player.currentItem else { return nil }
    // 0.0.2 attaches its 8-bit BGRA texture output even for platform views.
    // This item is presented by AVPlayerLayer and has no texture consumer.
    let textureOutput = owner.pixelBufferSource.videoOutput
    if item.outputs.contains(where: { $0 === textureOutput }) {
      item.remove(textureOutput)
    }
    return item
  }

  public func jellumeReportFailure(of item: AVPlayerItem) {
    let owner = playersByIdentifier.values.first { $0.player.currentItem === item }
    owner?.eventListener?.videoPlayerDidError(withMessage: "AVPlayerItemFailedToPlayToEndTime")
  }
}
