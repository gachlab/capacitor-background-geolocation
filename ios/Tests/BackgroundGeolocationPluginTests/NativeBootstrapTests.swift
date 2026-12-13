// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import XCTest
@testable import BackgroundGeolocationCore
@testable import BackgroundGeolocationPlugin

/// The native start-up that runs on a launch with no Capacitor bridge: the ObjC
/// hook, the run state that says whether to resume, and the store of geofence
/// events nobody was attached to hear.
final class NativeBootstrapTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "NativeBootstrapTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - The ObjC hook

    /// The loader finds the Swift side by runtime name. Renaming the class, or
    /// dropping `@objc(...)`, would turn the start-up into a silent no-op.
    func testTheBootstrapAnswersToTheNameTheLoaderCalls() {
        let cls: AnyClass? = NSClassFromString("GachlabBGBootstrap")
        XCTAssertNotNil(cls)
        XCTAssertTrue((cls as AnyObject).responds(to: NSSelectorFromString("start")))
    }

    /// The ObjC target is only useful if it ends up in the binary.
    func testTheLoaderIsLinked() {
        XCTAssertNotNil(NSClassFromString("GachlabBGBootstrapLoader"))
    }

    // MARK: - Pending geofence events

    func testStoredEventsComeBackOldestFirstAndOnlyOnce() {
        let store = PendingGeofenceEvents(defaults: defaults)
        store.append(GeofenceEventPayload.make(id: "a", action: "ENTER", location: nil))
        store.append(GeofenceEventPayload.make(id: "b", action: "EXIT", location: nil))

        let drained = store.drain()
        XCTAssertEqual(drained.map { $0["id"] as? String }, ["a", "b"])
        XCTAssertEqual(drained.map { $0["action"] as? String }, ["enter", "exit"])
        XCTAssertTrue(store.drain().isEmpty)
    }

    func testTheStoreKeepsOnlyTheNewestEvents() {
        let store = PendingGeofenceEvents(defaults: defaults)
        let total = PendingGeofenceEvents.maxEvents + 5
        for i in 0..<total {
            store.append(GeofenceEventPayload.make(id: "g\(i)", action: "enter", location: nil))
        }
        let ids = store.drain().compactMap { $0["id"] as? String }
        XCTAssertEqual(ids.count, PendingGeofenceEvents.maxEvents)
        XCTAssertEqual(ids.first, "g5")
        XCTAssertEqual(ids.last, "g\(total - 1)")
    }

    func testAStoredEventKeepsItsLocation() {
        let store = PendingGeofenceEvents(defaults: defaults)
        store.append(GeofenceEventPayload.make(id: "a", action: "dwell", location: location(lat: 1.5)))
        let loc = store.drain().first?["location"] as? [String: Any]
        XCTAssertEqual(loc?["latitude"] as? Double, 1.5)
    }

    /// A non-finite number is not JSON; the transition matters more than its fix.
    func testALocationThatIsNotJSONDoesNotLoseTheTransition() {
        let store = PendingGeofenceEvents(defaults: defaults)
        store.append(GeofenceEventPayload.make(id: "a", action: "enter", location: location(lat: .nan)))
        let drained = store.drain()
        XCTAssertEqual(drained.first?["id"] as? String, "a")
        XCTAssertNil(drained.first?["location"])
    }

    func testEventNames() {
        XCTAssertEqual(GeofenceEventPayload.eventName(for: "ENTER"), "geofenceEnter")
        XCTAssertEqual(GeofenceEventPayload.eventName(for: "exit"), "geofenceExit")
        XCTAssertEqual(GeofenceEventPayload.eventName(for: "DWELL"), "geofenceDwell")
    }

    // MARK: - The facade stores what no plugin can hear

    func testATransitionWithNoPluginAttachedIsStored() {
        let facade = makeFacade()
        GeofenceManager.shared.eventListener?(GeoEvent(geofenceId: "home", transition: .enter), nil)

        let drained = facade.drainPendingGeofenceEvents()
        XCTAssertEqual(drained.count, 1)
        XCTAssertEqual(drained.first?["id"] as? String, "home")
        XCTAssertEqual(drained.first?["action"] as? String, "enter")
    }

    func testATransitionWithAPluginAttachedIsNotStored() {
        let facade = makeFacade()
        let plugin = SilentLocationDelegate()
        facade.delegate = plugin
        GeofenceManager.shared.eventListener?(GeoEvent(geofenceId: "home", transition: .exit), nil)

        XCTAssertTrue(facade.drainPendingGeofenceEvents().isEmpty)
        withExtendedLifetime(plugin) {}
    }

    // MARK: - The plugin hands them to JavaScript

    /// What a background launch with no scene leaves behind must reach the app's
    /// listeners on the next load, even though they subscribe after it.
    func testLoadHandsStoredTransitionsOverRetained() {
        let facade = makeFacade()
        GeofenceManager.shared.eventListener?(GeoEvent(geofenceId: "home", transition: .exit), nil)

        let plugin = BackgroundGeolocationPlugin()
        plugin.handOverPendingGeofenceEvents(from: facade)

        let retained = plugin.retainedEventArguments?["geofenceExit"] as? NSArray
        XCTAssertEqual((retained?.firstObject as? [String: Any])?["id"] as? String, "home")
        XCTAssertTrue(facade.drainPendingGeofenceEvents().isEmpty,
                      "delivered events must not be delivered again")
    }

    /// Live transitions too: on a launch the event can beat the WebView's
    /// `addListener`, and a plain notify would drop it.
    func testALiveTransitionIsRetainedUntilSomeoneListens() {
        let plugin = BackgroundGeolocationPlugin()
        plugin.onGeofenceN(Notification(name: .BGGeofenceEnter, object: nil,
                                        userInfo: ["id": "office", "action": "ENTER"]))

        let retained = plugin.retainedEventArguments?["geofenceEnter"] as? NSArray
        XCTAssertEqual((retained?.firstObject as? [String: Any])?["id"] as? String, "office")
    }

    // MARK: - Resuming at launch

    // `start()` itself needs an app with the location background mode, which
    // the test host is not, so these pin the decision and the flag, not the GPS.

    func testNothingResumesWhenNoShiftWasRunning() throws {
        let facade = makeFacade()
        try facade.configure(config(stopOnTerminate: false))
        XCTAssertFalse(facade.shouldResumeAtLaunch())
    }

    /// The default: a shift the system killed stays stopped, as before.
    func testARunningShiftIsNotResumedWhenItShouldStopOnTerminate() throws {
        let facade = makeFacade()
        try facade.configure(config(stopOnTerminate: true))
        TrackingRunState(defaults: defaults).shouldRun = true
        XCTAssertFalse(facade.shouldResumeAtLaunch())
    }

    func testARunningShiftResumesWhenItShouldOutliveTheApp() throws {
        let facade = makeFacade()
        try facade.configure(config(stopOnTerminate: false))
        TrackingRunState(defaults: defaults).shouldRun = true
        XCTAssertTrue(facade.shouldResumeAtLaunch())
    }

    /// Ending the shift from a launch that never resumed it (nothing started in
    /// this process) must still keep every later launch from resuming it.
    func testStopEndsTheShiftEvenWhenThisProcessNeverStartedIt() throws {
        let facade = makeFacade()
        try facade.configure(config(stopOnTerminate: false))
        TrackingRunState(defaults: defaults).shouldRun = true

        try facade.stop()
        XCTAssertFalse(TrackingRunState(defaults: defaults).shouldRun)
        XCTAssertFalse(facade.shouldResumeAtLaunch())
    }

    // MARK: - Helpers

    private func makeFacade() -> BGFacade {
        BGFacade(runState: TrackingRunState(defaults: defaults),
                 pendingGeofenceEvents: PendingGeofenceEvents(defaults: defaults))
    }

    private func config(stopOnTerminate: Bool) -> BGConfig {
        let c = BGConfig()
        c.stopOnTerminate = stopOnTerminate
        return c
    }

    private func location(lat: Double) -> BGLocation {
        let l = BGLocation()
        l.latitude = lat
        l.longitude = 2
        l.time = Date(timeIntervalSince1970: 1_716_000_000)
        return l
    }
}

/// Stands in for the plugin: being attached is all that matters here.
private final class SilentLocationDelegate: LocationProviderDelegate {
    func onAuthorizationChanged(_ status: BGAuthorizationStatus) {}
    func onLocationChanged(_ location: BGLocation) {}
    func onStationaryChanged(_ location: BGLocation) {}
    func onLocationPause() {}
    func onLocationResume() {}
    func onActivityChanged(_ activity: BGActivity) {}
    func onAbortRequested() {}
    func onHttpAuthorization() {}
    func onError(_ error: Error) {}
}
