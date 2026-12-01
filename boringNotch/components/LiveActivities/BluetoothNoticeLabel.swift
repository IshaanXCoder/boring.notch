import AppKit
import SwiftUI

/// Sequence-scoped so a same-activity-ID replacement immediately shows status,
/// even before SwiftUI cancels the previous notice's delayed task.
struct BluetoothNoticeLabelPhase {
    private var revealedSequence: UInt64?

    func showsName(for sequence: UInt64) -> Bool { revealedSequence == sequence }
    mutating func reveal(sequence: UInt64) { revealedSequence = sequence }
}

struct BluetoothNoticeLabel: View {
    let notice: BluetoothNotice
    let maximumWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = BluetoothNoticeLabelPhase()

    var body: some View {
        let showsName = phase.showsName(for: notice.sequence)
        let width = max(
            Self.idealWidth(for: notice.status, maximumWidth: maximumWidth),
            Self.idealWidth(for: notice.name, maximumWidth: maximumWidth)
        )

        // Reserve both labels' width from the start so revealing the name never
        // resizes the notch. The fading overlay contributes no layout preferences
        // and its transition cannot reach the leading icon.
        Text(verbatim: notice.status)
            .fixedSize()
            .hidden()
            .frame(width: width, alignment: .trailing)
            .overlay(alignment: .trailing) {
                ZStack(alignment: .trailing) {
                    Text(verbatim: notice.status)
                        .fixedSize()
                        .opacity(showsName ? 0 : 1)
                    if showsName {
                        BluetoothScrollingName(name: notice.name, maximumWidth: maximumWidth)
                            .transition(.opacity)
                    }
                }
            }
            .clipped()
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(notice.connected ? .blue : .gray)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: showsName)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: showsName ? notice.name : notice.status))
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .task(id: notice.sequence) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                phase.reveal(sequence: notice.sequence)
            }
    }

    static func idealWidth(for text: String, maximumWidth: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let width = ceil((text as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ]).width)
        return min(width, max(0, maximumWidth))
    }
}

private struct BluetoothScrollingName: View {
    let name: String
    let maximumWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrolling = false

    // Measure exactly one verbatim label with the same font as the renderer.
    // Unlike the app marquee, no duplicated text/gap or preferred-font estimate
    // participates in measurement. Short labels keep their natural ideal width.
    private let idealWidth: CGFloat

    init(name: String, maximumWidth: CGFloat) {
        self.name = name
        self.maximumWidth = maximumWidth
        self.idealWidth = BluetoothNoticeLabel.idealWidth(for: name)
    }

    var body: some View {
        let width = min(idealWidth, max(0, maximumWidth))
        let overflow = max(0, idealWidth - width)
        Group {
            if reduceMotion || overflow == 0 {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .trailing)
            } else {
                Text(verbatim: name)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: scrolling ? -overflow : 0)
                    .frame(width: width, alignment: .leading)
                    .clipped()
            }
        }
        .accessibilityLabel(Text(verbatim: name))
        .task(id: ScrollKey(width: width, reduceMotion: reduceMotion)) {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { scrolling = false }
            guard !reduceMotion, overflow > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard !Task.isCancelled else { return }
            // One bounded pass; dismissal destroys this view and its animation.
            withAnimation(.linear(duration: max(1, Double(overflow / 30)))) {
                scrolling = true
            }
        }
    }

    private struct ScrollKey: Equatable {
        let width: CGFloat
        let reduceMotion: Bool
    }
}
