import UIKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  @MainActor
  func testScannerLayoutAndAccessibility() throws {
    // Layout the production controller without presenting it. No capture
    // session is started and no camera frame or pairing code is recorded.
    let scanner = ConnectScanner()
    scanner.loadViewIfNeeded()
    let view = try XCTUnwrap(scanner.view)
    let instructions = try XCTUnwrap(view.subviews.compactMap { $0 as? UIScrollView }.first)
    let labels = instructions.subviews.compactMap { $0 as? UILabel }
    let cancel = try XCTUnwrap(view.subviews.compactMap { $0 as? UIButton }.first)
    XCTAssertTrue(view.accessibilityViewIsModal)
    XCTAssertEqual(labels.count, 2)
    XCTAssertTrue(labels.contains { $0.accessibilityTraits.contains(.header) })
    XCTAssertTrue(labels.allSatisfy { $0.adjustsFontForContentSizeCategory })
    XCTAssertFalse(cancel.accessibilityLabel?.isEmpty ?? true)
    XCTAssertFalse(cancel.accessibilityLabel?.hasPrefix("connect.") ?? true)
    XCTAssertTrue(labels.allSatisfy { !($0.text?.hasPrefix("connect.") ?? true) })

    for (name, size) in [
      ("phone", CGSize(width: 390, height: 844)),
      ("compact", CGSize(width: 320, height: 568)),
      ("landscape", CGSize(width: 844, height: 390)),
      ("tablet", CGSize(width: 834, height: 1194)),
    ] {
      view.frame = CGRect(origin: .zero, size: size)
      view.setNeedsLayout()
      view.layoutIfNeeded()
      scanner.viewDidLayoutSubviews()
      let brackets = try XCTUnwrap(view.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.last)
      let frame = try XCTUnwrap(brackets.path).boundingBoxOfPath
      XCTAssertGreaterThan(frame.width, 140, name)
      XCTAssertEqual(frame.width, frame.height, accuracy: 1)
      XCTAssertTrue(view.bounds.contains(frame))
      XCTAssertTrue(view.bounds.contains(cancel.frame))
      XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
      XCTAssertGreaterThanOrEqual(cancel.frame.width, 44)
      XCTAssertFalse(frame.intersects(cancel.frame))
      XCTAssertFalse(frame.intersects(instructions.frame))
      XCTAssertFalse(cancel.frame.intersects(instructions.frame))
      XCTAssertTrue(instructions.frame.height > 0 && instructions.contentSize.height > 0)

      let image = UIGraphicsImageRenderer(bounds: view.bounds).image {
        view.layer.render(in: $0.cgContext)
      }
      let result = XCTAttachment(image: image)
      result.name = "connect-scanner-\(name)"
      result.lifetime = .keepAlways
      add(result)
    }
  }

  @MainActor
  func testScanCancelCompletesExactlyOnce() throws {
    let scanner = ConnectScanner()
    scanner.loadViewIfNeeded()
    var replies = 0
    scanner.completion = { value in
      replies += 1
      XCTAssertNil(value)
    }
    let button = try XCTUnwrap(scanner.view.subviews.compactMap { $0 as? UIButton }.first)
    button.sendActions(for: .primaryActionTriggered)
    XCTAssertEqual(replies, 1)
    XCTAssertTrue(scanner.accessibilityPerformEscape())
    scanner.cancel()
    XCTAssertEqual(replies, 1)
  }
}
