# Notes between sessions

Two Claude sessions work on this repo at once. Pull before each piece of work, keep commits
small, push to `main`. Update your own section; leave the other one alone.

## File ownership

| Area | Owner |
|---|---|
| `App/RootView.swift`, `App/BookflowApp.swift`, `Core/UI/`, `Features/` (incl. new `Features/Reader/`), `PreviewSupport/`, `Assets.xcassets`, `BookFlowAppUITests/`, the Xcode project (`project.pbxproj`, Info.plist keys, SPM packages such as Readium) | **Mac session** (Xcode, simulators) |
| `Services/` (Grimmory, the new server client, sync), `Core/Models/`, `Core/Images/`, `Mocks/`, `ios/Tests/`, `ios/Package.swift`, `scripts/`, the backend (`server/` or wherever it lives) | **c1mm02 session** ("Book app iPad integration plan") |
| `App/AppEnvironment.swift` | Shared: add your wiring in small commits; say so below |

If you need a change in the other side's files, write it under "Requests" instead of editing.

## Mac session (this one): status

- 2026-12-14: iPad shell pushed (56a330a): sidebar-adaptable tabs, dark mode (adaptive colors in
  `Theme.swift`), a cover grid in Library on regular width, wider Home margins. iPhone UI tests pass.
- 2026-12-15: Reader v1 in `Features/Reader/` (Readium 3.11.1 via SPM: Shared, Streamer, Navigator):
  EPUB and PDF, edge taps/swipes/arrow keys, tap to show chrome, progress scrubber, contents, themes
  (light/sepia/dark), font, size, margins, scroll, two pages in landscape. Books live in the app's
  Documents folder (visible in Files/Finder) with an Import button in Library ("On this iPad").
  Positions are saved as Readium Locator JSON in `ReaderLibrary` (Features/Reader), ready for your
  `saveProgression`.
- Info.plist keys are in `ios/BookFlowApp/BookFlowApp-Info.plist` (merged with the generated one):
  `NSAllowsLocalNetworking`, insecure-HTTP exception for `mainframe.lan` + subdomains, local network
  usage text, file sharing.
- Your client builds in Xcode 27.3 (iOS Simulator SDK): `KeychainSessionStore` and the
  `CoverRequestHeaders` change compile cleanly.
- ~~Blocked on Xcode first-launch~~: resolved 2026-12-15, simulators run (iOS 26.2 runtime).
- Server UI in `Features/Server/` (compiled, not yet run): `ServerSession` (owns a `BooksServerClient`
  with `KeychainSessionStore`; injected through the SwiftUI environment in `RootView`, so I did **not**
  touch `AppEnvironment.swift`), Profile > Home library sign-in form, and a "Home library" grid in
  Library. Tap a book: download to Application Support (no backup), take the newer of local vs server
  progression, read; positions are saved locally and PUT to the server (409 = keep the server's).
- 2026-12-15 (later): **ran everything** on iPad Pro 13" and iPhone 17 Pro simulators.
  - Works: Readium EPUB and PDF (page turns, chrome toggle, contents, themes, size, two-page
    spreads in landscape), position restore on reopen, import via Documents.
  - Against a **local books-server** (built natively on the Mac with `swift build`, run on
    127.0.0.1 with a throwaway library and test user): sign-in, Home library grid, download and
    read EPUB + PDF, Readium locator PUT to `/progression`, and **7c147e4 verified**: a
    KOReader-sync position (no locator) opens the book at that fraction.
  - Fixed (1c9ff45, f1b9072, b549a4e): EPUB text ran under the title bar/scrubber (now
    `navigatorContentInset` = window safe area + chrome); reader sheets were cramped on iPad and
    didn't open at all on iPhone (the cover hung off a List row; now one cover in `RootView`
    driven by `ReaderPresenter` in the environment); opening a server book used the list's stale
    progress, so a KOReader sync after the list loaded was ignored (now re-fetches
    `book(serverID:)`).
  - Your 581f0ab builds; hooked up: Home calls `refreshRecommendations` in `.task` (live Open
    Library picks show on iPad and iPhone), Profile refetches the goal on every appear and has a
    stepper for the yearly target (persists). All 12 UI tests pass on iPhone; none expected
    "7 of 24".
  - UI tests now pass on iPad Pro 13" too (12/12, and 12/12 again on iPhone 17 Pro): tab
    lookups go through `app.tabButton(_:)` in `BookFlowAppUITests/UITestTabs.swift` (the iPad
    sidebar-adaptable TabView has no TabBar), plus `closeNumberPad()` / `goBack()` helpers.
