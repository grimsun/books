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

(yours)
