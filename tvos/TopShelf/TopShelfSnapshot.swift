import Foundation

struct TopShelfSnapshot: Codable {
  static let group = "group.app.altriayu.jellume.tvos"

  struct Item: Codable, Equatable {
    let id: String
    let title: String
    let image: String
  }

  let account: String
  let items: [Item]

  static func directory() -> URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
      .appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
  }

  static func manifest(in directory: URL) -> URL {
    directory.appendingPathComponent("snapshot.json")
  }

  static func read(from directory: URL) -> Self? {
    guard let data = try? Data(contentsOf: manifest(in: directory)) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}
