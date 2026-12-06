import CloudKit
import Flutter

/// Only encrypted snapshots cross this channel. Account and record revision
/// are checked again when a user confirms a previously displayed preview.
enum CloudBackup {
  private static let containerID = "iCloud.app.altriayu.jellume"
  private static let recordID = CKRecord.ID(recordName: "servers-v1")
  private static let limit = 2 * 1024 * 1024

  private struct Failure: Error { let code: String; init(_ code: String) { self.code = code } }

  @MainActor
  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "googleConfigured" {
      let info = Bundle.main.infoDictionary ?? [:]
      let client = info["GIDClientID"] as? String ?? ""
      let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
      let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
      result(client.hasSuffix(".apps.googleusercontent.com") &&
               schemes.contains(client.components(separatedBy: ".").reversed().joined(separator: ".")))
      return
    }
    guard call.method == "read" || call.method == "write" else {
      result(FlutterMethodNotImplemented)
      return
    }
    Task {
      do {
        let container = CKContainer(identifier: containerID)
        guard try await container.accountStatus() == .available else { throw Failure("account") }
        let account = try await container.userRecordID().recordName
        let db = container.privateCloudDatabase
        let args = call.arguments as? [String: Any]
        if call.method == "write", args?["account"] as? String != account { throw Failure("conflict") }
        let record: CKRecord?
        do {
          record = try await db.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
          record = nil
        }

        if call.method == "read" {
          var reply: [String: Any] = ["account": account]
          if let record {
            guard let tag = record.recordChangeTag,
                  let url = (record["snapshot"] as? CKAsset)?.fileURL else { throw Failure("format") }
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
              throw Failure("size")
            }
            reply["tag"] = tag
            reply["body"] = try String(contentsOf: url, encoding: .utf8)
          }
          guard try await container.userRecordID().recordName == account else { throw Failure("conflict") }
          result(reply)
        } else {
          guard let body = args?["body"] as? String, body.utf8.count <= limit else { throw Failure("size") }
          guard record?.recordChangeTag == args?["tag"] as? String else { throw Failure("conflict") }
          let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
          defer { try? FileManager.default.removeItem(at: url) }
          try Data(body.utf8).write(to: url, options: .atomic)
          let target = record ?? CKRecord(recordType: "ServerBackup", recordID: recordID)
          target["snapshot"] = CKAsset(fileURL: url)
          guard try await container.userRecordID().recordName == account else { throw Failure("conflict") }
          let saved = try await db.modifyRecords(saving: [target], deleting: [],
                                                 savePolicy: .ifServerRecordUnchanged, atomically: false)
          guard let item = saved.saveResults[recordID] else { throw Failure("unavailable") }
          _ = try item.get()
          result(nil)
        }
      } catch {
        let code: String
        if let failure = error as? Failure { code = failure.code }
        else {
          switch (error as? CKError)?.code {
          case .serverRecordChanged, .batchRequestFailed, .unknownItem: code = "conflict"
          case .notAuthenticated, .accountTemporarilyUnavailable: code = "account"
          case .quotaExceeded: code = "quota"
          case .badContainer, .missingEntitlement: code = "configuration"
          case .permissionFailure: code = "permission"
          default: code = "unavailable"
          }
        }
        result(FlutterError(code: code, message: nil, details: nil))
      }
    }
  }
}
