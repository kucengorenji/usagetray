import os

nonisolated enum Log {
    static let subsystem = "com.mikelrisyad.dropsini"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let shelf = Logger(subsystem: subsystem, category: "shelf")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let shake = Logger(subsystem: subsystem, category: "shake")
    static let actions = Logger(subsystem: subsystem, category: "actions")
    static let media = Logger(subsystem: subsystem, category: "media")
}
