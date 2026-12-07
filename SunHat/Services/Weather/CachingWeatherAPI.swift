//
//  CachingWeatherAPI.swift
//  SunHat
//

import CoreLocation
import Foundation

/// Wraps a provider and records each full fetch in a `WeatherResponseCache`.
/// With `maxAge > 0`, a fresh cached response is served without a provider call;
/// with `maxAge == 0`, every call reaches the provider and only refreshes the cache.
nonisolated final class CachingWeatherAPI: WeatherAPI {
    let base: any WeatherAPI
    let cache: WeatherResponseCache
    let maxAge: TimeInterval

    init(base: any WeatherAPI, cache: WeatherResponseCache = .shared, maxAge: TimeInterval) {
        self.base = base
        self.cache = cache
        self.maxAge = maxAge
    }

    var provider: WeatherProvider { base.provider }

    var isAvailable: Bool {
        get async { await base.isAvailable }
    }

    func fetchCurrentWeather(for location: CLLocation) async throws -> WeatherDataDTO {
        try await base.fetchCurrentWeather(for: location)
    }

    func fetchForecast(for location: CLLocation, days: Int) async throws -> [ForecastDayDTO] {
        try await base.fetchForecast(for: location, days: days)
    }

    func fetchWeatherData(for location: CLLocation) async throws -> WeatherDataDTO {
        try await fetchWeatherDataWithFetchDate(for: location).dto
    }

    /// The response plus when the provider produced it, which is earlier than now on a cache hit.
    func fetchWeatherDataWithFetchDate(for location: CLLocation) async throws -> (dto: WeatherDataDTO, fetchedAt: Date) {
        if maxAge > 0, let cached = await cache.entry(for: location, maxAge: maxAge) {
            return (cached.dto, cached.fetchedAt)
        }
        let epoch = await cache.epoch
        let dto = try await base.fetchWeatherData(for: location)
        let fetchedAt = Date()
        await cache.store(dto, for: location, at: fetchedAt, epoch: epoch)
        return (dto, fetchedAt)
    }
}
