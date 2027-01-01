import ServiceManagement
import SwiftUI

// MARK: - Junk Cleaner View

struct JunkCleanerView: View {
    @Bindable var state: AppState
    @State var isConfirmingClean = false

    private var allSelected: Bool {
        !state.junkCategories.isEmpty && state.junkCategories.allSatisfy(\.isSelected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Junk files") {
                state.navigate(to: .overview)
            }

            if let freed = state.lastFreedBytes {
                PulseCard {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(PulseTheme.emerald)
                        Text("Freed \(Formatters.bytes(freed))")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textPrimary)
                        Spacer()
                    }
                }
            }

            PulseCard {
                VStack(alignment: .leading, spacing: 6) {
                    if state.isScanningJunk {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Scanning caches, logs, and dev folders…")
                                .font(.system(size: 12))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                    } else if state.junkCategories.isEmpty {
                        Text("No reclaimable junk found.")
                            .font(.system(size: 12))
                            .foregroundStyle(PulseTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    } else {
                        HStack {
                            Text("Choose what to delete")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(PulseTheme.textMuted)
                            Spacer()
                            Button(allSelected ? "Deselect all" : "Select all") {
                                let target = !allSelected
                                for i in state.junkCategories.indices {
                                    state.junkCategories[i].isSelected = target
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PulseTheme.blueText)
                        }
                        .padding(.bottom, 2)

                        ForEach($state.junkCategories) { $cat in
                            JunkCategoryRow(
                                name: cat.name,
                                subtitle: cat.subtitle,
                                bytes: cat.bytes,
                                isSelected: $cat.isSelected
                            )
                            .padding(.horizontal, -6) // Room for the highlight around the row
                        }
                    }
                }
            }

            if isConfirmingClean {
                HStack {
                    Text("Permanently delete \(Formatters.bytes(state.selectedJunkBytes))?")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(PulseTheme.textPrimary)
                    Spacer()
                    ConfirmDeleteButtons {
                        isConfirmingClean = false
                        state.cleanSelectedJunk()
                    } onCancel: {
                        isConfirmingClean = false
                    }
                }
            } else {
                HStack {
                    PillActionButton(
                        title: "Rescan",
                        disabled: state.isScanningJunk || state.isCleaningJunk
                    ) {
                        state.scanJunk()
                    }

                    Spacer()

                    PillActionButton(
                        title: state.isCleaningJunk
                            ? "Deleting…"
                            : "Delete \(Formatters.bytes(state.selectedJunkBytes))…",
                        tint: PulseTheme.blueText,
                        active: true,
                        disabled: state.isScanningJunk || state.isCleaningJunk || state.selectedJunkBytes == 0
                    ) {
                        isConfirmingClean = true
                    }
                }
            }
        }
        // What was confirmed must be what gets deleted
        .onChange(of: state.junkCategories.map(\.isSelected)) { isConfirmingClean = false }
        .onAppear {
            if state.junkCategories.isEmpty && !state.isScanningJunk {
                state.scanJunk()
            }
        }
    }
}

private struct JunkCategoryRow: View {
    let name: String
    let subtitle: String
    let bytes: UInt64
    @Binding var isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PulseTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(PulseTheme.textMuted)
            }
            Spacer()
            Text(Formatters.bytes(bytes))
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isSelected ? PulseTheme.textPrimary : PulseTheme.textMuted)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? Color.white.opacity(0.05) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { isSelected.toggle() }
        .onHover { hovering = $0 }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @Bindable var state: AppState

    private func settingLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(PulseTheme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var helperStatus: (label: String, color: Color) {
        if !state.helperInstalled { return ("Not installed", PulseTheme.amber) }
        // With the macOS limit the helper only frees up memory, which any version can do.
        if state.needsHelperUpdate { return ("Update needed", PulseTheme.amber) }
        return ("Installed", PulseTheme.emerald)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Settings") {
                state.navigate(to: .overview)
            }

            PulseCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Menu bar")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PulseTheme.textSecondary)

                    Picker("", selection: $state.menuBarStyle) {
                        Text("Icon").tag(MenuBarStyle.iconOnly)
                        Text("Dot").tag(MenuBarStyle.minimalDot)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Divider().opacity(0.2)

                    Toggle(isOn: $state.useFahrenheit) { settingLabel("Show temperature in °F") }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                    Toggle(isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    )) { settingLabel("Open MacPulse at login") }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if LevelPercentageController.isSupported {
                        Toggle(isOn: $state.showsLevelPercentage) { settingLabel("Show % on the volume and brightness bar") }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }

            PulseCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Helper tool")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PulseTheme.textPrimary)
                        Spacer()
                        Text(helperStatus.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(helperStatus.color)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(helperStatus.color.opacity(0.14), in: Capsule())
                    }
                    Text(state.helperInstallError ?? (state.usesNativeLimit
                        ? "Only used to free up memory. macOS handles your charge limit."
                        : "Lets MacPulse limit charging, discharge the battery and free up memory."))
                        .font(.system(size: 10.5))
                        .foregroundStyle(PulseTheme.textSecondary)

                    HStack(spacing: 8) {
                        PillActionButton(
                            title: state.isInstallingHelper ? "Installing…" : (!state.helperInstalled ? "Install…" : state.helperOutdated ? "Update…" : "Reinstall…"),
                            tint: state.helperInstalled ? PulseTheme.textPrimary : PulseTheme.amber,
                            active: !state.helperInstalled,
                            disabled: state.isInstallingHelper
                        ) {
                            state.installHelperWithAdminPrompt()
                        }

                        PillActionButton(title: "Check again") {
                            state.refreshHelperStatus()
                        }
                    }
                    .padding(.top, 2)
                }
            }

            HStack {
                Spacer()
                PillActionButton(title: "Quit MacPulse") { state.quitApp() }
            }
        }
    }
}
