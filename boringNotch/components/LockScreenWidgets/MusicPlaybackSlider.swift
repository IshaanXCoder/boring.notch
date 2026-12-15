// SPDX-License-Identifier: GPL-3.0-only
// Extracted from NotchHomeView.swift (Hugo Persson, Harsh Vardhan Goswami,
// Richard Kunkli and Mustafa Ramadan). Remaining-time support adapted from Atoll (GPL-3.0).
// Shared by the notch and built-in Now Playing; no player ownership or observers.

import SwiftUI

struct MusicPlaybackTimeline<Content: View>: View {
    let playbackRate: Double
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        // nil means display cadence, not stopped. A paused player needs no ticks.
        TimelineView(.animation(minimumInterval: 0.2, paused: !(playbackRate > 0))) { context in
            content(context.date)
        }
    }
}

/// The notch's timestamp gate: dragging owns the value until a sufficiently
/// recent player report arrives. Seeking does not invent a player timestamp.
enum MusicSliderSynchronization {
    static func time(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let whole = floor(seconds)
        let minutes = Int((whole / 60).truncatingRemainder(dividingBy: 60))
        let remainder = Int(whole.truncatingRemainder(dividingBy: 60))
        if whole >= 3600 {
            return String(format: "%.0f:%02d:%02d", floor(whole / 3600), minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    static func acceptsUpdate(dragging: Bool, timestamp: Date, lastDragged: Date) -> Bool {
        !dragging && timestamp.timeIntervalSince(lastDragged) > -1
    }
}

struct MusicPlaybackSlider: View {
    @Binding var sliderValue: Double
    let duration: Double
    @Binding var lastDragged: Date
    @Binding var dragging: Bool
    let currentDate: Date
    let timestampDate: Date
    let estimatedPosition: (Date) -> Double
    let color: Color
    let timeLabelColor: Color
    var trailingRemaining = false
    var labelFont: Font = .caption
    var spacing: CGFloat? = nil
    var onValueChange: (Double) -> Void

    private var safeDuration: Double { duration.isFinite && duration > 0 ? duration : 0 }

    func synchronizePosition() {
        guard MusicSliderSynchronization.acceptsUpdate(dragging: dragging,
            timestamp: timestampDate, lastDragged: lastDragged) else { return }
        let position = estimatedPosition(currentDate)
        sliderValue = position.isFinite ? min(max(position, 0), safeDuration) : 0
    }

    var body: some View {
        VStack(spacing: spacing) {
            CustomSlider(value: $sliderValue, range: 0...safeDuration, color: color,
                         dragging: $dragging, lastDragged: $lastDragged,
                         onValueChange: onValueChange)
                .frame(height: 10, alignment: .center)
            HStack {
                Text(MusicSliderSynchronization.time(sliderValue))
                Spacer()
                Text(trailingRemaining
                     ? "-" + MusicSliderSynchronization.time(max(safeDuration - sliderValue, 0))
                     : MusicSliderSynchronization.time(safeDuration))
            }
            .fontWeight(.medium)
            .foregroundColor(timeLabelColor)
            .font(labelFont)
        }
        .onAppear { synchronizePosition() }
        .onChange(of: currentDate) { synchronizePosition() }
        // Paused players still publish seeks/track changes; those are events,
        // not a reason to keep an animation clock running.
        .onChange(of: timestampDate) { synchronizePosition() }
        .onChange(of: duration) { synchronizePosition() }
        .onDisappear { dragging = false }
    }
}

struct CustomSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var color: Color = .white
    @Binding var dragging: Bool
    @Binding var lastDragged: Date
    var onValueChange: ((Double) -> Void)?
    var onDragChange: ((Double) -> Void)?

    /// Clicks and drags use the same absolute mapping, clamped to the track.
    static func mappedValue(x: Double, width: Double, range: ClosedRange<Double>) -> Double? {
        let span = range.upperBound - range.lowerBound
        guard x.isFinite, width.isFinite, width > 0,
              range.lowerBound.isFinite, range.upperBound.isFinite,
              span.isFinite, span > 0 else { return nil }
        return range.lowerBound + min(max(x / width, 0), 1) * span
    }

    func finishDrag(at date: Date) {
        guard dragging else { return }
        onValueChange?(value)
        dragging = false
        lastDragged = date
    }

    func cancelDrag() { dragging = false }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = CGFloat(dragging ? 9 : 5)
            let rangeSpan = range.upperBound - range.lowerBound
            let progress = rangeSpan == .zero ? 0 : (value - range.lowerBound) / rangeSpan
            let filledTrackWidth = (progress.isFinite ? min(max(progress, 0), 1) : 0) * width

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(.gray.opacity(0.3))
                    .frame(height: height)
                Rectangle()
                    .fill(color)
                    .frame(width: filledTrackWidth, height: height)
            }
            .cornerRadius(height / 2)
            .frame(height: 10)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard let newValue = Self.mappedValue(x: gesture.location.x,
                            width: width, range: range) else { return }
                        withAnimation { dragging = true }
                        value = newValue
                        onDragChange?(value)
                    }
                    .onEnded { _ in finishDrag(at: Date()) }
            )
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: dragging)
        }
        .onDisappear { cancelDrag() }
    }
}
