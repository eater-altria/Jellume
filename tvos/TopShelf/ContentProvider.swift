import Foundation
import TVServices

final class ContentProvider: TVTopShelfContentProvider {
  override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
    guard let directory = TopShelfSnapshot.directory(),
          let snapshot = TopShelfSnapshot.read(from: directory) else {
      completionHandler(nil)
      return
    }
    let items: [TVTopShelfCarouselItem] = snapshot.items.compactMap { media in
      let image = directory.appendingPathComponent(media.image)
      guard FileManager.default.isReadableFile(atPath: image.path) else { return nil }
      let item = TVTopShelfCarouselItem(identifier: "\(snapshot.account)/\(media.id)")
      item.title = media.title
      item.setImageURL(image, for: .screenScale1x)
      item.setImageURL(image, for: .screenScale2x)

      var link = URLComponents()
      link.scheme = "jellume-tv"
      link.host = "shelf"
      link.queryItems = [
        URLQueryItem(name: "account", value: snapshot.account),
        URLQueryItem(name: "id", value: media.id),
        URLQueryItem(name: "title", value: media.title),
      ]
      if let url = link.url { item.displayAction = TVTopShelfAction(url: url) }
      return item
    }
    completionHandler(items.isEmpty ? nil : TVTopShelfCarouselContent(style: .actions, items: items))
  }
}
