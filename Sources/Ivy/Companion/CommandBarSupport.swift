import SwiftUI

/// The command bar's prompt shortcuts. Home used them too; slice 5 (Summon) replaces the command bar.
enum HomeShortcut: String, CaseIterable, Identifiable {
    case browse = "Research", summarize = "Summarize"
    case write = "Write", files = "Files", explain = "Explain", plan = "Plan a task"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .browse: "globe"
        case .summarize: "doc.text"
        case .write: "pencil"
        case .files: "folder"
        case .explain: "lightbulb"
        case .plan: "checklist"
        }
    }
    var detail: String {
        switch self {
        case .browse: "Research a question"
        case .summarize: "Make the key points clear"
        case .write: "Emails, docs, ideas"
        case .files: "Find and organize"
        case .explain: "Untangle something tricky"
        case .plan: "Turn an idea into steps"
        }
    }
    var prompt: String {
        switch self {
        case .browse: "Research this question: "
        case .summarize: "Summarize this: "
        case .write: "Help me write: "
        case .files: "Help me find and organize these files: "
        case .explain: "Explain this to me: "
        case .plan: "/agent "
        }
    }
}

struct IvyNavigationButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}
