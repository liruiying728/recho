import SwiftUI

/// Compact truthful checks. No tutorial repeat. Missing items get one instruction and real Fix actions.
struct OnboardingReadyStep: View {
    @ObservedObject var model: AppModel
    let goTo: (OnboardingStep) -> Void

    init(model: AppModel, goTo: @escaping (OnboardingStep) -> Void) {
        self.model = model
        self.goTo = goTo
    }

    var body: some View {
        let ready = model.missingRequirements.isEmpty
        VStack(alignment: .leading, spacing: 24) {
            OnboardingHeader(title: ready ? "Ready to dictate" : "Almost ready",
                             summary: ready
                                 ? "Start recording from the Recho menu bar icon."
                                 : "Fix the items marked missing, or finish later in Settings.")
            SettingsGroup {
                ReadinessList(model: model) { fix in
                    switch fix {
                    case .connection: goTo(.welcome)
                    case .permissions: goTo(.permissions)
                    }
                }
            }
        }
    }
}
