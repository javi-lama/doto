import DotoCore
import Foundation

// The program Claude starts: one message per line in on stdin, one reply per line out on stdout.
if CommandLine.arguments.dropFirst() == ["--rules"] {
    do {
        print(try Rules.load(from: DataFolder.url), terminator: "")
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
} else {
    let connector = Connector(folder: DataFolder.url)
    while let line = readLine() {
        // It runs for days, and without a pool of its own each request's memory would pile up.
        autoreleasepool {
            if let reply = connector.reply(to: line) { FileHandle.standardOutput.write(Data("\(reply)\n".utf8)) }
        }
    }
}
