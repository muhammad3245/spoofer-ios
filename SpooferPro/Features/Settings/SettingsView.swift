import CoreLocation
import SpooferProCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var showPairOnDevice = false
    @State private var showNameEasterEgg = false
    @State private var tunnelIP = TunnelConfig.targetIP
    @State private var vpnInstalled = LocalDevVPN.isInstalled
    @State private var auditReport: SecurityAuditReport?
    @Environment(\.scenePhase) private var scenePhase

    private var supportsOnDevicePairing: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0-test.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                // Experimental test build notice
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Experimental iOS Test Build (\(appVersion))", systemImage: "flask.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(LocusTheme.accentSecondary)
                        Text("This is an early sideloadable test build combining Locus + LocSim's iOS tunnel engine with SpooferPro's transit, sidewalk, and audit features. Please try it out and share feedback or bugs on GitHub!")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Link("Give Feedback on GitHub Issues", destination: URL(string: "https://github.com/\(UpdateManager.repoSlug)/issues")!)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.vertical, 4)
                }

                // Security & Spoof Health Audit
                if let audit = auditReport {
                    Section {
                        HStack {
                            Image(systemName: audit.isSecured ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                .foregroundStyle(audit.isSecured ? LocusTheme.statusGood : LocusTheme.statusWarn)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(audit.isSecured ? (audit.hasWarnings ? "Secured (Minor Tips)" : "Secured — All Good") : "Action Required")
                                    .font(.subheadline.weight(.bold))
                                Text("\(audit.goodCount)/\(audit.items.count) checks good • Anti-reset recoveries: \(session.resetRecoveryCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Re-check") {
                                auditReport = session.runSecurityAudit(pairing: pairing)
                            }
                            .font(.caption.weight(.semibold))
                        }
                        ForEach(audit.items) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: iconForAudit(item.level))
                                    .foregroundStyle(colorForAudit(item.level))
                                    .font(.subheadline)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.subheadline.weight(.medium))
                                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("Security & Health Check")
                    }
                }

                // Developer Pairing
                Section {
                    Label {
                        Text(pairing.hasPairingFile ? "RPPairing file installed" : "No pairing file")
                    } icon: {
                        Image(systemName: pairing.hasPairingFile ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(pairing.hasPairingFile ? LocusTheme.statusGood : LocusTheme.statusWarn)
                    }

                    if supportsOnDevicePairing {
                        Button { showPairOnDevice = true } label: {
                            Label("Pair on this iPhone (iOS 27+)", systemImage: "iphone.gen3.radiowaves.left.and.right")
                        }
                    }

                    Button("Import RPPairing file...") { showImporter = true }
                    Button("Paste RPPairing from clipboard") {
                        do {
                            try pairing.importPairingFromClipboard()
                            auditReport = session.runSecurityAudit(pairing: pairing)
                        } catch {
                            session.lastError = error.localizedDescription
                        }
                    }
                    if pairing.hasPairingFile {
                        Button("Remove pairing file", role: .destructive) {
                            try? pairing.removePairing()
                            auditReport = session.runSecurityAudit(pairing: pairing)
                        }
                    }
                } header: {
                    Text("Developer Pairing")
                } footer: {
                    Text("On iOS 18–26, generate an RPPairing file with idevice_pair on a computer (not SideStore lockdown .mobiledevicepairing), then import or paste it here.")
                }

                // Tunnel
                Section {
                    TextField("Device tunnel IP", text: $tunnelIP)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { TunnelConfig.setTargetIP(tunnelIP) }
                    LabeledContent("Tunnel Status") {
                        Text(LocalDevVPN.isConnected ? "Connected" : "Not connected")
                            .foregroundStyle(LocalDevVPN.isConnected ? LocusTheme.statusGood : LocusTheme.statusWarn)
                    }
                    LabeledContent("Resolved Port") {
                        Text("\(TunnelConfig.resolvedPort)")
                            .font(.caption.monospaced())
                    }
                    Button("Save Tunnel IP") { TunnelConfig.setTargetIP(tunnelIP) }
                    Button {
                        LocalDevVPN.openOrInstall()
                    } label: {
                        Label(
                            vpnInstalled ? "Open \(LocalDevVPN.installedName ?? "Loopback VPN")" : "Get StosVPN (GitHub / SideStore)",
                            systemImage: vpnInstalled ? "lock.shield.fill" : "arrow.down.app.fill"
                        )
                    }
                } header: {
                    Text("Loopback VPN (StosVPN / LocalDevVPN)")
                } footer: {
                    Text("Start spoofing on Wi-Fi first; background anti-reset keeps the spoof alive afterward. Apple removed LocalDevVPN from the App Store, so StosVPN is also supported out of the box.")
                }

                // SpooferPro Realism
                Section("Spoofing Realism") {
                    Toggle("Static Micro-Jitter Drift", isOn: $session.jitterEnabled)
                    if session.jitterEnabled {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Drift Radius")
                                Spacer()
                                Text(String(format: "%.1f m", session.jitterRadiusMeters)).font(.caption.monospaced())
                            }
                            Slider(value: $session.jitterRadiusMeters, in: 0.5...8.0, step: 0.5)
                        }
                    }

                    Picker("Walking Sidewalk Curb", selection: $session.sidewalkSide) {
                        ForEach(SidewalkSide.allCases) { s in Text(s.label).tag(s) }
                    }
                    if session.sidewalkSide != .center {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Curb Offset")
                                Spacer()
                                Text(String(format: "%.1f m", session.sidewalkOffsetMeters)).font(.caption.monospaced())
                            }
                            Slider(value: $session.sidewalkOffsetMeters, in: 1.5...6.0, step: 0.3)
                        }
                    }

                    Toggle("Stop & Go Intersections / Red Lights", isOn: $session.stopAndGoEnabled)
                    Toggle("Low Battery Anchor Guard (≤10%)", isOn: $session.lowBatteryGuardEnabled)

                    Picker("Default Transit Mode", selection: $session.transitTimingMode) {
                        ForEach(TransitTimingMode.allCases) { m in Text(m.label).tag(m) }
                    }

                    SecureField("Optional Google Directions API Key", text: $session.googleMapsApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                // Updates
                Section("Updates & Build Info") {
                    Toggle("Auto-check Test Releases on Launch", isOn: $session.autoUpdateOnLaunch)
                    Button {
                        Task { await session.checkForUpdatesIfNeeded(force: true) }
                    } label: {
                        if session.updateCheckInProgress {
                            ProgressView()
                        } else {
                            Label("Check GitHub Releases Now", systemImage: "arrow.clockwise")
                        }
                    }
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Engine", value: "Locus + LocSim DVT + SpooferPro")
                }

                Section {
                    Button { showNameEasterEgg = true } label: {
                        Text("Built on MIT Locus, LocSim & idevice.")
                            .font(.footnote.italic())
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        TunnelConfig.setTargetIP(tunnelIP)
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showImporter) {
                PairingDocumentPicker(
                    onPick: { url in
                        showImporter = false
                        do {
                            try pairing.importPairing(from: url)
                            auditReport = session.runSecurityAudit(pairing: pairing)
                        } catch {
                            session.lastError = error.localizedDescription
                        }
                    },
                    onCancel: { showImporter = false }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showPairOnDevice) {
                PairOnDeviceView().environmentObject(pairing)
            }
            .fullScreenCover(isPresented: $showNameEasterEgg) {
                LocusEasterEggView()
            }
            .onAppear {
                vpnInstalled = LocalDevVPN.isInstalled
                auditReport = session.runSecurityAudit(pairing: pairing)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    vpnInstalled = LocalDevVPN.isInstalled
                    auditReport = session.runSecurityAudit(pairing: pairing)
                }
            }
        }
    }

    private func iconForAudit(_ level: AuditLevel) -> String {
        switch level {
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        }
    }

    private func colorForAudit(_ level: AuditLevel) -> Color {
        switch level {
        case .good: return LocusTheme.statusGood
        case .warning: return LocusTheme.statusWarn
        case .critical: return LocusTheme.statusBad
        }
    }
}

