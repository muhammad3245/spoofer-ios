import CoreLocation
import SpooferProCore
import SwiftUI

struct RoutePlannerSheet: View {
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var isRouting: Bool
    var onBuild: () -> Void
    var onPlay: () -> Void
    var onImportGPX: () -> Void
    var onExportGPX: () -> Void
    var onUseDrawn: () -> Void

    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Road & Sidewalk Route") {
                    Button("Start from current spoofed spot") {
                        start = session.originForNextHop
                    }
                    Button("Set destination to dropped pin") {
                        end = session.pin
                    }
                    if let home = session.homePlace {
                        Button("Set destination to Home (\(home.name))") {
                            end = home.coordinate
                        }
                    }
                    if let work = session.workPlace {
                        Button("Set destination to School/Work (\(work.name))") {
                            end = work.coordinate
                        }
                    }

                    LabeledContent("Start") {
                        Text(coordText(start)).font(.caption.monospaced())
                    }
                    LabeledContent("End") {
                        Text(coordText(end)).font(.caption.monospaced())
                    }

                    Button {
                        onBuild()
                    } label: {
                        if isRouting {
                            ProgressView()
                        } else {
                            Label("Build \(session.travelMode.title) route (sidewalk-snapped)", systemImage: "road.lanes")
                        }
                    }
                    .disabled(isRouting)
                }

                Section("Realism & Playback") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Speed Multiplier")
                            Spacer()
                            Text(String(format: "%.1fx", session.speedMultiplier))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $session.speedMultiplier, in: 0.5...5.0, step: 0.5)
                    }
                    Toggle("Stop & Go Intersections / Red Lights", isOn: $session.stopAndGoEnabled)
                    Picker("Walking Curb Offset", selection: $session.sidewalkSide) {
                        ForEach(SidewalkSide.allCases) { side in
                            Text(side.label).tag(side)
                        }
                    }
                }

                Section("Play / Draw / GPX") {
                    Button {
                        onUseDrawn()
                    } label: {
                        Label("Use drawn path from map", systemImage: "pencil.tip")
                    }
                    Button(action: onPlay) {
                        Label("Follow route", systemImage: "play.fill")
                    }
                    Button {
                        session.reverseActivePlayback(pairing: pairing)
                        dismiss()
                    } label: {
                        Label("Reverse & replay active route", systemImage: "arrow.uturn.backward")
                    }
                    Button(action: onImportGPX) {
                        Label("Import GPX", systemImage: "square.and.arrow.down")
                    }
                    Button(action: onExportGPX) {
                        Label("Export GPX", systemImage: "square.and.arrow.up")
                    }
                }

                Section {
                    Text("Walking routes smooth intersections with quadratic Bezier curves and snap laterally to sidewalks using OSRM/MapKit + Open-Meteo terrain pace modulation.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Routes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func coordText(_ c: CLLocationCoordinate2D?) -> String {
        guard let c else { return "-" }
        return String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }
}
