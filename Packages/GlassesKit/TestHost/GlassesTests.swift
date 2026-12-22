@testable import GlassesKit
import MWDATCore
import MWDATMockDevice
import UIKit
import XCTest

@MainActor
final class GlassesTests: XCTestCase {
    func testMetaAIApprovalDuringLaunchIsNotMissed() async throws {
        let changes = AsyncStream<RegistrationState>.makeStream()
        changes.continuation.yield(.available)
        try await Registration().wait(changes: changes.stream, current: { .available }, timeout: .seconds(1)) {
            changes.continuation.yield(.registering)
            changes.continuation.yield(.registered)
            try await Task.sleep(for: .seconds(5))
        }
    }

    func testStalledMetaAILaunchTimesOut() async {
        let changes = AsyncStream<RegistrationState>.makeStream()
        do {
            try await Registration().wait(changes: changes.stream, current: { .available }, timeout: .milliseconds(50)) {
                try await Task.sleep(for: .seconds(5))
                XCTFail("The timer must cover startRegistration itself")
            }
            XCTFail("No approval")
        } catch {
            XCTAssertEqual(error as? GlassesError, .timedOut)
        }
    }

    func testLaunchFailureKeepsTheSDKError() async {
        let changes = AsyncStream<RegistrationState>.makeStream()
        do {
            try await Registration().wait(changes: changes.stream, current: { .available }, timeout: .seconds(1)) {
                throw RegistrationError.networkUnavailable
            }
            XCTFail("Launch failed")
        } catch {
            XCTAssertEqual(error as? RegistrationError, .networkUnavailable)
        }
    }

    func testCallbackFailureEndsRegistrationWithTheSDKError() async {
        let changes = AsyncStream<RegistrationState>.makeStream()
        let attempt = Registration()
        do {
            try await attempt.wait(changes: changes.stream, current: { .available }, timeout: .seconds(1)) {
                attempt.fail(WearablesHandleURLError.registrationError)
            }
            XCTFail("The callback failed")
        } catch {
            XCTAssertEqual(error as? WearablesHandleURLError, .registrationError)
        }
    }

    func testRetryAfterFailedHandoffOpensMetaAIAgain() async throws {
        let changes = AsyncStream<RegistrationState>.makeStream()
        changes.continuation.yield(.registering)
        try await Registration().wait(changes: changes.stream, current: { .registering }, timeout: .seconds(1)) {
            changes.continuation.yield(.registered)
        }
    }

    func testCancelledApprovalEndsTheWait() async {
        let changes = AsyncStream<RegistrationState>.makeStream()
        do {
            try await Registration().wait(changes: changes.stream, current: { .available }, timeout: .seconds(1)) {
                changes.continuation.yield(.registering)
                changes.continuation.yield(.available)
            }
            XCTFail("Approval was cancelled")
        } catch {
            XCTAssertEqual(error as? GlassesError, .registrationEnded)
        }
    }

    func testPausedSessionCanResume() async throws {
        let glasses = MockGlassesDevice()
        addTeardownBlock { await glasses.disconnect() }
        try await glasses.connect()
        let session = try glasses.activeSession()
        let paused = expectation(description: "Pause is actionable")
        let observer = Task {
            var wasConnected = false
            for await state in glasses.state {
                if case .connected = state { wasConnected = true }
                else if wasConnected {
                    XCTAssertEqual(state, .paused)
                    paused.fulfill()
                    break
                }
            }
        }
        defer { observer.cancel() }
        session.pause()
        await fulfillment(of: [paused], timeout: 3)
        try await glasses.connect()
        XCTAssertTrue(try glasses.activeSession() === session)
    }

