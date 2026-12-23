import Foundation

/// Decides whether and when a dropped port forward is started again.
struct ReconnectPolicy {
    private static let delays: [TimeInterval] = [2, 5, 10, 30, 60]
    private var attempts = 0
    /// A forward that never worked has a setup problem; retrying would only hide the error.
    private(set) var hasWorked = false

    mutating func connected() { hasWorked = true; attempts = 0 }
    /// The network came back or the Mac woke up, so earlier failures say little.
    mutating func conditionsChanged() { attempts = 0 }

    /// Seconds until the next attempt, or nil to give up. AWS ends idle sessions with exit code 0,
    /// so there a clean exit counts as a drop too.
    mutating func nextDelay(exitCode: Int32?, output: String, cleanExitIsDrop: Bool = false) -> TimeInterval? {
        guard hasWorked, exitCode != 0 || cleanExitIsDrop, !Self.needsUser(output) else { return nil }
        defer { attempts += 1 }
        return Self.delays[min(attempts, Self.delays.count - 1)]
    }

    /// Repeating these cannot succeed, and repeated logins can get an account locked.
    static func needsUser(_ output: String) -> Bool {
        ["Permission denied", "Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED",
         "Too many authentication failures", "gcloud auth login",
         "ExpiredToken", "Token has expired", "token included in the request is", "aws sso login", "AccessDenied", "Unable to locate credentials"].contains { output.localizedCaseInsensitiveContains($0) }
    }
}
