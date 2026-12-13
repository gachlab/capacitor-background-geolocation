// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import XCTest
import CoreLocation
@testable import BackgroundGeolocationCore

/// How a `CLMonitor` condition state becomes a geofence transition. `.satisfied` for a
/// condition added with `assuming: .unsatisfied` is what yields the initial ENTER.
@available(iOS 17.0, *)
final class CLMonitorGeofenceBackendTests: XCTestCase {

    func testSatisfiedMeansInside() {
        XCTAssertEqual(CLMonitorGeofenceBackend.inside(for: .satisfied), true)
    }

    func testUnsatisfiedMeansOutside() {
        XCTAssertEqual(CLMonitorGeofenceBackend.inside(for: .unsatisfied), false)
    }

    /// Neither tells us where the device is, so neither may emit ENTER or EXIT.
    func testUnknownAndUnmonitoredAreNotTransitions() {
        XCTAssertNil(CLMonitorGeofenceBackend.inside(for: .unknown))
        if #available(iOS 17.2, *) {
            XCTAssertNil(CLMonitorGeofenceBackend.inside(for: .unmonitored))
        }
    }
}
