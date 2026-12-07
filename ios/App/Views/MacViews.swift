import PerlaKit
import SwiftUI

/// Pending approvals from every paired Mac, each bound to its own Mac.
struct AllApprovalsList: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        ForEach(fleet.allApprovals, id: \.approval.id) { item in
            ApprovalCard(approval: item.approval, showsSession: true, showsMac: fleet.macs.count > 1)
                .environment(item.mac)
        }
    }
}
