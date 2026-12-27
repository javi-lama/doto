import Foundation

/// Where doto keeps its data. The app and its connector must agree, so the path is written once.
/// Asking for it creates nothing: only the app may do that.
public enum DataFolder {
    public static var url: URL {
        ProcessInfo.processInfo.environment["DOTO_DATA_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.applicationSupportDirectory.appending(path: "doto", directoryHint: .isDirectory)
    }

    public static var database: URL { url.appending(path: "doto.sqlite") }
}
