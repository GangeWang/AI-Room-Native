import Foundation

/// Outcomes for the host, separate from the saved state. Each room keeps its own report
/// type; a nil project report or progress clears what the host shows for it.
public enum WorkstationReport: Sendable {
    case loadFailed(any Error)
    /// A write failed; the language is the preference in effect when it happened.
    case saveFailed(any Error, InterfaceLanguage)
    case desk(DeskReport)
    case backup(BackupReport)
    case member(MemberReport)
    case room(RoomReport)
    case roomProgress(RoomProgress?)
    case project(ProjectReport?)
    case projectProgress(ProjectProgress?)
    case legacyProject(LegacyProjectReport)
    case live(LiveReport)
}

/// A notification and its content, as the room produced them.
public enum WorkstationNotice: Equatable, Sendable {
    case desk(DeskNotice)
    case room(RoomNotice, String)
    case project(ProjectNotice)
    case memoryProposal(MemoryProposalNotice)
    case commandRoom(CommandNotice)
}

/// Where a workstation delivers its reports and notifications.
public struct WorkstationOutlets {
    public var report: @MainActor (WorkstationReport) -> Void
    public var notify: @MainActor (WorkstationNotice) -> Void

    // Synchronous presentation effects at the existing boundaries. No UI state in Core.
    package var selectProject: @MainActor (UUID) -> Void = { _ in }
    package var beforeOpening: @MainActor (Date) -> Void = { _ in }
    package var resetEditors: @MainActor () -> Void = {}

    public init(report: @escaping @MainActor (WorkstationReport) -> Void = { _ in },
                notify: @escaping @MainActor (WorkstationNotice) -> Void = { _ in }) {
        self.report = report
        self.notify = notify
    }
}

/// Everything a workstation uses from outside the core. The runner, the live stage and the
/// broadcast are the client's to name: the production runner needs the Apple adapters, and
/// building the real stage or OBS director starts audio or opens a connection (the Mac app
/// passes its own, tests pass stand-ins). Each of the rest has the production default.
public struct WorkstationServices {
    public var runner: any CLIRunning
    public var quotaReader: any AccountQuotaReading
    /// The stage, asked for only when a show first needs it.
    public var stage: @MainActor () -> any LiveStagePerforming
    public var broadcast: any LiveBroadcasting
    /// The body helper program (`airoom-body`) beside this executable, when it is installed.
    public var bodyExecutable: () -> URL?
    public var bodyServices: LiveBodyServices
    public var deskWorkspace: DeskWorkspace?
    public var draftScheduler: (any DraftSaveScheduling)?
    public var fileAccess: (any ScopedFileAccess)?
    /// Whether an official CLI is installed and signed in; it blocks, so it runs off the main actor.
    public var accountProbe: OfficialCLIAccountChecks.Probe
    /// The clock for launch, restore and quota decisions. Schedules tick on their own.
    public var now: @MainActor () -> Date

    public init(runner: any CLIRunning, quotaReader: any AccountQuotaReading = AccountQuotaReader(),
                stage: @escaping @MainActor () -> any LiveStagePerforming, broadcast: any LiveBroadcasting,
                bodyExecutable: @escaping () -> URL? = LiveBodyServices.bundledBody,
                bodyServices: LiveBodyServices = LiveBodyServices(),
                deskWorkspace: DeskWorkspace? = nil, draftScheduler: (any DraftSaveScheduling)? = nil,
                fileAccess: (any ScopedFileAccess)? = nil,
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                now: @escaping @MainActor () -> Date = { .now }) {
        self.runner = runner
        self.quotaReader = quotaReader
        self.stage = stage
        self.broadcast = broadcast
        self.bodyExecutable = bodyExecutable
        self.bodyServices = bodyServices
        self.deskWorkspace = deskWorkspace
        self.draftScheduler = draftScheduler
        self.fileAccess = fileAccess
        // The account check reads sign-in files under `home` and finds executables through `environment`.
        accountProbe = { agent, settings in
            OfficialCLIProbe.check(agent: agent, settings: settings, environment: environment, home: home.path)
        }
        self.now = now
    }
}
