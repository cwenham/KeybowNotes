import Foundation

/// Readings over time as graphs one above another, sharing the time across:
/// a translucent fill under a line, each on its own scale, named above with
/// its range and latest value. SVG, for a display's `ExplainedReadings`.
///
/// Pointing at a moment draws a line down through every graph and puts that
/// moment's values where the latest are, and how long ago it was under
/// them. Like `ExplainedReadings`, that's CSS alone, as a display runs no
/// scripts: each moment is a column holding its own hidden labels.
///
/// The newest reading is at the right edge; with fewer readings than
/// columns, the graphs start partway across.
public struct StripChart: Equatable, Sendable {
    public struct Strip: Equatable, Sendable {
        public var name: String
        /// The line's colour, "#338ced"; the fill is the same, faint.
        public var colour: String
        /// Oldest first, one for each moment; nil where there was none.
        public var values: [Double?]
        /// Bottom to top. Values outside it are drawn at its edge.
        public var range: ClosedRange<Double>
        /// After each value: "%", " °C".
        public var suffix: String
        public var decimals: Int

        public init(name: String, colour: String, values: [Double?], range: ClosedRange<Double>, suffix: String = "",
                    decimals: Int = 0) {
            self.name = name
            self.colour = colour
            self.values = values
            self.range = range
            self.suffix = suffix
            self.decimals = decimals
        }

        public func text(_ value: Double) -> String { String(format: "%.\(decimals)f", value) + suffix }

        /// "20–100 °C": whole numbers where they're whole.
        var rangeText: String {
            func bound(_ value: Double) -> String {
                String(format: value.rounded() == value ? "%.0f" : "%.\(decimals)f", value)
            }
            return bound(range.lowerBound) + "–" + bound(range.upperBound) + suffix
        }
    }

    /// How many moments there's room for, left to right.
    public var columns: Int
    /// When each moment was, as it's shown while pointed at: "2 min 10 s ago".
    public var moments: [String]
    /// Under the left edge: "13 min ago".
    public var span: String
    public var strips: [Strip]
    /// Points across.
    public var width: Double

    public init(columns: Int, moments: [String], span: String, strips: [Strip], width: Double = 400) {
        self.columns = max(1, columns)
        self.moments = moments
        self.span = span
        self.strips = strips
        self.width = width
    }

    static let labelHeight = 17.0
    static let plotHeight = 40.0
    static let gap = 6.0
    static let axisHeight = 16.0

    /// The height it takes.
    public var height: Double {
        Double(strips.count) * (Self.labelHeight + Self.plotHeight) + Double(max(0, strips.count - 1)) * Self.gap
            + Self.axisHeight
    }

    func plotTop(_ index: Int) -> Double {
        Double(index) * (Self.labelHeight + Self.plotHeight + Self.gap) + Self.labelHeight
    }

    /// How many moments are drawn: the newest, up to the room there is.
    var count: Int { min(columns, moments.count, strips.map(\.values.count).min() ?? 0) }

    /// The middle of a moment's column, newest at the right.
    func x(_ index: Int) -> Double {
        let step = width / Double(columns)
        return (Double(columns - count + index) + 0.5) * step
    }

