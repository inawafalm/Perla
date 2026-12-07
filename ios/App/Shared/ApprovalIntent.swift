import AppIntents

/// Allow / Deny buttons on the Live Activity. Runs in the app's process.
struct ResolveApprovalIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Claude"
    static let isDiscoverable = false

    @Parameter(title: "Mac") var macID: String
    @Parameter(title: "Approval") var approvalID: String
    @Parameter(title: "Allow") var allow: Bool

    init() {}

    init(macID: String, approvalID: String, allow: Bool) {
        self.macID = macID
        self.approvalID = approvalID
        self.allow = allow
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await ApprovalResolver.resolve(macID: macID, approvalID: approvalID, allow: allow)
        #endif
        return .result()
    }
}
