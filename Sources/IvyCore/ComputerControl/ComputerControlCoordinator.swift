import Foundation
import CoreGraphics

/// Result of running the sequential computer control loop.
public enum ComputerControlRunResult: Equatable, Sendable {
    case succeeded(summary: String)
    case paused(TaskPause)
    case failed(reason: String)
    case cancelled
}

/// Why a proposed desktop scope can't be put to the user for approval.
public struct ScopePinError: Error, Equatable, Sendable {
    public let reason: String
}

/// Coordinates the sequential observe-decide-execute adaptive computer control loop.
///
/// Ensures:
/// 1. Exactly one action per decision.
/// 2. Invalid or unknown model outputs cannot execute.
/// 3. Fresh observed state follows each executed action.
/// 4. Budgets and all primitive calls are strictly tracked through the dispatcher.
@MainActor
public final class ComputerControlCoordinator: ObservableObject {
    public let session: ComputerControlSession
    public let decisionProvider: ComputerDecisionProviding
    public let dispatcher: ToolDispatcher
    public let observationProvider: any DesktopObservationProviding
    public weak var feedbackController: (any ComputerControlFeedbackManaging)?
    public let driver: (any ComputerInputDriving)?
    /// Pins proposed scopes to one bundle id before the user approves them.
    public let apps: any RunningApplicationsProviding
    /// How long an app Ivy opened may take to show a window, and how often Ivy looks. Shortened in tests.
    var appLaunchWait: TimeInterval = 5
    var appLaunchPoll: Duration = .milliseconds(500)

    public private(set) var isCancelled: Bool = false
    public private(set) var history: [ComputerActionHistoryItem] = []
    public private(set) var lastObservation: DesktopObservation?

    public init(
        session: ComputerControlSession,
        decisionProvider: ComputerDecisionProviding,
        dispatcher: ToolDispatcher,
        observationProvider: any DesktopObservationProviding,
        feedbackController: (any ComputerControlFeedbackManaging)? = nil,
        driver: (any ComputerInputDriving)? = nil,
        apps: any RunningApplicationsProviding
    ) {
        self.session = session
        self.decisionProvider = decisionProvider
        self.dispatcher = dispatcher
        self.observationProvider = observationProvider
        self.feedbackController = feedbackController
        self.driver = driver
        self.apps = apps
    }

    /// The scope the user will be asked to approve: its identifier (a bundle id, or an app name taken from the front
    /// window) pinned to exactly one bundle id, which is never re-resolved afterwards.
    public func pin(_ scope: ComputerControlScope) async -> Result<ComputerControlScope, ScopePinError> {
        let identifier = scope.bundleIdentifier
        switch await apps.resolveBundleIdentifier(identifier) {
        case .bundle(let bundleID):
            let pinned = ComputerControlScope(bundleIdentifier: bundleID, windowTitle: scope.windowTitle,
                                              windowID: scope.windowID, displayID: scope.displayID)
            guard pinned.isPermittedApp else {
                return .failure(ScopePinError(reason: "Control of '\(bundleID)' is prohibited for security."))
            }
            return .success(pinned)
        case .unknown:
            return .failure(ScopePinError(reason: "I couldn't find an app called '\(identifier)'. Open it, or name it by its bundle id."))
        case .background(let bundleID):
            return .failure(ScopePinError(reason:
                "'\(bundleID)' runs in the menu bar or the background, so Ivy can't bring it to the front to control it."))
        case .ambiguous(let bundleIDs):
            return .failure(ScopePinError(reason: 
                "More than one app is called '\(identifier)' (\(bundleIDs.joined(separator: ", "))). Name the one you mean by its bundle id."))
        }
    }

    /// Starts a session for a scope the user has just approved, clearing the previous run's state.
    /// Fails without activating anything if the scope is prohibited or not authorized.
    public func begin(goal: String, scope: ComputerControlScope) -> Result<ObservationToken, ComputerControlSessionError> {
        isCancelled = false
        history = []
        lastObservation = nil
        return session.start(goal: goal, scope: scope)
    }

    /// Stops the active loop and invalidates session tokens.
    public func cancel() {
        isCancelled = true
        session.stop(reason: "Execution stopped by user")
        feedbackController?.clearTarget()
        feedbackController?.stop()
        if let driver {
            Task {
                await driver.releaseAllHeldInputs()
            }
        }
    }

    /// Pauses the active loop without losing completed history.
    public func pause(reason: ComputerControlPauseReason = .userRequested) {
        session.pause(reason: reason)
        feedbackController?.pause(reason: reason)
    }

