import Foundation
import os

/// The app's event log: names, ids and sizes. Never the dictated text, the audio or a token.
/// Read it in Console.app (subsystem `app.getmirza.keyboard`); the `id` of a dictation is
/// also the `attempt_id` the server keeps, so both records can be joined.
enum EventLog {
    private static let logger = Logger(subsystem: "app.getmirza.keyboard", category: "dictation")

    static func event(_ name: String, _ fields: String = "") {
        logger.info("\(name, privacy: .public) \(fields, privacy: .public)")
    }
}
