import SwiftUI
import Localization

// General settings render model state and delegate all actions to MainWindowModel.

struct GeneralPage: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        let general = model.general
        PageScroll {
            SectionHeader(title: L10n.tr("title", table: "Language"))
            SettingRow(caption: L10n.tr(model.languageRestartRequired ? "restartRequired" : "restartHint", table: "Language")) {
                Picker(L10n.tr("title", table: "Language"), selection: Binding(
                    get: { model.languageSelection }, set: { model.selectLanguage($0) }
                )) {
                    ForEach(LanguagePreference.allCases, id: \.self) { preference in
                        Text(L10n.tr(preference.rawValue, table: "Language")).tag(preference)
                    }
                }
                .accessibilityLabel(L10n.tr("title", table: "Language"))
                .accessibilityHint(L10n.tr("accessibilityHint", table: "Language"))
            }
            SectionDivider()
            SectionHeader(title: "系统")
            SettingRow(caption: general.permissionCaption) {
                permission(general.accessibilityName, granted: general.accessibilityGranted)
                permission(general.screenCaptureName, granted: general.screenCaptureGranted)
                Button("授权引导…", action: model.openPermissionGuide).contentButtonStyle()
            }
            SettingRow(caption: "开机后常驻菜单栏；屏幕排列变化时才能自动恢复。") {
                HStack(spacing: 8) {
                    FieldLabel(text: "登录时启动")
                    Toggle("登录时启动", isOn: Binding(get: { general.loginLaunchChecked },
                                                   set: { _ in model.toggleLoginLaunch() }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                }
            }
            SectionDivider()
            SectionHeader(title: "恢复")
            SettingRow(caption: "把窗口放回最近一次恢复之前的位置。") {
                HStack(spacing: 8) {
                    FieldLabel(text: "撤销上次恢复")
                    Button("撤销", action: model.undoLastRestore).contentButtonStyle().disabled(!general.canUndo)
                }
            }
            SectionDivider()
            SectionHeader(title: "数据")
            SettingRow(caption: general.dataCaption) {
                HStack(spacing: 8) {
                    FieldLabel(text: "预设文件夹")
                    Button("在访达中显示", action: model.openPresetsFolder).contentButtonStyle()
                }
                HStack(spacing: 8) {
                    FieldLabel(text: "日志")
                    Button("在访达中显示", action: model.openLogsFolder).contentButtonStyle()
                }
            }
        }
    }

    private func permission(_ name: String, granted: Bool) -> some View {
        HStack(spacing: 6) {
            FieldLabel(text: name)
            StatusDot(color: granted ? .green : .yellow)
                .help(GeneralPageState.permissionDotHelp(granted: granted))
        }
    }
}
