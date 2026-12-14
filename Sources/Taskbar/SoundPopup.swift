import SwiftUI

struct SoundPopup: View {
    @ObservedObject var catalog: AppCatalog
    let dismiss: () -> Void
    @ObservedObject private var mixer = AudioMixer.shared
    @State private var devices = false
    @State private var general: Double?

    var body: some View {
        VStack(spacing: 12) {
            Picker("Mixer", selection: $devices) {
                Text("Applications").tag(false)
                Text("Devices").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if devices { deviceList } else { applicationList }
            Divider()
            HStack {
                if catalog.visibility.includes("com.apple.systempreferences") {
                    Button("Sound Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                        dismiss()
                    }
                    .focusEffectDisabled()
                }
                Spacer()
                if devices && mixer.rules != MixerRules() {
                    Button("Reset device rules") { mixer.resetDevices() }
                } else if !devices && !mixer.levels.isEmpty && !catalog.isPresenting {
                    Button("Reset app volumes") { mixer.resetApps() }
                }
            }.controlSize(.small)
        }
        .onAppear { mixer.setOpen(true) }
        .onDisappear { mixer.setOpen(false) }
    }

    private var applicationList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("General").font(.headline)
                Spacer()
                Text(mixer.output?.name ?? "No output").foregroundStyle(.secondary).lineLimit(1)
            }
            if let output = mixer.output {
                volumeRow("General", volume: Binding(get: { general ?? output.volume ?? 0 }, set: {
                    general = $0
                    output.setVolume($0)
                }), canSet: output.canSetVolume, muted: output.isMuted == true, canMute: output.canMute,
                   mute: { output.setMuted(output.isMuted != true); mixer.refreshOutput() },
                   end: { general = nil; mixer.refreshOutput() })
            }
            Divider()
            let active = mixer.applications.filter { catalog.visibility.includes($0.id) }
            if active.isEmpty {
                Spacer()
                Label("Apps appear here when they play audio.", systemImage: "waveform")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(active) { app in
                            let level = mixer.levels[app.id] ?? MixLevel()
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(nsImage: app.icon).resizable().frame(width: 20, height: 20)
                                    Text(app.name).fontWeight(.medium).lineLimit(1)
                                    Spacer()
                                    if mixer.errors[app.id] != nil {
                                        if catalog.visibility.includes("com.apple.systempreferences") {
                                            Button("Privacy…") { WindowPreviews.openCaptureSettings(); dismiss() }
                                                .controlSize(.small)
                                        }
                                        Button("Retry") { mixer.retry(app) }.controlSize(.small)
                                    }
                                }
                                volumeRow(app.name, volume: Binding(get: { level.volume }, set: {
                                    mixer.setLevel(MixLevel(volume: $0, muted: false), for: app)
                                }), canSet: true, muted: level.muted, canMute: true, mute: {
                                    mixer.setLevel(MixLevel(volume: level.volume, muted: !level.muted), for: app)
                                })
                                if let error = mixer.errors[app.id] {
                                    Text(error).font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }
                    }.padding(.trailing, 6)
                }
            }
        }
        .onChange(of: mixer.output?.device) { general = nil }
    }

    private func volumeRow(_ name: String, volume: Binding<Double>, canSet: Bool, muted: Bool,
                           canMute: Bool, mute: @escaping () -> Void, end: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 10) {
            Button(action: mute) {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 22)
            }
            .buttonStyle(.plain).disabled(!canMute)
            .accessibilityLabel((muted ? "Unmute " : "Mute ") + name)
            if canSet {
                Slider(value: volume, in: 0...1, onEditingChanged: { if !$0 { end() } })
                    .accessibilityLabel(name + " volume")
                Text(volume.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().frame(width: 42, alignment: .trailing)
            } else {
                Text("Volume controlled by device").foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Select a device to use it now. Star a default for startup and reconnects.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(AudioSide.allCases, id: \.self) { side in
                        Label(side.rawValue, systemImage: side == .output ? "speaker.wave.2" : "mic")
                            .font(.headline).padding(.top, 4)
                        let rows = mixer.devices.filter { $0.side == side }
                        if rows.isEmpty { Text("No devices connected").foregroundStyle(.secondary) }
                        ForEach(rows) { device in deviceRow(device) }
                        if side == .output { Divider().padding(.vertical, 3) }
                    }
                }.padding(.trailing, 5)
            }
            if let warning = mixer.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
        }
    }

    private func deviceRow(_ device: MixerDevice) -> some View {
        let current = mixer.current[device.side] == device.object
        let favorite = mixer.rules.preferred[device.side.rawValue] == device.id
        let disabled = mixer.rules.disabled.contains(device.id)
        let reserved = mixer.reservations.held[device.id] != nil
        let action = disabled ? "Enable" : device.exclusive ? "Disable" : "Avoid"
        return HStack(spacing: 8) {
            Button { mixer.select(device) } label: {
                HStack {
                    Image(systemName: current ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(current ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name).lineLimit(1).truncationMode(.middle)
                        if disabled {
                            Text(reserved ? "Disabled while Taskbar runs" : "Avoided · not locked")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(disabled).help(device.name)
                .accessibilityAddTraits(current ? .isSelected : [])
            ShelfPinButton(symbol: "star", selected: favorite,
                           label: (favorite ? "Clear default " : "Set default ") + device.name) {
                mixer.favorite(device)
            }
            .disabled(disabled)
            Button(action) { mixer.toggleDisabled(device) }.controlSize(.small).frame(width: 64)
                .accessibilityLabel(action + " " + device.name + " " + device.side.rawValue)
        }
        .frame(minHeight: 32)
    }
}
