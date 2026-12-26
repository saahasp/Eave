import EaveDomain
import SwiftUI

// Owner: unassigned in Eave 2.6 (primary agent). The expanded Countdowns module.

extension NotchModuleLayout {
    static let countdowns = NotchModuleLayout(naturalSize: CGSize(width: 420, height: 120), sizesItself: true)
}

struct NotchCountdownsModule: View {
    let controller: NotchController
    let nowPlaying: Bool

    private var model: ProductivityModel { controller.model }

    var body: some View { countdownModule(nowPlaying: nowPlaying) }

    private func countdownModule(nowPlaying: Bool) -> some View {
        let deadlines = model.state.countdowns.filter { $0.completedAt == nil }.sorted { $0.deadline < $1.deadline }
        return VStack(alignment: .leading, spacing: JSpace.xs) {
            NotchModuleHeader(title: "Countdowns", count: deadlines.isEmpty ? nil : deadlines.count) {
                NotchWorkspaceButton(controller: controller, page: .countdowns)
            }
            if deadlines.isEmpty {
                Text("No active countdowns.").font(JFont.secondary).foregroundStyle(.notchSecondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(deadlines) { deadline in
                        HStack(spacing: JSpace.s) {
                            Text(deadline.title).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary)
                                .lineLimit(1)
                            Spacer(minLength: JSpace.s)
                            Text(deadline.deadline, style: .relative)
                                .font(JFont.caption.weight(.medium).monospacedDigit()).foregroundStyle(.notchSecondary)
                        }
                        .padding(.vertical, 3).padding(.horizontal, 6)
                        .notchRow()
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: NotchPanelSizing.countdowns(rows: deadlines.count, nowPlaying: nowPlaying), initial: true) {
            _, height in controller.sizeExpandedModule(.countdowns, height: height)
        }
    }
}
