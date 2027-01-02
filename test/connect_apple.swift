// Run on macOS from the repository root:
// cat ios/Runner/ConnectBridge.swift test/connect_apple.swift | xcrun swift -
private func verifyBonjour() {
  let record = ConnectRecord(id: "dev-A_1", version: 1, name: "客厅 📺", port: 5277)!
  let fields = NetService.dictionary(fromTXTRecord: record.txt)
  precondition(Set(fields.keys) == ["id", "name", "v"])
  precondition(ConnectRecord(txt: record.txt, port: 5277) == record)
  for port in [-1, 0, 65536] { precondition(ConnectRecord(txt: record.txt, port: port) == nil) }
  for input in [Data(), Data([8, 1]), Data(repeating: 42, count: 1301)] {
    precondition(ConnectRecord(txt: input, port: 5277) == nil)
  }
  for (key, value) in [("id", "bad/id"), ("name", "a\nb"), ("name", " "), ("v", "0"), ("v", "a")] {
    var invalid = fields
    invalid[key] = Data(value.utf8)
    precondition(ConnectRecord(txt: NetService.data(fromTXTRecord: invalid), port: 5277) == nil)
  }

  var routes = ConnectRoutes()
  var calls = [[String]]()
  func update(_ ips: [String]) {
    routes.refresh(ips.map { ConnectEndpoint(record: record, address: $0) }) { method, args in
      precondition(args["id"] as? String == record.id)
      if method == "found" {
        precondition(args["port"] as? Int == 5277 && args["version"] as? Int == 1)
        precondition(args["name"] as? String == record.name && args.count == 6)
        let addresses = args["addresses"] as! [String]
        precondition(addresses.first == args["address"] as? String)
        calls.append(addresses)
      } else {
        precondition(method == "lost" && args.count == 1)
        calls.append([])
      }
    }
  }
  update(["127.0.0.1", "fe80::1", "192.0.2.1", "::1", "172.32.0.1", "2001:db8::1"])
  precondition(calls.isEmpty)
  update(["fd00::1"])
  update(["fd00::1", "192.168.1.2"])
  update(["192.168.1.2", "fd00::1", "192.168.1.2", "fe80::1"])
  update(["10.1.2.3", "192.168.1.2", "fd00::1", "fc00::1"])
  update(["10.1.2.3", "192.168.1.2"])
  update(["192.168.1.2"])
  update(["10.1.2.3"])
  update([])
  update([])
  precondition(calls == [
    ["fd00::1"], ["192.168.1.2", "fd00::1"],
    ["192.168.1.2", "10.1.2.3", "fc00::1", "fd00::1"],
    ["192.168.1.2", "10.1.2.3"], ["192.168.1.2"], ["10.1.2.3"], []
  ])
  let otherPort = ConnectRecord(id: record.id, version: 1, name: record.name, port: 9999)!
  routes.refresh([ConnectEndpoint(record: record, address: "10.0.0.1"),
                  ConnectEndpoint(record: otherPort, address: "fd00::2")]) { method, args in
    precondition(method == "found" && args["addresses"] as? [String] == ["10.0.0.1"])
  }
  let bonjour = ConnectBonjour()
  var failures = [Bool]()
  bonjour.emit = { method, data in
    precondition(method == "discoveryFailed" && data.count == 1)
    failures.append(data["denied"] as! Bool)
  }
  precondition(!bonjour.advertise([:]))
  let query = BonjourQuery()
  query.failure = bonjour.failed
  precondition(!query.start(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)))
  precondition(!query.start(DNSServiceErrorType(kDNSServiceErr_Timeout)))
  precondition(failures == [false, true, false])
  bonjour.stopAdvertising()
  bonjour.stopDiscovery()
}
verifyBonjour()

// The isolated registration is visible only inside this mDNSResponder.
// The synthetic private address is a DNS record. No socket connects to it.
private func exerciseLocalBonjour() {
  let local = UInt32(kDNSServiceInterfaceIndexLocalOnly)
  let id = UUID().uuidString.lowercased()
  let target = "test-" + id + ".local."
  let client = ConnectBonjour()
  let address = BonjourQuery()
  var stored: DNSRecordRef?
  precondition(DNSServiceCreateConnection(&address.ref) == 0)
  precondition(address.start(0))
  defer { withExtendedLifetime(address) { client.stopDiscovery() } }
  let ip: [UInt8] = [10, 123, 202, 5]
  let status = ip.withUnsafeBytes { p in
    DNSServiceRegisterRecord(address.ref, &stored, UInt32(kDNSServiceFlagsUnique), local, target,
                             UInt16(kDNSServiceType_A), UInt16(kDNSServiceClass_IN),
                             UInt16(p.count), p.baseAddress, 10, { _, _, _, err, _ in
      precondition(err == 0, "Failed to register a local address")
    }, nil)
  }
  precondition(status == 0)
  var events: [Int] = []
  let name = "Test TV"
  client.emit = { method, data in
    precondition(method != "discoveryFailed")
    guard data["id"] as? String == id else { return }
    if method == "found" {
      precondition(data["address"] as? String == "10.123.202.5")
      precondition(data["name"] as? String == name)
      precondition(data["version"] as? Int == 1)
      events.append(data["port"] as! Int)
    } else {
      precondition(method == "lost")
      events.append(-1)
    }
  }
  func waitFor(_ expected: [Int]) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while events.count < expected.count && Date() < deadline {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    precondition(events == expected, "Unexpected DNS service transitions: \(events)")
  }
  precondition(client.discover(interface: local))
  func publish(_ port: Int) -> BonjourQuery {
    let publisher = BonjourQuery()
    let record = ConnectRecord(id: id, version: 1, name: name, port: port)!
    let status = record.txt.withUnsafeBytes { bytes in
      DNSServiceRegister(&publisher.ref, 0, local, "Jellume-" + id, "_jellume._tcp", "local.",
                         target, record.port.bigEndian, UInt16(bytes.count), bytes.baseAddress,
                         { _, _, err, _, _, _, _ in precondition(err == 0) }, nil)
    }
    precondition(publisher.start(status))
    return publisher
  }
  withExtendedLifetime(publish(11111)) { waitFor([11111]) }
  waitFor([11111, -1])
  withExtendedLifetime(publish(22222)) {
    waitFor([11111, -1, 22222])
    client.stopDiscovery()
    precondition(client.discover(interface: local))
    waitFor([11111, -1, 22222, 22222])
  }
  waitFor([11111, -1, 22222, 22222, -1])
}
exerciseLocalBonjour()
