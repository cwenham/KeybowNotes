import Foundation

/// A small page of readings for a display, each with a note on what it means
/// that shows, under them, while it's pointed at:
///
///   var page = ExplainedReadings(title: "CPU temperature", hint: "Point at a reading to see what it means.")
///   page.line([.init("Die 73 °C", bold: true, note: "The processor's own sensor.")])
///   page.row("Fan", "1,200 rpm", note: "How fast the fan is turning.")
///   ModuleDisplay(content: .fragment(page.html))
///
/// Done in CSS alone, since a display runs no scripts: each note waits,
/// hidden, in one place under the table, and `:has(:hover)` shows the one
/// for what's pointed at. The notes share that place, so it's as tall as
/// the longest and nothing moves as the pointer does.
public struct ExplainedReadings: Equatable, Sendable {
    /// Part of a line over the table.
    public struct Part: Equatable, Sendable {
        public var text: String
        public var bold: Bool
        public var note: String?

        public init(_ text: String, bold: Bool = false, note: String? = nil) {
            self.text = text
            self.bold = bold
            self.note = note
        }
    }

    public struct Row: Equatable, Sendable {
        public var name: String
        public var value: String
        public var note: String?
    }

    /// A picture between the lines and the table — a `StripChart`'s SVG —
    /// with a note on the whole of it.
    public struct Figure: Equatable, Sendable {
        public var html: String
        public var note: String?
    }

    public var title: String
    /// Shown where the notes go while nothing with one is pointed at.
    public var hint: String
    public private(set) var lines: [[Part]] = []
    public private(set) var rows: [Row] = []
    public private(set) var figures: [Figure] = []

    public init(title: String, hint: String) {
        self.title = title
        self.hint = hint
    }

    /// A line over the table, its parts joined by " · ".
    public mutating func line(_ parts: [Part]) {
        lines.append(parts)
    }

    /// HTML of the module's own making, under the lines and over the table.
    public mutating func figure(_ html: String, note: String? = nil) {
        figures.append(Figure(html: html, note: note))
    }

    public mutating func row(_ name: String, _ value: String, note: String? = nil) {
        rows.append(Row(name: name, value: value, note: note))
    }

    /// The note for something, by its name: a line's part or a row.
    public func note(for name: String) -> String? {
        rows.first { $0.name == name }?.note ?? lines.joined().first { $0.text == name }?.note
    }

    /// The page, as a part of one: for `ModuleDisplay.Content.fragment`.
    public var html: String {
        let escape = NotesHTML.escape
        var notes: [String] = []
        /// An ID for something with a note, and the note kept for later.
        func noted(_ note: String?) -> String {
            guard let note else { return "" }
            notes.append(note)
            return " id=\"r\(notes.count - 1)\" class=\"noted\""
        }

        var html = "<div><h3>\(escape(title))</h3></div>"
        for line in lines {
            let parts = line.map { part -> String in
                let text = part.bold ? "<b>\(escape(part.text))</b>" : escape(part.text)
                return "<span\(noted(part.note))>\(text)</span>"
            }
            html += "<div>\(parts.joined(separator: " · "))</div>"
        }
        for figure in figures {
            html += "<div class=\"figure\"><div\(noted(figure.note))>\(figure.html)</div></div>"
        }
        if !rows.isEmpty {
            html += "<table>"
            for row in rows {
                html += "<tr\(noted(row.note))><td>\(escape(row.name))</td><td>\(escape(row.value))</td></tr>"
            }
            html += "</table>"
        }
        guard !notes.isEmpty else { return html }

        html += "<div class=\"notes\"><div class=\"note hint\">\(escape(hint))</div>"
        for (index, note) in notes.enumerated() {
            html += "<div class=\"note\" id=\"n\(index)\">\(escape(note))</div>"
        }
        html += "</div>"
        let shown = notes.indices.map { "body:has(#r\($0):hover) #n\($0)" }.joined(separator: ",\n")
        html += """
            <style>
            .noted { cursor: default; }
            .figure { margin: 0.5em 0 0.4em; line-height: 0; }
            .figure > div { display: inline-block; }
            span.noted:hover, tr.noted:hover td { background: rgba(255,255,255,0.1); }
            span.noted { border-radius: 3px; }
            /* Under the table, as wide as what's over it: it never widens the page. */
            .notes { display: grid; width: 0; min-width: 100%; margin-top: 0.6em;
                     font-size: 13px; line-height: 1.35; color: rgba(255,255,255,0.75); }
            .note { grid-area: 1 / 1; visibility: hidden; }
            .hint { color: rgba(255,255,255,0.45); }
            body:not(:has(.noted:hover)) .hint,
            \(shown) { visibility: visible; }
            </style>
            """
        return html
    }
}