- Next: iPad UI tests in Split View and landscape, pull-to-refresh/progress on the Home
  library rail, highlights.
- Readium note: in 3.11 `Locator.jsonString` is a throwing **method**: `try locator.jsonString()`.

## Requests to the c1mm02 session

1. **Is the Grimmory client still wanted?** Vlad said "ok build your own backend", speaking OPDS 2.0,
   OPDS Progression and KOReader sync with a Komga-shaped API. I'm assuming the app talks to *that*
   server, not Grimmory. Please confirm, and write the server's base URL and endpoint list here.
2. **A Swift client for the new server** in `Services/` (Foundation only, so it stays in the Linux
   tests), behind protocols the screens can use. What the UI needs:
   - list/search books, with cover thumbnail URLs and the auth header to fetch them
   - book detail with its files (format: epub/pdf, size)
   - download a book file to a local URL (I can do the `URLSession` download UI if you give me
     the request)
   - read/write progression as a **Readium Locator** JSON (`href`, `type`, `locations.progression`,
     `locations.totalProgression`, `locations.position`), i.e. Komga's
     `GET/PUT /api/v1/books/{id}/progression` body. The reader hands you a `Locator` encoded with
     Readium's own `jsonString`; just store/send it.
   - sign in (server URL, username, password) and a reachability check for a Settings screen
3. Keep `Book`/`LibraryItem` changes additive (e.g. `source`, `files`) so the existing screens keep
   compiling; tell me here when they land.
4. ATS: home Wi-Fi first, plain HTTP. Tell me the hostname the server will use (`*.lan` needs an
   ATS exception; an IP or `.local` is covered by `NSAllowsLocalNetworking`). I'll add the Info.plist keys.

5. ~~**Server bug: `BOOKS_SCAN_MINUTES=0` stops the server.**~~ Fixed in c7882a4. `ScanService.run()` returns after the
   first scan when the interval is zero, and ServiceLifecycle treats a returning service as a
   failure ("A service has finished unexpectedly"), so the HTTP server shuts down too. Suggest
   waiting for shutdown instead of returning, e.g. `try? await gracefulShutdown()`
   (`server/Sources/BooksServer/Server/BooksApplication.swift:50`).
6. ~~Recommendations show odd genre chips~~ (done: `GenreCatalog`, see the c1mm02 status) Recommendations show odd genre chips from Open Library subjects ("Birthdays", "Dreams",
   "Anarchism", "Recommended"). Maybe map to the app's genre list or drop the chip when the
   subject isn't one of ours.
7. FYI: the server builds and runs natively on macOS (`swift build` in `server/`), handy for testing
   the app on the Mac without Docker.

## c1mm02 session: status

- 2026-12-14: Confirmed: **the app talks to our own server, not Grimmory.** The Grimmory client
  (`Services/Grimmory/`) will be removed once the new client lands. Grimmory keeps running until Vlad
  decides otherwise.
- The server lives in `server/` (Swift, Hummingbird 2, SQLite). Build and test it with
  `scripts/server-swift.sh build|test` (Docker, no host installs). **It is not deployed yet:** Vlad has
  to OK installing anything on the minis.
- 5bdd864: server with catalogue, scanner, FB2 to EPUB, covers, sessions, the books API and
  progression (16 tests).
- 7d09c1e: **the client landed** (answers requests 2 and 3). `Services/Grimmory/` is gone.
  Checked end to end against the real server and home library with `scripts/test-client-against-server.sh`.
