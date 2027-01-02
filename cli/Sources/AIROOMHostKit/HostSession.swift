import AIROOMCore
import Foundation

/// What the client asks for first. Nothing is opened before the versions agree.
package struct HostStart: Decodable, Sendable {
    package let `protocol`: Int
    /// The data folder. There is no default, so nothing is ever opened by accident.
    package let root: String
}

/// One client's connection to one workstation, from the greeting to the last save.
@MainActor
package final class HostSession {
    package typealias Launch = (HostStart, WorkstationOutlets) throws -> WorkstationHost
    private let output: HostOutput
    private let version: String
    private let launch: Launch
    private let studioAfterLaunch: @MainActor () -> HostStudio?
    private var studio: HostStudio?
    private let reports = HostReports()
    private let commands = HostCommands()
    // Client ids are consecutive in normal use, so one range covers the connection.
    private var received = IndexSet()
    /// Calls the client can make before `start`, such as bringing data from an older app.
    package let preparations = HostCommands()
    private let views: HostViews
    private var host: WorkstationHost?
    private var watch: HostWatch?
    private var waitingToQuit = false
    private struct QuitAnswer: Encodable { let reason: String? }

    package init(output: HostOutput, version: String, studio: @escaping @MainActor () -> HostStudio? = { nil },
                 launch: @escaping Launch) {
        self.studioAfterLaunch = studio
        self.output = output
        self.version = version
        self.launch = launch
        views = HostViews(output: output)
        output.send(HelloLine(hello: .init(version: version)))
    }

    /// False when the session is over and the program may end.
    package func receive(_ line: Data) -> Bool {
        guard let call = try? HostWire.decode(HostWire.Call.self, from: line) else {
            output.send(ErrorLine(id: nil, error: .badCall))
            return true
        }
        guard call.id >= 0, call.id < Int.max, !received.contains(call.id) else {
            output.send(ErrorLine(id: call.id, error: HostError("invalidCallID")))
            return true
        }
        // Mark before dispatch, including calls that suspend or fail.
        received.insert(call.id)
        do {
            switch call.call {
            case "start": try start(HostWire.decode(HostWire.With<HostStart>.self, from: line).with); reply(call.id, Nothing())
            case "quit":
                struct Quit: Decodable { let force: Bool }
                let force = try HostWire.decode(HostWire.With<Quit>.self, from: line).with.force
                guard !waitingToQuit else { throw HostError("busy") }
                if let reason = showBlockingQuit {
                    reply(call.id, QuitAnswer(reason: reason))
                    return true
                }
                _ = prepareToQuit()
                if let host, host.writesPending {
                    waitingToQuit = true
                    Task {
                        await host.finishPendingWrites()
                        guard self.host === host else { return }
                        // On a successful answer the client closes stdin.
                        // Keep processing other calls until the save finishes.
                        waitingToQuit = false
                        _ = answerQuit(call.id, force: force)
                    }
                    return true
                }
                return answerQuit(call.id, force: force)
            default: try carryOut(call, line)
            }
        } catch { fail(call.id, error) }
        return true
    }

    /// The client is gone without a word: keep what was typed.
    package func clientLeft() async {
        _ = prepareToQuit()
        await host?.finishPendingWrites(afterDisconnect: true)
        host = nil
    }

    private func prepareToQuit() -> QuitConfirmation.Reason? {
        host?.prepareToQuit()
    }

    /// Check again after suspension. Consent to lose unsaved edits never
    /// covers a recording or stream that may have started in the meantime.
    private var showBlockingQuit: String? {
        if host?.live.isRunning == true { return "liveActive" }
        return studio?.obs.showInProgress == true ? "obsPending" : nil
    }

    private func answerQuit(_ id: Int, force: Bool) -> Bool {
        let reason = showBlockingQuit ?? (force ? nil : host?.quitReason.map(Self.name))
        reply(id, QuitAnswer(reason: reason))
        if reason == nil { host = nil }
        return reason != nil
    }

    /// A disconnected client cannot answer a prompt. Request only the stops
    /// owned by this show and allow their acknowledgements a bounded grace period.
    package func finishAfterEOF(timeout: Duration = .seconds(8)) async {
        host?.live.stop()
        if let studio {
            studio.stage.stop()
            studio.obs.showEnded()
            let deadline = ContinuousClock.now.advanced(by: timeout)
            while (host?.live.isRunning == true || studio.obs.showInProgress),
                  ContinuousClock.now < deadline, !Task.isCancelled {
                #if os(Windows)
                // A prompt can coexist with a late STARTED or Start reply. Keep the
                // connection alive only while that could authorize a matching Stop.
                if studio.obs.stopActions != nil && !studio.obs.hasPendingStart { break }
                #else
                if studio.obs.stopActions != nil { break }
                #endif
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        await clientLeft()
    }

    private func start(_ request: HostStart) throws {
        guard request.protocol == HostWire.version else { throw HostError("protocol", "\(HostWire.version)") }
        guard host == nil else { throw HostError("alreadyStarted") }
        let host = try launch(request, reports.outlets)
        self.host = host
        studio = studioAfterLaunch()
        studio?.observe(reports) { [weak views] in views?.changed() }
        reports.other = { [weak self] report in
            guard let self, let host = self.host, let notice = HostWords(host).notice(report) else { return }
            self.say("notice", notice)
        }
        reports.notify = { [weak self] notice in
            guard let self, let host = self.host else { return }
            self.say("notify", HostWords(host).toast(notice))
        }
        watch = HostWatch(host) { [weak self] in self?.views.changed() }
        for page in pages(host) { page.add(to: views, commands) }
        struct View: Decodable { let view: String, key: String }
        commands.on("open") { [views] (with: View) in try views.open(with.view, key: with.key) }
        commands.on("close") { [views] (with: View) in views.close(with.view, key: with.key) }
    }

    /// Every page a client can open.
    private func pages(_ host: WorkstationHost) -> [any HostPage] {
        [ShellPage(host: host), AttentionPage(host: host), HomePage(host: host), QuotasPage(host: host),
         SettingsPage(host: host, reports: reports, version: version, studio: studio),
         MembersPage(host: host, reports: reports),
         DeskPage(host: host, reports: reports),
         LoungePage(host: host, reports: reports),
         SchedulesPage(host: host, reports: reports),
         RoundtablePage(host: host, reports: reports),
         ProjectsPage(host: host, reports: reports),
         CommandRoomsPage(host: host),
         LivePage(host: host, studio: studio, reports: reports)]
    }

    private func carryOut(_ call: HostWire.Call, _ line: Data) throws {
        let known = host == nil ? preparations : commands
        switch known.handler(for: call.call) {
        case nil: throw host == nil ? HostError.notStarted : HostError("unknownCall", call.call)
        case .now(let body): reply(call.id, try body(line))
        case .queued(let body):
            try body(line) { [self] result in
                do { reply(call.id, try result.get()) } catch { fail(call.id, error) }
            }
        case .later(let body):
            Task {
                do { reply(call.id, try await body(line)) } catch { fail(call.id, error) }
            }
        }
    }

    /// Something that belongs to no page.
    package func say(_ event: String, _ with: any Encodable) { output.send(EventLine(event: event, with: WireValue(with))) }

    private func reply(_ id: Int, _ value: any Encodable) { output.send(ReplyLine(id: id, ok: WireValue(value))) }

    private func fail(_ id: Int, _ error: any Error) {
        let known = error as? HostError ?? (error is DecodingError ? .badCall : HostError("failed", host.map { HostWords($0).error(error) } ?? error.localizedDescription))
        output.send(ErrorLine(id: id, error: known))
    }

    private static func name(_ reason: QuitConfirmation.Reason) -> String {
        switch reason {
        case .memoryOnly: "memoryOnly"
        case .saveFailed: "saveFailed"
        case .restoreQuestion: "restoreQuestion"
        }
    }
}

/// One page of the client: what it shows and what it can ask for.
@MainActor
protocol HostPage {
    func add(to views: HostViews, _ commands: HostCommands)
}
