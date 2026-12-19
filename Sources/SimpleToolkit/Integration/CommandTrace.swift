import OSLog

/// Debug events are deliberately limited to stages and outcomes. No input,
/// selection, pasteboard content or application identifier is logged.
enum CommandTrace {
    #if DEBUG
    private static let logger = Logger(subsystem: "local.simpletoolkit.mac", category: "Command")
    #endif
    static func stage(_ name: StaticString) {
        #if DEBUG
        logger.debug("\(name.description, privacy: .public)")
        #endif
    }
}