    /// Resumes the session.
    public func resume() -> Bool {
        let res = session.resume()
        if case .success = res {
            feedbackController?.resume()
            return true
        }
        return false
    }

    /// Denied or revoked Accessibility pauses visibly: nothing is observed or sent until the user turns it on
    /// and chooses Retry. The dispatcher has already asked macOS, which shows its own prompt the first time.
    /// An app that was just opened may not be running or have a window yet.
    static func isStillLaunching(_ error: Error) -> Bool {
        switch error as? DesktopObservationError {
        case .windowNotFound, .applicationNotRunning: true
        default: false
        }
    }

    private func permissionDenied() -> ComputerControlRunResult {
        session.pause(reason: .permissionRevoked)
        feedbackController?.pause(reason: .permissionRevoked)
        return .paused(.permission(.accessibility))
    }

    /// Why the loop must stop now, if it must. Stop or a cancelled task ends it; a pause from outside the loop
    /// (physical takeover, the panel's Pause) leaves the task paused and resumable, never cancelled.
    private func interruption(_ isTaskCancelled: () -> Bool, stepID: String) -> ComputerControlRunResult? {
        if isCancelled || isTaskCancelled() { return .cancelled }
        switch session.state {
        case .active:
            return nil
        case .paused(_, _, let reason):
            return .paused(.stepFailed(stepID: stepID, reason: "Paused: \(reason.rawValue). Choose Retry to continue."))
        case .idle, .requested, .completed, .cancelled, .failed:
            return .cancelled
        }
    }

