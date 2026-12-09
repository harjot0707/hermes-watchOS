// HermesComplication.swift
//
// Watch-face complication for Hermes. Three families:
//
//   accessoryCircular     the Hermes mark, ringed in the current state colour
//   accessoryRectangular  the mark + one line: "Hermes · Ready"
//   accessoryInline       "Hermes" inline with the clock
//
// Tapping any of them opens the app on the Talk page (hermes://talk).
//
// Why this file changed: the complication used to draw an SF Symbol and a bare
// "H" — nothing on the watch face looked like the app, and the extension bundle
// shipped no asset catalog at all, so there was no way for it to look like the
// app either. The brand mark now lives in the extension's own Assets.xcassets
// (HermesMark, template-rendered), and every drawing path degrades to a drawn
// monogram rather than to a blank slot.
//
// State comes from the app's last report, shared through the App Group. Without
// one (free accounts can't create App Groups) the complication falls back to a
// neutral "tap to talk" face — still useful, just not live.

import WidgetKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Shared state

/// Mirrors what the app last told the server. Written by the app into the shared
/// defaults when an App Group is available; otherwise the defaults stay nil.
enum HermesSharedState {
    static let appGroup = "group.com.hs.hermes.watch"

    static var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroup) ?? UserDefaults.standard
    }

    static var stateLabel: String {
        defaults?.string(forKey: "hermes.state") ?? "Ready"
    }

    static var pendingApproval: Bool {
        defaults?.bool(forKey: "hermes.pendingApproval") ?? false
    }

    static var tint: Color {
        if pendingApproval { return .red }
        switch (defaults?.string(forKey: "hermes.state") ?? "").lowercased() {
        case "working", "thinking": return .cyan
        case "speaking": return .green
        case "needs approval": return .red
        default: return .white
        }
    }
}

// MARK: - The mark

/// The Hermes face, or — if the asset catalogue ever fails to compile into the
/// extension — a drawn monogram. Never a blank tile.
struct HermesMark: View {
    var size: CGFloat
    /// `.primary`/`.accent` follow the watch face's colour scheme and tint, so the
    /// mark sits inside a Multicolour, Tinted or Monochrome face correctly.
    var tint: Color = .primary

    /// Exactly the same artwork the watch app uses (HermesLogo), with the older
    /// HermesMark as a fallback for builds that predate it.
    private static var assetName: String? {
        #if canImport(UIKit)
        if UIImage(named: "HermesLogo") != nil { return "HermesLogo" }
        if UIImage(named: "HermesMark") != nil { return "HermesMark" }
        #elseif canImport(AppKit)
        if NSImage(named: "HermesLogo") != nil { return "HermesLogo" }
        if NSImage(named: "HermesMark") != nil { return "HermesMark" }
        #endif
        return nil
    }

    var body: some View {
        Group {
            if let name = Self.assetName {
                Image(name)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundColor(tint)
                    .widgetAccentable()
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
    }

    private var monogram: some View {
        ZStack {
            Circle().fill(tint)
            Text("H")
                .font(.system(size: size * 0.55, weight: .heavy, design: .rounded))
                .foregroundColor(.black)
        }
    }
}

// MARK: - Timeline

struct HermesEntry: TimelineEntry {
    let date: Date
    let label: String
    let pendingApproval: Bool
}

struct HermesProvider: TimelineProvider {
    func placeholder(in context: Context) -> HermesEntry {
        HermesEntry(date: Date(), label: "Ready", pendingApproval: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (HermesEntry) -> Void) {
        completion(HermesEntry(date: Date(),
                               label: HermesSharedState.stateLabel,
                               pendingApproval: HermesSharedState.pendingApproval))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HermesEntry>) -> Void) {
        let entry = HermesEntry(date: Date(),
                                label: HermesSharedState.stateLabel,
                                pendingApproval: HermesSharedState.pendingApproval)
        // The system budgets complication refreshes; ask for a light refresh cadence.
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - Views

/// The Hermes monogram: an outline "H" stroked as a path, so it is a true vector
/// glyph — it stays crisp at any complication size and inherits the watch face's
/// colour scheme (accent on tinted faces, primary on multicolour ones).
struct HermesMonogram: View {
    var size: CGFloat
    var stroked: Bool = true

    var body: some View {
        HShape()
            .stroke(
                style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round, lineJoin: .round)
            )
            .widgetAccentable()
            .frame(width: size, height: size)
    }
}

/// Three strokes: left stem, right stem, crossbar. No filled areas, so nothing
/// paints a solid disc over the face.
struct HShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let insetX = rect.width * 0.27
        let insetY = rect.height * 0.20
        let top = insetY
        let bottom = rect.height - insetY
        let mid = rect.midY

        path.move(to: CGPoint(x: insetX, y: top))
        path.addLine(to: CGPoint(x: insetX, y: bottom))

        path.move(to: CGPoint(x: rect.width - insetX, y: top))
        path.addLine(to: CGPoint(x: rect.width - insetX, y: bottom))

        path.move(to: CGPoint(x: insetX, y: mid))
        path.addLine(to: CGPoint(x: rect.width - insetX, y: mid))

        return path
    }
}

struct HermesComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HermesEntry

    private var tint: Color {
        if entry.pendingApproval { return .red }
        switch entry.label.lowercased() {
        case "working", "thinking": return .cyan
        case "speaking": return .green
        case "needs approval": return .red
        default: return .white
        }
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        default:
            Label(entry.pendingApproval ? "Hermes needs approval" : "Hermes · \(entry.label)",
                  systemImage: "sparkles")
        }
    }

    /// The face, filling the slot, with a ring that carries the state colour.
    /// Internal rather than private so scripts/complication_preview can rasterise
    /// the real layout off-device (watchOS cannot be screenshotted from the Mac).
    var circular: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                // No ring, no disc: just the mark, in the face's own colour.
                HermesMonogram(size: side * 0.66)
                    .foregroundStyle(entry.pendingApproval ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var rectangular: some View {
        HStack(spacing: 5) {
            HermesMonogram(size: 26)

            VStack(alignment: .leading, spacing: 0) {
                Text("Hermes")
                    .font(.system(size: 12, weight: .semibold))
                Text(entry.pendingApproval ? "Tap to approve" : entry.label)
                    .font(.system(size: 10))
                    .foregroundColor(entry.pendingApproval ? .red : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A ring in the state colour. Used instead of filling the slot with black so the
/// complication inherits the face's background.
private struct CircularProgressView: View {
    let tint: Color
    let lineWidth: CGFloat

    var body: some View {
        Circle()
            .strokeBorder(tint.opacity(0.55), lineWidth: lineWidth)
    }
}

// MARK: - Widget

// Accessory families do not exist on macOS; the widget entry point is
// watchOS/iOS only. Guarding it is what lets the preview harness compile the
// same file against the macOS SDK.
#if os(watchOS) || os(iOS)
struct HermesComplication: Widget {
    let kind = "HermesComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HermesProvider()) { entry in
            HermesComplicationView(entry: entry)
                // watchOS 10+ requires an explicit container background; without it
                // the face shows the widget as an empty/broken slot.
                .containerBackground(for: .widget) {
                    if entry.pendingApproval {
                        AccessoryWidgetBackground()
                    } else {
                        AccessoryWidgetBackground()
                    }
                }
                .widgetURL(URL(string: "hermes://talk"))
        }
        .configurationDisplayName("Hermes")
        .description("Talk to Hermes from your watch face.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

#endif
