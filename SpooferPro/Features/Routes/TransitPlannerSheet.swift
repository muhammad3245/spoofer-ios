import CoreLocation
import SpooferProCore
import SwiftUI

struct TransitPlannerSheet: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.dismiss) private var dismiss

    @State private var activeTab = 0
    @State private var originCoord: CLLocationCoordinate2D?
    @State private var originLabel = "Current Spoofed / Real Location"
    @State private var destinationCoord: CLLocationCoordinate2D?
    @State private var destinationLabel = "Tap button below or search"
    @State private var destSearchText = ""
    @State private var searchSuggestions: [SearchSuggestion] = []
    @State private var useArrivalBy = false
    @State private var targetDate = Date().addingTimeInterval(15 * 60)

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $activeTab) {
                    Text("Plan Transit").tag(0)
                    Text("Nearby Stops").tag(1)
                    Text("Live Vehicles").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if activeTab == 0 {
                    planTransitList
                } else if activeTab == 1 {
                    nearbyStopsList
                } else {
                    liveVehiclesList
                }
            }
            .navigationTitle("Transit (Global)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if originCoord == nil {
                    originCoord = session.originForNextHop
                }
                if destinationCoord == nil, let pin = session.pin {
                    destinationCoord = pin
                    destinationLabel = String(format: "Pin (%.4f, %.4f)", pin.latitude, pin.longitude)
                }
            }
        }
    }

    private var planTransitList: some View {
        List {
            Section("Origin & Destination") {
                LabeledContent("From") {
                    Text(originLabel).font(.caption).foregroundStyle(.secondary)
                }
                Button("Anchor Origin to Current Spoof Spot") {
                    originCoord = session.originForNextHop
                    originLabel = session.simulated != nil ? "Current Spoofed Spot" : "Current Pin / Real GPS"
                }

                LabeledContent("To") {
                    Text(destinationLabel).font(.caption).foregroundStyle(.secondary)
                }

                TextField("Search destination address / link...", text: $destSearchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { searchDestination() }

                HStack {
                    if let pin = session.pin {
                        Button("Use Pin") {
                            destinationCoord = pin
                            destinationLabel = String(format: "%.4f, %.4f", pin.latitude, pin.longitude)
                        }
                        .buttonStyle(.bordered)
                    }
                    if let home = session.homePlace {
                        Button("Home") {
                            destinationCoord = home.coordinate
                            destinationLabel = home.name
                        }
                        .buttonStyle(.bordered)
                    }
                    if let work = session.workPlace {
                        Button("Work") {
                            destinationCoord = work.coordinate
                            destinationLabel = work.name
                        }
                        .buttonStyle(.bordered)
                    }
                }

                ForEach(searchSuggestions.prefix(4)) { s in
                    Button {
                        destinationCoord = s.coordinate
                        destinationLabel = s.title
                        destSearchText = ""
                        searchSuggestions = []
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.subheadline.weight(.semibold))
                            if !s.subtitle.isEmpty {
                                Text(s.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Schedule & Realism Mode") {
                Toggle("Specify Arrive-By / Future Time", isOn: $useArrivalBy)
                if useArrivalBy {
                    DatePicker("Target Arrival", selection: $targetDate, displayedComponents: [.date, .hourAndMinute])
                }

                Picker("Waiting Behaviour", selection: $session.transitTimingMode) {
                    ForEach(TransitTimingMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                Text(session.transitTimingMode.descriptionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Simulation Speed")
                        Spacer()
                        Text(String(format: "%.0fx", session.speedMultiplier))
                            .font(.caption.monospaced())
                    }
                    Slider(value: $session.speedMultiplier, in: 1...10, step: 1)
                }

                Button {
                    findRoutes()
                } label: {
                    if session.isBusy {
                        ProgressView()
                    } else {
                        Label("Find Transit Routes", systemImage: "magnifyingglass")
                    }
                }
                .disabled(session.isBusy || originCoord == nil || destinationCoord == nil)
            }

            if !session.transitItineraries.isEmpty {
                Section("Itineraries (\(session.transitItineraries.count))") {
                    ForEach(Array(session.transitItineraries.enumerated()), id: \.element.id) { idx, it in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("\(max(1, it.durationSeconds / 60)) min")
                                    .font(.headline)
                                Spacer()
                                Text(it.source)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(it.isRealTime ? LocusTheme.statusGood : .secondary)
                            }
                            Text(itinerariesLegLine(it))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(LocusTheme.accent)
                            HStack(spacing: 10) {
                                Text("\(it.transfers) transfer(s)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let fare = it.fareText {
                                    Text(fare).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Spoof Route") {
                                    session.selectedItineraryIndex = idx
                                    session.startTransitSpoof(itinerary: it, pairing: pairing)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(LocusTheme.accent)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private var nearbyStopsList: some View {
        List {
            Section {
                Button {
                    if let c = session.originForNextHop {
                        Task { await session.fetchNearbyStops(near: c) }
                    }
                } label: {
                    Label("Scan Stops Around Spoof / Pin", systemImage: "antenna.radiowaves.left.and.right")
                }
            }

            if !session.nearbyStops.isEmpty {
                Section("Nearby Stops") {
                    ForEach(session.nearbyStops) { stop in
                        Button {
                            Task { await session.selectNearbyStop(stop) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stop.name).font(.subheadline.weight(.semibold))
                                    Text("\(stop.distanceMeters)m away")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if session.selectedNearbyStop?.id == stop.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(LocusTheme.accent)
                                }
                            }
                        }
                    }
                }
            }

            if let selected = session.selectedNearbyStop {
                Section("Departures at \(selected.name)") {
                    if session.selectedStopDepartures.isEmpty {
                        Text("No upcoming departures returned.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.selectedStopDepartures) { dep in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(dep.routeShortName) • \(dep.headsign)")
                                    .font(.subheadline.weight(.semibold))
                                Text(formatEpoch(dep.departureEpochSec) + (dep.isRealTime ? " (Live)" : " (Sched)"))
                                    .font(.caption)
                                    .foregroundStyle(dep.isRealTime ? LocusTheme.statusGood : .secondary)
                            }
                            Spacer()
                            Button("Spoof Now") {
                                Task {
                                    await session.spoofDepartureNow(stop: selected, departure: dep, pairing: pairing)
                                    dismiss()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private var liveVehiclesList: some View {
        List {
            Section {
                Button {
                    if let c = session.originForNextHop {
                        session.showLiveVehiclesOnMap = true
                        Task { await session.refreshLiveVehicles(near: c) }
                    }
                } label: {
                    Label("Refresh Live Transit Vehicles", systemImage: "bus.doubledecker.fill")
                }
            }

            Section("Active Vehicles Nearby (\(session.liveVehicles.count))") {
                if session.liveVehicles.isEmpty {
                    Text("Tap Refresh above to scan active buses/trains near your location.")
                        .foregroundStyle(.secondary)
                }
                ForEach(session.liveVehicles) { v in
                    HStack {
                        Image(systemName: v.mode.sfSymbol)
                            .foregroundStyle(LocusTheme.accentSecondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(v.routeShortName) • \(v.fromStopName) → \(v.toStopName)")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Board") {
                            Task {
                                await session.boardLiveVehicle(v, pairing: pairing)
                                dismiss()
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func searchDestination() {
        let q = destSearchText
        let bias = originCoord ?? session.originForNextHop
        Task {
            let list = await GeocodingService.shared.resolveInputOrSearch(query: q, bias: bias)
            await MainActor.run {
                searchSuggestions = list
            }
        }
    }

    private func findRoutes() {
        guard let o = originCoord ?? session.originForNextHop,
              let d = destinationCoord else { return }
        let arrEpoch: Int64? = useArrivalBy ? Int64(targetDate.timeIntervalSince1970) : nil
        Task {
            await session.fetchTransitRoutes(from: o, to: d, arrivalEpochSec: arrEpoch)
        }
    }

    private func itinerariesLegLine(_ it: TransitItinerary) -> String {
        it.legs.map { leg in
            leg.mode == .walk ? "Walk" : (leg.lineShortName ?? leg.mode.label)
        }.joined(separator: " → ")
    }

    private func formatEpoch(_ epoch: Int64) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }
}
