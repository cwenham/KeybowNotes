import Foundation

/// Turns the navigator's state into the 16 colours the firmware wants.
///
/// - idle: every tree's first row is on offer, each in its own colours
/// - chosen keys stay lit at full strength, so the path is readable at a glance
/// - the row in play shows its options dimmed
/// - in a side tree, the main tree's top row glows faintly: pressing it escapes
/// - rows that cannot be used yet stay dark
/// - while idle, keys in `pulsing` breathe in their own colours: a module is
///   busy behind them, like a running stopwatch
/// - on a page: its key lit, the other pages on offer, its keys on offer in
///   its colour — unless they have their own — and the rows above glowing
///   faintly, since pressing them goes back to the trees. A key pressed
///   flashes bright as its action runs.
public struct Lighting {
    public var chosenLevel: Double = 1.0
    public var optionLevel: Double = 0.35
    public var escapeLevel: Double = 0.1
    public var invalidColour = KeyColour(red: 255, green: 0, blue: 0)
    /// Scales everything, the invalid-press flash included: 1 is full strength.
    public var brightness: Double = 1
    /// Idle keys to pulse.
    public var pulsing: Set<Int> = []
    /// On each page, the keys to pulse while it's showing, by their place on it.
    public var pulsingOnPages: [KeypadPage: Set<Int>] = [:]
    /// One breath, dim to bright and back.
    public var pulsePeriod: TimeInterval = 2

    public init() {}

    /// True while a key that's showing breathes, so its colour changes by itself.
    public func pulses(for navigator: Navigator) -> Bool {
        guard navigator.tree == nil else { return false }
        guard let page = navigator.page else { return !pulsing.isEmpty }
        return !(pulsingOnPages[page] ?? []).isEmpty
    }

    public func colours(for navigator: Navigator, config: KeybowConfig, flashing key: Int? = nil,
                        firing: Int? = nil, now: Date = Date()) -> [KeyColour] {
        var colours = [KeyColour](repeating: .off, count: KeybowProtocol.keyCount)
        // Rising from the idle level to full and back, smoothly.
        let phase = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: pulsePeriod) / pulsePeriod
        let pulseLevel = optionLevel + (chosenLevel - optionLevel) * (0.5 - 0.5 * cos(2 * .pi * phase))

        func paint(row: Int, nodes: [TreeNode?], level: Double) {
            for (column, node) in nodes.enumerated() {
                guard let node else { continue }
                colours[KeybowProtocol.key(row: row, column: column)] =
                    scale(node.colour ?? config.defaultColour, by: level)
            }
        }

        if let tree = navigator.tree {
            // Rows already decided.
            var level = config.roots(tree)
            var usedRows: Set<Int> = []
            for (depth, column) in navigator.path.enumerated() {
                guard column < level.count, let node = level[column] else { break }
                let row = tree.rows[depth]
                usedRows.insert(row)
                colours[KeybowProtocol.key(row: row, column: column)] =
                    scale(node.colour ?? config.defaultColour, by: chosenLevel)
                level = node.children
            }

            // The row on offer.
            if let row = navigator.currentRow {
                usedRows.insert(row)
                paint(row: row, nodes: navigator.currentOptions, level: optionLevel)
            }

            // The escape hatch back to the main tree.
            let top = TreeKind.main.startRow
            if !usedRows.contains(top) {
                paint(row: top, nodes: config.roots(.main), level: escapeLevel)
            }
        } else if let page = navigator.page {
            let tree = page.tree
            for above in TreeKind.allCases where above.startRow < tree.startRow {
                paint(row: above.startRow, nodes: config.roots(above), level: escapeLevel)
            }
            let roots = config.roots(tree)
            paint(row: tree.startRow, nodes: roots, level: optionLevel)
            if page.column < roots.count, let pageNode = roots[page.column] {
                let colour = pageNode.colour ?? config.defaultColour
                colours[KeybowProtocol.key(row: tree.startRow, column: page.column)] = scale(colour, by: chosenLevel)
                let busy = pulsingOnPages[page] ?? []
                for (slot, node) in pageNode.children.enumerated() {
                    guard let node, slot < tree.pageKeys else { continue }
                    let key = tree.key(onPage: slot)
                    let level = key == firing ? chosenLevel : busy.contains(slot) ? pulseLevel : optionLevel
                    colours[key] = scale(node.colour ?? colour, by: level)
                }
            }
        } else {
            for tree in TreeKind.allCases {
                paint(row: tree.startRow, nodes: config.roots(tree), level: optionLevel)
                for (column, node) in config.roots(tree).enumerated() {
                    let key = KeybowProtocol.key(row: tree.startRow, column: column)
                    guard let node, pulsing.contains(key) else { continue }
                    colours[key] = scale(node.colour ?? config.defaultColour, by: pulseLevel)
                }
            }
        }

        if let key, key >= 0, key < colours.count {
            colours[key] = invalidColour
        }
        return brightness >= 1 ? colours : colours.map { scale($0, by: brightness) }
    }

    private func scale(_ colour: KeyColour, by factor: Double) -> KeyColour {
        func channel(_ value: UInt8) -> UInt8 {
            UInt8(max(0, min(255, (Double(value) * factor).rounded())))
        }
        return KeyColour(red: channel(colour.red), green: channel(colour.green), blue: channel(colour.blue))
    }
}
