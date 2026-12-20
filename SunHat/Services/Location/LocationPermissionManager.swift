//
//  LocationPermissionManager.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/20/25.
//

import Foundation
import CoreLocation
import SwiftUI
import Combine
import os

@MainActor
final class LocationPermissionManager: NSObject, ObservableObject {
    static let shared = LocationPermissionManager()
    static let weatherReminderAccuracyPurposeKey = "WeatherReminderAccuracy"
    
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var currentLocation: CLLocation?
    /// Persisted across launches (see `didSet` below), without this, any consumer
    /// that reads `manualLocation` directly (e.g. `LocationPermissionManagerAdapter`,
    /// used by `WeatherViewModel`) silently lost a user's manual-location choice on
    /// every fresh app launch, even though `UserPreferences.manualLocationLatitude/
    /// Longitude` (read separately by `DashboardViewModel`) survived correctly.
    @Published var manualLocation: ManualLocationData? {
        didSet { persistManualLocation() }
    }
    @Published var showPermissionDeniedAlert = false
    @Published var isLocationServicesEnabled = true
    @Published var locationError: LocationError?

    private let locationManager = CLLocationManager()
    private let logger = Logger(subsystem: "org.wesley.sunhat", category: "LocationPermissionManager")
    private var permissionCompletionHandlers: [(Bool) -> Void] = []
    private let defaults: UserDefaults
    private static let manualLocationDefaultsKey = "LocationPermissionManager.manualLocation"

    // Location accuracy and timeout settings
    private let desiredAccuracy = kCLLocationAccuracyHundredMeters
    private let locationTimeout: TimeInterval = 15.0
    private var locationTimer: Timer?

    convenience override init() {
        self.init(userDefaults: .standard)
    }

    /// Test seam for verifying manual-location persistence without touching the
    /// real `UserDefaults.standard` (see `LocationPermissionManagerTests`).
    init(userDefaults: UserDefaults) {
        self.defaults = userDefaults
        super.init()
        manualLocation = Self.restoreManualLocation(from: userDefaults)
        setupLocationManager()
    }

    private static func restoreManualLocation(from defaults: UserDefaults) -> ManualLocationData? {
        guard let data = defaults.data(forKey: manualLocationDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(ManualLocationData.self, from: data)
    }

    private func persistManualLocation() {
        guard let manualLocation else {
            defaults.removeObject(forKey: Self.manualLocationDefaultsKey)
            return
        }
        guard let data = try? JSONEncoder().encode(manualLocation) else { return }
        defaults.set(data, forKey: Self.manualLocationDefaultsKey)
    }

    /// Removes location data owned by this service from memory and persistence.
    /// Keep this as the single deletion boundary so privacy reset flows cannot
    /// overlook newly persisted location state.
    func clearStoredLocationData() {
        locationManager.stopUpdatingLocation()
        locationTimer?.invalidate()
        locationTimer = nil
        currentLocation = nil
        manualLocation = nil
        locationError = nil
        LocationDisplayFormatter.clearCachedNames()
    }
    
    // MARK: - Setup
    
    private func setupLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = desiredAccuracy
        authorizationStatus = locationManager.authorizationStatus
        
        // Check location services status asynchronously to avoid main thread warning
        Task {
            await checkLocationServicesStatusAsync()
        }
        
        logger.info("Location manager initialized with status: \(self.authorizationStatus.description)")
    }
    
    private func checkLocationServicesStatusAsync() async {
        let servicesEnabled = await Task.detached {
            CLLocationManager.locationServicesEnabled()
        }.value
        
        await MainActor.run {
            isLocationServicesEnabled = servicesEnabled
            
            if !servicesEnabled {
                locationError = .locationServicesDisabled
                logger.warning("Location services are disabled system-wide")
            }
        }
    }
    
    // MARK: - Permission Request

    func requestLocationPermission(completion: @escaping (Bool) -> Void) {
        permissionCompletionHandlers.append(completion)
        guard isLocationServicesEnabled else {
            locationError = .locationServicesDisabled
            showPermissionDeniedAlert = true
            completePermissionRequest(false)
            return
        }


        switch authorizationStatus {
        case .notDetermined:
            logger.info("Requesting location permission for the first time")
            locationManager.requestWhenInUseAuthorization()

        case .denied, .restricted:
            logger.warning("Location permission denied or restricted")
            locationError = .permissionDenied
            showPermissionDeniedAlert = true
            completePermissionRequest(false)

        case .authorizedWhenInUse, .authorizedAlways:
            logger.info("Location permission already granted")
            requestFullAccuracyIfNeeded()
            getCurrentLocation()
            completePermissionRequest(true)

        @unknown default:
            logger.error("Unknown location authorization status")
            locationError = .unknown
            completePermissionRequest(false)
        }
    }

