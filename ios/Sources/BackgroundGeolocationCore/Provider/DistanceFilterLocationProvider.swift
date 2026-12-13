// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import Foundation
import CoreLocation

public final class DistanceFilterLocationProvider: AbstractLocationProvider, CLLocationManagerDelegate {

    // MARK: - Own CLLocationManager

    private let locationManager = LocationManagerFactory.make()

    // MARK: - State

    private var isStarted = false
    private var isMoving = false
    private var isAcquiringStationaryLocation = false
    private var isAcquiringSpeed = false
    /// Where the device came to rest; monitored for exit by `stationaryMonitor`.
    private var stationaryArea: StationaryArea?
    private var stationarySince: Date?
    private var bestLocation: BGLocation?
    private var acquisitionStartTime: Date?
    private var scaledDistanceFilter: Double = 0
    private var operationMode: BGOperationalMode = .foreground
    private var lastAuthStatus: BGAuthorizationStatus?

    // MARK: - Lifecycle

    public override func onCreate() {
        Self.releaseLegacyStationaryRegion()
        Self.stationaryOwner = self
        Self.stationaryMonitor.prune(keeping: [])  // a fresh provider is not at rest yet
        runOnMain {
            self.locationManager.delegate = self
            self.locationManager.allowsBackgroundLocationUpdates = true
            self.locationManager.pausesLocationUpdatesAutomatically = false
        }
    }

    public override func onDestroy() {
        runOnMain {
            self.locationManager.stopUpdatingLocation()
            self.locationManager.stopMonitoringSignificantLocationChanges()
            self.removeStationaryRegion()
        }
    }

    public override func onStart() throws {
        runOnMain {
            self.locationManager.desiredAccuracy = self.config.decodedDesiredAccuracy()
            self.locationManager.activityType = self.config.decodedActivityType()
            if let showIndicator = self.config.showsBackgroundLocationIndicator {
                self.locationManager.showsBackgroundLocationIndicator = showIndicator
            }
            self.isAcquiringSpeed = true
            self.acquisitionStartTime = Date()
            self.bestLocation = nil
            self.locationManager.distanceFilter = kCLDistanceFilterNone
            self.locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.locationManager.startUpdatingLocation()
            self.isStarted = true
            self.delegate?.onLocationResume()
        }
    }

    public override func onStop() throws {
        runOnMain {
            self.locationManager.stopUpdatingLocation()
            self.removeStationaryRegion()
            self.locationManager.stopMonitoringSignificantLocationChanges()
            self.isStarted = false
            self.isMoving = false
            self.isAcquiringSpeed = false
            self.isAcquiringStationaryLocation = false
            self.bestLocation = nil
            self.delegate?.onLocationPause()
        }
    }

    public override func onSwitchMode(_ mode: BGOperationalMode) {
        operationMode = mode
        runOnMain {
            let saveBattery = self.config.saveBatteryOnBackground ?? false
            if mode == .foreground || !saveBattery {
                self.isAcquiringSpeed = true
                self.acquisitionStartTime = Date()
                self.bestLocation = nil
                self.removeStationaryRegion()
                self.locationManager.stopMonitoringSignificantLocationChanges()
                self.locationManager.distanceFilter = kCLDistanceFilterNone
                self.locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
                self.locationManager.startUpdatingLocation()
            } else {
                // background AND saveBatteryOnBackground
                self.isAcquiringStationaryLocation = true
                self.acquisitionStartTime = Date()
                self.bestLocation = nil
                let fallback = self.config.iosBackgroundFallback ?? "significantchanges"
                if fallback != "none" {
                    self.locationManager.startMonitoringSignificantLocationChanges()
                    NotificationCenter.default.post(
                        name: .BGFallbackActivated,
                        object: nil,
                        userInfo: ["strategy": fallback]
                    )
                }
                self.locationManager.distanceFilter = kCLDistanceFilterNone
                self.locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
                self.locationManager.startUpdatingLocation()
            }
        }
    }

