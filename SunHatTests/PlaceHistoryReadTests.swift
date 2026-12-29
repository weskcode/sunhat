//
//  PlaceHistoryReadTests.swift
//  SunHatTests
//

import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct PlaceHistoryReadTests {
    private let store: ModelContainer
    private let actor: WeatherModelActor

    init() throws {
        let schema = SunHatModelSchema.schema
        store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        actor = WeatherModelActor(modelContainer: store)
    }

    private func insertSample(at place: CLLocation, temperature: Double, minutesAgo: Double = 60) {
        let sample = WeatherData(temperature: temperature, feelsLike: temperature, humidity: 50)
        sample.locationLatitude = place.coordinate.latitude
        sample.locationLongitude = place.coordinate.longitude
        sample.timestamp = Date().addingTimeInterval(-minutesAgo * 60)
        store.mainContext.insert(sample)
    }

    /// The point `meters` from `center` by `CLLocation.distance`, on the given compass bearing.
    private func point(from center: CLLocation, bearing: Double, meters: Double) -> CLLocation {
        let latitude = center.coordinate.latitude * .pi / 180
        let longitude = center.coordinate.longitude * .pi / 180
        let heading = bearing * .pi / 180

        func destination(_ distance: Double) -> CLLocation {
            let angle = distance / 6_371_000
            let newLatitude = asin(sin(latitude) * cos(angle) + cos(latitude) * sin(angle) * cos(heading))
            let turn = atan2(sin(heading) * sin(angle) * cos(latitude), cos(angle) - sin(latitude) * sin(newLatitude))
            let degrees = (longitude + turn) * 180 / .pi
            let wrapped = degrees > 180 ? degrees - 360 : (degrees < -180 ? degrees + 360 : degrees)
            return CLLocation(latitude: newLatitude * 180 / .pi, longitude: wrapped)
        }

        var near = 0.0
        var far = meters * 1.2
        for _ in 0..<60 {
            let middle = (near + far) / 2
            if destination(middle).distance(from: center) < meters { near = middle } else { far = middle }
        }
        return destination(far)
    }

    // MARK: - Weather history

    @Test(
        "History keeps samples up to 1 km away in every direction",
        arguments: [0, 37, 60, 78, 89.9, -45], [-122, 179.999, -179.999]
    )
    func historyKeepsOneKilometerCircle(latitude: Double, longitude: Double) async throws {
        let place = CLLocation(latitude: latitude, longitude: longitude)
        for step in 0..<8 {
            let bearing = Double(step) * 45
            insertSample(at: point(from: place, bearing: bearing, meters: 900), temperature: Double(step))
            insertSample(at: point(from: place, bearing: bearing, meters: 999), temperature: Double(step + 10))
            insertSample(at: point(from: place, bearing: bearing, meters: 1_001), temperature: Double(step + 100))
            insertSample(at: point(from: place, bearing: bearing, meters: 1_100), temperature: Double(step + 110))
        }
        try store.mainContext.save()

        let history = try await actor.fetchHistoricalWeatherData(for: place)

        #expect(history.map(\.temperature).sorted() == (Array(0..<8) + Array(10..<18)).map(Double.init))
    }

    @Test("History on one side of the 180° meridian includes samples stored on the other side")
    func historyCrossesAntimeridian() async throws {
        insertSample(at: CLLocation(latitude: 0, longitude: -179.999), temperature: 61)
        insertSample(at: CLLocation(latitude: 0, longitude: 180), temperature: 62)
        insertSample(at: CLLocation(latitude: 0, longitude: 0), temperature: 99)
        try store.mainContext.save()

        let history = try await actor.fetchHistoricalWeatherData(for: CLLocation(latitude: 0, longitude: 179.999))

        #expect(history.map(\.temperature).sorted() == [61, 62])
    }

    @Test("History beside a pole includes samples on the far side of the pole", arguments: [89.998, -89.998])
    func historyCrossesPole(latitude: Double) async throws {
        insertSample(at: CLLocation(latitude: latitude, longitude: 180), temperature: 10)
        insertSample(at: CLLocation(latitude: latitude, longitude: -120), temperature: 11)
        insertSample(at: CLLocation(latitude: latitude > 0 ? 89.98 : -89.98, longitude: 180), temperature: 99)
        try store.mainContext.save()

        let history = try await actor.fetchHistoricalWeatherData(for: CLLocation(latitude: latitude, longitude: 0))

        #expect(history.map(\.temperature).sorted() == [10, 11])
    }

    @Test("History for one place is in time order and leaves out other places")
    func historyLeavesOutOtherPlaces() async throws {
        let home = CLLocation(latitude: 40.71, longitude: -74.01)
        insertSample(at: home, temperature: 72, minutesAgo: 60)
        insertSample(at: home, temperature: 70, minutesAgo: 180)
        insertSample(at: CLLocation(latitude: 40.71, longitude: -87.63), temperature: 50)
        insertSample(at: CLLocation(latitude: 41.88, longitude: -74.01), temperature: 51)
        try store.mainContext.save()

        let history = try await actor.fetchHistoricalWeatherData(for: home)

        #expect(history.map(\.temperature) == [70, 72])
    }

    @Test("History for an invalid coordinate does not crash")
    func historyToleratesInvalidCoordinate() async throws {
        insertSample(at: CLLocation(latitude: 40.71, longitude: -74.01), temperature: 70)
        try store.mainContext.save()

        let history = try await actor.fetchHistoricalWeatherData(for: CLLocation(latitude: .nan, longitude: .nan))

        #expect(history.isEmpty)
    }

    // MARK: - Active reminders

    @Test("Active reminders keep their own condition and location, newest first, when some have none")
    func activeRemindersKeepTheirRelationships() async throws {
        func insertReminder(_ title: String, target: Double?, city: String?, age: TimeInterval) {
            let reminder = WeatherReminder(title: title)
            reminder.createdDate = Date().addingTimeInterval(-age)
            reminder.triggerCondition = target.map {
                TriggerCondition(triggerType: .exactTemperature, targetTemperature: $0, comparisonType: .above)
            }
            reminder.location = city.map { LocationData(latitude: 40.71, longitude: -74.01, city: $0) }
            store.mainContext.insert(reminder)
        }
        insertReminder("Oldest", target: 60, city: "New York", age: 400)
        insertReminder("No location", target: 70, city: nil, age: 300)
        insertReminder("No condition", target: nil, city: "Chicago", age: 200)
        insertReminder("Newest", target: 80, city: "Boston", age: 100)
        try store.mainContext.save()

        let displays = try await actor.fetchActiveRemindersForDisplay()
        let evaluations = try await actor.fetchActiveRemindersData()

        #expect(displays.map(\.title) == ["Newest", "No condition", "No location", "Oldest"])
        #expect(displays.map { $0.triggerCondition?.targetTemperature } == [80, nil, 70, 60])
        #expect(displays.map { $0.location?.city } == ["Boston", "Chicago", nil, "New York"])
        let evaluated = Dictionary(uniqueKeysWithValues: evaluations.map { ($0.locationData.city, $0.triggerCondition.targetTemperature) })
        #expect(evaluated == ["New York": 60, "Boston": 80])
    }
}
