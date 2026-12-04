/// Timing gate for ordinary partial ACKs, not full ACKs or immediate recovery NACKs.
public enum PartialACKTiming {
    /// Requires both a 500 ms silence window and a 500 ms partial-ACK cooldown.
    /// `lastNewDataAt` advances only on first admission or verified progress;
    /// duplicates and unverified out-of-order noise must not renew the window.
    public static func isDue(now: Double, lastNewDataAt: Double, lastPartialAt: Double) -> Bool {
        guard now.isFinite, lastNewDataAt.isFinite, lastPartialAt.isFinite,
              now >= 0, lastNewDataAt >= 0, lastPartialAt >= 0,
              now >= lastNewDataAt, now >= lastPartialAt else {
            return false
        }
        return now - lastNewDataAt >= 0.5 && now - lastPartialAt >= 0.5
    }
}