    private func completePermissionRequest(_ granted: Bool) {
        let completions = permissionCompletionHandlers
        permissionCompletionHandlers.removeAll()
        for completion in completions { completion(granted) }
    }

    // MARK: - iOS 26+ Temporary Location Permission

    @available(iOS 26, *)
    func requestTemporaryLocationPermission(
        purposeKey: String,
        completion: @escaping (Bool) -> Void
    ) {
        permissionCompletionHandlers.append(completion)
        guard isLocationServicesEnabled else {
            locationError = .locationServicesDisabled
            showPermissionDeniedAlert = true
            completePermissionRequest(false)
            return
        }


        switch authorizationStatus {
        case .notDetermined, .authorizedWhenInUse, .authorizedAlways:
            logger.info("Requesting temporary location permission for purpose: \(purposeKey)")
            locationManager.requestTemporaryFullAccuracyAuthorization(
                withPurposeKey: purposeKey
            )

        case .denied, .restricted:
            logger.warning("Location permission denied or restricted")
            locationError = .permissionDenied
            showPermissionDeniedAlert = true
            completePermissionRequest(false)

        @unknown default:
            logger.error("Unknown location authorization status")
            locationError = .unknown
            completePermissionRequest(false)
        }
    }
    
    // MARK: - Location Fetching
    
    func getCurrentLocation() {
        guard authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else {
            logger.warning("Attempted to get location without proper authorization")
            return
        }
        
        guard isLocationServicesEnabled else {
            locationError = .locationServicesDisabled
            return
        }
        
        guard locationTimer == nil else { return }
        locationError = nil
        logger.info("Starting location update")
        locationManager.startUpdatingLocation()
        
        // Set timeout for location request
        locationTimer = Timer.scheduledTimer(withTimeInterval: locationTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleLocationTimeout()
            }
        }
    }
    
    var freshCurrentLocation: CLLocation? {
        guard isLocationServicesEnabled,
              authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways,
              let location = currentLocation,
              location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate),
              abs(location.timestamp.timeIntervalSinceNow) <= 300 else { return nil }
        return location
    }

    func resolveCurrentLocation(maxAttempts: Int = 60) async -> CLLocation? {
        guard !Task.isCancelled, isLocationServicesEnabled else { return nil }
        if let location = freshCurrentLocation { return location }
        if authorizationStatus == .notDetermined {
            requestLocationPermission { _ in }
            // The system prompt belongs to the user; only GPS acquisition times out.
            for await status in $authorizationStatus.values {
                guard !Task.isCancelled else { return nil }
                if status != .notDetermined { break }
            }
        }
        guard !Task.isCancelled,
              authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else { return nil }
        getCurrentLocation()
        for _ in 0..<maxAttempts {
            guard !Task.isCancelled else { return nil }
            if let location = freshCurrentLocation { return location }
            if authorizationStatus == .denied || authorizationStatus == .restricted || !isLocationServicesEnabled {
                return nil
            }
            if locationError == .timeout { return nil }
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return nil }
        }
        return nil
    }

    private func handleLocationTimeout() {
        guard locationTimer != nil else { return }
        logger.warning("Location request timed out")
        locationManager.stopUpdatingLocation()
        locationError = .timeout
        
        locationTimer?.invalidate()
        locationTimer = nil
    }
    
    // MARK: - Manual Location
    
    func setManualLocation(_ location: ManualLocationData) {
        manualLocation = location
        currentLocation = CLLocation(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        
        logger.info("Manual location set: \(location.name)")
    }

    func clearManualLocation() {
        guard let manual = manualLocation else { return }
        manualLocation = nil
        // setManualLocation stores the city as currentLocation, which would pass as a fresh GPS fix.
        if let current = currentLocation,
           current.coordinate.latitude == manual.coordinate.latitude,
           current.coordinate.longitude == manual.coordinate.longitude {
            currentLocation = nil
        }
        logger.info("Manual location cleared")
    }
    
    // MARK: - Utility Methods
    
    func openAppSettings() {
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else {
            logger.error("Could not create settings URL")
            return
        }
        
        logger.info("Opening app settings")
        Task { @MainActor in
            UIApplication.shared.open(settingsURL)
        }
    }
    
    func hasValidLocation() -> Bool {
        return freshCurrentLocation != nil || manualLocation != nil
    }

    private func requestFullAccuracyIfNeeded() {
        guard locationManager.accuracyAuthorization == .reducedAccuracy else {
            return
        }

        logger.info("Requesting temporary full accuracy for weather reminders")
        locationManager.requestTemporaryFullAccuracyAuthorization(
            withPurposeKey: Self.weatherReminderAccuracyPurposeKey
        )
    }
    
    func getDisplayLocation() -> String {
        if let manual = manualLocation {
            return LocationDisplayFormatter.privacyPreservingName(from: manual.displayName)
        } else if let current = currentLocation {
            logger.debug("Current location available for broad display: \(current.coordinate.latitude, privacy: .private), \(current.coordinate.longitude, privacy: .private)")
            return String(localized: "Current Location", comment: "Displayed in place of an exact location when using GPS")
        } else {
            return String(localized: "No Location Set", comment: "Displayed when the user has neither GPS nor a manual location configured")
        }
    }

    // MARK: - Privacy Information

    func getPrivacyExplanation() -> String {
        return String(localized: """
        SunHat uses your location to:
        • Provide accurate weather data for your area
        • Send timely reminders based on local conditions
        • Ensure weather triggers work for your specific location

        Your location data:
        • Stays on your device
        • Is only used for weather updates
        • Is sent only to enabled weather providers to fetch forecasts
        • Can be changed to manual entry at any time
        """, comment: "Multi-paragraph explanation of location data usage shown in a privacy info sheet; keep the bullet ('•') formatting")
    }
}