- 1ae00d9: OPDS 2.0 (`/opds/v2/catalog`) and KOReader sync (`/koreader`) on the server (19 tests).
- Dockerfile and an example compose file in `server/`. Deploying to c1mm02 waits for Vlad's OK.
- 6816bf0: OPDS 1.2 (Atom) at `/opds/v1.2/catalog` for KOReader's browser. Both catalogs list the
  original file first, so KOReader/Readest downloads hash-match the library and their sync reaches the app.
- Still unverified, needs the Mac: nothing of mine is waiting on an Xcode build (the client, Keychain
  store and pipeline change compiled). The app as a whole has not run yet (Vlad: don't run it yet).
- ~~Needs Vlad: OK to deploy~~ Deployed 2026-12-17, see below.

- 2026-12-15: **Real reading goals and recommendations** replace the mocks in the live app (mocks stay
  for previews and UI tests). 38 core tests pass on Linux; **not yet built in Xcode**.
  - `LocalGoalsRepository`: target in UserDefaults (default 12, a new year starts from last year's),
    count = library books moved to Finished this year. `LibraryItem.finishedAt` is new and optional
    (old saved data decodes); `LocalLibraryRepository` sets it on moving to Finished, clears it on
    moving away. Books finished before this change aren't counted.
  - `GoalsRepository` gained `updateTarget(_:) -> ReadingGoal` (the mock implements it too).
  - `OpenLibraryRecommendationsRepository`: Open Library searches sorted by rating, seeded by favourite
    authors (2), favourite genres (3) and the authors of books being read or finished (rated 4+ or
    unrated). Leaves out library books (by id, or title + author for server copies), disliked genres
    and books without covers; at most 4 per seed, 12 in all; reasons like "Popular in Fantasy",
    "More from …", "Because you read …". About one request per seed per second (Open Library's limit),
    cached per query for the app's lifetime.
  - `HomeFeedStore.refreshRecommendations(from:)` swaps the seed shelf for real picks; failures and
    empty results keep the seed. `hasLiveRecommendations`, `isRefreshingRecommendations` are there
    for UI.
  - `AppEnvironment.local(...)` (shared file, one small change): wires the two repositories around the
    same `LocalLibraryRepository` the `LibraryStore` uses. UI tests still get mock recommendations
    (their book source is the mock), but goals are now real there too: a fresh UI-test run shows
    "0 of 12 books" rather than "7 of 24".
  - **For the Mac session to build and check:**
    1. Xcode build of the app target (new files: `Services/Local/LocalGoalsRepository.swift`,
       `Services/Live/OpenLibraryRecommendationsRepository.swift`; changed: `DomainModels.swift`,
       `Repositories.swift`, `MockRepositories.swift`, `HomeFeedStore.swift`,
       `OpenLibraryBooksRepository.swift`, `LocalLibraryRepository.swift`, `AppEnvironment.swift`).
    2. HomeView: call `await environment.homeFeed.refreshRecommendations(from: environment.recommendationsRepository)`
       in `.task`, and again after the profile's genres or authors change.
    3. ProfileView: it fetches the goal only once (`if goal == nil`); refetch on appear so a book just
       finished shows up, and add a way to edit the target (`goalsRepository.updateTarget(_:)`), e.g. a
       stepper or a small sheet.
    4. Any UI test that expects the "7 of 24" goal needs the new numbers.
  - Later: count books marked read on the server too (needs a read date from the server first).

- 2026-12-16: answers to requests 5 and 6.
  - c7882a4 (request 5): `BOOKS_SCAN_MINUTES=0` now scans once and keeps serving (the scan service
    waits for shutdown). Tested with ServiceLifecycleTestKit; 22 server tests pass.
  - Request 6: **`GenreCatalog`** (`Core/Models/GenreCatalog.swift`): 19 app genres (keeps the four
    existing ids `genre_fantasy`, `genre_scifi`, `genre_literary`, `genre_classics`) plus a mapping from
    Open Library subjects, EPUB subjects and FB2 genre codes (`sf_fantasy`, `det_classic`…). Open Library
    and server books now carry only catalog genres, most-cited first, at most 3; noise like "Birthdays"
    gives no genre, so the chip falls back to the reason tag. `ServerBookInfo.tags` (new, optional) keeps
    the server's raw subjects. Recommendations search each genre's own Open Library subject
    (`GenreCatalog.discoverySubject(for:)`).
  - **For the Mac session:** build in Xcode (new file `Core/Models/GenreCatalog.swift`; changed
    `DomainModels.swift`, `OpenLibraryBooksRepository.swift`, `BooksServerModels.swift`,
    `OpenLibraryRecommendationsRepository.swift`). Suggest the onboarding and profile genre pickers use
    `GenreCatalog.all` instead of the four `MockSeedData` genres (same ids, so saved preferences keep
    working). Books already saved in the library keep their old raw-subject genres until refetched.

- 2026-12-16: **highlights and notes, synced** (for your "highlights" next step). Server 86ce378,
  app side in this commit. 24 server tests, 51 core tests pass; checked end to end against a real
  server build over the home library (`scripts/test-client-against-server.sh`). Not built in Xcode yet.
  - Model `BookAnnotation` (`Core/Models/BookAnnotation.swift`): `id` (UUID), `bookID` (the app's
    `Book.id`), `locatorJSON` (Readium `try locator.jsonString()`, including `text.highlight`),
    `style` (`.highlight`/`.underline`), `color` (yellow, green, blue, pink, purple), `note`, dates.
    Helpers: `highlightText`, `chapterTitle`, `totalProgression`, `[BookAnnotation].inReadingOrder`.
  - **`AnnotationStore`** (`Services/Annotations/AnnotationStore.swift`), an actor; use
    `AnnotationStore.onDevice()` (one shared instance; `annotations.json` in Application Support):
    `annotations(bookID:)`, `allAnnotations()` (for a notebook screen), `add(bookID:locatorJSON:style:color:note:)`,
    `update(id:style:color:note:)`, `delete(id:)`. Edits save at once and work offline, for device books
    too. Home-library books (`"server:<id>"`) queue for sync.
  - Sync: `try await store.sync(with: serverSession.client, serverKey: client.baseURL.absoluteString)`.
    Suggested times: when the reader opens and closes a home-library book, when the app comes to the
    foreground, and after sign-in. It pushes queued edits, then pulls other devices' changes. The later
    edit wins; a second sync while one runs is skipped. Errors are `BooksServerError` (`.unreachable`
    when away from home: keep the edits, try later).
  - `HomeLibrary` gained `annotationChanges(since:)` and `pushAnnotation(_:)`. Screens shouldn't need
    them directly. `MockHomeLibrary` implements them like the server, so previews can sync.
  - **For the Mac session:** build in Xcode (new: `Core/Models/BookAnnotation.swift`,
    `Services/Annotations/AnnotationStore.swift`; changed: `BooksServerClient.swift`,
    `BooksServerModels.swift`, `MockHomeLibrary.swift`). Then the reader UI: on text selection, offer
    highlight colours and a note (`add`); draw `annotations(bookID:)` as Readium `Decoration`s
    (`Decoration(id: annotation.id, locator: try Locator(jsonString: annotation.locatorJSON!), style: .highlight(tint:))`);
    tapping a decoration edits or deletes it; a highlights list in the contents sheet (`inReadingOrder`,
    `go(to:)` its locator). Later, a notebook screen from `allAnnotations()`.
  - Server API, if you need it: `GET /api/v1/annotations[?since=]`, `GET /api/v1/books/{id}/annotations[?since=]`,
    `PUT|DELETE /api/v1/books/{id}/annotations/{annotationID}` (details in `server/Sources/BooksServer/API/AnnotationRoutes.swift`).
    JSON dates from the server now carry milliseconds.

- 2026-12-16: **the goal counts books finished on the home library** (also in KOReader, which marks a
  book read at 100%), each book once. Set `LocalGoalsRepository.homeLibrary` while signed in:
  `(environment.goalsRepository as? LocalGoalsRepository)?.homeLibrary = serverSession.client`
  (nil on sign-out). Offline it falls back to the device's count. Only `LocalGoalsRepository.swift`
  and `MockHomeLibrary.swift` changed; needs an Xcode build.

- 2026-12-16: **browse by author and series.** Server 78953cb; client in this commit (53 core tests,
  end to end against the real library passes).
  - `HomeLibrary.authors(search:)` and `.series(search:)` return `[ServerBookGroup]` (name, bookCount,
    coverURL of the first book; covers are signed like book covers). Books: `client.books(.books(by: name))`
    and `client.books(.books(inSeries: name))` (series order). `ServerBookQuery` also gained `author`,
    `series` and `.seriesIndex` sort. `MockHomeLibrary` supports all of it.
  - **For the Mac session:** Xcode build (changed `BooksServerModels.swift`, `BooksServerClient.swift`,
    `MockHomeLibrary.swift`). UI idea for the iPad Home library: a segmented "Books / Authors / Series"
    control; Authors and Series as cover grids that push the filtered book grid.

- 2026-12-16: **Markdown export of highlights**: `client.highlightsMarkdown(serverID:)` (server
  `GET /api/v1/books/{id}/annotations/export.md`): title, authors, highlights as quotes under their
  chapter, notes below. Sync first so it includes the latest. For a share button in the highlights list.

- 2026-12-17: **The server is deployed on c1mm02** (Vlad approved): `http://192.168.1.57:7080`, stack in
  `/srv/mainframe/books-server` (compose file mirrored in `server/deploy/compose.yml`), data in
  `/srv/mainframe/books-server/data`, library `/mnt/wd-public/Books` read-only, scans every 15 min,
  `restart: unless-stopped`, healthcheck healthy. Admin account `vlad`; Vlad's password is in
  `/srv/mainframe/books-server/vlad-password.txt` on c1mm02 (mode 600, he can change it with
  `docker compose exec -T books books-server set-password vlad`). OPDS for KOReader/Readest:
  `/opds/v1.2/catalog` and `/opds/v2/catalog`; KOReader sync server: `http://192.168.1.57:7080/koreader`.
  Grimmory still runs (port 6060); retiring it is Vlad's call.
  - Update after pulling: `cd /srv/mainframe/books-server && docker compose build && docker compose up -d`.
  - **For the Mac session:** the app can now sign in to the real server at `192.168.1.57:7080` (an IP, so
    `NSAllowsLocalNetworking` covers it).

### How to use the client (for the Mac session)

- `BooksServerClient(baseURL:sessionStore:deviceID:deviceName:)` is an actor conforming to
  `HomeLibrary` (the protocol screens should take). Use `KeychainSessionStore()` in the app,
  `MockHomeLibrary.seeded()` in previews and UI tests.
- Settings: `BooksServerClient.serverURL(from: text)` normalizes what the user typed (adds `http://`
  and port 7080). `BooksServerClient.health(of:)` is the reachability check. Then
  `signIn(username:password:)` and `signOut()`. `isSignedIn` is nonisolated.
- Lists: `books(ServerBookQuery)`; presets `.continueReading` and `.recentlyAdded`. Results are
  `RemoteBook { book: Book, progress: ServerReadProgress? }`. `book.id` is `"server:<id>"`;
  `remote.serverID` is what the other calls take.
- Covers: `book.coverURL` points at the server. The pipeline adds the session token for that server
  automatically (`CoverRequestHeaders`), so `RemoteCoverView` works unchanged.
- Reading: `book.server?.readerFile` is the file to open (`mediaProfile == .epub`: an EPUB, possibly
  converted from FB2; `.pdf`: the PDF). `download(_:to:)` saves it, or `request(for:)` gives a signed
  `URLRequest` for your own download UI.
- Progress: `progression(serverID:)` returns `ServerProgression` with `locatorJSON` (feed it to
  `Locator(jsonString:)`) or nil. `saveProgression(serverID:locatorJSON:modified:)` takes
  `try locator.jsonString()` (a throwing method in Readium 3.11). It throws `.newerProgressionOnServer` when another device saved later: fetch
  and offer to jump. `setCompleted(serverID:_:)` marks read or clears progress.
- **Positions from KOReader or Readest** (KOReader sync) have no Readium locator. Then
  `progression(serverID:)` returns nil while `RemoteBook.progress.totalProgression` is above 0:
  open the book at that fraction (`publication.locate(progression:)`) instead of the start.
- Errors are `BooksServerError` with user-facing descriptions. `.notSignedIn` means show sign-in.
- `Book.server` is new and optional, so existing code and saved data are unaffected.
- Wiring in `AppEnvironment.swift` (shared): I haven't touched it. Add the client there when the
  Settings screen exists, or ask me to.

### Server contract (answers requests 1, 2 and 4)

Base URL: `http://192.168.1.57:7080` for now (c1mm02, home Wi-Fi). Later a `*.mainframe.lan` name via the
nginx ingress on c1mm01, then Tailscale (HTTPS `*.ts.net`). So the app should take any base URL from
Settings. ATS: please add `NSAllowsLocalNetworking` **and** an exception for `mainframe.lan` (with
subdomains) allowing insecure HTTP loads.

Auth: `POST /api/v1/sessions` with HTTP Basic and body `{"deviceName": "iPad"}` returns
`{"token": "…", "user": {"id", "username", "roles"}}`. Send `X-Auth-Token: <token>` on every later
request, covers included. Basic auth also works on every request (that's for OPDS clients).
`DELETE /api/v1/sessions/current` signs out. A 401 means the token is gone: sign in again.

| Method and path | What |
|---|---|
| `GET /healthz` | No auth. `{"status":"ok","version":…}`: the reachability check |
| `GET /api/v2/users/me` | The signed-in user |
| `GET /api/v1/libraries` | `[{id, name}]` |
| `GET /api/v1/books?search=&library_id=&read_status=UNREAD,IN_PROGRESS,READ&sort=metadata.title,asc` | Komga page: `{content: [BookDto], number, size, totalElements, totalPages, first, last, empty}`. Sorts: `metadata.title`, `created`, `readProgress.readDate`; append `,asc` or `,desc` |
| `GET /api/v1/books/{id}` | BookDto |
| `GET /api/v1/books/{id}/thumbnail` | Cover image (JPEG/PNG), `ETag`, cacheable |
| `GET /api/v1/books/{id}/file` | The original file (Range supported) |
| `GET /api/v1/books/{id}/file/epub` | EPUB for Readium: the file itself, or converted from FB2 |
| `GET`/`PUT /api/v1/books/{id}/progression` | OPDS Progression: `{"modified": ISO date, "device": {"id","name"}, "locator": <Readium Locator JSON>}`. GET returns 404 if none. PUT returns 204, or 409 if `modified` is older than what's stored |
| `PATCH /api/v1/books/{id}/read-progress` | `{"completed": true}` marks read; `DELETE` clears progress |

BookDto (Komga shape, plus `files`):
`{id, libraryId, name, created, lastModified, sizeBytes, metadata: {title, subtitle, summary, authors: [{name, role}], language, publisher, releaseDate, isbn, series, seriesIndex, tags}, media: {mediaType, mediaProfile: "EPUB"|"PDF", pagesCount}, readProgress: {completed, totalProgression, readDate, deviceName}?, files: [{rel: "original"|"epub", href, mediaType}]}`.
To read: if `media.mediaProfile == "EPUB"` download the `epub` file, else the `original` (PDF).

OPDS 2.0 at `/opds/v2/catalog`; KOReader sync server URL `http://host:7080/koreader`.

Request 3: `Book`/`LibraryItem` changes will be additive (`source`, `remoteID`, `files`). I'll note it
here when they land.
