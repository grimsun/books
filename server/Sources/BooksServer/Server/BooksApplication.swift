import Foundation
import Hummingbird
import Logging
import ServiceLifecycle

/// Builds the server: storage, libraries, routes and the periodic scanner.
public enum BooksApplication {
    public static func make(configuration: ServerConfiguration, logger: Logger = Logger(label: "books")) async throws -> some ApplicationProtocol {
        let (router, services) = try await makeRouter(configuration: configuration, logger: logger)
        return Application(
            router: router,
            configuration: .init(address: .hostname(configuration.host, port: configuration.port), serverName: "books"),
            services: [ScanService(store: services.store, scanner: services.scanner, interval: configuration.scanInterval, logger: logger)],
            logger: logger)
    }

    static func makeRouter(configuration: ServerConfiguration, logger: Logger) async throws -> (Router<BooksContext>, ServerServices) {
        try FileManager.default.createDirectory(at: configuration.dataDirectory, withIntermediateDirectories: true)
        let store = try LibraryStore(path: configuration.databasePath)
        for folder in configuration.libraries {
            let root = URL(fileURLWithPath: folder.path).standardizedFileURL
            try await store.upsertLibrary(Library(id: LibraryScanner.stableID(library: "library", path: root.path),
                                                  name: folder.name, root: root))
        }
        var scanner = LibraryScanner(store: store)
        scanner.logger = logger
        let services = ServerServices(
            store: store, authenticator: Authenticator(store: store),
            assets: try BookAssets(coverDirectory: configuration.coverCache, epubDirectory: configuration.epubCache),
            scanner: scanner)
        let router = Router(context: BooksContext.self)
        router.add(middleware: LogRequestsMiddleware(.debug))
        APIRoutes.add(to: router, services: services)
        OPDSRoutes.add(to: router, services: services)
        OPDS1Routes.add(to: router, services: services)
        KOReaderRoutes.add(to: router, services: services)
        AnnotationRoutes.add(to: router, services: services)
        return (router, services)
    }
}

/// Scans every library at start-up and then every `interval`, until the server shuts down.
struct ScanService: Service {
    let store: LibraryStore
    let scanner: LibraryScanner
    let interval: Duration
    let logger: Logger

    func run() async throws {
        await scanAll()
        guard interval > .zero else {
            // A service that returns early is a failure to ServiceLifecycle and would stop the HTTP server.
            try? await gracefulShutdown()
            return
        }
        while !Task.isShuttingDownGracefully {
            do {
                try await cancelWhenGracefulShutdown { try await Task.sleep(for: interval) }
            } catch {
                return
            }
            await scanAll()
        }
    }

    private func scanAll() async {
        for library in (try? await store.libraries()) ?? [] {
            do {
                let report = try await scanner.scan(library)
                logger.info("Scanned \(library.name): \(report.added) added, \(report.updated) updated, \(report.moved) moved, \(report.removed) removed, \(report.failed.count) failed")
            } catch {
                logger.error("Scan of \(library.name) failed: \(error)")
            }
        }
    }
}