// MARK: - CLLocationManagerDelegate

extension LocationPermissionManager: CLLocationManagerDelegate {
    
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Capture the status immediately in the nonisolated context
        // to avoid sending manager across actor boundaries
        let capturedStatus = manager.authorizationStatus

        Task { @MainActor [capturedStatus] in
            logger.info("Location authorization changed to: \(capturedStatus.description)")

            authorizationStatus = capturedStatus
            
            // Check location services status whenever authorization changes
            await checkLocationServicesStatusAsync()

            switch capturedStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                locationError = nil
                requestFullAccuracyIfNeeded()
                getCurrentLocation()
                completePermissionRequest(true)
                
            case .denied, .restricted:
                currentLocation = nil
                locationManager.stopUpdatingLocation()
                locationTimer?.invalidate()
                locationTimer = nil
                locationError = .permissionDenied
                showPermissionDeniedAlert = true
                completePermissionRequest(false)
                
            case .notDetermined:
                // Still waiting for user decision
                break
                
            @unknown default:
                locationError = .unknown
                completePermissionRequest(false)
            }
            
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last,
                  authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else { return }
            
            logger.info("Location updated: \(location.coordinate.latitude, privacy: .private), \(location.coordinate.longitude, privacy: .private)")
            
            // Validate location accuracy
            if location.horizontalAccuracy < 0 {
                logger.warning("Invalid location accuracy: \(location.horizontalAccuracy)")
                locationError = .inaccurateLocation
                return
            }
            
            // Check if location is too old (more than 5 minutes)
            if abs(location.timestamp.timeIntervalSinceNow) > 300 {
                logger.warning("Location timestamp is too old: \(location.timestamp)")
                locationError = .staleLocation
                return
            }

            // Stop location updates and timer
            locationManager.stopUpdatingLocation()
            locationTimer?.invalidate()
            locationTimer = nil
            
            currentLocation = location
            locationError = nil
            
            logger.info("Successfully obtained current location with accuracy: \(location.horizontalAccuracy)m")
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            logger.error("Location manager failed with error: \(error.localizedDescription)")
            
            locationManager.stopUpdatingLocation()
            locationTimer?.invalidate()
            locationTimer = nil
            
            if let clError = error as? CLError {
                switch clError.code {
                case .denied:
                    locationError = .permissionDenied
                    showPermissionDeniedAlert = true
                case .network:
                    locationError = .networkError
                case .locationUnknown:
                    locationError = .locationUnavailable
                default:
                    locationError = .unknown
                }
            } else {
                locationError = .unknown
            }
        }
    }
}

// MARK: - Location Error Types

enum LocationError: LocalizedError, Sendable {
    case permissionDenied
    case locationServicesDisabled
    case networkError
    case timeout
    case inaccurateLocation
    case staleLocation
    case locationUnavailable
    case unknown
    
