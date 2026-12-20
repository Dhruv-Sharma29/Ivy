import SwiftUI
import IvyCore

/// The Morning briefing routine in Settings › Routines: on/off, time, days, steps, Run now, its last runs, and
/// the risky calls it queued for the owner ("Waiting for your review"). Settings shows the switch and time always
/// (`.switchAndTime`) and the rest in a disclosure (`.details`).
struct RoutineSection: View {
    enum Part { case all, switchAndTime, details }

    @ObservedObject var routines: RoutineRunner
    var part: Part = .all
    let runNow: (UUID) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let routine = routines.routines.first(where: { $0.id == Routine.morningBriefingID }) {
                if part != .details { switchAndTime(routine) }
                if part != .switchAndTime { details(routine) }
            }
            if part != .switchAndTime {
                if let notice = routines.notice {
                    HStack(alignment: .top) {
                        Text(notice).font(IvyTheme.labelFont).foregroundStyle(IvyTheme.danger)
                        Button("Dismiss", action: routines.dismissNotice).font(IvyTheme.labelFont)
                    }
                }
                waitingList
            }
        }
    }

    @ViewBuilder
    private func switchAndTime(_ routine: Routine) -> some View {
        Toggle(routine.name, isOn: binding(routine, \.isEnabled))
        if routine.isEnabled {
            MinutesTimePicker(title: "At", minutes: binding(routine, \.minutes))
        }
    }

    private func details(_ routine: Routine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if routine.isEnabled {
                HStack(spacing: 4) {
                    ForEach(1...7, id: \.self) { day in
                        Toggle(Self.shortDay(day), isOn: weekday(routine, day))
                            .toggleStyle(.button)
                            .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                    }
                }
                Text("No days picked means every day.").font(IvyTheme.labelFont).foregroundStyle(.secondary)
                ForEach(RoutineStep.allCases, id: \.self) { step in
                    Toggle(step.displayName, isOn: stepBinding(routine, step))
                }
            }
            HStack {
                Button("Run Now") { Task { await runNow(routine.id) } }
                    .disabled(routines.runningID != nil)
                Text("Only reads; anything risky waits for your review below.").font(IvyTheme.labelFont).foregroundStyle(.secondary)
            }
            let recent = Array(routine.history.suffix(7).reversed())
            if !recent.isEmpty {
                Text("Last runs").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(recent) { run in
                    Text(Self.describe(run)).font(IvyTheme.labelFont).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var waitingList: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Waiting for your review").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            if routines.approvals.isEmpty {
                Text("Nothing. Routines never run risky actions; they'd wait here.").font(IvyTheme.labelFont).foregroundStyle(.secondary)
            }
            ForEach(routines.approvals) { approval in
                // Rebuilt from the tool and its arguments; the saved file holds no display text.
                let card = routines.card(for: approval)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: card?.title ?? approval.toolName).font(IvyTheme.labelFont)
                        Text(verbatim: card?.detail ?? "").font(IvyTheme.labelFont).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer()
                    Button("Review") { Task { await routines.review(approval.id) } }
                        .disabled(routines.isReviewing)
                        .help("Shows the usual approval card in the conversation")
                    Button("Dismiss") { routines.dismiss(approval.id) }
                }
                .font(IvyTheme.labelFont)
            }
        }
    }

    // MARK: - Bindings (each change is saved through the runner)

    private func binding<T>(_ routine: Routine, _ keyPath: WritableKeyPath<Routine, T>) -> Binding<T> {
        Binding(get: { routine[keyPath: keyPath] }, set: { value in
            var edited = routine
            edited[keyPath: keyPath] = value
            routines.update(edited)
        })
    }

    private func weekday(_ routine: Routine, _ day: Int) -> Binding<Bool> {
        Binding(get: { routine.weekdays.contains(day) }, set: { on in
            var edited = routine
            if on { edited.weekdays.insert(day) } else { edited.weekdays.remove(day) }
            routines.update(edited)
        })
    }

    private func stepBinding(_ routine: Routine, _ step: RoutineStep) -> Binding<Bool> {
        Binding(get: { routine.steps.contains(step) }, set: { on in
            var edited = routine
            // Kept in the fixed order, whatever order they were ticked in.
            edited.steps = RoutineStep.allCases.filter { $0 == step ? on : routine.steps.contains($0) }
            routines.update(edited)
        })
    }

    static func shortDay(_ day: Int) -> String {
        Calendar.current.veryShortWeekdaySymbols[day - 1]
    }

    /// "20 Dec 2026, 08:30 · shown · Today's calendar ok, Reminders due failed (…), Waiting for you ok"
    static func describe(_ run: RoutineRun) -> String {
        let steps = run.steps.map { result -> String in
            switch result.outcome {
            case .ok: return "\(result.step.displayName) ok"
            case .queued: return "\(result.step.displayName) queued for you"
            case .failed(let reason): return "\(result.step.displayName) failed (\(reason))"
            }
        }
        return "\(run.date.formatted(date: .abbreviated, time: .shortened)) · \(run.delivered ? "shown" : "not shown") · "
            + steps.joined(separator: ", ")
    }
}