    func testDisplayGlasses() async throws {
        let glasses = MockGlassesDevice()
        addTeardownBlock { await glasses.disconnect() }
        let unrelated = try await glasses.handleURL(URL(string: "fleetd://pair")!)
        XCTAssertFalse(unrelated)
        var states = glasses.state.makeAsyncIterator()
        let initial = await states.next()
        XCTAssertEqual(initial, .disconnected)
        try await glasses.connect()
        var connecting = await states.next()
        if connecting == .searching { connecting = await states.next() }
        XCTAssertEqual(connecting, .connecting)
        let connected = await states.next()
        guard case .connected(let name, _) = connected else {
            return XCTFail("Not connected: \(String(describing: connected))")
        }
        XCTAssertFalse(name.isEmpty)
        let jpeg = try await glasses.capturePhoto()
        XCTAssertTrue(jpeg.starts(with: [0xff, 0xd8]))
        XCTAssertEqual(UIImage(data: jpeg)?.size, CGSize(width: 960, height: 640))
        try await glasses.show(GlassesScreen(id: "review", heading: "Send photo?", image: jpeg, controls: [.init("send", "Send"), .init("cancel", "Cancel")]))
        XCTAssertNotNil(glasses.displayPreview())
        let second = try await glasses.capturePhoto()
        XCTAssertEqual(UIImage(data: second)?.size, CGSize(width: 960, height: 640))
        try await glasses.show(GlassesScreen(id: "sent", heading: "Sent", controls: [.init("home", "Home")]))
        let device = try XCTUnwrap(MockDeviceKit.shared.pairedDevices.first as? any MockGlasses)
        let battery = expectation(description: "Battery changed")
        let disconnected = expectation(description: "Lost connection")
        let observer = Task {
            for await state in glasses.state {
                if state == .connected(name: name, battery: 34) { battery.fulfill() }
                if state == .disconnected {
                    disconnected.fulfill()
                    break
                }
            }
        }
        defer { observer.cancel() }
        device.setBatteryLevel(34)
        await fulfillment(of: [battery], timeout: 3)
        device.powerOff()
        await fulfillment(of: [disconnected], timeout: 3)
        do {
            _ = try await glasses.capturePhoto()
            XCTFail("Captured without a session")
        } catch {
            XCTAssertEqual(error as? GlassesError, .disconnected)
        }
    }

    /// A pinch on the display says what was pressed and on which screen, read from what Meta's mock display was sent.
    func testPressesCarryTheirScreen() async throws {
        let glasses = MockGlassesDevice()
        addTeardownBlock { await glasses.disconnect() }
        try await glasses.connect()
        XCTAssertTrue(glasses.hasDisplay)
        let ask = GlassesScreen(id: "ask", caption: "inventory asks", text: ["Which regions?"], controls: [.init("talk", "Talk")], rows: [
            .init(id: "option.0", lead: .number(1), title: "Only the north"), .init(id: "option.1", lead: .number(2), title: "All of them"),
        ])
        try await glasses.show(ask)
        let sent = try await glasses.content()
        if let folder = ProcessInfo.processInfo.environment["PAYLOADS"] { try sent.write(to: URL(filePath: folder).appending(path: "ask.json")) }
        let clicks = Self.clicks(try JSONSerialization.jsonObject(with: sent))
        XCTAssertEqual(clicks.count, 3)
        let pressed = expectation(description: "The second option")
        let observer = Task {
            for await gesture in glasses.gestures {
                XCTAssertEqual(gesture, .press("option.1", screen: "ask"))
                pressed.fulfill()
                break
            }
        }
        defer { observer.cancel() }
        let device = try XCTUnwrap(MockDeviceKit.shared.pairedDevices.first as? any MockGlasses)
        XCTAssertTrue(device.services.display.sendClick(identifier: try XCTUnwrap(clicks.last)))
        await fulfillment(of: [pressed], timeout: 3)
    }

    /// The identifiers of what can be pressed, in order.
    private static func clicks(_ node: Any) -> [String] {
        if let list = node as? [Any] { return list.flatMap(clicks) }
        guard let node = node as? [String: Any] else { return [] }
        let own = (node["identifier"] as? String).map { [$0] } ?? []
        return own + ["root", "content", "children"].compactMap { node[$0] }.flatMap(clicks)
    }

