import NetworkExtension
import SpooferProCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @State private var showSettings = false
    @State private var showPlaces = false
    @State private var showTransit = false

    var body: some View {
        ZStack(alignment: .bottom) {
            MapHomeView()

            BottomControlsView(
                showSettings: $showSettings,
                showPlaces: $showPlaces,
                showTransit: $showTransit
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showPlaces) {
            PlacesView()
        }
        .sheet(isPresented: $showTransit) {
            TransitPlannerSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spooferProOpenNextHop)) { _ in
            showTransit = true
        }
        .alert("SpooferPro", isPresented: Binding(
            get: { session.lastError != nil },
            set: { if !$0 { session.lastError = nil } }
        )) {
            Button("OK", role: .cancel) { session.lastError = nil }
        } message: {
            Text(session.lastError ?? "")
        }
    }
}

struct StatusBarView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @ObservedObject private var tzWatch = TimeZoneWatch.shared
    @ObservedObject private var nwMonitor = NetworkMonitor.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var tunnelConnected = LocalDevVPN.isConnected

    private enum Display {
        case notSpoofing
        case connectVPN
        case status(String)
    }

    private var display: Display {
        switch session.status {
        case .idle:
            return tunnelConnected ? .notSpoofing : .connectVPN
        case .connecting:
            return .status("Connecting...")
        case .active:
            if let t = session.transitPlaybackState {
                if t.isHoldingAtOrigin {
                    return .status("Holding until leave • \(formatCountdown(t.waitRemainingSeconds))")
                }
                if t.isAwaitingBoardTap {
                    return .status("Waiting at \(t.currentLine ?? "Stop") • Tap Start Bus")
                }
                if t.isWaitingForDeparture {
                    return .status("Waiting \(t.currentLine ?? "Transit") • \(formatCountdown(t.waitRemainingSeconds))")
                }
                if t.stairPhase != .none {
                    return .status("\(t.stairPhase.rawValue) • \(Int(t.currentAltitudeMeters))m")
                }
                return .status("\(t.currentLine ?? t.currentLegMode.label) • \(formatDistance(session.remainingDistanceMeters))")
            }
            if session.playbackKind == .route {
                if session.isPaused { return .status("Paused • \(formatDistance(session.remainingDistanceMeters))") }
                if session.isTrafficLightPause { return .status("Red light hold") }
                if session.currentStairPhase != .none { return .status("\(session.currentStairPhase.rawValue)") }
                return .status("Moving • \(formatDistance(session.remainingDistanceMeters))")
            }
            if session.arrivedAtDestination {
                return .status("Arrived (Anchored)")
            }
            return .status("Spoofing")
        case .reconnecting:
            return .status("Reconnecting...")
        case .dropped(let reason):
            return .status(reason.isEmpty ? "Disconnected" : "Disconnected — \(reason)")
        }
    }

    private var color: Color {
        switch display {
        case .notSpoofing: return Color.primary.opacity(0.55)
        case .connectVPN: return LocusTheme.statusWarn
        case .status:
            switch session.status {
            case .active: return LocusTheme.statusGood
            case .connecting, .reconnecting: return LocusTheme.statusWarn
            case .dropped: return LocusTheme.statusBad
            case .idle: return Color.primary.opacity(0.55)
            }
        }
    }

    private var title: String {
        switch display {
        case .notSpoofing: return "Not Spoofing"
        case .connectVPN: return "Connect \(LocalDevVPN.installedName ?? "StosVPN / LocalDevVPN")"
        case .status(let text): return text
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if case .connectVPN = display {
                    Button(action: LocalDevVPN.openOrInstall) { statusContent }
                        .buttonStyle(.plain)
                } else {
                    statusContent
                }
            }

            if session.status == .active {
                HStack(spacing: 8) {
                    Image(systemName: nwMonitor.transport == .cellular ? "antenna.radiowaves.left.and.right" : "checkmark.shield.fill")
                        .foregroundStyle(LocusTheme.statusGood)
                    Text(
                        nwMonitor.transport == .cellular
                        ? "Active on Cellular — keep session open (don't tap Stop)"
                        : "Tunnel Warm & Ready — safe to switch off Wi-Fi for Cellular"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .locusGlass(.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if session.status == .idle && tunnelConnected && pairing.hasPairingFile && nwMonitor.transport == .wifi {
                Button {
                    session.warmTunnelOnWiFi(pairing: pairing)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.circle.fill")
                            .foregroundStyle(LocusTheme.accent)
                        Text("On Wi-Fi — Tap to Warm Tunnel before switching to Cellular")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                            .foregroundStyle(LocusTheme.accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .locusGlass(.interactive, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if tzWatch.showsNotice, let zone = tzWatch.changedTo {
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .foregroundStyle(LocusTheme.statusWarn)
                    Text(TimeZoneWatch.helpText(for: zone))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Button { tzWatch.dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if case .updateAvailable(let tag, _, let dlUrl, _, _) = session.availableUpdate {
                Link(destination: dlUrl) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(LocusTheme.accent)
                        Text("New Test Build \(tag) available — Tap to download IPA")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .onAppear { refreshTunnel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshTunnel() }
        }
        .onChange(of: session.status) { _, _ in refreshTunnel() }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            refreshTunnel()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                refreshTunnel()
            }
        }
    }

    private var statusContent: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.7), radius: 4)

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if case .connectVPN = display {
                Image(systemName: "lock.shield.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LocusTheme.accent)
            } else if case .active = session.status, let sim = session.simulated {
                Text(String(format: "%.4f, %.4f", sim.latitude, sim.longitude))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .locusGlass(.clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func refreshTunnel() {
        tunnelConnected = LocalDevVPN.isConnected
    }

    private func formatDistance(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000.0) : String(format: "%.0f m", meters)
    }

    private func formatCountdown(_ sec: Int64) -> String {
        let m = sec / 60
        let s = sec % 60
        return m > 0 ? "\(m)m \(s)s" : "\(s)s"
    }
}

struct BottomControlsView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Binding var showSettings: Bool
    @Binding var showPlaces: Bool
    @Binding var showTransit: Bool

    private let trayShape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    var body: some View {
        VStack(spacing: 10) {
            if session.joystickActive {
                JoystickPad { vector in
                    session.updateJoystick(vector: vector)
                }
                .frame(width: 148, height: 148)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            // Contextual SpooferPro playback / next-hop bar right above the tray
            if let tState = session.transitPlaybackState, tState.isAwaitingBoardTap {
                Button {
                    session.confirmBoardTransitVehicle()
                } label: {
                    Label("Start \(tState.currentLine ?? tState.currentLegMode.label) & Adapt Transfers", systemImage: "bus.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(LocusTheme.accentSecondary))
                }
                .buttonStyle(.plain)
            } else if session.arrivedAtDestination {
                Button {
                    showTransit = true
                } label: {
                    Label("Next Destination (From Here)", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(LocusTheme.accent))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                ForEach(TravelMode.allCases) { mode in
                    let selected = session.travelMode == mode
                    Button {
                        session.travelMode = mode
                    } label: {
                        Image(systemName: mode.icon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(selected ? .black : .primary)
                            .frame(width: 42, height: 38)
                            .background(
                                Capsule().fill(selected ? LocusTheme.accent : Color.primary.opacity(0.08))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                if session.playbackKind == .route || session.playbackKind == .transit || session.playbackKind == .routine {
                    Button {
                        session.togglePause()
                    } label: {
                        Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.primary.opacity(0.10)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        session.reverseActivePlayback(pairing: pairing)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.primary.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                trayIcon("gearshape.fill") { showSettings = true }
                trayIcon("star.fill") { showPlaces = true }
                trayIcon("tram.fill") { showTransit = true }

                Button {
                    if session.joystickActive {
                        session.stopJoystick()
                    } else {
                        session.startJoystick(pairing: pairing)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "dot.circle.and.hand.point.up.left.fill")
                        Text(session.joystickActive ? "On" : "Joy")
                            .lineLimit(1)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(session.joystickActive ? .black : .primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        Capsule().fill(session.joystickActive ? LocusTheme.accentSecondary : Color.primary.opacity(0.08))
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if session.isSpoofing {
                    Button {
                        session.stop(pairing: pairing)
                    } label: {
                        Text("Stop")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 68)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 8)
                            .background(Capsule().fill(LocusTheme.danger))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        guard let pin = session.pin else {
                            session.lastError = "Tap the map to drop a pin first."
                            return
                        }
                        session.teleport(to: pin, pairing: pairing)
                    } label: {
                        Text("Teleport")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .frame(minWidth: 88)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 8)
                            .background(Capsule().fill(LocusTheme.accent))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isBusy)
                }
            }
        }
        .padding(14)
        .locusGlass(.regular, in: trayShape)
        .contentShape(trayShape)
    }

    private func trayIcon(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

struct IconButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .locusGlass(.interactive, in: Circle())
        .foregroundStyle(.primary)
    }
}
