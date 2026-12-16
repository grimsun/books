import BooksServer
import Foundation
import Hummingbird
import Logging

let usage = """
Usage:
  books-server [serve]                 Run the server
  books-server add-user NAME [--admin] Create a user (password from BOOKS_PASSWORD or stdin)
  books-server set-password NAME       Change a password and sign the user out everywhere
  books-server scan                    Scan the libraries once

Settings come from the environment: BOOKS_DATA, BOOKS_LIBRARIES ("Name=/path;..."),
BOOKS_HOST, BOOKS_PORT (7080), BOOKS_SCAN_MINUTES (15), LOG_LEVEL.
"""

func readPassword() -> String {
    if let password = ProcessInfo.processInfo.environment["BOOKS_PASSWORD"], !password.isEmpty { return password }
    FileHandle.standardError.write(Data("Password: ".utf8))
    return readLine(strippingNewline: true) ?? ""
}

let arguments = Array(CommandLine.arguments.dropFirst())
let configuration = ServerConfiguration.fromEnvironment()

do {
    switch arguments.first ?? "serve" {
    case "serve":
        var logger = Logger(label: "books")
        logger.logLevel = ProcessInfo.processInfo.environment["LOG_LEVEL"].flatMap(Logger.Level.init(rawValue:)) ?? .info
        if configuration.libraries.isEmpty { logger.warning("BOOKS_LIBRARIES is empty: there is nothing to serve") }
        let app = try await BooksApplication.make(configuration: configuration, logger: logger)
        try await app.runService()
    case "add-user" where arguments.count >= 2:
        try await BooksAdmin.addUser(arguments[1], password: readPassword(), isAdmin: arguments.contains("--admin"),
                                     configuration: configuration)
        print("Created \(arguments[1])")
    case "set-password" where arguments.count == 2:
        try await BooksAdmin.setPassword(arguments[1], password: readPassword(), configuration: configuration)
        print("Changed the password for \(arguments[1])")
    case "scan":
        for line in try await BooksAdmin.scan(configuration: configuration) { print(line) }
    default:
        print(usage)
        exit(arguments.first == "help" || arguments.first == "--help" ? 0 : 2)
    }
} catch {
    FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
    exit(1)
}
