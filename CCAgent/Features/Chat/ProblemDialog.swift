import SwiftUI

extension View {
    /// What went wrong with something asked for in this chat.
    func problemDialog(_ model: ConversationModel, when shown: Bool = true) -> some View {
        alert("CC Agent", isPresented: Binding(get: { shown && model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button(L.t("好", "OK"), role: .cancel) {}
        } message: { Text(model.problem ?? "") }
    }
}
