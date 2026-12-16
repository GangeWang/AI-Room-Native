import Foundation

/// One show and its rehearsal controls use the same OBS and stage directors.
/// The stage stays lazy so creating a workspace does not start audio.
@MainActor
package final class LiveSession {
    package let engine: LiveShowEngine
    package let setup: LiveStageSetup

    package init(state: any SavedStateHolding, activity: ActivityState, quotas: AccountQuotas,
                 runner: any CLIRunning, workspace: URL, obs: OBSShowDirector,
                 stage: @escaping @MainActor () -> LiveStageDirector, bodyExecutable: @escaping () -> URL?,
                 bodyServices: LiveBodyServices = LiveBodyServices(), quotaNow: @escaping () -> Date = { .now },
                 report: @escaping @MainActor (LiveReport) -> Void = { _ in }) {
        engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: runner, workspace: workspace, stage: stage, broadcast: obs,
            executor: { runner.executor(for: $0) },
            quotaExhausted: { agent in QuotaSignal.blocks(quotas.quota(of: agent), now: quotaNow()) },
            activity: activity, bodyExecutable: bodyExecutable, makeHub: bodyServices.makeHub,
            makeSession: { agent, body, hub, cwd, settings in
                try bodyServices.session(for: agent, runner: runner, body: body, hub: hub, cwd: cwd, settings: settings)
            },
            report: report))
        setup = LiveStageSetup(state: state, activity: activity, stage: stage, obs: obs)
    }

    package func buildOBSScene() {
        setup.buildOBSScene(participants: engine.liveRoom?.participants ?? [])
    }
}
