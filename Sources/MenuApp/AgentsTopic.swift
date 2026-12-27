import AppKit
import SwiftUI
import AppCore

/// Every open agent, how busy it is, and what it takes from this Mac.
struct AgentsTopic: View {
    let model: AppModel
    @State private var lit: String?

    var body: some View {
        let sessions = model.agents ?? [], closable = model.closable
        let current = sessions.filter { s in !closable.contains { $0.id == s.id } }
        Topic(model: model, page: .agents, focus: model.openAgents.first) {
            picture(sessions)
            if sessions.isEmpty {
                Placeholder(symbol: model.agents == nil ? nil : "terminal", title: model.agents == nil ? localized("Looking for agents…") : localized("No agents open"), text: localized("Claude Code, Codex and others show up here when you start them."))
            }
            if !current.isEmpty { RowGroup { ForEach(current) { row($0) } } }
            if !closable.isEmpty {
                RowGroup(title: localized("Finished"), button: ("xmark", localized("Close finished"), { model.reviewClose(closable) })) { ForEach(closable) { row($0) } }
            }
            if !model.leftovers.isEmpty {
                let all = model.leftovers.filter { !$0.mayBeAtAJob }
                RowGroup(title: localized("Left running"), button: all.isEmpty ? nil : ("stop.fill", localized("Stop all"), { model.reviewStop(all) })) {
                    ForEach(model.leftovers) { ProgramRow(program: $0, stop: { model.reviewStop([$0]) }) }
                }
            }
            if !model.servers.isEmpty {
                RowGroup(title: localized("Servers")) {
                    ForEach(model.servers) { ProgramRow(program: $0, stop: { model.reviewStop(server: $0, of: nil) }) }
                }
            }
        }
    }

    private func row(_ session: AgentSession) -> some View {
        // Only agents in the same project have to say what they're at to be told apart.
        AgentRow(model: model, session: session, saysTask: (model.agents ?? []).filter { $0.name == session.name }.count > 1, lit: $lit).id(session.id)
    }

    /// What all agents take together, as part of the whole Mac.
    private func picture(_ sessions: [AgentSession]) -> some View {
        let load = model.agentLoad, used = max(model.processor?.share ?? 0, load)
        return VStack(spacing: 8) {
            line("memorychip", localized("\(formatMemory(model.agentMemory)) of memory"), formatMemory(model.agentMemory), .memory,
                 ShareBar(parts: ShareBar.parts(sessions, { Double($0.memory) }, all: Double(model.memory?.used ?? 0)), total: Double(model.memory?.total ?? 1), lit: lit, isLive: model.isOpen, room: room(.memory)))
            line("cpu", localized("\(formatShare(load)) of the processor"), formatShare(load), .processor,
                 ShareBar(parts: ShareBar.parts(sessions, { $0.load / model.cores }, all: used), total: 1, lit: lit, isLive: model.isOpen, room: room(.processor)))
        }
        .padding(.horizontal, Theme.reach)
        .padding(.vertical, 2)
    }

    private func line(_ symbol: String, _ name: String, _ value: String, _ limit: Room.Limit, _ bar: ShareBar) -> some View {
        HStack(spacing: 8) {
            Symbol(name: symbol)
            bar
            Text(value).font(.bodyStrong).monospacedDigit().contentTransition(.numericText()).frame(minWidth: 46, alignment: .trailing)
        }
        .help(listed([name, model.room?.limit == limit ? reason : nil]) + "\n" + localized("Dark is what agents use, light is everything else, and the rest is free."))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(listed([name, model.room?.limit == limit ? reason : nil]))
    }

    /// "+2" in the free part of what runs out first.
    private func room(_ limit: Room.Limit) -> String? { model.room.flatMap { $0.limit == limit && $0.more > 0 ? "+\($0.more)" : nil } }

    private var reason: String? { model.room.map { $0.more == 0 ? localized("no room for more") : localized("room for \($0.more) more") } }
}

/// The two columns inside an open agent, so numbers can be compared down the page.
private struct Columns: View {
    let memory: Int64
    let share: Double

    var body: some View {
        HStack(spacing: 0) {
            Text(formatMemory(memory)).frame(width: 52, alignment: .trailing)
            Text(formatShare(share)).frame(width: 36, alignment: .trailing)
        }
        .monospacedDigit()
        .contentTransition(.numericText())
        .lineLimit(1)
    }
}

private struct AgentRow: View {
    let model: AppModel
    let session: AgentSession
    let saysTask: Bool
    @Binding var lit: String?

