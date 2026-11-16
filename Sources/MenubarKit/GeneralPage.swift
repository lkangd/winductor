import SwiftUI
import Localization

// General settings render model state and delegate all actions to MainWindowModel.

struct GeneralPage: View {
    @ObservedObject var model: MainWindowModel
    var localization: Localization = L10n.current

    var body: some View {
        let general = model.general
        PageScroll {
            SectionHeader(title: localization.text("title", table: "Language"))
            SettingRow(caption: localization.text(model.languageRestartRequired ? "restartRequired" : "restartHint", table: "Language")) {
                Picker(localization.text("title", table: "Language"), selection: Binding(
                    get: { model.languageSelection }, set: { model.selectLanguage($0) }
                )) {
                    ForEach(LanguagePreference.allCases, id: \.self) { preference in
                        Text(localization.text(preference.rawValue, table: "Language")).tag(preference)
                    }
                }
                .accessibilityLabel(localization.text("title", table: "Language"))
                .accessibilityHint(localization.text("accessibilityHint", table: "Language"))
            }
            SectionDivider()
            SectionHeader(title: localization.text("general.system", table: "Shell"))
            SettingRow(caption: general.permissionCaption) {
                permission(general.accessibilityName, granted: general.accessibilityGranted)
                permission(general.screenCaptureName, granted: general.screenCaptureGranted)
                Button(localization.text("general.guide", table: "Shell"), action: model.openPermissionGuide).contentButtonStyle()
            }
            SettingRow(caption: localization.text("general.loginCaption", table: "Shell")) {
                HStack(spacing: 8) {
                    FieldLabel(text: localization.text("general.login", table: "Shell"))
                    Toggle(localization.text("general.login", table: "Shell"), isOn: Binding(get: { general.loginLaunchChecked },
                                                   set: { _ in model.toggleLoginLaunch() }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                }
            }
            SectionDivider()
            SectionHeader(title: localization.text("general.restore", table: "Shell"))
            SettingRow(caption: localization.text("general.undoCaption", table: "Shell")) {
                HStack(spacing: 8) {
                    FieldLabel(text: localization.text("menu.undo", table: "Shell"))
                    Button(localization.text("general.undo", table: "Shell"), action: model.undoLastRestore).contentButtonStyle().disabled(!general.canUndo)
                }
            }
            SectionDivider()
            SectionHeader(title: localization.text("general.data", table: "Shell"))
            SettingRow(caption: general.dataCaption) {
                HStack(spacing: 8) {
                    FieldLabel(text: localization.text("general.presetsFolder", table: "Shell"))
                    Button(localization.text("general.finder", table: "Shell"), action: model.openPresetsFolder).contentButtonStyle()
                }
                HStack(spacing: 8) {
                    FieldLabel(text: localization.text("general.logs", table: "Shell"))
                    Button(localization.text("general.finder", table: "Shell"), action: model.openLogsFolder).contentButtonStyle()
                }
            }
        }
    }

    private func permission(_ name: String, granted: Bool) -> some View {
        HStack(spacing: 6) {
            FieldLabel(text: name)
            StatusDot(color: granted ? .green : .yellow)
                .help(GeneralPageState.permissionDotHelp(granted: granted, localization: localization))
        }
    }
}
