import Localization
import SwiftUI

// About page (ui-refactor 03, spec §5.6), using the Swish composition without permission rows.
// 34pt heavy title with a transparent app subject; visible height is cap height × 1.1 × 1.2, baseline aligned.
// Three 13pt rows with secondary icons: author, repository link, and local data counts.
// A divider precedes the version and GitHub release notes link; no third-party library section is needed.

enum AboutLinks {
    static let repositoryText = "github.com/lkangd/winductor"
    static let repository = URL(string: "https://github.com/lkangd/winductor")!
    static let releases = URL(string: "https://github.com/lkangd/winductor/releases")!
}

struct AboutPage: View {
    @ObservedObject var model: MainWindowModel
    var localization: Localization = L10n.current
    @Environment(\.openURL) private var openURL

    /// The title font is shared with Text and used only to measure cap height.
    static let titleFont = NSFont.systemFont(ofSize: 34, weight: .heavy)

    /// Transparent app subject cropped to its visible bounds; omitted if unavailable.
    private static let subject = BrandAssets.appIconSubject()

    /// Increase the previous 1.1× subject by 20%, preserving aspect ratio and bottom baseline alignment.
    static func subjectSize(for image: NSImage) -> CGSize {
        let height = titleFont.capHeight * 1.1 * 1.2
        return CGSize(width: height * image.size.width / image.size.height, height: height)
    }

    var body: some View {
        PageScroll {
            // The image's bottom is its first baseline, aligned with the title's W.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Winductor").font(.system(size: 34, weight: .heavy))
                if let subject = Self.subject {
                    let size = Self.subjectSize(for: subject)
                    Image(nsImage: subject).resizable().interpolation(.high).frame(width: size.width, height: size.height)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                infoRow("c.circle") { Text("lkangd") }
                infoRow("globe") {
                    Link(AboutLinks.repositoryText, destination: AboutLinks.repository)
                        .help(AboutLinks.repository.absoluteString)
                }
                infoRow("rectangle.3.group") { Text(model.state.aboutStatsText) }
            }
            .padding(.top, 10)
            SectionDivider()
            HStack(spacing: 12) {
                FieldLabel(text: localization.format("about.version", table: "Shell", model.version))
                Button { openURL(AboutLinks.releases) } label: {
                    // One Text shares a baseline; separate HStack glyph boxes misalign inside legacy native buttons.
                    (Text(localization.text("about.releaseNotes", table: "Shell")) + Text(" ") + Text(Image(systemName: "chevron.right")).baselineOffset(0.25))
                        .imageScale(.small)
                        .accessibilityLabel(localization.text("about.releaseNotes", table: "Shell"))
                }
                .contentButtonStyle()
            }
        }
    }

    private func infoRow(_ symbol: String, @ViewBuilder _ text: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).resizable().scaledToFit().frame(width: 13, height: 13).foregroundStyle(.secondary)
            text().font(.system(size: 13))
        }
    }
}
