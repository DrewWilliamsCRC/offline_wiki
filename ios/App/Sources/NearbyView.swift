import CoreLocation
import SwiftUI

/// The articles about the places around the reader, nearest first, each with how far it is. The
/// location is asked for while this screen is in use, found on the device (GPS works without a
/// network), and used only to read the places index beside the book; it goes nowhere else. There is
/// no map: there are no map tiles offline.
struct NearbyView: View {
    let library: Library
    let open: (Library.Article) -> Void
    @StateObject private var locator = Locator()
    @State private var places: [Library.Nearby] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            switch locator.state {
            case .finding:
                Text("Finding where you are…").foregroundStyle(.secondary)
            case .refused:
                Text("Wiki Reader may not use your location. To list what is near you, allow it in Settings, Privacy & Security, Location Services.")
                    .foregroundStyle(.secondary)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            case .failed(let why):
                Text("Your location could not be found: \(why)").foregroundStyle(.secondary)
                Button("Try again") { locator.start() }
            case .found:
                if places.isEmpty {
                    Text("Nothing in this copy is within 200 km of you.").foregroundStyle(.secondary)
                }
                ForEach(places) { place in
                    Button { open(place.article) } label: {
                        HStack {
                            Text(place.article.title)
                            Spacer()
                            Text(NearbyView.distance(place.meters)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .tint(.primary) // a row like the search screen's, not a blue link
                }
            }
        }
        .navigationTitle("Nearby")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .onAppear { locator.start() }
        .onChange(of: locator.state) { state in
            guard case .found(let latitude, let longitude) = state else { return }
            let library = library
            Task {
                places = await Task.detached(priority: .userInitiated) {
                    library.nearby(latitude: latitude, longitude: longitude, limit: 60)
                }.value
            }
        }
    }

    /// "350 m", "2.4 km", or in feet and miles where those are used.
    static func distance(_ meters: Double) -> String {
        Measurement(value: meters, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road))
    }
}

/// Finds the device's location once, asking first if it has not been asked.
@MainActor
final class Locator: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum State: Equatable {
        case finding
        case refused
        case failed(String)
        case found(Double, Double)
    }

    @Published private(set) var state: State = .finding
    private let manager = CLLocationManager()

    func start() {
        // For the UI tests, which cannot move the simulator: `-nearbyAt <latitude>,<longitude>`.
        if let fixed = UserDefaults.standard.string(forKey: "nearbyAt") {
            let parts = fixed.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2 {
                state = .found(parts[0], parts[1])
                return
            }
        }
        state = .finding
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization() // answered in the delegate
        case .denied, .restricted: state = .refused
        default: manager.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .notDetermined: break
            case .denied, .restricted: self.state = .refused
            default: self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let (latitude, longitude) = (location.coordinate.latitude, location.coordinate.longitude)
        Task { @MainActor in self.state = .found(latitude, longitude) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let words = (error as? CLError)?.code == .denied ? nil : error.localizedDescription
        Task { @MainActor in self.state = words.map { .failed($0) } ?? .refused }
    }
}
