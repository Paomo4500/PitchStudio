import SwiftUI

struct TuningSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: Studio

    var body: some View {
        SheetFrame(title: "基准音高") {
            VStack(spacing: 17) {
                VStack(spacing: 5) {
                    Text(String(format: "%.0f Hz", studio.a4))
                        .font(.system(size: 48, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.text)
                        .monospacedDigit()
                        .contentTransition(.numericText(value: studio.a4))
                        .animation(reduceMotion ? nil : StudioMotion.fade, value: studio.a4)
                        .accessibilityIdentifier("tuningValue")
                    Text("A4 · 十二平均律")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                }
                Slider(value: Binding(get: { studio.a4 }, set: { studio.a4 = $0 }),
                       in: 415...466, step: 1)
                    .accessibilityLabel("A4 频率")
                HStack(spacing: 8) {
                    ForEach([432.0, 440.0, 442.0], id: \.self) { frequency in
                        Button {
                            studio.a4 = frequency
                        } label: {
                            Text(String(format: "%.0f Hz", frequency))
                        }
                        .buttonStyle(TransportStyle(foreground: studio.a4 == frequency ? Theme.background : Theme.text,
                                                    background: studio.a4 == frequency ? Theme.lavender : Theme.inset,
                                                    bordered: studio.a4 != frequency, height: 44))
                    }
                }
            }
            .padding(16)
            .modifier(Panel())
        }
        .presentationDetents([.medium, .large])
    }
}

struct LibrarySheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete: Recording?

    var body: some View {
        SheetFrame(title: "录音库") {
            if studio.library.isEmpty {
                VStack(spacing: 11) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 31, weight: .light))
                        .foregroundStyle(Theme.lavender)
                    Text("还没有保存的录音")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("录音结束后，点「保存」即可在这里回看。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(24)
                .modifier(Panel())
                .transition(.opacity)
            } else {
                VStack(spacing: 9) {
                    ForEach(studio.library, id: \.details.id) { item in
                        HStack(spacing: 4) {
                            Button {
                                studio.open(item)
                                dismiss()
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: "waveform")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Theme.lavender)
                                        .frame(width: 39, height: 39)
                                        .background(Theme.lavender.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(item.details.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                        Text(item.details.date.formatted(.dateTime.year().month().day().hour().minute()))
                                            .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                                    }
                                    .lineLimit(1)
                                    Spacer(minLength: 3)
                                    Text(timestamp(item.details.duration))
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Theme.secondary)
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressFeedback())
                            .accessibilityIdentifier("savedRecordingRow")

                            Menu {
                                Button("删除录音", systemImage: "trash", role: .destructive) { pendingDelete = item }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("录音选项")
                        }
                        .padding(.leading, 10)
                        .padding(.trailing, 3)
                        .modifier(Panel(radius: 16))
                        .transition(.opacity)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : StudioMotion.layout, value: studio.library.map(\.details.id))
        .onAppear { studio.refreshLibrary() }
        .alert("删除录音？", isPresented: Binding(get: { pendingDelete != nil },
                                                  set: { if !$0 { pendingDelete = nil } })) {
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                if let pendingDelete { studio.delete(pendingDelete) }
                pendingDelete = nil
            }
        } message: {
            Text(pendingDelete?.details.title ?? "")
        }
    }
}

private struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(title)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 44, height: 44)
                            .background(Theme.surface, in: Circle())
                            .overlay { Circle().strokeBorder(Theme.border) }
                    }
                    .buttonStyle(PressFeedback())
                    .accessibilityLabel("关闭")
                }
                content
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.background)
    }
}
