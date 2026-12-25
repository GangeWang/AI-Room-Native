import AIROOMCore

package struct QuotaPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    /// "5 小時" or "Limit name · 每週". The vendor's own limit name stays as it is.
    package func label(_ window: QuotaWindow) -> String {
        guard language == .english else { return window.label }
        let mark = window.label.range(of: " · ", options: .backwards)
        let duration = mark.map { String(window.label[$0.upperBound...]) } ?? window.label
        guard let match = QuotaLabel.read(duration, among: QuotaLabel.allCases) else { return window.label }
        return (mark.map { String(window.label[..<$0.upperBound]) } ?? "") + english(match.note, match.details)
    }

    private func english(_ label: QuotaLabel, _ d: [String]) -> String {
        switch label {
        case .fiveHours: "5 hours"
        case .weekly: "Weekly"
        case .weeklyModel: "Weekly \(QuotaLabel.model.details(in: d[0]) == nil ? d[0] : "model limit")"
        case .minutes: "\(d[0]) min"
        case .model: "Model"
        }
    }
}
