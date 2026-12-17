import AppKit
import SwiftUI

/// The update window, laid out like a Mac app updater: icon and headline, what's new, then a
/// progress bar with named stages. The raw build output stays behind "Show details".
struct UpdateView: View {
    static let width: CGFloat = 540
    /// Drawn from the same code as the bundle's icon, so it shows the same in a test or a dev run.
    private static let icon = (try? IconRenderer.png(size: 128)).flatMap(NSImage.init(data:)) ?? NSApp.applicationIconImage ?? NSImage()

    @ObservedObject var center: UpdateCenter
    /// The user picked "Build latest main" instead of the release.
    @State private var showingMain = false
    @State private var detailsOpen: Bool

    init(center: UpdateCenter, detailsOpen: Bool = false) {
        self.center = center
        _detailsOpen = State(initialValue: detailsOpen)
    }

    private var shownOffer: UpdateOffer? { showingMain ? center.latestMain : center.offer }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            switch center.activity {
            case .running(let p): running(p)
            case .failed(let summary, let p): failed(summary, p)
            case .fallback(let reason, _): fallback(reason)
            case .idle, .checking:
                if let offer = shownOffer { available(offer) } else { upToDate }
            }
            footer
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(width: Self.width, alignment: .leading)
        .background {
            GeometryReader { geo in
                LivingField(mood: mood, lens: UnitPoint(x: 1 - 70 / Self.width, y: 62 / max(geo.size.height, 1)), lensHeight: 64,
                            progress: progress, veiled: true)
            }
            .background(Theme.background)
        }
        .animation(Motion.change, value: phase)
    }

    /// Light gathers into the keyhole as the update runs, blooms when it restarts, turns rose when it fails.
    private var mood: LivingField.Mood {
        switch center.activity {
        case .running(let p): p.stage == .restarting ? .success : .working
        case .failed: .failure
        case .idle, .checking, .fallback: .locked
        }
    }

    private var progress: Double {
        if case .running(let p) = center.activity { return p.fraction }
        return 0
    }

    /// What the window shows, without the build output: every batch of log lines changes
    /// `center.activity`, and animating the whole window on each made the bar and labels stutter.
    private var phase: String {
        switch center.activity {
        case .running(let p): "running \(p.stage.rawValue)"
        case .failed: "failed"
        case .fallback: "fallback"
        case .checking: "checking"
        case .idle: "idle"
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            mark
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                Text(subline)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var mark: some View {
        Image(nsImage: Self.icon).resizable()
    }

    private var headline: String {
        switch center.activity {
        case .running(let p): return p.stage == .restarting ? "Restarting Keyling" : "Updating Keyling"
        case .failed: return "The update did not finish"
        case .fallback(_, let offer): return "Keyling \(offer.title) can't be downloaded"
        case .idle, .checking:
            guard let offer = shownOffer else { return "Keyling is up to date" }
            return showingMain ? "Build Keyling from \(offer.title)" : "Keyling \(offer.title) is available"
        }
    }

    private var subline: String {
        let have = "You have \(center.installed.label)."
        switch center.activity {
        case .running(let p):
            if p.prebuilt, p.stage == .downloading, let offer = center.offer { return "Downloading \(offer.title) from GitHub…" }
            return "\(p.stage.title)…"
        case .failed: return "Your current Keyling stays as it is."
        case .fallback: return "Nothing changed. Keyling can build it on this Mac instead."
        case .checking: return "Checking GitHub for a new release…"
        case .idle:
            if let notice = center.notice { return notice }
            if shownOffer != nil { return have + (showingMain ? " This builds unreleased work on your Mac." : " Install it now?") }
            return have + (center.lastChecked.map { " Last checked \(BuildStamp.format($0, "d MMM, HH:mm"))." } ?? "")
        }
    }

    // MARK: States

    private func available(_ offer: UpdateOffer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            whatsNew(offer)
            ForEach(offer.blockers, id: \.self) { Banner(text: $0, systemImage: "exclamationmark.triangle", color: Theme.warning) }
            if offer.blockers.isEmpty {
                Label("macOS will ask for the signing keychain password, then to use the key.", systemImage: "key")
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder
    private func whatsNew(_ offer: UpdateOffer) -> some View {
        let lines = offer.notes.isEmpty ? offer.commits.map(\.subject) : offer.notes
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "What's new")
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if lines.isEmpty {
                        Text("No list of changes for this version.").foregroundStyle(Theme.muted)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Theme.faint).frame(width: 4, height: 4).offset(y: -3)
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if offer.notes.isEmpty, offer.more > 0 {
                        Text("and \(Plural.count(offer.more, "more change"))").foregroundStyle(Theme.muted)
                    }
                }
                .font(.callout)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .card()
        }
    }

    private var upToDate: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let refusal = center.refusal {
                Banner(text: refusal, systemImage: "exclamationmark.shield", color: Theme.warning)
            }
            if let main = center.latestMain {
                Button("Build latest main (\(main.target.prefix(7))\(main.changeCount > 0 ? ", " + Plural.count(main.changeCount, "change") : ""))…") {
                    showingMain = true
                }
                .buttonStyle(.link)
                .font(.callout)
            }
        }
    }

    private func running(_ p: UpdateProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressTrack(fraction: p.fraction, working: p.stage != .restarting)
            HStack(spacing: 0) {
                ForEach(UpdateStage.route(prebuilt: p.prebuilt), id: \.self) { stage in
                    StageLabel(stage: stage, current: p.stage)
                        .frame(maxWidth: .infinity, alignment: stage == .downloading ? .leading : stage == .restarting ? .trailing : .center)
                }
            }
            if p.stage <= .signing {
                Label("macOS will ask for the signing keychain password, then to use the key.", systemImage: "key")
                    .font(.callout)
                    .foregroundStyle(p.stage == .signing ? Theme.text : Theme.muted)
            }
            details(p.log)
        }
    }

    private func failed(_ summary: String, _ p: UpdateProgress?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Banner(text: summary, systemImage: "exclamationmark.triangle", color: Theme.warning)
            if let path = p?.logPath {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(title: "Log")
                    CommandRow(command: path).card()
                }
            }
            if let log = p?.log, !log.isEmpty { details(log) }
        }
    }

    private func fallback(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Banner(text: reason, systemImage: "exclamationmark.triangle", color: Theme.warning)
            Label("Building takes a few minutes. macOS will ask for Touch ID, then for the signing keychain password.", systemImage: "hammer")
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func details(_ log: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(Motion.change) { detailsOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(detailsOpen ? 90 : 0))
                    Text(detailsOpen ? "Hide details" : "Show details")
                }
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if detailsOpen {
                ScrollView {
                    Text(log.suffix(400).joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: 160)
                .background(Theme.well, in: .rect(cornerRadius: 10))
                .transition(.arrive)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle("Check automatically", isOn: $center.autoCheck)
                .toggleStyle(.checkbox)
                .font(.callout)
            Spacer(minLength: 12)
            buttons
        }
        .controlSize(.large)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var buttons: some View {
        switch center.activity {
        case .running(let p):
            Button("Cancel") { center.cancel() }
                .disabled(!p.cancellable)
        case .failed:
            Button("Close") { center.dismissFailure() }
            if let offer = shownOffer, offer.blockers.isEmpty {
                Button("Try Again") { center.install(offer) }.buttonStyle(.accent)
            }
        case .fallback(_, let offer):
            Button("Close") { center.dismissFailure() }
            Button("Build on This Mac") { center.install(offer, prebuilt: false) }.buttonStyle(.accent)
        case .idle, .checking:
            if let offer = shownOffer {
                Button(showingMain ? "Back" : "Later") {
                    if showingMain { showingMain = false } else { NSApp.keyWindow?.performClose(nil) }
                }
                Button(showingMain ? "Build and Restart" : "Update and Restart") { center.install(offer) }
                    .buttonStyle(.accent)
                    .disabled(!offer.blockers.isEmpty)
            } else {
                Button("Check Now") { center.check() }
                    .disabled(center.activity == .checking)
            }
        }
    }
}

/// One named stage under the progress bar: done, current or still ahead. The mark sits in a fixed
/// slot and the weight never changes, so the labels hold still as the stages pass.
private struct StageLabel: View {
    let stage: UpdateStage
    let current: UpdateStage

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: stage < current ? "checkmark.circle.fill" : stage == current ? "circle.inset.filled" : "circle")
                .font(.system(size: 10, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 12)
            Text(stage == .downloading ? "Download" : stage == .verifying ? "Check" : stage.title)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(stage == current ? Theme.accent : stage < current ? Theme.muted : Theme.faint)
        .lineLimit(1)
    }
}
