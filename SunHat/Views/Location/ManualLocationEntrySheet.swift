//
//  ManualLocationEntrySheet.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/20/25.
//

import CoreLocation
import SwiftUI

struct ManualLocationEntrySheet: View {
    @ObservedObject var viewModel: LocationManagementViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ManualLocationDraft()
    @State private var showingError: Bool = false
    @State private var errorMessage: String = ""

    @FocusState private var focusedField: Field?

    private enum Field {
        case name, latitude, longitude
    }

    var body: some View {
        NavigationStack {
            Form {
                headerSection
                locationDetailsSection
                currentLocationSection
                examplesSection
            }
            .navigationTitle("Enter Coordinates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        saveLocation()
                    }
                    .bold()
                    .disabled(!isValidInput)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                    }
                }
            }
            .alert("Invalid Coordinates", isPresented: $showingError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
            .onAppear {
                focusedField = .name
            }
        }
    }

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "pencil.circle.fill")
                        .font(.title)
                        .foregroundStyle(.purple)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Manual Location Entry")
                            .font(.headline)
                            .fontWeight(.semibold)

                        Text("Enter coordinates for a custom location")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    private var locationDetailsSection: some View {
        Section("Location Details") {
            TextField("Location Name", text: $draft.name)
                .focused($focusedField, equals: .name)
                .textContentType(.addressCity)

            HStack {
                Text("Latitude")
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("e.g., 37.7749", text: $draft.latitudeText)
                    // Not .decimalPad: it has no minus key, which would make
                    // every southern-hemisphere latitude impossible to type.
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .latitude)
            }

            HStack {
                Text("Longitude")
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("e.g., -122.4194", text: $draft.longitudeText)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .longitude)
            }
        }
    }

    private var currentLocationSection: some View {
        Section {
            Button("Use Current Location") {
                useCurrentLocation()
            }
            .disabled(viewModel.currentLocation == nil)
        } footer: {
            Text("Latitude ranges from -90 to 90. Longitude ranges from -180 to 180.")
        }
    }

    private var examplesSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Examples")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)

                ExampleLocationRow(name: "San Francisco", lat: "37.7749", lon: "-122.4194") {
                    fillExample(name: "San Francisco", lat: "37.7749", lon: "-122.4194")
                }

                ExampleLocationRow(name: "New York", lat: "40.7128", lon: "-74.0060") {
                    fillExample(name: "New York", lat: "40.7128", lon: "-74.0060")
                }

                ExampleLocationRow(name: "London", lat: "51.5074", lon: "-0.1278") {
                    fillExample(name: "London", lat: "51.5074", lon: "-0.1278")
                }

                ExampleLocationRow(name: "Tokyo", lat: "35.6762", lon: "139.6503") {
                    fillExample(name: "Tokyo", lat: "35.6762", lon: "139.6503")
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var isValidInput: Bool {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        guard let lat = Self.parseCoordinate(draft.latitudeText),
              let lon = Self.parseCoordinate(draft.longitudeText),
              lat >= -90 && lat <= 90,
              lon >= -180 && lon <= 180 else {
            return false
        }

        return true
    }

    private func useCurrentLocation() {
        guard let location = viewModel.currentLocation else { return }

        draft.useCoordinate(location.coordinate)

        Task {
            guard let name = await LocationDisplayFormatter.placeName(for: location) else { return }
            draft.applyPlaceName(name, for: location.coordinate)
        }
    }

    private func fillExample(name: String, lat: String, lon: String) {
        draft.fill(name: name, latitude: lat, longitude: lon)
    }

    /// Parses a typed coordinate. Users in decimal-comma locales type
    /// "-33,8688", which `Double(_:)` rejects, leaving Save disabled with no
    /// explanation. A text containing both "," and "." is ambiguous and is
    /// rejected rather than guessed.
    nonisolated static func parseCoordinate(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2212}", with: "-")
        guard !(trimmed.contains(",") && trimmed.contains(".")) else { return nil }
        return Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }

    private func saveLocation() {
        guard let lat = Self.parseCoordinate(draft.latitudeText),
              let lon = Self.parseCoordinate(draft.longitudeText) else {
            errorMessage = String(localized: "Please enter valid numeric coordinates.", comment: "Validation error in the manual location entry form")
            showingError = true
            return
        }

        guard lat >= -90 && lat <= 90 else {
            errorMessage = String(localized: "Latitude must be between -90 and 90 degrees.", comment: "Validation error in the manual location entry form")
            showingError = true
            return
        }

        guard lon >= -180 && lon <= 180 else {
            errorMessage = String(localized: "Longitude must be between -180 and 180 degrees.", comment: "Validation error in the manual location entry form")
            showingError = true
            return
        }

        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "Please enter a location name.", comment: "Validation error in the manual location entry form")
            showingError = true
            return
        }

        let savedLocation = SavedLocation(
            latitude: lat,
            longitude: lon,
            name: trimmedName,
            source: .manual
        )

        viewModel.addSavedLocation(savedLocation)

        // Saving to the list alone doesn't change the app's active location.
        viewModel.activateManualLocation(ManualLocationData(
            name: trimmedName,
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)
        ))

        dismiss()
    }
}

/// The text in the coordinates form. It remembers which name the form filled in,
/// so "Use Current Location" never keeps the name of an earlier place.
struct ManualLocationDraft {
    var name = ""
    var latitudeText = ""
    var longitudeText = ""
    private var filledName: String?

    mutating func fill(name: String, latitude: String, longitude: String) {
        self.name = name
        filledName = name
        latitudeText = latitude
        longitudeText = longitude
    }

    /// Clears a name the form filled in, and keeps one the user typed.
    mutating func useCoordinate(_ coordinate: CLLocationCoordinate2D) {
        if name == filledName {
            name = ""
        }
        (latitudeText, longitudeText) = Self.text(for: coordinate)
    }

    /// Ignores a late name when the user has typed one or changed the coordinate.
    mutating func applyPlaceName(_ placeName: String, for coordinate: CLLocationCoordinate2D) {
        guard name.isEmpty, (latitudeText, longitudeText) == Self.text(for: coordinate) else { return }
        name = placeName
        filledName = placeName
    }

    private static func text(for coordinate: CLLocationCoordinate2D) -> (String, String) {
        (String(format: "%.6f", coordinate.latitude), String(format: "%.6f", coordinate.longitude))
    }
}

private struct ExampleLocationRow: View {
    let name: String
    let lat: String
    let lon: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(.primary)

                Spacer()

                Text("\(lat), \(lon)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Image(systemName: "arrow.right.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}
