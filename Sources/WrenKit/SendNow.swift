import Foundation

extension JMAPClient {
    /// Send a message now that is still held for Undo Send (`EmailSubmission/sendNow`). Throws the server's own words
    /// when it's no longer waiting ("This message is no longer waiting to send") or isn't allowed.
    public func sendNow(emailId: String, account: String) async throws {
        _ = try await call([("EmailSubmission/sendNow", ["accountId": .string(account), "emailId": .string(emailId)])])
    }
}
