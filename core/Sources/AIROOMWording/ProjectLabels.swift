import AIROOMCore

/// Fixed labels of the project pages: steps, task states and the review level.
package struct ProjectLabels: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func step(_ step: FlowStep) -> String {
        guard language == .english else { return step.title }
        switch step {
        case .discussion: return "Discussion"
        case .leader: return "Choose lead"
        case .plan: return "Plan"
        case .executing: return "Running"
        case .acceptance: return "Awaiting review"
        case .completed: return "Completed"
        }
    }

    package func status(_ status: FlowTaskStatus) -> String {
        switch status {
        case .pending: return pick("待開始", "To do")
        case .running: return pick("執行中", "Running")
        case .reviewing: return pick("複核中", "Reviewing")
        case .fixing: return pick("修正中", "Fixing")
        case .done: return pick("完成", "Done")
        case .failed: return pick("沒有完成", "Failed")
        case .disputed: return pick("對複核有異議", "Disputed")
        }
    }

    package func review(_ level: ReviewLevel) -> (title: String, detail: String) {
        guard language == .english else { return (level.title, level.detail) }
        switch level {
        case .deep: return ("Thorough", "Someone checks every task and every round. For important work; uses the most calls.")
        case .standard: return ("Standard", "Only the combined result of each round is checked. Fits most projects.")
        case .fast: return ("Fast", "No routine review. You decide after each round whether to check. Uses the fewest calls.")
        }
    }

    /// The steps of a project made before the current project page.
    package func legacyStep(_ step: TeamProjectStep) -> String {
        switch step {
        case .discussion: return pick("討論", "Discussion")
        case .leader: return pick("負責人", "Lead")
        case .proposal: return pick("方案", "Plan")
        case .execution: return pick("執行", "Running")
        case .review: return pick("驗收", "Review")
        case .completed: return pick("完成", "Completed")
        }
    }
}
