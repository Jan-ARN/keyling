import SwiftUI

/// Across the top of every screen: each unlocked secret with its time left and its own Lock, and
/// Lock all. Red while Watch has an unseen alert.
struct VaultStrip: View {
    let secrets: [SecretOps.Info]
    let alerts: Int
    let onLock: (String) -> Void
    let onLockAll: () -> Void
    let onOpenWatch: () -> Void
    let onPalette: () -> Void

    static let height: CGFloat = 52

    /// Soonest to close first.
    private var open: [SecretOps.Info] {
        secrets.filter(\.unlocked).sorted { ($0.unlockedUntil ?? .distantFuture, $0.id) < ($1.unlockedUntil ?? .distantFuture, $1.id) }
    }

    private var tint: Color? { alerts > 0 ? Theme.warning : open.isEmpty ? nil : Theme.accent }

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
            if !open.isEmpty {
                Button(action: onLockAll) {
                    Label("Lock all", systemImage: "lock.fill")
                }
                .controlSize(.small)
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
                    LinearGradient(colors: [tint.opacity(0.15), tint.opacity(0)], startPoint: .leading,
                                   endPoint: UnitPoint(x: 0.6, y: 0.5))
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
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.warning)
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.background)
            } else if !open.isEmpty {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "lock.open.fill").foregroundStyle(Theme.onAccent)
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
            // One clock read for both: a second read could land past `until` and trap the range.
            let now = Date.now
            Group {
                if let until = first.unlockedUntil, until > now {
                    Text("\(first.id) locks first, in \(Text(timerInterval: now...until, countsDown: true))")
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
            .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke) }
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

    var body: some View {
        HStack(spacing: 6) {
            ItemTile(icon: secret.icon, name: secret.id, size: 20, unlocked: true, placeholder: "key.fill")
            if !compact {
                Text(secret.id).fontWeight(.semibold).lineLimit(1)
            }
            UnlockCountdown(until: secret.unlockedUntil).monospacedDigit()
            Button(action: onLock) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background(Theme.accentFill.opacity(0.18), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Lock \(secret.id) now")
            .accessibilityLabel("Lock \(secret.id)")
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Theme.accent)
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(Theme.accentFill.opacity(0.14), in: Capsule())
        .help(compact ? secret.id : "")
    }
}
