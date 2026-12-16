import SwiftUI

/// Across the top of every screen: each unlocked secret with its time left and its own Lock,
/// Unlock (Touch ID) for the locked ones, and Lock all. Rose while Watch has an unseen alert.
struct VaultStrip: View {
    let secrets: [SecretOps.Info]
    let alerts: Int
    var unlocking: String?
    var onUnlock: (String) -> Void = { _ in }
    let onLock: (String) -> Void
    let onLockAll: () -> Void
    let onOpenWatch: () -> Void
    let onPalette: () -> Void

    static let height: CGFloat = 52

    private var open: [SecretOps.Info] { UnlockMenu.openSoonestFirst(secrets) }

    private var tint: Color? { alerts > 0 ? Theme.warning : open.isEmpty ? nil : Theme.accent }

    private var locked: [SecretOps.Info] { UnlockMenu.order(secrets.filter { !$0.unlocked }) }

    var body: some View {
        HStack(spacing: 12) {
            glyph
            title
            ViewThatFits(in: .horizontal) {
                pills(compact: false)
                pills(compact: true)
                summary
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            if !locked.isEmpty {
                UnlockMenu(locked: locked, unlocking: unlocking, onUnlock: onUnlock)
            }
            if !open.isEmpty {
                Button(action: onLockAll) {
                    Label("Lock all", systemImage: "lock.fill")
                }
                .buttonStyle(.soft)
                .fixedSize()
                .help("Lock every secret now (keyling lock)")
            }
            ViewThatFits(in: .horizontal) {
                searchButton(wide: true)
                searchButton(wide: false)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                Theme.background
                if let tint {
                    LinearGradient(colors: [tint.opacity(0.08), tint.opacity(0)], startPoint: .leading,
                                   endPoint: UnitPoint(x: 0.5, y: 0.5))
                }
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: open.map(\.id))
        .animation(.easeInOut(duration: 0.4), value: alerts > 0)
    }

    private var glyph: some View {
        ZStack {
            if alerts > 0 {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.tint(Theme.warning))
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            } else if !open.isEmpty {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.tint(Theme.accentFill))
                Image(systemName: "lock.open.fill").foregroundStyle(Theme.accent)
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.surfaceRaised)
                Image(systemName: "lock.fill").foregroundStyle(Theme.muted)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var title: some View {
        if alerts > 0 {
            Button(action: onOpenWatch) {
                Text("Watch alert")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .help("Open Watch: \(Plural.count(alerts, "unseen warning"))")
        } else {
            Text(open.isEmpty ? "All locked" : "\(open.count) open")
                .font(.system(size: 13.5, weight: .semibold))
                .fixedSize()
                .contentTransition(.numericText())
        }
    }

    @ViewBuilder
    private func pills(compact: Bool) -> some View {
        if open.isEmpty {
            Text(alerts > 0 ? "Nothing is unlocked" : "The next use asks for Touch ID")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .fixedSize()
        } else {
            HStack(spacing: 6) {
                ForEach(open, id: \.id) { secret in
                    VaultPill(secret: secret, compact: compact) { onLock(secret.id) }
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .fixedSize()
        }
    }

    /// Too narrow for one pill each: which closes first and when.
    @ViewBuilder
    private var summary: some View {
        if let first = open.first {
            Group {
                if let left = UnlockCountdown.remaining(until: first.unlockedUntil) {
                    Text("\(first.id) locks first, in \(Text(timerInterval: left, countsDown: true))")
                } else {
                    Text("\(first.id) and \(open.count - 1) more")
                }
            }
            .font(.system(size: 12.5).monospacedDigit())
            .foregroundStyle(Theme.accent)
            .lineLimit(1)
            .help(open.map(\.id).joined(separator: ", "))
        }
    }

    private func searchButton(wide: Bool) -> some View {
        Button(action: onPalette) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12))
                if wide {
                    Text("Search or run")
                    Spacer(minLength: 8)
                    Text("⌘K")
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.surfaceRaised, in: .rect(cornerRadius: 5))
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.muted)
            .padding(.leading, wide ? 11 : 8)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .frame(width: wide ? 180 : nil)
            .background(Theme.field, in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help("Search or run a command (⌘K)")
        .accessibilityLabel("Search or run a command")
    }
}

/// One unlocked secret: its tile, name, live time left and a Lock button of its own.
private struct VaultPill: View {
    let secret: SecretOps.Info
    let compact: Bool
    let onLock: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            ItemTile(icon: secret.icon, name: secret.id, size: 20, unlocked: true, placeholder: "key.fill")
            if !compact {
                Text(secret.id).fontWeight(.semibold).foregroundStyle(Theme.text).lineLimit(1)
            }
            UnlockCountdown(until: secret.unlockedUntil).monospacedDigit().foregroundStyle(Theme.accent)
            Button(action: onLock) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.text : Theme.muted)
                    .frame(width: 20, height: 20)
                    .background(hovering ? Theme.surfaceRaised : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Lock \(secret.id) now")
            .accessibilityLabel("Lock \(secret.id)")
        }
        .font(.system(size: 12.5))
        .padding(.leading, 4)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(Theme.selection, in: Capsule())
        .help(compact ? secret.id : "")
    }
}

/// Unlock for the locked secrets: one button for one, a menu for several. Each runs the same Touch ID
/// path as `keyling unlock <id>`; while it waits the button says so.
struct UnlockMenu: View {
    let locked: [SecretOps.Info]
    let unlocking: String?
    let onUnlock: (String) -> Void

    /// gh first (the one the user unlocks by hand most), then by name.
    static func order(_ secrets: [SecretOps.Info]) -> [SecretOps.Info] {
        secrets.sorted { ($0.id == "gh" ? 0 : 1, $0.id) < ($1.id == "gh" ? 0 : 1, $1.id) }
    }

    /// The open secrets, soonest to close first: that is the one the user is most likely to care about.
    static func openSoonestFirst(_ secrets: [SecretOps.Info]) -> [SecretOps.Info] {
        secrets.filter(\.unlocked).sorted { closesFirst(($0.unlockedUntil, $0.id), ($1.unlockedUntil, $1.id)) }
    }

    /// Soonest close time first, no close time last, then by name.
    static func closesFirst(_ a: (until: Date?, id: String), _ b: (until: Date?, id: String)) -> Bool {
        (a.until ?? .distantFuture, a.id) < (b.until ?? .distantFuture, b.id)
    }

    var body: some View {
        Group {
            if let unlocking {
                Label("Touch ID for \(unlocking)…", systemImage: "touchid")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Theme.tint(Theme.accentFill), in: Capsule())
                    .phaseAnimator([1.0, 0.55]) { content, o in content.opacity(o) } animation: { _ in .easeInOut(duration: 0.9) }
            } else if locked.count == 1, let only = locked.first {
                Button { onUnlock(only.id) } label: { Label("Unlock \(only.id)", systemImage: "touchid") }
                    .buttonStyle(.soft(Theme.accent))
                    .help("Unlock \(only.id) with Touch ID")
            } else {
                Menu {
                    ForEach(locked) { secret in
                        Button("Unlock \(secret.id)") { onUnlock(secret.id) }
                    }
                } label: {
                    Label("Unlock", systemImage: "touchid")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.soft(Theme.accent))
                .help("Unlock a secret with Touch ID")
            }
        }
        .fixedSize()
    }
}
