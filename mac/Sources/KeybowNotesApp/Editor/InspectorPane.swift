import AppKit
import KeybowKit
import KeybowWindows
import SwiftUI

struct InspectorPane: View {
    let model: EditorModel
    /// ⇧Return's work: a step for the selected key, or after the selected step.
    var addStep: () -> Void = {}
    /// An Else, or an Else if, for the If a step belongs to.
    var addElse: (UUID) -> Void = { _ in }
    var addElseIf: (UUID) -> Void = { _ in }

    var body: some View {
        ScrollView {
            Group {
                if model.selectedIDs.count > 1 {
                    SeveralSelected(model: model)
                } else if let id = model.selectedNodeID, let node = model.node(id),
                   let location = model.document.location(of: id) {
                    NodeInspector(model: model, id: id, node: node, location: location, addStep: addStep)
                        .id(id)          // fresh drafts for each node
                } else if let id = model.selectedNodeID, let node = model.node(id),
                          let address = model.document.stepAddress(of: id) {
                    NodeInspector(model: model, id: id, node: node, location: address.key, step: address.path,
                                  addStep: addStep, addElse: addElse, addElseIf: addElseIf)
                        .id(id)
                } else if case .empty(let location)? = model.selection {
                    Text("Key \(location.slot + 1) is empty. Type to put a node on it.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Select a node in the outline, or a key below.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }
}

/// Several nodes selected: what can be done with them together.
private struct SeveralSelected: View {
    let model: EditorModel

    var body: some View {
        let labels = model.selectedIDs.compactMap { model.node($0)?.label }
        VStack(alignment: .leading, spacing: 8) {
            Text("\(labels.count) nodes selected").font(.headline)
            Text(labels.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(4)
            Text("⌘X cuts them and ⌘C copies them, each with everything under it, to paste with ⌘V — here, in "
                 + "another tree, or under another keypad. ⌫ deletes them. Right-click for the same, and click one "
                 + "to edit it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The fields each action type uses, in the order they're shown.
/// Inherit, then every type — built in or from a module — by name.
private var typeNames: [(String?, String)] { allTypeNames(forDisplay: true) }

/// Without the types only keypads with screens show — live keys like CPU —
/// unless `forDisplay`.
private func allTypeNames(forDisplay: Bool) -> [(String?, String)] {
    [(nil, "Inherit")] + ModuleRegistry.shared.vocabulary.types.filter { forDisplay || !$0.needsDisplay }
        .map { ($0.type, $0.title) }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
}

private func fields(for type: String) -> [ModuleField]? {
    ModuleRegistry.shared.vocabulary.describe(type)?.fields
}

private func typeName(_ type: String?) -> String {
    typeNames.first { $0.0 == type }?.1 ?? type ?? "—"
}

/// "okCancel" → "OK and Cancel", "ok" → "OK", "typing" → "Typing".
private func choiceTitle(_ word: String) -> String {
    let spaced = word.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    let words = spaced.split(separator: " ").map { $0.lowercased() == "ok" ? "OK" : $0.capitalized }
    return words.count == 2 ? words.joined(separator: " and ") : words.joined(separator: " ")
}

/// How an outcome's action is written: its keyword, if it has one.
private func outcomeWord(for type: String) -> String {
    ModuleRegistry.shared.vocabulary.keyword(for: type) ?? type
}

/// What a node's brackets hold for a type, beside its title in the Type menu
/// so the menu can be scanned for the word: `[Done]`, `[type: shortcut]`.
private func bracketWord(for type: String) -> String {
    if let word = ModuleRegistry.shared.vocabulary.keyword(for: type) { return "[\(word)]" }
    return type == "app.open" ? "[app name]" : "[type: \(type)]"
}

/// Every way of writing a type, under the Type menu: `[Done]`,
/// `[Complete Reminder]` or `[Tick Off]`. An app is opened by its name.
private func writingHint(for type: String) -> String? {
    guard let words = ModuleRegistry.shared.vocabulary.describe(type)?.keywords else { return nil }
    if type == "app.open" { return "In the outline: the app's name, like [Safari]." }
    let written = words.isEmpty ? [bracketWord(for: type)] : words.map { "[\($0)]" }
    let listed = written.count < 2 ? written.joined()
        : written.dropLast().joined(separator: ", ") + " or " + written.last!
    return "In the outline: \(listed)."
}

private struct NodeInspector: View {
    let model: EditorModel
    let id: UUID
    let node: OutlineNode
    /// The key's place — for a step, its key's.
    let location: OutlineLocation
    /// For one of a key's steps: its place among them, and in each If's
    /// steps down to it.
    var step: [Int]?
    let addStep: () -> Void
    var addElse: (UUID) -> Void = { _ in }
    var addElseIf: (UUID) -> Void = { _ in }

    private var tree: TreeKind? {
        if case .tree(let kind, _) = location.container { return kind }
        return nil
    }

    private var isStep: Bool { step != nil }

    /// The nodes from the top of the tree down to this one — for a step,
    /// down to its key, then the Ifs it's under, then itself.
    private var chain: [OutlineNode] {
        let keys = (1...location.path.count).compactMap {
            model.document.node(at: OutlineLocation(location.container, Array(location.path.prefix($0))))
        }
        return isStep ? keys + model.document.stepChain(of: id) : keys
    }

    private var config: KeybowConfig? { model.keypadConfig }

    /// Everything down to and including this node — for a branch, what its
    /// leaves inherit; for a step, what it runs.
    private var action: ActionSpec? {
        guard let tree else { return nil }
        if let step { return config?.inheritedAction(tree: tree, path: location.path, step: step) }
        return config?.inheritedAction(tree: tree, path: location.path)
    }

    /// What's above it gives it: a key's branch — or, for a step, its key
    /// and the Ifs it's under.
    private var actionAbove: ActionSpec? {
        guard let tree else { return nil }
        if let step { return config?.inheritedAction(tree: tree, path: location.path, step: step, above: true) }
        guard location.path.count > 1 else { return nil }
        return config?.inheritedAction(tree: tree, path: Array(location.path.dropLast()))
    }

    /// The annotations with what the compiler made of each.
    private var annotated: [(Annotation, AnnotationRole)] {
        Array(zip(node.annotations, model.info(id)?.roles ?? []))
    }

    /// The type this node sets itself — by keyword, by naming an app, or `type:`.
    private var ownType: String? {
        for (annotation, role) in annotated {
            switch (annotation, role) {
            case (_, .actionType(let type)): return type
            case (_, .app): return "app.open"
            case (.pair("type", let value), _): return value
            // A link opens itself when nothing above says what to do with it.
            case (_, .link) where parentType == nil: return "url.open"
            default: continue
            }
        }
        return nil
    }

    /// The type the outline gives this node's parent — not the config's
    /// default action, which applies only where nothing names a type.
    private var parentType: String? {
        chain.dropLast().last.flatMap { model.info($0.id)?.actionType }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            preview
            Divider()
            DraftField(title: node.isCondition ? "Condition" : "Label", value: node.label,
                       help: isStep ? (node.isCondition ? FieldHelp.condition : FieldHelp.stepLabel) : FieldHelp.label) { label in
                model.edit("Rename") { try $0.setLabel(id, label) }
            }
            if !isStep {
                colourSection
                KeyFaceSection(model: model, id: id, node: node, colour: keyColour)
            }
            actionSection
            leftoversSection
            valuesSection
            if !isStep { entrySection }
            problemsSection
        }
    }

    // MARK: - Where and what

    /// A name in the path: the label — or, without one, a step's number among
    /// its neighbours, and for a key just added and not yet named, "New key".
    private func name(_ node: OutlineNode) -> String {
        guard node.label.isEmpty else { return node.label }
        guard let address = model.document.stepAddress(of: node.id) else { return "New key" }
        return "Step \((address.path.last ?? 0) + 1)"
    }

    /// Where a step is, and when it runs.
    private var stepPlace: String {
        let key = chain[location.path.count - 1].label
        let index = (step?.last ?? 0) + 1
        if case .success(let condition)? = node.condition {
            return condition.branch == .otherwise
                ? "Its steps run when nothing before it held"
                : "Its steps run when it holds"
        }
        if let step, step.count > 1, let above = chain.dropLast().last {
            return "Step \(index) under “\(above.label)”" + (index == 1 ? ": runs when it holds" : "")
        }
        return index == 1 ? "Step 1 of “\(key)”: runs when it's pressed"
            : "Step \(index) of “\(key)”: runs once the one before has finished"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(chain.map(name).joined(separator: " › "))
                .font(.headline)
                .lineLimit(2)
            if isStep {
                Text(stepPlace)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let tree, model.isPaged(tree) {
                let place = location.path.count == 1
                    ? "a page, on row \(tree.startRow + 1) · key \(location.slot + 1)"
                    : "row \(tree.key(onPage: location.slot) / KeybowProtocol.columns + 1) · "
                        + "key \(location.slot % KeybowProtocol.columns + 1) · runs at once"
                Text("Row \(tree.startRow + 1) pages · \(place)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let tree, tree.isPinned {
                Text("Pinned key \(location.slot + 1) · always shown on a keypad with screens · runs at once")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let tree {
                let depth = location.path.count - 1
                Text("\(tree.title) tree · row \(tree.rows[depth] + 1) · key \(location.slot + 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if case .list(let name) = location.container {
                Text("List @\(name) · key \(location.slot + 1)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Each step, summed up as the overlay would: "New event · Standup",
    /// and an If's steps under it.
    private func stepLines(_ steps: [ResolvedStep], of selection: ResolvedSelection, config: KeybowConfig,
                           depth: Int = 0) -> [(depth: Int, text: String, isCondition: Bool)] {
        var lines: [(depth: Int, text: String, isCondition: Bool)] = []
        for step in steps {
            switch step.kind {
            case .action:
                let summary = ActionSummary(selection: selection.doing(step), config: config,
                                            environment: ActionSummary.stepStandIns)
                lines.append((depth, "\(summary.verb) · \(summary.subject)", false))
            case .condition(let condition):
                lines.append((depth, condition.label, true))
                lines += stepLines(step.steps, of: selection, config: config, depth: depth + 1)
            }
        }
        return lines
    }

    private var addStepButton: some View {
        Button("Add Step") { addStep() }
            .controlSize(.small)
            .help(FieldHelp.addStep)
    }

    @ViewBuilder
    private var preview: some View {
        if isStep, node.isCondition {
            let branch: StepCondition.Branch? = {
                if case .success(let condition)? = node.condition { return condition.branch }
                return nil
            }()
            let hasElse = model.document.hasElse(id)
            VStack(alignment: .leading, spacing: 6) {
                Text(node.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(.indigo)
                Text(branch == .otherwise
                     ? "The steps indented under it run when nothing before it held. ⇧↩ adds one under it."
                     : "The steps indented under it run only when it holds. ⇧↩ adds one under it; Tab moves the step below it in, and ⇧⇥ moves one out.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    addStepButton
                    if branch != nil, branch != .otherwise {
                        Button("Add Else If") { addElseIf(id) }
                            .controlSize(.small)
                            .help("Another test, tried when nothing before it held: Else if {{answer}} is no.")
                        Button("Add Else") { addElse(id) }
                            .controlSize(.small)
                            .disabled(hasElse)
                            .help(hasElse ? "This If already has an Else."
                                  : "Steps to run when nothing before it held, after this If and its Else ifs.")
                    }
                }
            }
        } else if isStep, let config, let selection = model.resolved(id) {
            let summary = ActionSummary(selection: selection, config: config, environment: ActionSummary.stepStandIns)
            VStack(alignment: .leading, spacing: 3) {
                Text("This step").font(.caption).foregroundStyle(.secondary)
                Text("\(summary.verb) · \(summary.subject)").font(.system(size: 13, weight: .semibold))
                if !summary.details.isEmpty {
                    Text(summary.details.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
                if !summary.missing.isEmpty {
                    Label("Needs \(summary.missing.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                addStepButton.padding(.top, 4)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        } else if isStep {
            addStepButton
        } else if let tree, let config, node.isLeaf, let selection = config.resolve(tree: tree, path: location.path),
                  !selection.steps.isEmpty {
            let summary = ActionSummary(selection: selection, config: config)
            VStack(alignment: .leading, spacing: 3) {
                Text("Pressing this runs, in turn").font(.caption).foregroundStyle(.secondary)
                // By position: a line's place in the list is what tells it apart.
                ForEach(Array(stepLines(selection.steps, of: selection, config: config).enumerated()), id: \.offset) { _, line in
                    Text(line.text)
                        .font(.system(size: 13, weight: line.isCondition ? .regular : .semibold))
                        .foregroundStyle(line.isCondition ? Color.indigo : Color.primary)
                        .padding(.leading, CGFloat(line.depth) * 14)
                        .lineLimit(1)
                }
                if !summary.missing.isEmpty {
                    Label("Needs \(summary.missing.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if config.commitDelay > 0, config.commitDelay(for: selection) == 0 {
                    Label("Runs the moment it's pressed", systemImage: "bolt.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                addStepButton.padding(.top, 4)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        } else if let tree, let config, node.isLeaf, let selection = config.resolve(tree: tree, path: location.path) {
            let summary = ActionSummary(selection: selection, config: config)
            VStack(alignment: .leading, spacing: 3) {
                Text("Pressing this")
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(summary.verb) · \(summary.subject)")
                    .font(.system(size: 13, weight: .semibold))
                if !summary.details.isEmpty {
                    Text(summary.details.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
                if !summary.missing.isEmpty {
                    Label("Needs \(summary.missing.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if config.commitDelay > 0, config.commitDelay(for: selection) == 0 {
                    Label("Runs the moment it's pressed", systemImage: "bolt.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !(tree.canHavePages && model.isPaged(tree) && location.path.count == 1) {
                    addStepButton.padding(.top, 4)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        } else if tree != nil, let action {
            Text("Leaves under this: \(typeName(action.type))")
                .font(.callout).foregroundStyle(.secondary)
        } else if model.compilation.config == nil {
            Label("The outline doesn't compile yet; see the problems.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        } else if let left = model.compilation.leftOut.first {
            Label("Left out when loaded: \(left)", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    // MARK: - Action

    @ViewBuilder
    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Action").font(.subheadline.weight(.semibold))
            InspectorRow("Type", help: FieldHelp.type) {
                VStack(alignment: .leading, spacing: 2) {
                    Picker("Type", selection: Binding(
                        get: { ownType },
                        set: { type in model.edit("Set Type") { try $0.setType(id, type) } }
                    )) {
                        // Live keys and the like only where they show — or where one's set already.
                        let display = model.forDisplayKeypad || model.tab.isPinned
                            || ownType.map { ModuleRegistry.shared.needsDisplay($0) } == true
                        ForEach(Array(allTypeNames(forDisplay: display).enumerated()), id: \.offset) { _, entry in
                            let (type, name) = entry
                            Text(type.map { "\(name)  \(bracketWord(for: $0))" }
                                 ?? "Inherit (\(typeName(inheritedTypeAbove)))").tag(type)
                        }
                    }
                    .labelsHidden()
                    if let hint = ownType.flatMap(writingHint) {
                        Text(hint).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if let type = action?.type, let fields = fields(for: type) {
                let shown = ModuleRegistry.shared.module(handling: type)?.shownFields(type: type, fields: effectiveFields(of: type))
                if type == SpacesModule.type {
                    SpacesPicker(own: { ownValue($0) }, above: { inheritedValue($0) }, source: { source(of: $0) },
                                 set: { setField($0, $1) })
                }
                ForEach(fields.filter { spec in
                    if case .action = spec.kind { return false }
                    // Drawn as screens and desktops, above.
                    if type == SpacesModule.type, SpacesModule.screen(ofKey: spec.key) != nil { return false }
                    return shown.map { $0.contains(spec.key) || ownValue(spec.key) != nil } ?? true
                }, id: \.key) { spec in
                    fieldRow(spec)
                }
                ForEach(fields.filter { if case .action = $0.kind { return outcomeShown($0.key) }; return false },
                        id: \.key) { spec in
                    outcomeSection(spec)
                }
            }
            // A key's first step decides whether it waits: set on the key.
            if action != nil, !isStep {
                fieldRow(ModuleField(key: "instant", title: "Run at once", kind: .flag))
            }
            if action?.type == "clock.timer" {
                let shortcut = effectiveValue("shortcut")
                TimerSetup(shortcut: shortcut.isEmpty ? ActionPlanner.timerShortcut : shortcut)
            }
            let template = effectiveValue("template")
            if !template.isEmpty {
                TemplateSection(model: model, name: template, source: source(of: "template"), context: valueContext(.file))
                    .padding(.top, 6)
            }
        }
    }

    private var inheritedTypeAbove: String? { actionAbove?.type }

    /// A field set here, by a pair or by a word: `[Rider]` sets the app,
    /// `[worklog.md]` the template, `[5 min alert]` the alert.
    private func ownValue(_ key: String) -> String? {
        for case .pair(key, let value) in node.annotations { return value }
        for (annotation, role) in annotated {
            guard case .word(let word) = annotation else { continue }
            switch (role, key) {
            case (.app, "app"), (.template, "template"), (.target, "target"), (.link, "url"), (.link, "open"): return word
            case (.alert(let minutes), "alertMinutes"): return String(minutes)
            default: continue
            }
        }
        return nil
    }

    /// Sets the app, replacing an app word where there is one so the outline
    /// keeps its `[Rider]` style. A bundle ID is written only when the name
    /// alone wouldn't find the app. A key with no icon of its own takes the
    /// app's: its icon is copied beside the tree as a PNG.
    private func setApp(_ name: String?, _ bundle: String?) {
        let icon = appIconPath(for: name, bundle: bundle)
        let roles = model.info(id)?.roles ?? []
        model.edit("Set App") { document in
            guard var current = document.node(id) else { return }
            let appIndex = zip(current.annotations.indices, roles).first { pair in
                if case .app = pair.1, case .word = current.annotations[pair.0] { return true }
                return false
            }?.0
            if let appIndex {
                if let name { current.annotations[appIndex] = .word(name) } else { current.annotations.remove(at: appIndex) }
                try document.setText(id, current.text)
            } else {
                try document.setPair(id, key: "app", value: name)
            }
            let findable = name.flatMap(AppLocator.locate)?.bundleIdentifier != nil
            try document.setPair(id, key: "bundleId", value: findable ? nil : bundle)
            if let icon { try document.setPair(id, key: "icon", value: icon) }
        }
    }

    /// The app's icon as a path beside the tree, when this is a key that opens
    /// an app and it has no icon of its own. Nil leaves the icon alone.
    private func appIconPath(for name: String?, bundle: String?) -> String? {
        guard !isStep, action?.type == "app.open",
              !node.annotations.contains(where: { $0.key == "icon" }),
              let app = appURL(for: name, bundle: bundle) else { return nil }
        return try? IconFiles.placeAppIcon(app, besideTreeIn: model.outlineURL.deletingLastPathComponent())
    }

    /// Where the app is on this Mac: by its bundle ID where there is one, else
    /// by the name people call it — `VSCode`, `Fusion`.
    private func appURL(for name: String?, bundle: String?) -> URL? {
        if let bundle, !bundle.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) { return url }
        guard let name else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return AppLocator.installedPath(trimmed) ?? AppCatalog.named(trimmed)?.url
    }

    /// What a flag comes to when left to inherit. For Run at once, what the
    /// key will actually do — a module can ask for its actions to run at once.
    private func inheritedFlag(_ key: String) -> String {
        if key == "instant", let tree, let config, node.isLeaf,
           let selection = config.resolve(tree: tree, path: location.path) {
            return config.commitDelay(for: selection) == 0 ? "at once" : "after \(Self.seconds(config.commitDelay))"
        }
        let value = effectiveValue(key)
        return value.isEmpty ? "—" : value
    }

    private static func seconds(_ interval: TimeInterval) -> String {
        interval == interval.rounded() ? "\(Int(interval)) s" : String(format: "%.1f s", interval)
    }

    /// Every field of the type as it stands here, set or inherited: what a
    /// module's choices for one field can follow.
    private func effectiveFields(of type: String) -> [String: String] {
        var values: [String: String] = [:]
        for spec in fields(for: type) ?? [] {
            let value = effectiveValue(spec.key)
            if !value.isEmpty { values[spec.key] = value }
        }
        return values
    }

    private func effectiveValue(_ key: String) -> String {
        guard let action else { return "" }
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2, case .object(let inner)? = action.fields[parts[0]] {
            return inner[parts[1]]?.stringValue ?? ""
        }
        return action.fields[key]?.stringValue ?? ""
    }

    /// What the branches above give a field — nil when they give nothing, or
    /// give it to another type of action, whose fields this one doesn't take.
    private func inheritedValue(_ key: String) -> String? {
        guard let type = action?.type, let above = actionAbove,
              above.type == type, let value = above.fields[key]?.stringValue, !value.isEmpty else { return nil }
        return value
    }

    /// "set here", "from Meeting", or "default". A field can be set by a pair
    /// or by a word: `5 min alert` sets alertMinutes, `worklog.md` the template.
    private func source(of key: String) -> String {
        func sets(_ node: OutlineNode) -> Bool {
            let roles = model.info(node.id)?.roles ?? []
            for (annotation, role) in zip(node.annotations, roles) {
                if annotation.key == key { return true }
                switch (role, key) {
                case (.alert, "alertMinutes"), (.template, "template"), (.app, "app"), (.target, "target"),
                     (.link, "url"), (.link, "open"): return true
                default: continue
                }
            }
            return false
        }
        if sets(node) { return "set here" }
        for ancestor in chain.dropLast().reversed() where sets(ancestor) {
            return "from \(ancestor.label)"
        }
        return effectiveValue(key).isEmpty ? "" : "default"
    }

    @ViewBuilder
    private func fieldRow(_ spec: ModuleField) -> some View {
        let own = ownValue(spec.key)
        let help = FieldHelp.field(spec.key, type: action?.type) ?? (spec.help.isEmpty ? nil : spec.help)
        switch spec.kind {
        case .flag:
            InspectorRow(spec.title, help: help) {
                Picker(spec.title, selection: Binding(
                    get: { own.map { ["true", "yes", "on", "1"].contains($0.lowercased()) ? "on" : "off" } ?? "inherit" },
                    set: { choice in setField(spec.key, choice == "inherit" ? nil : (choice == "on" ? "true" : "false")) }
                )) {
                    Text("Inherit (\(inheritedFlag(spec.key)))").tag("inherit")
                    Text("On").tag("on")
                    Text("Off").tag("off")
                }
                .labelsHidden()
                .fixedSize()
            }
        case .choice(let words):
            InspectorRow(spec.title, help: help) {
                VStack(alignment: .leading, spacing: 2) {
                    Picker(spec.title, selection: Binding(
                        get: { own.map { $0.lowercased() } ?? "" },
                        // Written as the module spells it: okCancel, not okcancel.
                        set: { choice in setField(spec.key, choice.isEmpty ? nil : words.first { $0.lowercased() == choice } ?? choice) }
                    )) {
                        Text(effectiveValue(spec.key).isEmpty ? "Inherit" : "Inherit (\(choiceTitle(effectiveValue(spec.key))))").tag("")
                        ForEach(words, id: \.self) { Text(choiceTitle($0)).tag($0.lowercased()) }
                        // A value written by hand that isn't one of the choices.
                        if let own, !words.map({ $0.lowercased() }).contains(own.lowercased()) { Text(own).tag(own.lowercased()) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    if !spec.hint.isEmpty {
                        Text(spec.hint).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        case .colour:
            ColourField(title: spec.title, own: own, placeholder: effectiveValue(spec.key), note: source(of: spec.key),
                        hint: spec.hint, help: help) { value in
                setField(spec.key, value)
            }
        default:
            if spec.offersChoices, let type = action?.type {
                ModuleChoiceField(title: spec.title, key: spec.key, type: type, fields: effectiveFields(of: type),
                                  own: own, placeholder: effectiveValue(spec.key), hint: spec.hint,
                                  note: source(of: spec.key), help: help) { value in
                    setField(spec.key, value)
                }
            } else if spec.key == "app" {
                AppField(own: own, placeholder: effectiveValue("app"), note: source(of: "app"), help: help) { name, bundle in
                    setApp(name, bundle)
                }
            } else if spec.key == "name", action?.type == "shortcut" {
                ShortcutField(own: own, placeholder: effectiveValue("name"), note: source(of: "name"), help: help) { name in
                    setField("name", name)
                }
            } else if spec.key == "template" {
                let unused = unusedReason("template", type: action?.type)
                TemplateFileField(model: model, own: own, placeholder: effectiveValue("template"),
                                  note: source(of: "template"), help: help, unused: unused) { name in
                    setField("template", name)
                }
                .disabled(unused != nil)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    textField(spec, key: spec.key, own: own, placeholder: effectiveValue(spec.key), note: source(of: spec.key),
                              help: help, unused: unusedReason(spec.key, type: action?.type))
                    if spec.key == "open" {
                        Button("Choose…") { chooseFileToOpen() }
                            .controlSize(.small)
                            .help("Choose a file or folder in the Finder.")
                    }
                }
            }
        }
    }

    // MARK: - Outcomes

    /// A display's OK and Cancel sections show only with those buttons.
    private func outcomeShown(_ key: String) -> Bool {
        guard fields(for: action?.type ?? "")?.contains(where: { $0.key == "button" }) == true else { return true }
        let buttons = effectiveValue("button").lowercased().filter { $0.isLetter }
        return buttons == "both" || buttons.contains(key)
    }

    /// The type of the action held in `key`: `ok: Copy`, or `ok.type: …`.
    private func outcomeType(_ key: String) -> String? {
        (ownValue(key) ?? ownValue(key + ".type")).flatMap(ModuleRegistry.shared.vocabulary.knownType)
    }

    /// What runs on an outcome: a type, like any action's, and its fields,
    /// written as `ok: Copy` and `ok.text: …`.
    @ViewBuilder
    private func outcomeSection(_ spec: ModuleField) -> some View {
        let chosen = outcomeType(spec.key)
        VStack(alignment: .leading, spacing: 8) {
            InspectorRow(spec.title, help: spec.help.isEmpty ? nil : spec.help) {
                Picker(spec.title, selection: Binding(
                    get: { chosen },
                    set: { type in setOutcomeType(spec.key, type) }
                )) {
                    Text("Nothing: just close").tag(String?.none)
                    ForEach(Array(allTypeNames(forDisplay: false).enumerated()), id: \.offset) { _, entry in
                        if let type = entry.0 {
                            Text("\(entry.1)  \(spec.key): \(outcomeWord(for: type))").tag(Optional(type))
                        }
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if let chosen, let fields = fields(for: chosen) {
                ForEach(fields.filter { if case .action = $0.kind { return false }; return true }, id: \.key) { sub in
                    outcomeFieldRow(sub, in: spec.key, type: chosen)
                }
                let given = action?.type == "ask" ? "{{answer}} is what was typed" : "{{displayed}} is the text shown"
                Text(given + (["clipboard.copy", "text.insert", "text.insertDirect"].contains(chosen) ? ", and what's used with no text." : "."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 10)
        .padding(.vertical, 6)
        .overlay(alignment: .leading) {
            Rectangle().fill(.quaternary).frame(width: 2)
        }
    }

    private func outcomeFieldRow(_ spec: ModuleField, in holder: String, type: String) -> some View {
        let key = holder + "." + spec.key
        let own = ownValue(key)
        let help = FieldHelp.field(spec.key, type: type) ?? (spec.help.isEmpty ? nil : spec.help)
        return Group {
            switch spec.kind {
            case .flag:
                InspectorRow(spec.title, help: help) {
                    Picker(spec.title, selection: Binding(
                        get: { own.map { ["true", "yes", "on", "1"].contains($0.lowercased()) ? "on" : "off" } ?? "default" },
                        set: { choice in setField(key, choice == "default" ? nil : (choice == "on" ? "true" : "false")) }
                    )) {
                        Text("Default").tag("default")
                        Text("On").tag("on")
                        Text("Off").tag("off")
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            case .choice(let words):
                InspectorRow(spec.title, help: help) {
                    Picker(spec.title, selection: Binding(
                        get: { own.map { $0.lowercased() } ?? "" },
                        set: { choice in setField(key, choice.isEmpty ? nil : words.first { $0.lowercased() == choice } ?? choice) }
                    )) {
                        Text("Default").tag("")
                        ForEach(words, id: \.self) { Text(choiceTitle($0)).tag($0.lowercased()) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            default:
                let unused = unusedReason(spec.key, type: type, holder: holder)
                if spec.key == "template" {
                    TemplateFileField(model: model, own: own, placeholder: "", help: help, unused: unused) { name in
                        setField(key, name)
                    }
                    .disabled(unused != nil)
                } else {
                    textField(spec, key: key, own: own, placeholder: "", note: "", help: help, unused: unused)
                }
            }
        }
    }

    // MARK: - Text and {{values}}

    /// Fields that hold several lines.
    private static let longText: Set<String> = ["body", "entry", "notes", "text"]
    /// Fields that name one thing exactly, where {{values}} have no place.
    private static let exactText: Set<String> = ["bundleId", "calendarId"]

    /// A text field: one that takes {{values}}, coloured, explained and
    /// checked as it's typed, with ƒx for the list of them; or, for numbers
    /// and exact names, a plain one.
    @ViewBuilder
    private func textField(_ spec: ModuleField, key: String, own: String?, placeholder: String, note: String,
                           help: String?, unused: String?) -> some View {
        if spec.kind == .text, !Self.exactText.contains(spec.key) {
            TemplateField(title: spec.title, value: own ?? "", placeholder: placeholder, note: note, hint: spec.hint,
                          multiline: Self.longText.contains(spec.key), help: help, unused: unused,
                          context: valueContext(.field(key))) { value in
                setField(key, value.isEmpty ? nil : value)
            }
            .disabled(unused != nil)
        } else {
            DraftField(title: spec.title, value: own ?? "", placeholder: placeholder, note: note, hint: spec.hint,
                       multiline: Self.longText.contains(spec.key), help: help, unused: unused) { value in
                setField(key, value.isEmpty ? nil : value)
            }
            .disabled(unused != nil)
        }
    }

    /// What the {{values}} in this node's text are explained and checked
    /// against: those for its key, with what the tree sets above and below it.
    private func valueContext(_ place: TemplatePlace) -> ValueContext {
        let catalog = ValueCatalog(registry: .shared)
        guard let config, let selection = model.resolved(id) else {
            return ValueContext(catalog: catalog, params: [:], place: place)
        }
        return ValueContext(catalog: catalog.atKey(selection, config: config), params: selection.params, place: place)
    }

    /// For a type that takes a template file or text — Copy's text, a note's
    /// entry, a message's body — why one of the pair is out of use, to grey
    /// it: the file, when there is one, is used in place of the text. For an
    /// outcome's fields, `holder` is where they're held: `ok`.
    private func unusedReason(_ key: String, type: String?, holder: String? = nil) -> String? {
        guard let type, let replaced = ModuleRegistry.shared.vocabulary.describe(type)?.templateReplaces,
              key == "template" || key == replaced.key else { return nil }
        let prefix = holder.map { $0 + "." } ?? ""
        // An outcome's fields are only ever set here; an action's may come from above.
        let template = holder == nil ? effectiveValue("template") : ownValue(prefix + "template") ?? ""
        if key == replaced.key, !template.isEmpty {
            let from = holder == nil ? source(of: "template") : "set here"
            switch from {
            case "set here": return "Not used while there's a template file. Empty Template file to use this instead."
            case "default": return "Not used: the default template file is used instead."
            default: return "Not used: the template file set on \(from.dropFirst("from ".count)) is used instead."
            }
        }
        if key == "template", template.isEmpty, ownValue(prefix + replaced.key) != nil {
            return "Not used while “\(replaced.title)” is set here. Empty it to choose a file instead."
        }
        return nil
    }

    /// Names the outcome's type by its keyword, `ok: Copy`; nothing removes it.
    private func setOutcomeType(_ key: String, _ type: String?) {
        model.edit(type == nil ? "Remove \(key)" : "Set \(key)") { document in
            try document.setPair(id, key: key + ".type", value: nil)
            try document.setPair(id, key: key, value: type.map(outcomeWord(for:)))
        }
    }

    private func chooseFileToOpen() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Choose a file or folder for the app to open."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setField("open", (url.path as NSString).abbreviatingWithTildeInPath)
    }

    /// Writes a field as a pair. Alerts, templates and links can also be
    /// written as words (`5 min alert`, `worklog.md`, `https://…`); setting the
    /// pair replaces those.
    private func setField(_ key: String, _ value: String?) {
        // A target word — a bare word under an app — is replaced by the pair
        // too, rather than left behind beside it.
        let targetWords = Set(annotated.compactMap { annotation, role -> String? in
            if case .target = role, case .word(let word) = annotation { return word }
            return nil
        })
        model.edit("Set \(key)") { document in
            if ["alertMinutes", "template", "url", "open", "target"].contains(key), var current = document.node(id) {
                current.annotations.removeAll { annotation in
                    guard case .word(let word) = annotation else { return false }
                    let lower = word.lowercased()
                    switch key {
                    case "template": return lower.hasSuffix(".md")
                    case "url", "open": return word.contains("://")
                    case "target": return targetWords.contains(word)
                    default: return OutlineCompiler.alertMinutes(lower) != nil
                    }
                }
                try document.setText(id, current.text)
            }
            try document.setPair(id, key: key, value: value)
        }
    }

    // MARK: - Leftovers

    /// Annotations that do nothing here, and have no field above to show them:
    /// a field the action doesn't use — a target left from when this opened an
    /// app — or a word that wasn't understood, kept as a note. Without this
    /// they could only be found, and removed, by editing the line.
    private var leftovers: [(annotation: Annotation, reason: String)] {
        let type = action?.type
        var used = Set((type.flatMap(fields(for:)) ?? []).map(\.key)).union(["type", "instant"]).union(Annotation.appearanceKeys)
        switch type {
        case "app.open": used.insert("url")                    // opened when there's no Open
        case "clock.timer": used.insert("due")                 // a reminder's due works too
        default: break
        }
        let actionName = type.map { "“\(typeName($0))”" } ?? "this node"
        return annotated.compactMap { annotation, role -> (Annotation, String)? in
            switch (annotation, role) {
            case (.word, .unknown):
                return (annotation, "Not understood, so kept only as a note. It does nothing.")
            case (.word, .target) where !used.contains("target"):
                return (annotation, "A place in an app, but \(actionName) doesn't open an app.")
            case (.word, .link) where !used.contains("url") && !used.contains("open"):
                return (annotation, "A link, but \(actionName) doesn't open links.")
            case (.word, .template) where !used.contains("template"):
                return (annotation, "A template, but \(actionName) doesn't use one.")
            case (.word, .alert) where !used.contains("alertMinutes"):
                return (annotation, "An alert, but \(actionName) doesn't have alerts.")
            case (.pair(let key, _), .field) where type != nil:
                // `ok.text`: used when the action run on OK uses text.
                if let held = ModuleRegistry.shared.vocabulary.heldField(key), used.contains(held.holder) {
                    let heldType = outcomeType(held.holder)
                    let heldUsed = Set((heldType.flatMap(fields(for:)) ?? []).map(\.key)).union(["type"])
                    guard !heldUsed.contains(held.field) else { return nil }
                    return (annotation, heldType == nil
                        ? "\(held.holder) runs nothing, so \(held.field) does nothing."
                        : "“\(typeName(heldType))” on \(held.holder) doesn't use \(held.field).")
                }
                return used.contains(key) ? nil : (annotation, "\(actionName) doesn't use \(key).")
            default:
                return nil
            }
        }
    }

    @ViewBuilder
    private var leftoversSection: some View {
        let items = leftovers
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Not used here").font(.subheadline.weight(.semibold))
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button {
                            removeAnnotation(item.annotation)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove it from this node.")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.annotation.text)
                                .font(.callout.monospaced())
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Text(item.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func removeAnnotation(_ annotation: Annotation) {
        model.edit("Remove \(annotation.key ?? annotation.text)") { document in
            guard var current = document.node(id), let index = current.annotations.firstIndex(of: annotation) else { return }
            current.annotations.remove(at: index)
            try document.setText(id, current.text)
        }
    }

    // MARK: - Values

    private var ownParameters: [(String, String)] {
        node.annotations.compactMap { annotation in
            guard case .pair(let key, let value) = annotation,
                  !ModuleRegistry.shared.vocabulary.isActionField(key), !Annotation.appearanceKeys.contains(key) else { return nil }
            return (key, value)
        }
    }

    private var inheritedParameters: [(key: String, value: String, from: String)] {
        var seen = Set(ownParameters.map(\.0))
        var result: [(String, String, String)] = []
        for ancestor in chain.dropLast().reversed() {
            for case .pair(let key, let value) in ancestor.annotations
            where !ModuleRegistry.shared.vocabulary.isActionField(key) && !Annotation.appearanceKeys.contains(key) && !seen.contains(key) {
                seen.insert(key)
                result.append((key, value, ancestor.label))
            }
        }
        return result
    }

    // MARK: - Colour

    /// Colours that read well on the keys, to pick with one click.
    private static let swatches = ["0060ff", "00c060", "ff8c00", "b060ff", "ff3030", "ffd000", "00c8ff", "ff60c0", "ffffff"]

    /// While the colour panel is being dragged: shown at once, written once it settles.
    @State private var draftColour: Color?
    @State private var colourCommit: Task<Void, Never>?

    /// The colour in force: this node's own, or inherited.
    private var keyColour: KeyColour? {
        guard let tree, let config else { return nil }
        return config.resolve(tree: tree, path: location.path)?.node.colour
    }

    private var ownColour: String? {
        node.annotations.first { $0.key == "colour" || $0.key == "color" }.flatMap {
            if case .pair(_, let value) = $0 { return value }
            return nil
        }
    }

    private var colourSource: String {
        if ownColour != nil { return "set here" }
        for ancestor in chain.dropLast().reversed()
        where ancestor.annotations.contains(where: { $0.key == "colour" || $0.key == "color" }) {
            return "from \(ancestor.label)"
        }
        return keyColour == nil ? "" : "default"
    }

    private var colourSection: some View {
        InspectorRow("Key colour", help: FieldHelp.colour) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ColorPicker("Key colour", selection: Binding(
                        get: { draftColour ?? keyColour?.swatch ?? .gray },
                        set: { colour in
                            draftColour = colour
                            colourCommit?.cancel()
                            colourCommit = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(350))
                                guard !Task.isCancelled, let hex = Self.hex(colour) else { return }
                                setColour(hex)
                            }
                        }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    ForEach(Self.swatches, id: \.self) { hex in
                        let chosen = keyColour?.hex == hex
                        Button {
                            colourCommit?.cancel()
                            draftColour = nil
                            setColour(hex)
                        } label: {
                            Circle()
                                .fill(KeyColour(hex: hex)?.swatch ?? .gray)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(chosen ? Color.primary : Color.secondary.opacity(0.5),
                                                               lineWidth: chosen ? 2 : 0.5))
                        }
                        .buttonStyle(.plain)
                        .help("#\(hex)")
                    }
                }
                // Level with the label: the row has no text of its own.
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                HStack(alignment: .firstTextBaseline) {
                    if let keyColour {
                        Text("#\(keyColour.hex)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if ownColour != nil {
                        Button("Use Inherited") {
                            colourCommit?.cancel()
                            draftColour = nil
                            setColour(nil)
                        }
                        .controlSize(.small)
                        .help("Remove this node's own colour, so it takes the one from above.")
                    }
                    SourceNote(note: colourSource)
                }
            }
        }
    }

    /// Written as `colour:`, replacing a `color:` spelling if there is one.
    private func setColour(_ hex: String?) {
        model.edit(hex == nil ? "Use Inherited Colour" : "Set Colour") { document in
            try document.setPair(id, key: "color", value: nil)
            try document.setPair(id, key: "colour", value: hex)
        }
    }

    private static func hex(_ colour: Color) -> String? {
        guard let rgb = NSColor(colour).usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> UInt8 { UInt8((min(max(component, 0), 1) * 255).rounded()) }
        return KeyColour(red: byte(rgb.redComponent), green: byte(rgb.greenComponent), blue: byte(rgb.blueComponent)).hex
    }

    @State private var newKey = ""
    @State private var newValue = ""

    private var valuesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Values").font(.subheadline.weight(.semibold))
            ForEach(ownParameters, id: \.0) { key, value in
                HStack(alignment: .firstTextBaseline) {
                    TemplateField(title: key, value: value, note: "set here", help: FieldHelp.parameter(key),
                                  context: valueContext(.value)) { updated in
                        model.edit("Set \(key)") { try $0.setPair(id, key: key, value: updated) }
                    }
                    Button {
                        model.edit("Remove \(key)") { try $0.setPair(id, key: key, value: nil) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \(key) from this node.")
                }
            }
            ForEach(inheritedParameters, id: \.key) { item in
                InspectorRow(item.key, help: FieldHelp.inheritedParameter(item.key, from: item.from)) {
                    Text("\(item.value) — from \(item.from)").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: InspectorLayout.spacing) {
                TextField("name", text: $newKey).frame(width: InspectorLayout.labelWidth)
                    .help(FieldHelp.newParameterName)
                TextField("value", text: $newValue)
                    .help(FieldHelp.newParameterValue)
                Button("Add") {
                    let key = newKey.trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty else { return }
                    model.edit("Add \(key)") { try $0.setPair(id, key: key, value: newValue) }
                    newKey = ""
                    newValue = ""
                }
                .disabled(newKey.trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Add it to this node's brackets as name: value.")
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Contact or project

    @ViewBuilder
    private var entrySection: some View {
        if let tree, let selection = config?.resolve(tree: tree, path: location.path) {
            if let name = selection.params["contact.name"] {
                entryFields(.contacts, name: name, title: "Contact", keys: ["phone", "email"], params: selection.params, prefix: "contact.")
            }
            if let name = selection.params["project.name"] {
                entryFields(.projects, name: name, title: "Project", keys: ["path"], params: selection.params, prefix: "project.")
            }
        }
    }

    private func entryFields(_ kind: OutlineEntryKind, name: String, title: String, keys: [String],
                             params: [String: String], prefix: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title): \(name)").font(.subheadline.weight(.semibold))
            let extra = params.keys.filter { $0.hasPrefix(prefix) && $0 != prefix + "name" }
                .map { String($0.dropFirst(prefix.count)) }.filter { !keys.contains($0) }.sorted()
            ForEach(keys + extra, id: \.self) { key in
                DraftField(title: key, value: params[prefix + key] ?? "", note: "shared",
                           help: FieldHelp.entry(key, contact: kind == .contacts)) { value in
                    model.edit("Set \(key)") { $0.setEntryField(kind, name: name, key: key, value: value) }
                }
            }
            if kind == .contacts {
                ContactLookup(name: name) { key, value in
                    model.edit("Set \(key)") { $0.setEntryField(.contacts, name: name, key: key, value: value) }
                }
            }
        }
    }

    // MARK: - Problems

    @ViewBuilder
    private var problemsSection: some View {
        let problems = model.info(id)?.diagnostics ?? []
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Problems").font(.subheadline.weight(.semibold))
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    Label(problem.message, systemImage: problem.severity == .error ? "exclamationmark.octagon.fill"
                          : problem.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                        .foregroundStyle(problem.severity == .error ? .red : problem.severity == .warning ? .orange : .blue)
                        .font(.callout)
                }
            }
        }
    }
}

/// One labelled row of the inspector. Labels sit in a right-aligned column
/// so the controls line up, and each label is level with the first line of
/// text in its control — not centred on the control and whatever note or
/// extra lines sit beneath it.
enum InspectorLayout {
    static let labelWidth: CGFloat = 104
    static let spacing: CGFloat = 8
}

struct InspectorRow<Content: View>: View {
    let title: String
    /// Shown when the pointer rests on the label or the control.
    let help: String?
    var labelWidth = InspectorLayout.labelWidth
    @ViewBuilder let content: Content

    init(_ title: String, help: String? = nil, labelWidth: CGFloat = InspectorLayout.labelWidth,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.help = help
        self.labelWidth = labelWidth
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: InspectorLayout.spacing) {
            Text(title)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: labelWidth, alignment: .trailing)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(OptionalHelp(text: help))
    }
}

/// A tooltip when there's something to say, and none at all otherwise.
struct OptionalHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.help(text)
        } else {
            content
        }
    }
}

/// Where a field's value comes from — "set here", "from Meeting", "default" —
/// under the field, in the accent colour when it's the node's own.
struct SourceNote: View {
    let note: String

    var body: some View {
        Text(note).font(.caption2).foregroundStyle(note == "set here" ? Color.accentColor : .secondary)
    }
}

/// Under a field: why it's out of use, when it is, and where its value comes from.
struct FieldFooter: View {
    let unused: String?
    let note: String

    var body: some View {
        if unused != nil || !note.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                if let unused {
                    Text(unused).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if !note.isEmpty { SourceNote(note: note) }
            }
        }
    }
}

/// A text field that commits on Return or on leaving it, rather than on every
/// keystroke — one edit, one undo step.
struct DraftField: View {
    let title: String
    let value: String
    var placeholder = ""
    var note = ""
    var hint = ""
    /// Grows to several lines; ⌥Return starts a new line.
    var multiline = false
    var help: String?
    /// Why it's out of use — a template file is used instead — under it, greyed.
    var unused: String?
    var labelWidth = InspectorLayout.labelWidth
    let commit: (String) -> Void

    @State private var draft = ""
    /// The value the draft started from. Only a draft that differs from it —
    /// something typed — is saved: the value may have changed some other way
    /// meanwhile, by editing the line, and an untouched field mustn't put the
    /// old one back.
    @State private var original = ""
    @FocusState private var focused: Bool

    var body: some View {
        InspectorRow(title, help: help, labelWidth: labelWidth) {
            VStack(alignment: .trailing, spacing: 2) {
                TextField(placeholder.isEmpty ? hint : placeholder, text: $draft, axis: multiline ? .vertical : .horizontal)
                    .lineLimit(multiline ? 1...6 : 1...1)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(save)
                FieldFooter(unused: unused, note: note)
            }
        }
        .onAppear { draft = value; original = value }
        .onChange(of: value) { _, newValue in
            // Follow it unless something's been typed here.
            if !focused || draft == original { draft = newValue }
            original = newValue
        }
        .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard trimmed != original.trimmingCharacters(in: .whitespaces) else { return }
        original = trimmed
        commit(trimmed)
    }
}

/// The app to open: type a name (with completion from the installed apps),
/// or choose one in the file browser. Records the bundle ID too, so the app is
/// found wherever it lives.
private struct AppField: View {
    let own: String?
    let placeholder: String
    let note: String
    let help: String?
    let set: (String?, String?) -> Void

    var body: some View {
        InspectorRow("App", help: help) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    NameComboBox(items: AppCatalog.all.map(\.name), value: own ?? "", placeholder: placeholder,
                                 toolTip: help) { name in
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return set(nil, nil) }
                        set(trimmed, AppCatalog.named(trimmed)?.bundleIdentifier)
                    }
                    Button("Choose…", action: choose)
                        .controlSize(.small)
                        .help("Choose the app in the Finder.")
                }
                if !note.isEmpty {
                    SourceNote(note: note)
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose the app to open."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        set(url.deletingPathExtension().lastPathComponent, Bundle(url: url)?.bundleIdentifier)
    }
}

/// Clock timers are started by a helper shortcut, which only the person can
/// make. Says how when it's missing.
private struct TimerSetup: View {
    let shortcut: String
    @State private var exists: Bool?

    var body: some View {
        Group {
            if exists == false {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Clock timers need a shortcut called “\(shortcut)”.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    // One literal, so the ** are read as Markdown.
                    Text("Clock can't be scripted, but Shortcuts can start its timers. In Shortcuts, make a new shortcut called “\(shortcut)” with one action, **Start Timer**. Click its duration, choose **Shortcut Input**, and set the unit to **seconds**. Open Shortcuts copies its name, ready to paste.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Shortcuts") {
                        Modules.host.copy(shortcut)
                        Task { _ = await ShortcutsApp.openNewShortcut() }
                    }
                    .controlSize(.small)
                }
                .font(.callout)
                .padding(10)
                .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                // Something to hang the check on: an empty view never appears.
                Color.clear.frame(height: 0)
            }
        }
        .task(id: shortcut) { await check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await check() }
        }
    }

    private func check() async {
        exists = await ShortcutsApp.names().contains(shortcut)
    }
}

/// The shortcut to run: type a name, with completion from the Shortcuts app,
/// or pick one from the list. Warns when no shortcut has that name.
private struct ShortcutField: View {
    let own: String?
    let placeholder: String
    let note: String
    let help: String?
    let set: (String?) -> Void

    @State private var names: [String] = []
    @State private var loaded = false

    /// The name in force here, set or inherited.
    private var current: String { own ?? placeholder }

    private var isMissing: Bool {
        loaded && !current.isEmpty && !current.contains("{{") && !names.contains(current)
    }

    var body: some View {
        InspectorRow("Shortcut", help: help) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    NameComboBox(items: names, value: own ?? "", placeholder: placeholder, toolTip: help) { name in
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        set(trimmed.isEmpty ? nil : trimmed)
                    }
                    Button(current.isEmpty || isMissing ? "Open Shortcuts" : "Edit…", action: open)
                        .controlSize(.small)
                        .help(current.isEmpty || isMissing ? "Open the Shortcuts app, to make one."
                              : "Open this shortcut in Shortcuts, to change it.")
                }
                HStack(alignment: .firstTextBaseline) {
                    if isMissing {
                        Text("There's no shortcut called “\(current)”.")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    Spacer(minLength: 0)
                    if !note.isEmpty {
                        SourceNote(note: note)
                    }
                }
            }
        }
        .task { await reload() }
        // Back from the Shortcuts app, perhaps with a new one.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    private func reload() async {
        names = await ShortcutsApp.names()
        loaded = true
    }

    /// Opens the shortcut for editing, or the app when there isn't one yet.
    private func open() {
        var link = "shortcuts://"
        if !current.isEmpty, !isMissing, let name = current.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            link = "shortcuts://open-shortcut?name=\(name)"
        }
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}

/// A text field with a list to choose from, completing as you type: apps,
/// shortcuts, templates. Commits on choosing or on leaving the field.
struct NameComboBox: NSViewRepresentable {
    let items: [String]
    let value: String
    let placeholder: String
    /// Set on the box itself: SwiftUI's help doesn't reach an AppKit view.
    var toolTip: String?
    let commit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(commit: commit) }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.completes = true
        box.numberOfVisibleItems = 16
        box.addItems(withObjectValues: items)
        box.delegate = context.coordinator
        box.stringValue = value
        box.placeholderString = placeholder
        box.toolTip = toolTip
        box.isEnabled = context.environment.isEnabled
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.commit = commit
        // The list can arrive after the field does.
        if (box.objectValues as? [String]) != items {
            box.removeAllItems()
            box.addItems(withObjectValues: items)
        }
        if box.currentEditor() == nil, box.stringValue != value { box.stringValue = value }
        box.placeholderString = placeholder
        box.toolTip = toolTip
        // SwiftUI's disabled() doesn't reach an AppKit view by itself.
        box.isEnabled = context.environment.isEnabled
    }

    final class Coordinator: NSObject, NSComboBoxDelegate {
        var commit: (String) -> Void

        init(commit: @escaping (String) -> Void) {
            self.commit = commit
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, box.indexOfSelectedItem >= 0,
                  let name = box.itemObjectValue(at: box.indexOfSelectedItem) as? String else { return }
            commit(name)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox else { return }
            commit(box.stringValue)
        }
    }
}

/// A field whose module lists what it can be set to — Home Assistant's
/// lamps, a thermostat's modes — asked again when the other fields change,
/// since one choice follows another. Anything can still be typed.
private struct ModuleChoiceField: View {
    let title: String
    let key: String
    let type: String
    let fields: [String: String]
    let own: String?
    let placeholder: String
    let hint: String
    let note: String
    let help: String?
    let set: (String?) -> Void

    @State private var choices: [FieldChoice] = []
    @State private var problem: String?

    /// "light.desk_lamp — Desk lamp — on": the value first, so typing it completes.
    private static let separator = " — "

    var body: some View {
        InspectorRow(title, help: help) {
            VStack(alignment: .trailing, spacing: 2) {
                NameComboBox(items: choices.map { choice in choice.title.map { choice.value + Self.separator + $0 } ?? choice.value },
                             value: own ?? "", placeholder: placeholder.isEmpty ? hint : placeholder, toolTip: help) { text in
                    let value = text.components(separatedBy: Self.separator)[0].trimmingCharacters(in: .whitespaces)
                    set(value.isEmpty ? nil : value)
                }
                HStack(alignment: .firstTextBaseline) {
                    if let problem {
                        Text(problem).font(.caption2).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if !note.isEmpty {
                        SourceNote(note: note)
                    }
                }
            }
        }
        .task(id: following) { await load() }
    }

    /// The other fields, which its choices may follow.
    private var following: String {
        type + "|" + fields.filter { $0.key != key }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            .joined(separator: ";")
    }

    private func load() async {
        do {
            if let module = ModuleRegistry.shared.module(handling: type) {
                choices = try await module.choices(for: key, type: type, fields: fields)
            } else {
                choices = try await BuiltInChoices.choices(for: key, type: type, fields: fields)
            }
            problem = nil
        } catch let error as ModuleError {
            choices = []
            problem = "Nothing to list: " + error.message.prefix(1).lowercased() + error.message.dropFirst()
        } catch {
            choices = []
        }
    }
}

/// A colour: a swatch to pick it with, and the field it's written in —
/// `#ff8800`, or a name.
private struct ColourField: View {
    let title: String
    let own: String?
    let placeholder: String
    let note: String
    let hint: String
    let help: String?
    let set: (String?) -> Void

    @State private var picked = Color.white
    @State private var pending: Task<Void, Never>?

    /// Names a light takes, with how they look.
    static let named: [(name: String, hex: String)] = [
        ("red", "#ff0000"), ("orange", "#ffa500"), ("gold", "#ffd700"), ("yellow", "#ffff00"), ("green", "#008000"),
        ("lime", "#00ff00"), ("turquoise", "#40e0d0"), ("cyan", "#00ffff"), ("blue", "#0000ff"), ("navy", "#000080"),
        ("purple", "#800080"), ("magenta", "#ff00ff"), ("pink", "#ffc0cb"), ("hotpink", "#ff69b4"), ("white", "#ffffff"),
    ]

    var body: some View {
        InspectorRow(title, help: help) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    ColorPicker(title, selection: $picked, supportsOpacity: false)
                        .labelsHidden()
                        .help("Choose a colour")
                    NameComboBox(items: Self.named.map(\.name), value: own ?? "",
                                 placeholder: placeholder.isEmpty ? hint : placeholder, toolTip: help) { text in
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        set(trimmed.isEmpty ? nil : trimmed)
                    }
                }
                if !note.isEmpty {
                    SourceNote(note: note)
                }
            }
        }
        .onAppear { picked = Self.colour(own ?? placeholder) ?? picked }
        .onChange(of: own) { _, value in picked = Self.colour(value ?? placeholder) ?? picked }
        .onChange(of: picked) { _, colour in
            // The panel sends every step of a drag: write down where it stops.
            guard let hex = Self.hex(colour), hex != own?.lowercased() else { return }
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                set(hex)
            }
        }
    }

    static func hex(_ colour: Color) -> String? {
        guard let rgb = NSColor(colour).usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }

    static func colour(_ text: String) -> Color? {
        var hex = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let known = named.first(where: { $0.name == hex.replacingOccurrences(of: " ", with: "") }) { hex = known.hex }
        guard hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

/// Finds a contact by name in the Contacts app and offers their numbers and
/// addresses to fill in.
private struct ContactLookup: View {
    let name: String
    let apply: (String, String) -> Void

    @State private var matches: [ContactsService.Match] = []
    @State private var searched = false
    @State private var denied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !ContactsService.isAvailable {
                Text("Looking people up in Contacts works in KeybowNotes.app.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !ContactsService.isAuthorised {
                Button("Look Up “\(name)” in Contacts…") {
                    NSApp.activate()
                    Task {
                        denied = await ContactsService.shared.requestAccess() != .granted
                        await search()
                    }
                }
                .controlSize(.small)
                .help("Search the Contacts app for this name, then click a number or address to use it.")
                if denied {
                    Text("KeybowNotes isn't allowed to read Contacts. Allow it in System Settings → Privacy & Security → Contacts.")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else if searched && matches.isEmpty {
                Text("No one called “\(name)” in Contacts.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(matches) { match in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.organisation.isEmpty ? match.name : "\(match.name) · \(match.organisation)")
                            .font(.caption.weight(.semibold))
                        ForEach(match.phones, id: \.self) { phone in
                            Button { apply("phone", phone.value) } label: {
                                Label("\(phone.label.isEmpty ? "phone" : phone.label)  \(phone.value)", systemImage: "phone")
                            }
                        }
                        ForEach(match.emails, id: \.self) { email in
                            Button { apply("email", email.value) } label: {
                                Label("\(email.label.isEmpty ? "email" : email.label)  \(email.value)", systemImage: "envelope")
                            }
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                if !matches.isEmpty {
                    Text("From Contacts: click one to use it.").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: name) { await search() }
    }

    private func search() async {
        guard ContactsService.isAuthorised else { return }
        matches = await ContactsService.shared.search(name)
        searched = true
    }
}
