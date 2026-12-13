import AIROOMCore

extension LoungeStore: StoppableWork {
    var isRunning: Bool { roomRunning }
    func stop() { stopRoom() }
}

extension RoundtableStore: StoppableWork {
    var isRunning: Bool { roundtableRunning }
    func stop() { stopRoundtable() }
}

extension LegacyProjectStore: StoppableWork {
    var isRunning: Bool { projectBusy }
    func stop() { stopProject() }
}

extension ProjectFlowStore: StoppableWork {
    var isRunning: Bool { flowRunning }
    func stop() { stopFlow() }
}

extension LiveStore: StoppableWork {
    var isRunning: Bool { liveActive }
    func stop() { stopLiveShow() }
}