    nonisolated var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return String(localized: "Location permission denied", comment: "Location error title")
        case .locationServicesDisabled:
            return String(localized: "Location services are disabled", comment: "Location error title")
        case .networkError:
            return String(localized: "Network error while getting location", comment: "Location error title")
        case .timeout:
            return String(localized: "Location request timed out", comment: "Location error title")
        case .inaccurateLocation:
            return String(localized: "Location accuracy is too low", comment: "Location error title")
        case .staleLocation:
            return String(localized: "Location data is too old", comment: "Location error title")
        case .locationUnavailable:
            return String(localized: "Current location is unavailable", comment: "Location error title")
        case .unknown:
            return String(localized: "Unknown location error", comment: "Location error title fallback")
        }
    }

    nonisolated var failureReason: String? {
        switch self {
        case .permissionDenied:
            return String(localized: "The app does not have permission to access your location", comment: "Location error failure reason")
        case .locationServicesDisabled:
            return String(localized: "Location services are turned off in device settings", comment: "Location error failure reason")
        case .networkError:
            return String(localized: "Unable to connect to location services", comment: "Location error failure reason")
        case .timeout:
            return String(localized: "Location request took too long to complete", comment: "Location error failure reason")
        case .inaccurateLocation:
            return String(localized: "The GPS signal is too weak for accurate positioning", comment: "Location error failure reason")
        case .staleLocation:
            return String(localized: "The last known location is too old to be useful", comment: "Location error failure reason")
        case .locationUnavailable:
            return String(localized: "Your current location cannot be determined", comment: "Location error failure reason")
        case .unknown:
            return String(localized: "An unexpected error occurred", comment: "Location error failure reason fallback")
        }
    }

    nonisolated var recoverySuggestion: String? {
        switch self {
        case .permissionDenied:
            return String(localized: "Go to Settings > Privacy & Security > Location Services to enable location access", comment: "Location error recovery suggestion; \">\" separates iOS Settings menu levels and should stay as-is")
        case .locationServicesDisabled:
            return String(localized: "Enable Location Services in Settings > Privacy & Security > Location Services", comment: "Location error recovery suggestion; \">\" separates iOS Settings menu levels and should stay as-is")
        case .networkError:
            return String(localized: "Check your internet connection and try again", comment: "Location error recovery suggestion")
        case .timeout:
            return String(localized: "Try moving to an area with better GPS reception", comment: "Location error recovery suggestion")
        case .inaccurateLocation:
            return String(localized: "Move to an open area away from buildings and try again", comment: "Location error recovery suggestion")
        case .staleLocation:
            return String(localized: "Try getting your location again", comment: "Location error recovery suggestion")
        case .locationUnavailable:
            return String(localized: "Try entering your city manually instead", comment: "Location error recovery suggestion")
        case .unknown:
            return String(localized: "Try again or enter your city manually", comment: "Location error recovery suggestion fallback")
        }
    }
}

// MARK: - Manual Location Data

struct ManualLocationData: Sendable, Identifiable {
    let id: UUID
    let name: String
    private let codableCoordinate: CodableCoordinate
    let country: String?
    let administrativeArea: String? // State/Province
    
    init(name: String, coordinate: CLLocationCoordinate2D, country: String? = nil, administrativeArea: String? = nil) {
        self.id = UUID()
        self.name = name
        self.codableCoordinate = CodableCoordinate(coordinate)
        self.country = country
        self.administrativeArea = administrativeArea
    }

    nonisolated var coordinate: CLLocationCoordinate2D {
        codableCoordinate.clCoordinate
    }
    
    nonisolated var displayName: String {
        var components = [name]
        if let admin = administrativeArea {
            components.append(admin)
        }
        if let country = country {
            components.append(country)
        }
        return components.joined(separator: ", ")
    }
}

// MARK: - Codable Implementation
extension ManualLocationData: Codable {
    nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(codableCoordinate.latitude, forKey: .latitude)
        try container.encode(codableCoordinate.longitude, forKey: .longitude)
        try container.encode(country, forKey: .country)
        try container.encode(administrativeArea, forKey: .administrativeArea)
    }
    
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let latitude = try container.decode(Double.self, forKey: .latitude)
        let longitude = try container.decode(Double.self, forKey: .longitude)
        codableCoordinate = CodableCoordinate(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        country = try container.decodeIfPresent(String.self, forKey: .country)
        administrativeArea = try container.decodeIfPresent(String.self, forKey: .administrativeArea)
    }
    
    nonisolated private enum CodingKeys: String, CodingKey {
        case id
        case name
        case latitude
        case longitude
        case country
        case administrativeArea
    }
}


// MARK: - CLAuthorizationStatus Description Extension

extension CLAuthorizationStatus {
    var description: String {
        switch self {
        case .notDetermined:
            return "notDetermined"
        case .restricted:
            return "restricted"
        case .denied:
            return "denied"
        case .authorizedAlways:
            return "authorizedAlways"
        case .authorizedWhenInUse:
            return "authorizedWhenInUse"
        @unknown default:
            return "unknown"
        }
    }
}
