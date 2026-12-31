//
//  WeatherHistoryStore.swift
//  SunHat
//

import CoreLocation
import Foundation
import SwiftData

/// Persists weather history samples off the main thread. Rows cross the actor
/// boundary as `Sample` snapshots, never as managed `WeatherData` objects.
@ModelActor
actor WeatherHistoryStore {
    /// Writes from a fetch that started before the latest `removeAll` are rejected.
    private var minimumGeneration = 0

    struct Sample: Sendable {
        let id: UUID
        let fetchedAt: Date
        let latitude: Double
        let longitude: Double
        let dto: WeatherDataDTO
    }

    /// Inserts one sample unless the same rounded place already has one inside
    /// `dedupeInterval`. Returns whether a row was written.
    @discardableResult
    func recordSample(
        _ dto: WeatherDataDTO,
        id: UUID,
        latitude: Double,
        longitude: Double,
        at timestamp: Date,
        dedupeInterval: TimeInterval,
        generation: Int
    ) throws -> Bool {
        guard generation >= minimumGeneration else { return false }
        let recentCutoff = timestamp.addingTimeInterval(-dedupeInterval)
        let recentSamples = FetchDescriptor<WeatherData>(predicate: #Predicate { sample in
            sample.locationLatitude == latitude && sample.locationLongitude == longitude &&
            sample.timestamp >= recentCutoff && sample.timestamp <= timestamp
        })
        guard try modelContext.fetchCount(recentSamples) == 0 else { return false }

        let weather = dto.toWeatherData()
        weather.id = id
        weather.locationLatitude = latitude
        weather.locationLongitude = longitude
        weather.timestamp = timestamp
        weather.lastUpdated = timestamp
        weather.expiresAt = timestamp.addingTimeInterval(dedupeInterval)
        modelContext.insert(weather)
        do {
            try modelContext.save()
        } catch {
            // Otherwise a later save, even the one in a purge, would store this sample.
            modelContext.rollback()
            throw error
        }
        return true
    }

    /// Deletes samples older than `cutoff`, with their forecast children.
    @discardableResult
    func cleanup(olderThan cutoff: Date) throws -> Int {
        try deleteHistory(olderThan: cutoff)
    }

    /// Deletes every sample and rejects later writes from fetches older than `generation`.
    func removeAll(generation: Int) throws {
        minimumGeneration = max(minimumGeneration, generation)
        try deleteHistory()
    }

    @discardableResult
    private func deleteHistory(olderThan cutoff: Date? = nil) throws -> Int {
        do {
            return try modelContext.deleteWeatherHistory(olderThan: cutoff)
        } catch {
            // Otherwise the next recorded sample would commit the deletes that failed here.
            modelContext.rollback()
            throw error
        }
    }

    /// The newest stored sample within 1 km whose age is under `maxAge`, or,
    /// when `allowExpiredUpTo` is set, no older than that.
    func latestSample(
        latitude: Double,
        longitude: Double,
        maxAge: TimeInterval,
        allowExpiredUpTo: TimeInterval?,
        now: Date
    ) throws -> Sample? {
        var descriptor = FetchDescriptor<WeatherData>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 50
        let target = CLLocation(latitude: latitude, longitude: longitude)

        for weatherData in try modelContext.fetch(descriptor) {
            let cachedLatitude = weatherData.location?.latitude ?? weatherData.locationLatitude
            let cachedLongitude = weatherData.location?.longitude ?? weatherData.locationLongitude
            guard CLLocation(latitude: cachedLatitude, longitude: cachedLongitude).distance(from: target) <= 1_000 else {
                continue
            }
            let age = now.timeIntervalSince(weatherData.timestamp)
            let isFresh = age < maxAge
            let isAllowedExpired = allowExpiredUpTo.map { age <= $0 } ?? false
            if age >= 0 && (isFresh || isAllowedExpired) {
                return Sample(
                    id: weatherData.id,
                    fetchedAt: weatherData.timestamp,
                    latitude: cachedLatitude,
                    longitude: cachedLongitude,
                    dto: Self.dto(from: weatherData)
                )
            }
        }
        return nil
    }

    private static func dto(from weather: WeatherData) -> WeatherDataDTO {
        WeatherDataDTO(
            temperature: weather.temperature,
            feelsLike: weather.feelsLike,
            humidity: weather.humidity,
            dewPoint: weather.dewPoint,
            pressure: weather.pressure,
            visibility: weather.visibility,
            uvIndex: weather.uvIndex,
            cloudCover: weather.cloudCover,
            windSpeed: weather.windSpeed,
            windDirection: weather.windDirection,
            precipitationAmount: weather.precipitationAmount,
            precipitationType: weather.precipitationType,
            weatherCondition: weather.weatherCondition,
            dataSource: weather.dataSource,
            accuracy: weather.accuracy,
            forecast: weather.forecastDays.map { day in
                ForecastDayDTO(
                    date: day.date,
                    highTemperature: day.highTemperature,
                    lowTemperature: day.lowTemperature,
                    weatherCondition: day.weatherCondition,
                    precipitationProbability: day.precipitationProbability,
                    precipitationAmount: day.precipitationAmount,
                    precipitationType: day.precipitationType,
                    windSpeed: day.windSpeed,
                    windDirection: day.windDirection,
                    humidity: day.humidity,
                    uvIndex: day.uvIndex,
                    cloudCover: day.cloudCover
                )
            },
            sunrise: weather.sunrise,
            sunset: weather.sunset,
            windGust: weather.windGust
        )
    }
}

nonisolated extension ModelContext {
    /// Deletes the samples older than `cutoff`, or every sample when it is nil,
    /// then every forecast row that has no sample. Returns the number of samples removed.
    @discardableResult
    func deleteWeatherHistory(olderThan cutoff: Date? = nil) throws -> Int {
        let deletesAll = cutoff == nil
        let limit = cutoff ?? .distantFuture

        // SwiftData refuses to batch-delete a sample that still has a location.
        let linked = try fetch(FetchDescriptor<WeatherData>(
            predicate: #Predicate { $0.location?.id != nil && (deletesAll || $0.timestamp < limit) }
        ))
        for sample in linked {
            for forecast in sample.forecastDays {
                delete(forecast)
            }
            delete(sample)
        }
        try save()

        let expired = #Predicate<WeatherData> { deletesAll || $0.timestamp < limit }
        let expiredCount = try fetchCount(FetchDescriptor(predicate: expired))
        if expiredCount > 0 {
            try delete(model: WeatherData.self, where: expired)
        }
        // Runs every time: a run that stopped after the samples leaves their forecasts behind.
        try delete(model: ForecastDay.self, where: #Predicate { $0.weatherData == nil })
        try save()
        return linked.count + expiredCount
    }
}
