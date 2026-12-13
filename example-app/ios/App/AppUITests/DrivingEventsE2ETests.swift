// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import XCTest
import CoreLocation

// End-to-end driving-events tests for iOS Simulator.
//
// GPS injection is done EXTERNALLY by e2e-ios-driving-events.sh via
// `xcrun simctl location set` running in the host shell process (not here).
// This test only handles UI interaction (Configure, Start) and event verification.
//
// The shell script must be started BEFORE this test runs. It continuously
// injects a moving GPS fix every 500 ms so that by the time the plugin is
// started, speed is already non-zero and driving events fire within seconds.

final class DrivingEventsE2ETests: XCTestCase {

    private let app = XCUIApplication()

    // SpringBoard — used to dismiss system permission dialogs directly.
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        continueAfterFailure = false
        // Wipe persisted geofences before launch so each test starts clean — otherwise a
        // prior run's geofences reload from UserDefaults and saturate the 19-region cap,
        // crowding out this test's geofence (AppDelegate honours this arg).
        app.launchArguments = ["-uitest-reset-geofences"]
        app.launch()

        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow", "OK", "Continue"] {
                let btn = alert.buttons[label]
                if btn.exists { btn.tap(); return true }
            }
            return false
        }
        let webView = app.webViews.firstMatch
        XCTAssert(webView.waitForExistence(timeout: 20), "WebView did not load in 20 s")
    }

    // Dismiss any system alert (location / notification / etc.) visible in SpringBoard.
    private func dismissSystemAlerts() {
        for label in ["Allow While Using App", "Allow Once", "Allow", "OK", "Continue", "Don't Allow"] {
            let btn = springboard.buttons[label]
            if btn.exists { btn.tap(); return }
        }
        // Trigger interruption monitor as a fallback
        app.tap()
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    // MARK: - Tests

    func testSpeedingEventFires() throws {
        tapConfigure()
        tapStart()
        // GPS is injected by the external shell script; `xcrun simctl location set` is
        // slow and unreliable on CI runners (3-4 s/fix, occasional stalls), so the
        // injected fixes can take a while to start landing. Allow a generous window —
        // this is pure test tolerance, not a product timing constraint.
        XCTAssert(waitForEvent("event:speeding", timeout: 90), "speeding event not fired within 90 s")
    }

    func testPossibleCrashEventFires() throws {
        tapConfigure()
        tapStart()
        // possibleCrash needs a full decel cycle (high-speed → near-stop → confirm),
        // which the injector reaches once per ~cycle. On a slow CI runner a single
        // cycle can eat most of the budget, leaving one fragile attempt, and simctl
        // injection can stall for tens of seconds. Allow 180 s so several decel cycles
        // land — pure test tolerance, not a product timing constraint.
        XCTAssert(waitForEvent("event:possibleCrash", timeout: 180), "possibleCrash event not fired within 180 s")
    }

    // MARK: - Geofencing (#20)
    //
    // The external script injects a STATIONARY fix at the geofence center
    // (37.3349, -122.009 — matches GF_CENTER in www/main.js), so the device is
    // already inside the region when it registers.

    // Initial ENTER (GMS INITIAL_TRIGGER_ENTER parity): registering a geofence the
    // device is already inside must deliver an ENTER (CLMonitor reports .satisfied;
    // legacy monitoring synthesises it from requestState(.inside)).
    // The 4 s loiteringDelay then fires a foreground DWELL via the Timer fast-path.
    func testGeofenceInitialEnterAndDwell() throws {
        tapConfigure()
        tapStart()
        clearGeofences()
        tapGeofenceButton("GF: enter-here")
        // Called outside XCTAssert: it would catch the XCTSkip as a failure.
        let entered = try waitForEnterOrSkipIfUnsupported(timeout: 30)
        XCTAssert(entered, "initial ENTER (already-inside) not synthesised")
        XCTAssert(waitForEvent("event:geofenceDwell", timeout: 30),
                  "DWELL not fired after loiteringDelay")
        clearGeofences()
    }

    // Region cap: iOS allows 19 user geofences (20 app-wide − 1 stationary). Registering
    // 21 must surface a geofence `error` (code 1005) for the overflow instead of failing
    // silently.
    func testGeofenceLimitEmitsError() throws {
        tapConfigure()
        tapStart()
        clearGeofences()
        tapGeofenceButton("GF: 21 geofences")
        // Match the cap's own message: a platform that rejects every geofence also
        // emits geofenceError, which must not count as the cap working.
        XCTAssert(waitForEvent("limit reached", timeout: 30),
                  "geofence limit (>19) did not surface a geofenceError")
        clearGeofences()
    }

    // Suspension-resilient DWELL: after ENTER, background the app; the per-region Timer
    // may be suspended, but evaluateDwell driven by incoming fixes still fires DWELL.
    // On return to foreground the WebView log shows it.
    func testGeofenceDwellSurvivesBackground() throws {
        tapConfigure()
        tapStart()
        clearGeofences()
        tapGeofenceButton("GF: enter-here")
        let entered = try waitForEnterOrSkipIfUnsupported(timeout: 30)
        XCTAssert(entered, "ENTER not fired before backgrounding")
        // Background before the 4 s Timer would fire, then let injected fixes drive dwell.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 8)
        app.activate()
        XCTAssert(waitForEvent("event:geofenceDwell", timeout: 30),
                  "DWELL did not survive the background transition")
        clearGeofences()
    }

    // The case the native start-up exists for (Capacitor 9). With the SwiftUI
    // template the plugin loads only once the bridge view appears, so a
    // transition that happens while the app is not running reached nothing: the
    // CLMonitor was rebuilt too late, and its event went out before JavaScript
    // subscribed. Now the monitor is rebuilt at launch, the event is stored, and
    // it is handed over (retained) once the plugin loads.
    //
    // Run on its own, with the script's GPS loop stopped: it drives the location
    // itself, and the loop would put the device back inside the region.
    func testGeofenceExitWhileTerminatedReachesJavaScriptOnNextLaunch() throws {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 37.3349, longitude: -122.009))
        tapConfigure()
        tapStart()
        clearGeofences()
        tapGeofenceButton("GF: enter-here")
        let entered = try waitForEnterOrSkipIfUnsupported(timeout: 30)
        XCTAssert(entered, "ENTER not fired before terminating")

        app.terminate()
        // ~7 km north: well outside the 200 m region.
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 37.40, longitude: -122.009))
        Thread.sleep(forTimeInterval: 15)

        // No reset argument: it would wipe the stored geofences before the
        // monitor is rebuilt, which is exactly what must survive here.
        app.launchArguments = []
        app.activate()
        XCTAssert(app.webViews.firstMatch.waitForExistence(timeout: 20), "WebView did not load after relaunch")
        XCTAssert(waitForEvent("event:geofenceExit", timeout: 30),
                  "EXIT that happened while terminated never reached JavaScript")
        clearGeofences()
    }

    // MARK: - Geofence helpers

    /// Waits for the ENTER of "GF: enter-here". If the platform instead reports that it
    /// cannot monitor circular geofences at all — the iOS 27 simulator does: CLMonitor
    /// flags `conditionUnsupported`, legacy monitoring fails with "unsupported fence
    /// type" — the plugin surfaces it as a geofenceError and the test is skipped, since
    /// no ENTER/DWELL can ever arrive there.
    private func waitForEnterOrSkipIfUnsupported(timeout: TimeInterval) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if waitForEvent("event:geofenceEnter", timeout: 1) { return true }
            if waitForEvent("condition unsupported", timeout: 1) {
                throw XCTSkip("This platform does not support circular geofence monitoring (conditionUnsupported)")
            }
        }
        return false
    }

    private func tapGeofenceButton(_ label: String) {
        tapWebButton(label, timeout: 10)
    }

    private func clearGeofences() {
        let webView = app.webViews.firstMatch
        guard webView.buttons["GF: clear"].waitForExistence(timeout: 5) else { return }
        tapWebButton("GF: clear", timeout: 5)
    }

    /// Taps a WebView button robustly. The geofence buttons sit below the fold, and an
    /// off-screen WKWebView element taps at a clamped coordinate that lands on a neighbouring
    /// button (e.g. "GF: enter-here" hitting the adjacent "GF: 21 geofences"). Scroll it into
    /// the viewport until it is hittable, then tap the element's own centre.
    private func tapWebButton(_ label: String, timeout: TimeInterval) {
        let webView = app.webViews.firstMatch
        let btn = webView.buttons[label]
        XCTAssert(btn.waitForExistence(timeout: timeout), "WebView button '\(label)' not found")
        // Scroll it into the viewport if it's below the fold — an off-screen element taps at
        // a clamped/scrolled coordinate that can miss. The geofence buttons are block-level
        // full-width rows (see .gf-row in index.html) so there is no horizontal neighbour to
        // hit by mistake once the correct row is on screen.
        var attempts = 0
        while !btn.isHittable && attempts < 6 {
            webView.swipeUp()
            attempts += 1
        }
        btn.tap()
        sleep(1)
    }

    // MARK: - Helpers

    private func tapConfigure() {
        let webView = app.webViews.firstMatch
        let btn = webView.buttons["Configure"]
        XCTAssert(btn.waitForExistence(timeout: 30), "Configure button not found in WebView")
        btn.tap()
        sleep(1)
        dismissSystemAlerts()
        sleep(1)
    }

    private func tapStart() {
        let webView = app.webViews.firstMatch
        let btn = webView.buttons["Start"]
        XCTAssert(btn.waitForExistence(timeout: 5), "Start button not found")
        btn.tap()
        sleep(1)
        dismissSystemAlerts()
        sleep(1)
        dismissSystemAlerts()
        sleep(2)

        // Verify service actually started — the 'start' event sets service-status to "running"
        // Newer WebKit exposes the inline "Status: <span>" line as one static
        // text, so accept the whole line as well as the bare span value.
        let statusPred = NSPredicate(format: "label == 'running' OR label CONTAINS 'Status: running'")
        let statusEl = webView.staticTexts.matching(statusPred).firstMatch
        if !statusEl.waitForExistence(timeout: 15) {
            // Dump accessibility tree to diagnose
            print("=== service-status 'running' not found; WebView texts ===")
            webView.staticTexts.allElementsBoundByIndex.forEach { print("  '\($0.label)'") }
            XCTFail("Service did not start within 15 s (service-status never 'running')")
        }
    }

    private func waitForEvent(_ label: String, timeout: TimeInterval) -> Bool {
        // Check the last-event span (updated with each event name, e.g. "event:speeding")
        // and also the full log div as a fallback.
        let webView = app.webViews.firstMatch
        let exactPred = NSPredicate(format: "label == %@", label)
        let containsPred = NSPredicate(format: "label CONTAINS %@", label)
        let lastEvent = webView.staticTexts.matching(exactPred).firstMatch
        let logText   = webView.staticTexts.matching(containsPred).firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if lastEvent.exists || logText.exists { return true }
            Thread.sleep(forTimeInterval: 1)
        }
        return false
    }
}
