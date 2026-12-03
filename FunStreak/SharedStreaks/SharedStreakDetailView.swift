import SwiftUI

/// The shared streak's own screen. shortcut: M2b shows the card only; M2c adds the four blocks and actions.
struct SharedStreakDetailView: View {
    @EnvironmentObject private var model: AppModel
    let streakID: UUID

    var body: some View {
        ScrollView {
            if let s = model.sharedStreak(streakID) {
                SharedStreakCardView(card: TodayViewModel.sharedCard(s, model.sharedStatus(s))).padding()
            }
        }
        .background(Color("PageBackground").ignoresSafeArea())
        .navigationTitle(model.sharedStreak(streakID)?.goal.name ?? "")
    }
}
