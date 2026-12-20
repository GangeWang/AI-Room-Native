import Foundation

/// Keep the same prefix used by the status interpreter. A model list can be much
/// larger, so inspect complete lines and keep draining even after finding a model.
struct AccountProbeOutput {
    static let limit = 64_000
    private let isModelList: Bool
    private var buffer = Data()
    private var skippingLine = false
    private var discardedLine = false
    private var foundModel = false

    init(agent: Executor) { isModelList = agent == .antigravity }

    var retainedBytes: Int { buffer.count }

    mutating func append(_ chunk: Data) {
        guard isModelList else {
            buffer.append(chunk.prefix(Self.limit - buffer.count))
            return
        }
        guard !foundModel else { return }
        var rest = chunk[...]
        while !rest.isEmpty {
            let end = rest.firstIndex { $0 == 10 || $0 == 13 } ?? rest.endIndex
            if !skippingLine {
                if rest.distance(from: rest.startIndex, to: end) > Self.limit - buffer.count {
                    // Never interpret the tail of an oversized line as a new model.
                    skippingLine = true
                    discardedLine = true
                    buffer.removeAll(keepingCapacity: true)
                } else {
                    buffer.append(rest[..<end])
                }
            }
            guard end != rest.endIndex else { return }
            if !buffer.isEmpty && Antigravity.status(modelsOutput: buffer) == .authenticated {
                foundModel = true
                buffer.removeAll()
                return
            }
            skippingLine = false
            buffer.removeAll(keepingCapacity: true)
            rest = rest[rest.index(after: end)...]
        }
    }

    func status(exitCode: Int32) -> OfficialCLIStatus {
        guard isModelList else { return OfficialCLIProbe.interpret(exitCode: exitCode, output: buffer) }
        if foundModel || Antigravity.status(modelsOutput: buffer) == .authenticated { return .authenticated }
        return discardedLine ? .notConfirmed : .notLoggedIn
    }
}
