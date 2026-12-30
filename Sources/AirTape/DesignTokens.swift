import SwiftUI

enum Palette {
  static let blue = Color.accentColor
  static let ink = Color.primary
  static let muted = Color.secondary
  static let line = Color(nsColor: .separatorColor).opacity(0.45)
  static let soft = Color(nsColor: .separatorColor).opacity(0.28)
  static let paper = Color(nsColor: .windowBackgroundColor)
  static let pearl = Color(nsColor: .controlBackgroundColor)
  static let hover = Color.primary.opacity(0.07)
  static let red = Color.red
  static let green = Color.green
  static let amber = Color.orange
}

private struct RecordingPillStyle: ButtonStyle {
  let tint: Color
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let pressed = enabled && configuration.isPressed
    let label = configuration.label
      .foregroundStyle(.white)
      .contentShape(Capsule())

    Group {
      if #available(macOS 26.0, *) {
        label.glassEffect(.regular.tint(tint).interactive(enabled), in: Capsule())
      } else {
        label.background(tint, in: Capsule())
      }
    }
    .brightness(pressed ? -0.12 : (enabled && hovered ? 0.06 : 0))
    .opacity(enabled ? 1 : 0.5)
    .onHover { hovered = $0 }
  }
}

extension View {
  func recordingPillStyle(recording: Bool) -> some View {
    buttonStyle(RecordingPillStyle(tint: recording ? .red : .accentColor))
      .controlSize(.large)
  }

  @ViewBuilder
  func secondaryCapsule(compact: Bool = false) -> some View {
    let pill = buttonBorderShape(.capsule).controlSize(compact ? .small : .regular)
    if #available(macOS 26.0, *) {
      pill.buttonStyle(.glass)
    } else {
      pill.buttonStyle(.bordered)
    }
  }
}

struct SubtleIconButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.labelStyle(.iconOnly).modifier(IconHover(pressed: configuration.isPressed))
  }
}

private struct IconHover: ViewModifier {
  let pressed: Bool
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  func body(content: Content) -> some View {
    let active = enabled && (hovering || pressed)
    content.frame(width: 26, height: 26)
      .foregroundStyle(active ? Color.primary : .secondary)
      .background(active ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .opacity(enabled ? 1 : 0.45)
  }
}

enum SurfaceRole { case content, sidebar }

struct CardSurface: ViewModifier {
  var role: SurfaceRole = .content
  var padding: CGFloat = 16
  var hovered = false
  @Environment(\.pixelLength) private var pixel

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    let sidebar = role == .sidebar
    content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
      .background(sidebar ? Color.primary.opacity(0.045) : Palette.pearl, in: shape)
      .overlay {
        shape.fill(Color.primary.opacity(hovered && !sidebar ? 0.025 : 0))
          .strokeBorder(sidebar ? Palette.hover : Color(nsColor: .separatorColor).opacity(0.42),
                        lineWidth: pixel)
          .allowsHitTesting(false)
      }
  }
}

struct SegmentedLevelMeter: View {
  let db: Float
  let color: Color
  var body: some View {
    HStack(spacing: 2) {
      ForEach(0..<24, id: \.self) { i in
        let threshold = Float(i) * 2.5 - 60
        RoundedRectangle(cornerRadius: 1.5).fill(
          db <= threshold
            ? Color.primary.opacity(0.11)
            : (threshold >= -6 ? Palette.amber : color)
        ).frame(maxWidth: .infinity)
      }
    }.frame(height: 9)
  }
}
struct Badge: View {
  let text: String
  var color = Palette.muted
  var body: some View {
    Text(text).lineLimit(1).font(.system(size: 11, weight: .medium)).foregroundStyle(color).padding(
      .horizontal, 8
    ).padding(.vertical, 3).background(color.opacity(0.12), in: Capsule())
  }
}
struct IconAction: View {
  let title: String
  let symbol: String
  let action: () -> Void
  init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.action = action
  }
  var body: some View {
    Button(title, systemImage: symbol, action: action).buttonStyle(SubtleIconButtonStyle()).help(
      title)
  }
}