    /// Runs the sequential observe -> decide -> execute loop for the given goal and scope.
    public func runLoop(
        runID: UUID,
        goal: String,
        scope: ComputerControlScope,
        budget: TaskBudget,
        startTime: Date = Date(),
        existingStepCount: Int = 0,
        existingToolCalls: Int = 0,
        onStepCreated: (TaskStep) -> Void,
        onStepUpdated: (TaskStep) -> Void,
        onToolCallDispatched: () -> Void,
        isTaskCancelled: () -> Bool
    ) async -> ComputerControlRunResult {
        guard !isCancelled && !isTaskCancelled() && session.state.isActive else {
            return .cancelled
        }
        var stepCount = existingStepCount
        var totalToolCalls = existingToolCalls
        /// When Ivy opened the scoped app itself; it waits up to `appLaunchWait` for its window.
        var openedAppAt: Date?

        // Available primitive tools for the model
        let availableTools = dispatcher.registry.allTools
            .filter { ComputerDecisionValidator.allowedTools.contains($0.name) }
            .map(\.declaration)

        feedbackController?.updateStatus("Starting desktop session for \(scope.bundleIdentifier)...")

        while true {
            if let interrupted = interruption(isTaskCancelled, stepID: "\(stepCount)") {
                return interrupted
            }
            // Check budget constraints
            if stepCount >= budget.maxSteps {
                session.pause(reason: .budgetExhausted)
                feedbackController?.pause(reason: .budgetExhausted)
                return .paused(.budget("Action step limit of \(budget.maxSteps) steps reached."))
            }

            if totalToolCalls >= budget.maxToolCalls {
                session.pause(reason: .budgetExhausted)
                feedbackController?.pause(reason: .budgetExhausted)
                return .paused(.budget("Dispatched tool call limit of \(budget.maxToolCalls) calls reached."))
            }

            let elapsed = Date().timeIntervalSince(startTime)
            if elapsed >= budget.maxDuration {
                session.pause(reason: .budgetExhausted)
                feedbackController?.pause(reason: .budgetExhausted)
                return .paused(.budget("Task duration limit of \(Int(budget.maxDuration / 60)) minutes reached."))
            }

            // 1. Observe state: dispatch ui_observe through dispatcher so it counts against budget & safety
            feedbackController?.updateStatus("Observing \(scope.bundleIdentifier)...")
            let obsCall = FunctionCall(
                name: "ui_observe",
                args: ["bundle_id": AnyCodable(scope.bundleIdentifier)],
                id: "obs-\(runID.uuidString.prefix(6))-\(stepCount)"
            )
            onToolCallDispatched()
            totalToolCalls += 1
            let obsResponse = await dispatcher.dispatch(obsCall)

            if let interrupted = interruption(isTaskCancelled, stepID: "\(stepCount)") {
                return interrupted
            }

            if obsResponse.isCancelled || obsResponse.isSafetyRejection {
                return .cancelled
            }
            if obsResponse.isPermissionDenied {
                return permissionDenied()
            }

            // Capture actual structured observation
            let observation: DesktopObservation
            do {
                observation = try await observationProvider.observe(session: session, scope: scope)
                lastObservation = observation
            } catch {
                if isCancelled || isTaskCancelled() || !session.state.isActive {
                    return .cancelled
                }
                // The scoped app isn't open: open it once (open_app runs without asking, through the same dispatcher
                // and budget), then give it a moment to show its window.
                if case DesktopObservationError.applicationNotRunning(let name) = error, openedAppAt == nil {
                    openedAppAt = Date()
                    feedbackController?.updateStatus("Opening \(name)...")
                    onToolCallDispatched()
                    totalToolCalls += 1
                    let opened = await dispatcher.dispatch(FunctionCall(
                        name: "open_app", args: ["name": AnyCodable(name)], id: "open-\(runID.uuidString.prefix(6))"))
                    if let interrupted = interruption(isTaskCancelled, stepID: "\(stepCount)") { return interrupted }
                    if opened.isCancelled || opened.isSafetyRejection { return .cancelled }
                    try? await Task.sleep(for: appLaunchPoll)
                    continue
                }
                if let openedAppAt, Date().timeIntervalSince(openedAppAt) < appLaunchWait, Self.isStillLaunching(error) {
                    try? await Task.sleep(for: appLaunchPoll)
                    continue
                }
                let reason: ComputerControlPauseReason
                switch error as? DesktopObservationError {
                case .accessibilityPermissionDenied: return permissionDenied()
                case .applicationNotRunning: reason = .appNotOpen
                default: reason = .observationFailed
                }
                session.pause(reason: reason)
                feedbackController?.pause(reason: reason)
                return .paused(.stepFailed(stepID: "\(stepCount)", reason: error.localizedDescription))
            }

            // 2. Decide next action: one action per decision
            feedbackController?.updateStatus("Deciding next action for \(scope.bundleIdentifier)... (Step \(stepCount + 1)/\(budget.maxSteps))")
            let decision: ComputerDecision
            do {
                decision = try await decisionProvider.decideNextAction(
                    goal: goal,
                    scope: scope,
                    observation: observation,
                    history: history,
                    availableTools: availableTools
                )
            } catch {
                if isCancelled || isTaskCancelled() || !session.state.isActive {
                    return .cancelled
                }
                // Invalid or unknown output cannot execute; a refused request (bad schema, quota) lands here too.
                session.pause(reason: .decisionFailed)
                feedbackController?.pause(reason: .decisionFailed)
                return .paused(.stepFailed(stepID: "\(stepCount)", reason: "Model decision invalid or rejected: \(error.localizedDescription)"))
            }

            if let interrupted = interruption(isTaskCancelled, stepID: "\(stepCount)") {
                return interrupted
            }

            // 3. Process decision
            switch decision {
            case .finish(let summary):
                session.complete(summary: summary)
                feedbackController?.clearTarget()
                feedbackController?.updateStatus("Goal accomplished: \(summary)")
                return .succeeded(summary: summary)

            case .ask(let reason):
                session.pause(reason: .userRequested)
                feedbackController?.pause(reason: .userRequested)
                return .paused(.stepFailed(stepID: "\(stepCount)", reason: "Ivy needs input: \(reason)"))

            case .abort(let reason):
                session.stop(reason: reason)
                feedbackController?.stop()
                return .failed(reason: "Desktop task aborted: \(reason)")

            case .action(let call, let explanation):
                if totalToolCalls >= budget.maxToolCalls {
                    session.pause(reason: .budgetExhausted)
                    feedbackController?.pause(reason: .budgetExhausted)
                    return .paused(.budget("Dispatched tool call limit of \(budget.maxToolCalls) calls reached."))
                }
                stepCount += 1
                let stepID = "\(stepCount)"
                let targetDesc = call.args["element_id"]?.stringValue ?? (call.args["x"] != nil ? "(\(call.args["x"]?.doubleValue ?? 0), \(call.args["y"]?.doubleValue ?? 0))" : "")
                let title = explanation ?? "\(call.name) \(targetDesc)".trimmingCharacters(in: .whitespaces)

                // Highlight target element if present in current observation
                if let elementID = call.args["element_id"]?.stringValue,
                   let element = observation.elements.first(where: { $0.id == elementID }) {
                    feedbackController?.updateTarget(
                        element: element,
                        point: CGPoint(x: element.frame.midX, y: element.frame.midY)
                    )
                } else if let x = call.args["x"]?.doubleValue, let y = call.args["y"]?.doubleValue {
                    feedbackController?.updateTarget(element: nil, point: CGPoint(x: x, y: y))
                }

                feedbackController?.updateStatus("\(title)... (Step \(stepCount)/\(budget.maxSteps))")

                var taskStep = TaskStep(
                    id: stepID,
                    title: title,
                    tool: call.name,
                    arguments: call.args
                )
                taskStep.status = .running
                onStepCreated(taskStep)

                // The card is shown against this observation; after approval the tool re-observes and compares.
                var approvalBasis = observation

                // The model chose this element from an earlier observation (and time passed while it decided):
                // re-resolve it in a fresh one, and never act on a target that moved, vanished or changed app.
                if let elementID = call.args["element_id"]?.stringValue {
                    let reason: String
                    do {
                        let fresh = try await observationProvider.observe(session: session, scope: scope)
                        switch ComputerActionVerifier.verifyTargetFreshness(elementID: elementID, original: observation, fresh: fresh) {
                        case .success:
                            approvalBasis = fresh
                            reason = ""
                        case .failure(.targetInvalidated(let why)):
                            reason = why
                        case .failure(let other):
                            reason = "Target '\(elementID)' could not be confirmed: \(other.localizedDescription)"
                        }
                    } catch {
                        reason = "Couldn't re-check the target: \(error.localizedDescription)"
                    }
                    if let interrupted = interruption(isTaskCancelled, stepID: stepID) {
                        taskStep.status = .cancelled
                        onStepUpdated(taskStep)
                        return interrupted
                    }
                    if !reason.isEmpty {
                        session.pause(reason: .staleTarget)
                        feedbackController?.pause(reason: .staleTarget)
                        taskStep.status = .failed("Target changed before acting: \(reason)")
                        onStepUpdated(taskStep)
                        return .paused(.stepFailed(stepID: stepID, reason: reason))
                    }
                }

                // Cross-application scope review check
                if let targetApp = call.args["bundle_id"]?.stringValue,
                   targetApp != scope.bundleIdentifier {
                    let newScope = ComputerControlScope(bundleIdentifier: targetApp, isAuthorized: false)
                    guard newScope.isPermittedApp else {
                        session.pause(reason: .permissionRevoked)
                        feedbackController?.pause(reason: .permissionRevoked)
                        taskStep.status = .failed("Targeting prohibited application '\(targetApp)'.")
                        onStepUpdated(taskStep)
                        return .paused(.stepFailed(stepID: stepID, reason: "Targeting prohibited application '\(targetApp)'."))
                    }

                    session.pause(reason: .scopeReviewRequired)
                    feedbackController?.pause(reason: .scopeReviewRequired)
                    let reason = "Targeting new application '\(targetApp)' requires explicit scope authorization."
                    taskStep.status = .failed(reason)
                    onStepUpdated(taskStep)
                    return .paused(.stepFailed(stepID: stepID, reason: reason))
                }

                var finalArgs = call.args

                // Translate pixel coordinates. Whether the window moved since is checked by the tool after approval,
                // against a fresh observation.
                if let visual = observation.visualMetadata {
                    if let px = call.args["pixel_x"]?.doubleValue,
                       let py = call.args["pixel_y"]?.doubleValue {
                        do {
                            let globalPt = try visual.transform.pixelToGlobalPoint(pixelPoint: CGPoint(x: px, y: py))
                            finalArgs["x"] = AnyCodable(globalPt.x)
                            finalArgs["y"] = AnyCodable(globalPt.y)
                            feedbackController?.updateTarget(element: nil, point: globalPt)
                        } catch {
                            session.pause(reason: .staleTarget)
                            feedbackController?.pause(reason: .staleTarget)
                            let reason = error.localizedDescription
                            taskStep.status = .failed("Visual coordinate transform failed: \(reason)")
                            onStepUpdated(taskStep)
                            return .paused(.stepFailed(stepID: stepID, reason: reason))
                        }
                    }
                }

                // The tool takes this call's basis after approval; the id is Ivy's, never the model's.
                let callID = "act-\(runID.uuidString.prefix(6))-\(stepID)"
                finalArgs[InputPreflight.approvalIDKey] = AnyCodable(callID)
                session.setApprovalBasis(approvalBasis, for: callID)
                // Routine input in the app approved for this task runs without a card; everything else asks.
                let target = call.args["element_id"]?.stringValue.flatMap { id in approvalBasis.elements.first { $0.id == id } }
                if DesktopTaskAllowance.isRoutine(tool: call.name, arguments: finalArgs, target: target) {
                    session.markRoutine(callID, app: await apps.displayName(scope.bundleIdentifier))
                }
                let actionCall = FunctionCall(name: call.name, args: finalArgs, id: callID)

                onToolCallDispatched()
                totalToolCalls += 1

                // Dispatch primitive through ToolDispatcher & SafetyGate
                let response = await dispatcher.dispatch(actionCall)
                _ = session.takeApprovalBasis(for: callID) // a declined or failed call leaves nothing behind

                guard !isCancelled && !isTaskCancelled() else {
                    taskStep.status = .cancelled
                    onStepUpdated(taskStep)
                    return .cancelled
                }

                let outputText = response.resultMessage ?? response.errorMessage ?? ""
                taskStep.output = TaskStep.clip(outputText)

                if response.isPermissionDenied {
                    taskStep.status = .failed("Accessibility access is off for Ivy. Nothing was clicked or typed.")
                    onStepUpdated(taskStep)
                    return permissionDenied()
                }

                // The panel's Pause (or a takeover) while the card waited denies the card: report that pause, not a decline.
                if response.isCancelled || response.isSafetyRejection, case .paused(_, _, let reason) = session.state {
                    let why = "Paused: \(reason.rawValue). Choose Retry to continue."
                    taskStep.status = .failed(why)
                    onStepUpdated(taskStep)
                    feedbackController?.pause(reason: reason)
                    return .paused(.stepFailed(stepID: stepID, reason: why))
                }

                if response.isCancelled || response.isSafetyRejection {
                    taskStep.status = .failed("Action declined by user.")
                    onStepUpdated(taskStep)
                    session.pause(reason: .userRequested)
                    feedbackController?.pause(reason: .userRequested)
                    return .paused(.stepFailed(stepID: stepID, reason: "You declined this step."))
                }

                if response.isSuccess {
                    if let kind = ComputerControlActionKind(rawValue: call.name) {
                        feedbackController?.didSendInput(kind)
                    }
                    // Result verification: observe post-action state
                    var postObs: DesktopObservation? = nil
                    do {
                        postObs = try await observationProvider.observe(session: session, scope: scope)
                        lastObservation = postObs
                    } catch {
                        // Observation failed or timed out
                    }

                    let targetElement = call.args["element_id"]?.stringValue.flatMap { id in
                        observation.elements.first(where: { $0.id == id })
                    }
                    let actionKind = ComputerControlActionKind(rawValue: call.name) ?? .click
                    let actionObj = ComputerControlAction(
                        kind: actionKind,
                        target: call.args["element_id"]?.stringValue.map { .elementID($0) },
                        text: call.args["text"]?.stringValue
                    )

                    var verificationNote = ""
                    if let postObs {
                        let outcome = ComputerActionVerifier.verifyActionOutcome(
                            action: actionObj,
                            targetElement: targetElement,
                            preObservation: observation,
                            postObservation: postObs
                        )
                        switch outcome {
                        case .verified(let explanation):
                            taskStep.status = .succeeded
                            verificationNote = " [Verified: \(explanation)]"
                        case .unchanged(let explanation):
                            taskStep.status = .failed("No UI state change observed: \(explanation)")
                            verificationNote = " [Unchanged: \(explanation)]"
                        case .uncertain(let explanation):
                            taskStep.status = .succeeded
                            verificationNote = " [Uncertain: \(explanation)]"
                        case .targetInvalidated(let reason):
                            taskStep.status = .failed("Target invalidated: \(reason)")
                            session.pause(reason: .staleTarget)
                            feedbackController?.pause(reason: .staleTarget)
                            onStepUpdated(taskStep)
                            return .paused(.stepFailed(stepID: stepID, reason: reason))
                        }
                    } else {
                        taskStep.status = .succeeded
                    }

                    taskStep.output = (taskStep.output ?? "") + verificationNote
                    onStepUpdated(taskStep)
                    history.append(ComputerActionHistoryItem(
                        stepNumber: stepCount,
                        toolName: call.name,
                        summary: title,
                        result: (response.resultMessage ?? "OK") + verificationNote,
                        succeeded: taskStep.status == .succeeded
                    ))
                } else {
                    let errMsg = response.errorMessage ?? "Action failed"
                    taskStep.status = .failed(errMsg)
                    onStepUpdated(taskStep)
                    // The tool refused after approval and paused the session (target changed, app not in front):
                    // show that on the panel and keep its specific reason for the paused card.
                    if case .paused(_, _, let reason) = session.state {
                        feedbackController?.pause(reason: reason)
                        return .paused(.stepFailed(stepID: stepID, reason: errMsg))
                    }
                    history.append(ComputerActionHistoryItem(
                        stepNumber: stepCount,
                        toolName: call.name,
                        summary: title,
                        result: errMsg,
                        succeeded: false
                    ))
                }
            }
        }

    }
}
