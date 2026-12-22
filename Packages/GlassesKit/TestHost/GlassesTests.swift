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
        try await glasses.show(GlassesCard(title: "Review", body: "Send photo?", options: ["Send", "Cancel"], image: jpeg))
        XCTAssertNotNil(glasses.displayPreview())
        let second = try await glasses.capturePhoto()
        XCTAssertEqual(UIImage(data: second)?.size, CGSize(width: 960, height: 640))
        try await glasses.show(GlassesCard(title: "Sent", body: "The lead received your photo."))
        let device = try XCTUnwrap(MockDeviceKit.shared.pairedDevices.first as? any MockGlasses)
        let moved = expectation(description: "Neural Band navigation")
        let navigation = Task {
            for await gesture in glasses.gestures where gesture == .right {
                moved.fulfill()
                break
            }
        }
        defer { navigation.cancel() }
        device.services.input.navRight(source: .neuralBand)
        await fulfillment(of: [moved], timeout: 3)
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

    func testNoDisplay() async throws {
        let glasses = MockGlassesDevice(supportsDisplay: false)
        addTeardownBlock { await glasses.disconnect() }
        try await glasses.connect()
        do {
            try await glasses.show(GlassesCard(title: "Update", body: "Ready"))
            XCTFail("Sent content to a device without a display")
        } catch {
            XCTAssertEqual(error as? GlassesError, .displayUnsupported)
        }
    }
}