    private var isOpen: Bool { model.openAgents.contains(session.id) }
    private var share: Double { session.load / model.cores }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Button { withAnimation(.smooth(duration: 0.25)) { model.openAgents.formSymmetricDifference([session.id]) } } label: { Color.clear.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(listed([session.name, session.task, session.agent, state, localized("\(formatMemory(session.memory)) of memory"), localized("\(formatShare(share)) of the processor")]))
                    .accessibilityHint(isOpen ? localized("Hides what it runs") : localized("Shows what it runs"))
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        StateDot(state: session.state)
                        Text(session.name).truncationMode(.middle).layoutPriority(1)
                        if saysTask, let task = session.task { Text(task).font(.small).foregroundStyle(Color.muted) }
                        Spacer(minLength: 0)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                    HStack(spacing: 0) {
                        if session.app != nil, session.state != .asking { RowButton(symbol: "macwindow", label: localized("Open window"), isQuiet: true) { Task { await model.show(session) } } }
                        if session.canClose { RowButton(symbol: "xmark", label: localized("Close agent…"), isQuiet: true) { model.reviewClose([session]) } }
                    }
                    if session.state == .asking, session.app != nil {
                        Button("Answer") { Task { await model.show(session) } }.buttonStyle(PillStyle(tint: Level.watch.color)).accessibilityLabel("Answer \(session.name)")
                    } else {
                        PulseChart(levels: (model.pulses[session.id]?.levels(at: .now) ?? []).map { $0 / model.cores }, isBusy: session.state == .working).allowsHitTesting(false)
                    }
                    Amount(formatMemory(session.memory)).frame(width: 50, alignment: .trailing).allowsHitTesting(false).accessibilityHidden(true)
                }
                .padding(.horizontal, Theme.reach)
            }
            .lineLimit(1)
            .frame(height: Theme.row)
            .help([session.task, listed([session.agent, state]), listed([localized("\(formatMemory(session.memory)) of memory"), localized("\(formatShare(share)) of the processor")])].compactMap { $0 }.joined(separator: "\n"))
            if let question = session.question {
                Text(question).font(.small).foregroundStyle(Color.muted).lineLimit(isOpen ? 6 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 23).padding(.trailing, Theme.reach).padding(.bottom, 6)
                    .help(question)
            }
            if isOpen { inside }
        }
        .modifier(Backdrop())
        .onHover { isIn in if isIn { lit = session.id } else if lit == session.id { lit = nil } }
    }

    private var inside: some View {
        // The smallest ones only add noise, so they share a line.
        let main = session.programs.filter { $0.memory >= 20 << 20 || !$0.ports.isEmpty }.prefix(6)
        let rest = session.programs.filter { p in !main.contains { $0.id == p.id } }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(listed([session.task, state])).font(.small).lineLimit(1)
                Spacer(minLength: 4)
                RowButton(symbol: "folder", label: localized("Show folder")) { NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
            }
            .frame(height: 24)
            ForEach(main) { program in
                line(program.processes.count > 1 ? "\(program.name) ×\(program.processes.count)" : program.name, program.memory, program.load) {
                    PortLinks(ports: program.ports)
                    if program.canStop, !program.ports.isEmpty { RowButton(symbol: "stop.fill", label: localized("Stop \(program.name)")) { model.reviewStop(server: program, of: session) } }
                }
                .help(program.command)
            }
            if !rest.isEmpty { line(rest.count == 1 ? rest[0].name : localized("\(rest.count) small programs"), rest.reduce(0) { $0 + $1.memory }, rest.reduce(0) { $0 + $1.load }) {} }
        }
        .padding(.leading, 23)
        .padding(.trailing, Theme.reach)
        .padding(.bottom, 6)
    }

    private func line(_ name: String, _ memory: Int64, _ load: Double, @ViewBuilder _ more: () -> some View) -> some View {
        HStack(spacing: 4) {
            Text(name).truncationMode(.middle)
            more()
            Spacer(minLength: 0)
            Columns(memory: memory, share: load / model.cores)
        }
        .font(.small)
        .foregroundStyle(Color.muted)
        .lineLimit(1)
        .frame(height: 22)
    }

    private var state: String {
        let span = session.since.map { formatSpan(Date.now.timeIntervalSince($0)) }
        switch session.state {
        case .asking: return localized("asked you a question \(formatAgo(session.since))")
        case .working: return span.map { localized("working for \($0)") } ?? localized("working")
        case .idle: return span.map { localized("done for \($0)") } ?? localized("done")
        case .quiet: return localized("quiet")
        }
    }
}

/// A program no open agent belongs to.
private struct ProgramRow: View {
    let program: Program
    let stop: (Program) -> Void

    var body: some View {
        Row(title: program.name, value: formatMemory(program.memory), hint: listed([program.project, localized("Running for \(formatSpan(Date.now.timeIntervalSince(program.since)))"), program.isOnPurpose ? localized("Meant to keep running") : nil])) {
            if let app = program.processes[0].bundle { AppPicture(image: AppIcon.forApp(at: app)) } else { Symbol(name: program.canStop ? "gearshape.2" : "cylinder.split.1x2") }
        } trailing: {
            PortLinks(ports: program.ports)
            if program.canStop { RowButton(symbol: "stop.fill", label: localized("Stop \(program.name)")) { stop(program) } }
        }
    }
}

/// Ports, each of which opens in the browser.
private struct PortLinks: View {
    let ports: [Int]

    var body: some View {
        // Databases answer on these, but not to a browser.
        let closed: Set<Int> = [5432, 54322, 3306, 6379, 27017, 11211, 9092]
        ForEach(ports.prefix(2), id: \.self) { port in
            let label = Text(verbatim: ":\(port)").font(.small).monospacedDigit()
            if closed.contains(port) {
                label.foregroundStyle(Color.muted).help("Port \(String(port))")
            } else {
                Button { NSWorkspace.shared.open(URL(string: "http://localhost:\(port)")!) } label: { label.foregroundStyle(Color.ink).underline().padding(.horizontal, 2).frame(height: 24).contentShape(.rect) }
                    .buttonStyle(.plain).help("Open localhost:\(String(port)) in the browser").accessibilityLabel("Open port \(String(port)) in the browser")
            }
        }
    }
}
