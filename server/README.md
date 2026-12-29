# Books server

A small home server for Bookflow. It serves a folder of books (EPUB, FB2, PDF) to the app and to
other readers.

- **Komga-shaped REST API** (`/api/v1/books`, …) for the app
- **OPDS Progression**: Readium Locators at `/api/v1/books/{id}/progression`
- **FB2 → EPUB** conversion on the fly, so Readium-based readers can open FictionBook files
- Covers from EPUB and FB2 files, and from the first page of PDFs when Poppler is installed
- **OPDS 2.0** catalog at `/opds/v2/catalog` (HTTP Basic), with acquisition and progression links
- **OPDS 1.2** (Atom) at `/opds/v1.2/catalog`, for KOReader's catalog browser
- **KOReader sync** at `/koreader` for KOReader and Readest. Use your books-server username and
  password. When the document is a library book, its percentage also updates the app's progress.

The library folders are read only. The server keeps its database and caches in `BOOKS_DATA`.

## Build and test

No Swift on the host? Everything runs in the official Swift container:

```sh
scripts/server-swift.sh test
scripts/server-swift.sh build -c release
```

## Run

```sh
BOOKS_DATA=./data BOOKS_LIBRARIES="Books=${BOOKS_LIBRARY_DIR:-./library}" books-server add-user NAME --admin
BOOKS_DATA=./data BOOKS_LIBRARIES="Books=${BOOKS_LIBRARY_DIR:-./library}" books-server        # port 7080
```

| Variable | Default | Meaning |
|---|---|---|
| `BOOKS_DATA` | `./data` | Database and caches (writable) |
| `BOOKS_LIBRARIES` | — | `Name=/path;Other=/path` |
| `BOOKS_HOST`, `BOOKS_PORT` | `0.0.0.0`, `7080` | Where to listen |
| `BOOKS_SCAN_MINUTES` | `15` | Rescan interval; `0` scans only at start-up |

`books-server set-password NAME` changes a password and signs that user out everywhere.
`books-server scan` scans once and prints what changed.

The server implements a Komga-shaped REST API, OPDS 1.2 and 2.0 catalogs, and the KOReader sync protocol.

## Deploy

From the repository root, push the commit to an origin branch before deploying.
The host needs Git access to the repository and Docker with Compose.

Set `DEPLOY_HOST` (an SSH host) and `DEPLOY_HEALTH_URL` in the environment, or copy
[`deploy/local.env.example`](../deploy/local.env.example) to `deploy/local.env` (gitignored)
and fill it in. Environment variables override the file.

```sh
./deploy/deploy.sh --dry-run           # local preview, no SSH
./deploy/deploy.sh                     # build and deploy HEAD on DEPLOY_HOST
./deploy/deploy.sh rollback --dry-run  # check history and image over SSH
./deploy/deploy.sh rollback            # switch to the previous distinct image
```

The script builds from `$HOME/Dev/books/server` on the host and pins the image in
`/srv/books-server/compose.override.yml`. Rollback switches images only.
Each successful Compose start records the SHA in `.deploy-history` before the caller
checks `DEPLOY_HEALTH_URL`. A failed health check leaves the selected image in place.

`DEPLOY_URL` is optional and only shown in the summary. Override the other defaults with
`DEPLOY_STACK_DIR`, `DEPLOY_SERVICE`, `DEPLOY_IMAGE`, and `DEPLOY_SRC_DIR` (absolute path
of the clone on the host). Set `DEPLOY_KEEP_IMAGES` to change how many recent SHA tags to
keep (default 3). The current and previous distinct tags are always protected.

## Design notes

- Book IDs come from the library and relative path. A renamed or moved file is recognised by its
  KOReader hash and keeps its ID, so reading positions survive.
- A library folder that looks empty (an unmounted share) never removes books.
- HTTP Basic works everywhere (for OPDS readers). The app signs in once with
  `POST /api/v1/sessions` and then sends `X-Auth-Token`. A verified Basic header is cached for five
  minutes, so a grid of covers doesn't pay for bcrypt on every image.
