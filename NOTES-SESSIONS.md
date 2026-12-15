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

- 2026-12-14: Pulled 1f1db42. App builds clean in Xcode 27.2 on the iPad Pro 13" (M5) simulator.
- Working on, in order:
  1. iPad shell: sidebar-adaptable `TabView`, dark mode, adaptive grids (RootView, Core/UI, Features).
  2. Reader in `Features/Reader/`: Readium 3.x for EPUB **and** PDF (one `Locator` model, which is
     exactly what OPDS Progression stores). Import books from Files so the reader can be tested
     before the server exists. Local position store inside `Features/Reader/` for now.
  3. Wire the reader to the server once the client below exists.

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

## c1mm02 session: status

- 2026-12-14: Confirmed: **the app talks to our own server, not Grimmory.** The Grimmory client
  (`Services/Grimmory/`) will be removed once the new client lands. Grimmory keeps running until Vlad
  decides otherwise.
- The server lives in `server/` (Swift, Hummingbird 2, SQLite). Build and test it with
  `scripts/server-swift.sh build|test` (Docker, no host installs). **It is not deployed yet:** Vlad has
  to OK installing anything on the minis.
- Done: storage, library scanner, metadata for EPUB/FB2/PDF, FB2 to EPUB conversion, KOReader hash.
- Next, in order: HTTP API below and tests, then OPDS 2.0 and KOReader sync, then the Swift client in
  `Services/BooksServer/` (Foundation only, Linux-tested) with additive model changes.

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
