#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)

# Read deploy/local.env first, then restore anything set in the environment.
if [[ -f $root/deploy/local.env ]]; then
    overrides=()
    for name in DEPLOY_HOST DEPLOY_STACK_DIR DEPLOY_SERVICE DEPLOY_IMAGE DEPLOY_URL \
        DEPLOY_HEALTH_URL DEPLOY_KEEP_IMAGES DEPLOY_SRC_DIR; do
        if [[ -n ${!name+set} ]]; then overrides+=("$name=${!name}"); fi
    done
    # shellcheck source=/dev/null
    source "$root/deploy/local.env"
    # The + form keeps an empty array safe under set -u in the macOS bash 3.2.
    for pair in ${overrides[@]+"${overrides[@]}"}; do
        printf -v "${pair%%=*}" '%s' "${pair#*=}"
    done
fi

host=${DEPLOY_HOST:-}
stack=${DEPLOY_STACK_DIR:-/srv/books-server}
service=${DEPLOY_SERVICE:-books}
image=${DEPLOY_IMAGE:-books-server}
url=${DEPLOY_URL:-}
health=${DEPLOY_HEALTH_URL:-}
keep=${DEPLOY_KEEP_IMAGES:-3}
src=${DEPLOY_SRC_DIR:-} # Path on the host. Empty means $HOME/Dev/books there.

action=deploy
dry_run=false
if [[ ${1:-} == rollback ]]; then action=rollback; shift; fi
if [[ ${1:-} == --dry-run ]]; then dry_run=true; shift; fi
if (( $# )); then
    echo "Usage: $0 [rollback] [--dry-run]" >&2
    exit 2
fi
if ! [[ $keep =~ ^[0-9]+$ && $service =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ &&
        $image =~ ^[a-zA-Z0-9][a-zA-Z0-9_./:-]*$ && $stack == /* &&
        ( -z $src || $src == /* ) ]]; then
    echo "Invalid image, service, absolute stack or source path, or image retention count" >&2
    exit 2
fi
if [[ -z $host ]]; then
    echo "DEPLOY_HOST is not set. Set it in the environment or in deploy/local.env (see deploy/local.env.example)." >&2
    exit 2
fi
if [[ -z $health ]] && ! $dry_run; then
    echo "DEPLOY_HEALTH_URL is not set. Set it in the environment or in deploy/local.env (see deploy/local.env.example)." >&2
    exit 2
fi

target_sha=
target_full=
printf '%s books-server on %s\nStack: %s\nHealth: %s\n' "$action" "$host" "$stack" "${health:-DEPLOY_HEALTH_URL is unset}"
if [[ $action == deploy ]]; then
    cd "$root"
    target_sha=$(git rev-parse --short HEAD)
    target_full=$(git rev-parse HEAD)
    printf 'Target: %s\nImages: %s:%s, %s:local\n' "$target_sha" "$image" "$target_sha" "$image"
    if $dry_run; then exit 0; fi

    git fetch --prune origin
    branches=$(git branch --remotes --list 'origin/*' --contains "$target_full")
    if [[ -z $branches ]]; then
        echo "Commit $target_full is not on an origin branch. Push it before deploying." >&2
        exit 1
    fi
fi

# SSH passes a single command through the login shell. Quote each argument once.
printf -v args ' %q' "$action" "$dry_run" "$stack" "$service" "$image" "$keep" "$target_sha" "$target_full" "$src"
deployed_sha=$(ssh -- "$host" "bash -s --$args" <<'REMOTE'
# Reserve stdout for the SHA returned to the caller.
exec 3>&1 1>&2
set -euo pipefail
action=$1 dry_run=$2 stack=$3 service=$4 image=$5 keep=$6 target_sha=$7 target_full=$8
repo=${9:-$HOME/Dev/books}
origin=git@github.com:grimsun/books.git

fail() { echo "$*" >&2; exit 1; }

if [[ $action == deploy ]]; then
    mkdir -p "$stack/data"
fi
cd "$stack"
# Serialize stack changes and history reads without creating a lock file.
exec 9< .
flock -n 9 || fail "Another deployment is running in $stack"
for file in compose.yml compose.override.yml .deploy-history; do
    [[ ! -L $file ]] || fail "Refusing symlink: $stack/$file"
done

current=
previous=
if [[ -f .deploy-history ]]; then
    while read -r timestamp sha; do
        [[ $sha =~ ^[0-9a-f]{4,40}$ ]] || fail "Invalid SHA in .deploy-history"
        if [[ $sha != "$current" ]]; then
            previous=$current
            current=$sha
        fi
    done < .deploy-history
fi

if [[ $action == rollback ]]; then
    [[ -n $previous ]] || fail "No previous distinct SHA in $stack/.deploy-history"
    target_sha=$previous
    printf 'Current: %s\nRollback target: %s\n' "$current" "$target_sha"
    docker image inspect "$image:$target_sha" >/dev/null ||
        fail "Rollback image unavailable: $image:$target_sha"
    if $dry_run; then exit 0; fi
    docker tag "$image:$target_sha" "$image:local"
else
    if [[ ! -d $repo/.git ]]; then
        git clone "$origin" "$repo"
    fi
    (
        cd "$repo"
        [[ $(git remote get-url origin) == "$origin" ]] || fail "Unexpected origin in $repo"
        git fetch --prune origin
        [[ -z $(git status --porcelain -- server) ]] || fail "Uncommitted changes in $repo/server"
        git checkout --detach "$target_full"
    )
    docker build --label "org.opencontainers.image.revision=$target_sha" \
        -t "$image:$target_sha" -t "$image:local" -f "$repo/server/Dockerfile" "$repo/server"
    cp "$repo/server/deploy/compose.yml" compose.yml
fi

printf 'services:\n  "%s":\n    image: "%s:%s"\n' "$service" "$image" "$target_sha" > compose.override.yml
docker compose -f compose.yml -f compose.override.yml up -d --no-build "$service"
if [[ $target_sha != "$current" ]]; then
    printf '%s %s\n' "$(date -u +%FT%TZ)" "$target_sha" >> .deploy-history
fi
printf '%s\n' "$target_sha" >&3

if [[ $action == deploy ]]; then
    # Prefer deployment order over build time, including after a rollback.
    # List only tags for this exact repository and remove by tag, never by ID.
    docker image ls --format '{{.Repository}} {{.Tag}}' |
        awk -v repo="$image" -v keep="$keep" '
            FILENAME == ".deploy-history" {history[++n] = $2; next}
            $1 == repo && $2 ~ /^[0-9a-f]{4,40}$/ {available[$2] = 1; tags[++m] = $2}
            function consider(tag) {
                if (available[tag] && !seen[tag]++ && ++count > keep && !protected[tag])
                    print tag
            }
            END {
                for (i = n; i > 0; i--) {
                    tag = history[i]
                    if (distinct < 2 && !protected[tag]) {
                        protected[tag] = 1
                        distinct++
                    }
                    consider(tag)
                }
                for (i = 1; i <= m; i++) consider(tags[i])
            }
        ' .deploy-history - |
        while read -r tag; do
            docker image rm "$image:$tag"
        done
fi
REMOTE
)

if $dry_run; then exit 0; fi
for ((attempt=1; attempt<=20; attempt++)); do
    if code=$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' "$health") && [[ $code == 200 ]]; then
        printf 'books-server %s succeeded at %s on %s%s\n' "$action" "$deployed_sha" "$host" "${url:+ $url}"
        exit 0
    fi
    if (( attempt < 20 )); then sleep 2; fi
done
echo "books-server $action on $host failed health check at $health (last HTTP status: $code)" >&2
exit 1