struct PlacesView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.dismiss) private var dismiss

    @State private var tab = 0
    @State private var placeToRename: SavedPlace?
    @State private var renameText = ""
    @State private var newRoutineName = ""
    @State private var draftStops: [RoutineStop] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $tab) {
                    Text("Places").tag(0)
                    Text("Routines").tag(1)
                    Text("History").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if tab == 0 {
                    placesList
                } else if tab == 1 {
                    routinesList
                } else {
                    historyList
                }
            }
            .navigationTitle("Saved & Routines")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Rename Favorite", isPresented: Binding(
                get: { placeToRename != nil },
                set: { if !$0 { placeToRename = nil } }
            )) {
                TextField("Name", text: $renameText)
                Button("Cancel", role: .cancel) { placeToRename = nil }
                Button("Save") {
                    if let p = placeToRename { session.renameFavorite(p, to: renameText) }
                    placeToRename = nil
                }
            }
        }
    }

    private var placesList: some View {
        List {
            Section("Quick Pinned Spots") {
                if let home = session.homePlace {
                    placeButton(home)
                }
                if let pin = session.pin {
                    Button("Set current pin as Home") { session.setHomePlace(pin) }
                }
                if let work = session.workPlace {
                    placeButton(work)
                }
                if let pin = session.pin {
                    Button("Set current pin as School / Work") { session.setWorkPlace(pin) }
                }
            }

            Section("Favorites") {
                if session.favorites.isEmpty {
                    Text("Star a pin from the map to save it.").foregroundStyle(.secondary)
                }
                ForEach(session.favorites) { place in
                    placeButton(place)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { session.removeFavorite(place) } label: {
                                Label("Delete", systemImage: "trash.fill")
                            }
                            Button {
                                placeToRename = place
                                renameText = place.name
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(.gray)
                        }
                }
            }

            Section("Recents") {
                if session.recents.isEmpty {
                    Text("Teleports show up here.").foregroundStyle(.secondary)
                }
                ForEach(session.recents) { place in
                    placeButton(place)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { session.removeRecent(place) } label: {
                                Label("Delete", systemImage: "trash.fill")
                            }
                        }
                }
            }
        }
    }

    private var routinesList: some View {
        List {
            Section("Create Multi-Stop Routine") {
                TextField("Routine Name (e.g. Campus Loop)", text: $newRoutineName)
                if let pin = session.pin {
                    Button("Add current pin as stop (\(draftStops.count) added)") {
                        draftStops.append(RoutineStop(
                            label: "Stop \(draftStops.count + 1)",
                            latitude: pin.latitude,
                            longitude: pin.longitude,
                            dwellSeconds: 30
                        ))
                    }
                }
                ForEach(draftStops) { s in
                    Text("\(s.label) • \(s.dwellSeconds)s dwell")
                        .font(.caption)
                }
                Button("Save Routine") {
                    session.saveRoutine(name: newRoutineName, stops: draftStops)
                    newRoutineName = ""
                    draftStops.removeAll()
                }
                .disabled(newRoutineName.trimmingCharacters(in: .whitespaces).isEmpty || draftStops.isEmpty)
            }

            Section("Saved Routines") {
                if session.routines.isEmpty {
                    Text("Add stops from map pins to build an automated multi-stop routine.").foregroundStyle(.secondary)
                }
                ForEach(session.routines) { routine in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(routine.name).font(.subheadline.weight(.semibold))
                            Text("\(routine.stops.count) stops").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Run") {
                            session.runRoutine(routine, pairing: pairing)
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    }
                    .swipeActions {
                        Button(role: .destructive) { session.deleteRoutine(routine) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private var historyList: some View {
        List {
            if !session.history.isEmpty {
                Button("Clear History", role: .destructive) { session.clearHistory() }
            }
            ForEach(session.history) { entry in
                Button {
                    session.teleport(to: CLLocationCoordinate2D(latitude: entry.latitude, longitude: entry.longitude), pairing: pairing, label: entry.label)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.label).font(.subheadline.weight(.medium))
                            Spacer()
                            Text(entry.mode).font(.caption2).foregroundStyle(LocusTheme.accent)
                        }
                        Text(String(format: "%.5f, %.5f • %@", entry.latitude, entry.longitude, entry.timestamp.formatted(date: .abbreviated, time: .shortened)))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func placeButton(_ place: SavedPlace) -> some View {
        Button {
            session.teleport(to: place.coordinate, pairing: pairing, label: place.name)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name).foregroundStyle(.primary)
                Text(String(format: "%.5f, %.5f", place.latitude, place.longitude))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