    public override func onTerminate() {
        guard isStarted, !(config.stopOnTerminate ?? true) else { return }
        let fallback = config.iosBackgroundFallback ?? "significantchanges"
        guard fallback != "none" else { return }
        runOnMain {
            self.locationManager.startMonitoringSignificantLocationChanges()
            NotificationCenter.default.post(
                name: .BGFallbackActivated,
                object: nil,
                userInfo: ["strategy": fallback]
            )
        }
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for clLocation in locations {
            processLocation(clLocation)
        }
    }

    /// `CLMonitor` reported the device outside the stationary area: leave rest and
    /// re-acquire speed (what legacy `didExitRegion` used to trigger).
    private func onLeftStationaryArea() {
        guard stationaryArea != nil else { return }
        removeStationaryRegion()
        isAcquiringSpeed = true
        acquisitionStartTime = Date()
        bestLocation = nil
        runOnMain {
            self.locationManager.distanceFilter = kCLDistanceFilterNone
            self.locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.locationManager.startUpdatingLocation()
        }
    }

    public func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        handleAuthorizationChange(manager: manager)
    }

    @available(iOS 14.0, *)
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        handleAuthorizationChange(manager: manager)
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        delegate?.onError(error)
    }

    // MARK: - Location processing

    private func processLocation(_ clLocation: CLLocation) {
        // 1. Age filter: skip locations older than 30 seconds
        let age = Date().timeIntervalSince(clLocation.timestamp)
        guard age <= 30 else { return }

        // 2. Invalid accuracy
        guard clLocation.horizontalAccuracy >= 0 else { return }

        // 3. maxAcceptedAccuracy filter
        if let maxAcc = config.maxAcceptedAccuracy, clLocation.horizontalAccuracy > maxAcc {
            return
        }

        // 4. Mock location policy
        if config.mockLocationPolicy?.lowercased() == "drop" {
            if #available(iOS 15.0, *) {
                if clLocation.sourceInformation?.isSimulatedBySoftware == true {
                    return
                }
            }
        }

        // 5. Build BGLocation
        var bgLoc = BGLocation.from(clLocation: clLocation)
        bgLoc.provider = "gps"
        bgLoc.locationProvider = BGLocationProvider.distanceFilter.rawValue

        // 6. Acquisition modes
        if isAcquiringStationaryLocation || isAcquiringSpeed {
            let isBetter = bgLoc.isBetter(than: bestLocation) || bestLocation == nil
            if isBetter {
                bestLocation = bgLoc
            }

            let desiredAcc = config.desiredAccuracy ?? 100
            let timedOut: Bool
            if let start = acquisitionStartTime {
                timedOut = Date().timeIntervalSince(start) >= 15
            } else {
                timedOut = false
            }

            let accuracyMet = clLocation.horizontalAccuracy <= desiredAcc

            if accuracyMet || timedOut {
                let finalLocation = bestLocation ?? bgLoc

                if isAcquiringStationaryLocation {
                    isAcquiringStationaryLocation = false
                    isMoving = false
                    stationarySince = Date()
                    runOnMain { [weak self] in
                        guard let self = self else { return }
                        self.locationManager.stopUpdatingLocation()
                        self.startMonitoringStationary(at: finalLocation)
                    }
                    delegate?.onStationaryChanged(finalLocation)
                } else if isAcquiringSpeed {
                    isAcquiringSpeed = false
                    isMoving = true
                    let speed = max(clLocation.speed, 0)
                    scaledDistanceFilter = calculateDistanceFilter(speedMps: speed)
                    runOnMain { [weak self] in
                        guard let self = self else { return }
                        self.locationManager.distanceFilter = self.scaledDistanceFilter
                        self.locationManager.desiredAccuracy = self.config.decodedDesiredAccuracy()
                        self.locationManager.startUpdatingLocation()
                    }
                    delegate?.onLocationResume()
                }
            }
            return
        }

        // 7. Normal moving mode
        if isMoving {
            let speed = max(clLocation.speed, 0)
            let newDistanceFilter = calculateDistanceFilter(speedMps: speed)
            if abs(newDistanceFilter - scaledDistanceFilter) > 10 {
                scaledDistanceFilter = newDistanceFilter
                runOnMain { [weak self] in
                    guard let self = self else { return }
                    self.locationManager.distanceFilter = self.scaledDistanceFilter
                    self.locationManager.startUpdatingLocation()
                }
            }

            // Check if moved beyond stationary region
            if let area = stationaryArea {
                let regionCenter = BGLocation()
                regionCenter.latitude = area.latitude
                regionCenter.longitude = area.longitude
                if bgLoc.isBeyond(regionCenter, radius: area.radius) {
                    removeStationaryRegion()
                    isAcquiringStationaryLocation = true
                    acquisitionStartTime = Date()
                    bestLocation = nil
                }
            }

            delegate?.onLocationChanged(bgLoc)
        }
    }

    // MARK: - Stationary area (CLMonitor)

    private struct StationaryArea {
        let latitude: Double
        let longitude: Double
        let radius: Double
    }

    private static let stationaryId = "BGStationaryRegion"

    /// One `CLMonitor` per name may exist at a time, while providers can be rebuilt,
    /// so the monitor is process-wide and delivers to the provider that owns it now.
    private static weak var stationaryOwner: DistanceFilterLocationProvider?
    private static let stationaryMonitor = CLMonitorGeofenceBackend(
        name: "gachlabStationary",  // CLMonitor throws on a non-alphanumeric name
        onState: { id, inside in
            guard id == stationaryId, !inside else { return }
            stationaryOwner?.onLeftStationaryArea()
        },
        onError: { id, message in
            // Without the exit trigger, rest is still left by the `isBeyond` check on
            // significant-change fixes; report it, don't fail tracking.
            NSLog("[BackgroundGeolocation] stationary area not monitored (%@): %@", id, message)
        }
    )

    private func startMonitoringStationary(at location: BGLocation) {
        guard let lat = location.latitude, let lon = location.longitude else { return }
        let radius = config.stationaryRadius ?? 50
        stationaryArea = StationaryArea(latitude: lat, longitude: lon, radius: radius)
        Self.stationaryOwner = self
        // Added where the device stands: assume inside, so only the move out reports.
        Self.stationaryMonitor.add(
            id: Self.stationaryId, latitude: lat, longitude: lon, radius: radius, assumingInside: true
        )
    }

    private func removeStationaryRegion() {
        if stationaryArea != nil {
            Self.stationaryMonitor.remove(ids: [Self.stationaryId])
            stationaryArea = nil
        }
        stationarySince = nil
    }

    /// One-time cleanup, not a monitoring path: plugin versions before `CLMonitor`
    /// registered the stationary area as a legacy region, which iOS keeps across app
    /// updates (holding a slot and waking the app). Stop it.
    private static func releaseLegacyStationaryRegion() {
        let manager = LocationManagerFactory.make()
        manager.monitoredRegions
            .filter { $0.identifier == stationaryId }
            .forEach { manager.stopMonitoring(for: $0) }
    }

    // MARK: - Distance filter calculation

    private func calculateDistanceFilter(speedMps: Double) -> Double {
        let speedKmh = speedMps * 3.6
        if speedKmh >= 100 {
            return config.distanceFilter ?? 500
        }
        let rounded = 5.0 * floor(abs(speedMps) / 5.0 + 0.5)
        let result = rounded * rounded + (config.distanceFilter ?? 500)
        return min(result, 1000)
    }

    // MARK: - Authorization

    private func handleAuthorizationChange(manager: CLLocationManager) {
        let status: CLAuthorizationStatus
        if #available(iOS 14.0, *) {
            status = manager.authorizationStatus
        } else {
            status = CLLocationManager.authorizationStatus()
        }

        let bgStatus: BGAuthorizationStatus
        switch status {
        case .authorizedAlways:
            bgStatus = .always
        case .authorizedWhenInUse:
            bgStatus = .foreground
        case .denied, .restricted:
            bgStatus = .denied
        case .notDetermined:
            bgStatus = .notDetermined
        @unknown default:
            bgStatus = .notDetermined
        }

        guard bgStatus != lastAuthStatus else { return }
        lastAuthStatus = bgStatus
        delegate?.onAuthorizationChanged(bgStatus)
    }
}
