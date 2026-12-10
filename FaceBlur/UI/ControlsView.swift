import SwiftUI

struct ControlsView: View {
    @EnvironmentObject var store: EditorStore

    var body: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BlurStyle.allCases) { style in
                        let on = store.settings.style == style
                        Button {
                            store.settings.style = style
                        } label: {
                            Text(style.title)
                                .font(.subheadline.weight(on ? .semibold : .regular))
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? Color.accentColor : Color.gray)
                    }
                }
            }

            Picker("Shape", selection: $store.settings.shape) {
                ForEach(MaskShape.allCases) { shape in
                    Text(shape.title).tag(shape)
                }
            }
            .pickerStyle(.segmented)
            .disabled(store.settings.style == .news)

            SliderRow(title: "Strength", value: $store.settings.strength, range: 1...10, step: 1) { "\(Int($0))" }
            SliderRow(title: "Area", value: $store.settings.padding, range: 0...60, step: 5) { "\(Int($0))%" }

            HStack(spacing: 8) {
                ToolButton(title: "Add Area", icon: "rectangle.dashed", on: store.drawMode) {
                    store.drawMode.toggle()
                }
                ToolButton(title: store.showFrames ? "Frames" : "Frames Off",
                           icon: store.showFrames ? "eye" : "eye.slash",
                           on: !store.showFrames) {
                    store.showFrames.toggle()
                }
                ToolButton(title: "Blur All", icon: "checkmark.circle", on: false) {
                    store.enableAll()
                }
                ToolButton(title: "Clear", icon: "eraser", on: false) {
                    store.clearManual()
                }
            }
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: (Double) -> String

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline)
                .frame(width: 70, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            Text(label(value))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

struct ToolButton: View {
    let title: String
    let icon: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(on ? Color.accentColor : Color.gray)
    }
}