    /// The display keeps its own band and touchpad gestures; glasses without one send them to the app.
    func testBandGesturesReachTheAppOnlyWithoutADisplay() async throws {
        for display in [true, false] {
            let glasses = MockGlassesDevice(supportsDisplay: display)
            try await glasses.connect()
            let arrived = expectation(description: "Band select, display \(display)")
            arrived.isInverted = display
            let observer = Task {
                for await gesture in glasses.gestures where gesture == .select {
                    arrived.fulfill()
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            glasses.neuralBand(.select)
            await fulfillment(of: [arrived], timeout: display ? 1 : 3)
            observer.cancel()
            await glasses.disconnect()
        }
    }

    /// Back on the temple ends the display: only a screen that matters brings it back.
    func testAClosedDisplayStaysClosedForAnUpdate() async throws {
        let glasses = MockGlassesDevice()
        addTeardownBlock { await glasses.disconnect() }
        try await glasses.connect()
        let talk = GlassesScreen.Control("talk", "Talk")
        try await glasses.show(GlassesScreen(id: "home", controls: [talk]))
        glasses.display?.stop()
        for _ in 0..<50 where glasses.display?.state != .stopped { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(glasses.display?.state, .stopped)
        do {
            try await glasses.show(GlassesScreen(id: "home", controls: [talk], wakes: false))
            XCTFail("An update opened a display the wearer closed")
        } catch {
            XCTAssertEqual(error as? GlassesError, .displayClosed)
        }
        try await glasses.show(GlassesScreen(id: "ask", heading: "New question", controls: [talk]))
        XCTAssertEqual(glasses.display?.state, .started)
    }

    func testLinesStayPutAsWordsArrive() {
        let said = "tell inventory to run the full block for all three regions and check that every shelf is counted twice before the morning shift starts"
        var before: [String] = []
        for end in said.indices where said[end] == " " {
            let now = GlassesText.lines(String(said[..<end]))
            XCTAssertEqual(Array(now.prefix(max(0, before.count - 1))), Array(before.dropLast()))
            for line in now { XCTAssertLessThanOrEqual(GlassesText.width(line), GlassesScreen.Layout.text) }
            before = now
        }
        XCTAssertGreaterThan(before.count, 2)
    }

    func testPagesKeepEveryWord() {
        let reply = (1...40).map { "Sentence \($0) says something short about the shelves." }.joined(separator: " ")
        let paragraphs = [reply, "A last line.", reply]
        let pages = GlassesText.pages(paragraphs, height: 7 * 36)
        XCTAssertEqual(pages.flatMap { $0 }.joined(separator: " "), paragraphs.joined(separator: " "))
        for page in pages { XCTAssertLessThanOrEqual(page.reduce(-8) { $0 + 8 + 36 * Double(GlassesText.lines($1).count) }, 7 * 36) }
        XCTAssertEqual(GlassesText.pages([], height: 7 * 36), [])
        XCTAssertEqual(GlassesText.pages(["Done."], height: 7 * 36), [["Done."]])
    }

    func testLongWordsBreakAndNamesShorten() {
        let command = "rsync --delete /srv/warehouse/exports/2026/december/regional-stock-levels-final.csv backup:/srv/archive"
        let lines = GlassesText.lines(command, mark: "\\")
        for line in lines { XCTAssertLessThanOrEqual(GlassesText.width(line), GlassesScreen.Layout.text) }
        // Read as a shell does, it is the very same command.
        XCTAssertEqual(lines.joined(separator: "\n").replacingOccurrences(of: "\\\n", with: "").replacingOccurrences(of: "\n", with: " "), command)
        XCTAssertEqual(GlassesText.fitted("inventory", width: 300), "inventory")
        let short = GlassesText.fitted("customer-support-automation-europe", width: 300)
        XCTAssertTrue(short.hasPrefix("customer-support") && short.hasSuffix("…"), short)
        XCTAssertLessThanOrEqual(GlassesText.width(short), 300)
        // What the display's font draws them as: taken narrower, a shortened name wraps.
        XCTAssertGreaterThanOrEqual(GlassesText.width("…", .meta), 0.791 * 22)
        XCTAssertGreaterThanOrEqual(GlassesText.width("…", .heading), 0.855 * 40)
        XCTAssertGreaterThanOrEqual(GlassesText.width("—"), 28)
    }

    func testNoDisplay() async throws {
        let glasses = MockGlassesDevice(supportsDisplay: false)
        addTeardownBlock { await glasses.disconnect() }
        try await glasses.connect()
        do {
            try await glasses.show(GlassesScreen(id: "update", heading: "Ready", controls: []))
            XCTFail("Sent content to a device without a display")
        } catch {
            XCTAssertEqual(error as? GlassesError, .displayUnsupported)
        }
    }
}
