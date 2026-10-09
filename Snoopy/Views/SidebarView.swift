import SwiftUI
import SnoopyCore

struct SidebarView: View {
    @EnvironmentObject var controller: AppController
    @EnvironmentObject var store: CaptureStore

    private var selectedAppIsRunning: Bool {
        controller.selectedApp.map { controller.runningApps[$0.bundleId] != nil } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            List {
                Section {
                    Picker("Device", selection: $controller.selectedDevice) {
                        ForEach(controller.devices) { d in
                            Text("\(d.name) · \(d.runtime)").tag(Optional(d))
                        }
                        if controller.devices.isEmpty {
                            Text("No booted simulators").tag(Optional<SimDevice>.none)
                        }
                    }
                    .labelsHidden()
                } header: {
                    HStack {
                        Text("Simulator")
                        Spacer()
                        // Refreshing is automatic now (see AppController.startDeviceWatch),
                        // so this is a nudge rather than the only way to notice a new device.
                        if controller.isLoadingDevices {
                            ProgressView().controlSize(.small).scaleEffect(0.6)
                        } else {
                            Button { Task { await controller.refreshDevices() } } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless).font(.caption2)
                        }
                    }
                }

                Section {
                    if controller.isLoadingApps {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).scaleEffect(0.6)
                            Text("Reading installed apps…").font(.caption).foregroundStyle(.secondary)
                        }
                    } else if controller.apps.isEmpty {
                        Text(controller.selectedDevice == nil
                             ? "Boot a simulator to choose an app"
                             : "No user apps installed")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                    ForEach(controller.apps) { app in
                        HStack {
                            Image(systemName: "app.dashed")
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name).lineLimit(1)
                                Text(app.bundleId).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if controller.runningApps[app.bundleId] != nil {
                                Circle().fill(.green).frame(width: 6, height: 6)
                                    .help("Running — Attach can capture it without a relaunch")
                            }
                            if controller.selectedApp == app { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { controller.selectedApp = app }
                    }
                } header: {
                    Text("App to capture")
                }
            }
            .listStyle(.sidebar)

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                // "Launch" rather than a second play glyph: the toolbar's record control is
                // what starts and stops capture, and having two play buttons that meant
                // different things was the clearest source of confusion in the old UI.
                Button { Task { await controller.launchSelected() } } label: {
                    HStack {
                        if controller.isLaunching {
                            ProgressView().controlSize(.small).scaleEffect(0.7)
                        } else {
                            Image(systemName: "arrow.up.forward.app.fill")
                        }
                        Text(controller.isLaunching ? "Launching…" : "Launch with Snoopy")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.selectedApp == nil || controller.isLaunching || controller.isAttaching)

                Button { Task { await controller.attachSelected() } } label: {
                    HStack {
                        if controller.isAttaching {
                            ProgressView().controlSize(.small).scaleEffect(0.7)
                        } else {
                            Image(systemName: "link")
                        }
                        Text(controller.isAttaching ? "Attaching…" : "Attach to Running App")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(!selectedAppIsRunning || controller.isLaunching || controller.isAttaching)
                .help(selectedAppIsRunning
                      ? "Capture the app as it runs now, without relaunching it. Needs a debug build, and Xcode's debugger must not be attached."
                      : "Start the app with bazel run, simctl or the Home Screen and it can be attached here. For Xcode runs, use Capture Xcode runs.")

                Toggle(isOn: Binding(get: { controller.capturesXcodeRuns },
                                     set: { controller.setCapturesXcodeRuns($0) })) {
                    Text("Capture Xcode runs").font(.caption)
                }
                .toggleStyle(.checkbox)
                .help("Every app you run from Xcode on a simulator is captured while Snoopy is open. Adds a few lines to ~/.lldbinit-Xcode; unticking removes them.")

                if !store.isRecording {
                    Label("Capture is paused", systemImage: "pause.circle")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            .padding(12)
        }
    }
}