    func y(_ value: Double, strip: Int) -> Double {
        let range = strips[strip].range
        let span = range.upperBound - range.lowerBound
        let share = span > 0 ? (min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / span : 0
        return plotTop(strip) + Self.plotHeight * (1 - share)
    }

    /// The SVG, or nothing when there are no readings yet.
    public var svg: String {
        let count = count
        guard count > 0 else { return "" }
        let escape = NotesHTML.escape
        func number(_ value: Double) -> String { String(format: "%.1f", value) }
        let step = width / Double(columns)
        let bottom = plotTop(strips.count - 1) + Self.plotHeight
        var svg = """
            <svg class="strips" width="\(number(width))" height="\(number(height))" \
            viewBox="0 0 \(number(width)) \(number(height))" xmlns="http://www.w3.org/2000/svg">
            <style>
            .strips text { font: 11px -apple-system, sans-serif; fill: rgba(255,255,255,0.6); }
            .strips text.value { font-weight: 600; fill: rgba(255,255,255,0.92); }
            .strips .h { visibility: hidden; }
            .strips .col:hover .h { visibility: visible; }
            .strips:has(.col:hover) .rest { visibility: hidden; }
            </style>
            """

        for (index, strip) in strips.enumerated() {
            let top = plotTop(index)
            let base = top + Self.plotHeight
            let values = strip.values.suffix(count)
            svg += "<text x=\"0\" y=\"\(number(top - 5))\">\(escape(strip.name)) · \(escape(strip.rangeText))</text>"
            if let latest = values.last(where: { $0 != nil }) ?? nil {
                svg += "<text class=\"value rest\" x=\"\(number(width))\" y=\"\(number(top - 5))\" "
                    + "text-anchor=\"end\">\(escape(strip.text(latest)))</text>"
            }
            // The scale's top and bottom, faintly.
            svg += "<line x1=\"0\" x2=\"\(number(width))\" y1=\"\(number(top + 0.5))\" y2=\"\(number(top + 0.5))\" "
                + "stroke=\"rgba(255,255,255,0.1)\"/>"
            svg += "<line x1=\"0\" x2=\"\(number(width))\" y1=\"\(number(base - 0.5))\" y2=\"\(number(base - 0.5))\" "
                + "stroke=\"rgba(255,255,255,0.22)\"/>"

            // A fill and a line for each run of readings without a gap.
            var runs: [[(Double, Double)]] = []
            var run: [(Double, Double)] = []
            for (offset, value) in values.enumerated() {
                if let value {
                    run.append((x(offset), y(value, strip: index)))
                } else if !run.isEmpty {
                    runs.append(run)
                    run = []
                }
            }
            if !run.isEmpty { runs.append(run) }
            for var points in runs {
                // One reading alone is drawn as wide as its column.
                if points.count == 1 {
                    points = [(points[0].0 - step / 2, points[0].1), (points[0].0 + step / 2, points[0].1)]
                }
                let line = points.map { "\(number($0.0)),\(number($0.1))" }.joined(separator: " L")
                let first = number(points[0].0), last = number(points[points.count - 1].0)
                svg += "<path d=\"M\(first),\(number(base)) L\(line) L\(last),\(number(base)) Z\" "
                    + "fill=\"\(strip.colour)\" fill-opacity=\"0.12\" stroke=\"none\"/>"
                svg += "<path d=\"M\(line)\" fill=\"none\" stroke=\"\(strip.colour)\" stroke-width=\"2\" "
                    + "stroke-linejoin=\"round\" stroke-linecap=\"round\"/>"
            }
        }

        let axis = height - 3
        svg += "<text class=\"rest\" x=\"0\" y=\"\(number(axis))\">\(escape(span))</text>"
        svg += "<text class=\"rest\" x=\"\(number(width))\" y=\"\(number(axis))\" text-anchor=\"end\">now</text>"

        // Each moment's column: a target for the pointer, and what it shows.
        let moments = moments.suffix(count)
        for (offset, moment) in moments.enumerated() {
            let x = x(offset)
            svg += "<g class=\"col\"><rect x=\"\(number(x - step / 2))\" y=\"0\" width=\"\(number(step))\" "
                + "height=\"\(number(height))\" fill=\"#000\" fill-opacity=\"0\" pointer-events=\"all\"/><g class=\"h\">"
            svg += "<line x1=\"\(number(x))\" x2=\"\(number(x))\" y1=\"\(number(plotTop(0)))\" y2=\"\(number(bottom))\" "
                + "stroke=\"rgba(255,255,255,0.55)\"/>"
            for (index, strip) in strips.enumerated() {
                let values = strip.values.suffix(count)
                let value = values[values.startIndex + offset]
                svg += "<text class=\"value\" x=\"\(number(width))\" y=\"\(number(plotTop(index) - 5))\" "
                    + "text-anchor=\"end\">\(value.map { escape(strip.text($0)) } ?? "–")</text>"
            }
            // Under the moment, kept inside the edges.
            let anchor = x < width * 0.2 ? "start" : x > width * 0.8 ? "end" : "middle"
            svg += "<text x=\"\(number(anchor == "start" ? 0 : anchor == "end" ? width : x))\" y=\"\(number(axis))\" "
                + "text-anchor=\"\(anchor)\">\(escape(moment))</text></g></g>"
        }
        return svg + "</svg>"
    }
}
