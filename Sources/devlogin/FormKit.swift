import AppKit
import SwiftUI

// MARK: - Form building blocks

/// Settings-style group: a title above one rounded surface holding divided rows.
struct FormSection<Content: View>: View {
    let title: String
    let footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content }
                .background(.background.opacity(0.65), in: .rect(cornerRadius: Theme.cardRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                        .strokeBorder(.separator, lineWidth: 0.5)
                }
            if let footer {
                Text(.init(footer))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }
}

struct FormRow<Content: View>: View {
    let label: String
    let alignment: VerticalAlignment
    @ViewBuilder let content: Content
    @FocusState private var focused: Bool

    init(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.label = label
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 12) {
            Text(label)
                .foregroundStyle(focused ? Theme.accent : .secondary)
                .frame(width: Theme.labelWidth, alignment: .leading)
            content
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, 14)
    }
}

struct RowNote: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            RowDivider()
            Label(text, systemImage: systemImage)
                .font(.callout)
                .foregroundStyle(color)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Segmented control where a neutral pill slides to the selected option.
struct PillPicker<Value: Hashable, Content: View>: View {
    let options: [Value]
    @Binding var selection: Value
    @ViewBuilder let label: (Value) -> Content
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { selection = option }
                } label: {
                    label(option)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(selection == option ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if selection == option {
                                Capsule()
                                    .fill(.background)
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

/// Environment choice; color only lives in the dots.
struct EnvironmentPicker: View {
    @Binding var selection: AccountEnvironment

    var body: some View {
        PillPicker(options: AccountEnvironment.allCases, selection: $selection) { env in
            HStack(spacing: 6) {
                EnvironmentDot(environment: env)
                Text(env.label)
            }
        }
    }
}

struct PlatformPicker: View {
    @Binding var selection: LoginPlatform

    var body: some View {
        PillPicker(options: LoginPlatform.allCases, selection: $selection) { platform in
            Label(platform.label, systemImage: platform.symbol)
        }
    }
}

extension LoginPlatform {
    var symbol: String {
        switch self {
        case .both: "laptopcomputer.and.iphone"
        case .web: "globe"
        case .mobile: "iphone"
        }
    }
}

/// The pixel robot that sleeps when agents are locked out and blinks now and then when awake.
struct BlinkingRobot: View {
    let awake: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.12)
            PixelSpriteView(sprite: Sprites.robot(awake: awake, blink: awake && tick % 32 == 0))
        }
        .keyframeAnimator(initialValue: 1.0, trigger: awake) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(1.2, duration: 0.12)
            SpringKeyframe(1.0, duration: 0.3)
        }
    }
}

struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Theme.accent : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .help("Copy command")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
