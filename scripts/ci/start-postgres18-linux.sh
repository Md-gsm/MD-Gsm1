#!/usr/bin/env bash
set -euo pipefail

# Keep the approved immutable PostgreSQL image and disposable trust-only test
# database, but avoid the runner's inherited Docker credential store. GitHub
# Actions service containers are pulled before steps execute, so they cannot
# opt out of stale/invalid ambient registry credentials.
readonly POSTGRES_IMAGE="postgres:18.6-bookworm@sha256:5c4783a8cc3f0074912164f94dfa1be4e043438f0f707cf968d7af9a0d31a2c8"
readonly CONTAINER_NAME="mdgsm-postgres18"

docker_config="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/mdgsm-docker-config.XXXXXX")"
trap 'rm -rf "$docker_config"' EXIT
printf '{ "auths": {} }\n' > "$docker_config/config.json"

printf '%s\n' "Pulling the approved PostgreSQL 18.6 image with an isolated anonymous Docker config."
pulled=false
for attempt in 1 2 3 4 5; do
    if docker --config "$docker_config" pull "$POSTGRES_IMAGE"; then
        pulled=true
        break
    fi
    if [[ "$attempt" -eq 5 ]]; then
        break
    fi
    delay=$((attempt * 5))
    printf 'Docker Hub pull attempt %s failed; retrying in %s seconds.\n' "$attempt" "$delay" >&2
    sleep "$delay"
done

if [[ "$pulled" != true ]]; then
    printf '%s\n' "ERROR: could not pull the approved immutable PostgreSQL 18.6 image after five attempts." >&2
    exit 1
fi

# Fail closed if the named disposable container already exists; never remove
# or repurpose an unrelated runner container.
if docker --config "$docker_config" container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
    printf 'ERROR: refusing to reuse existing container %s.\n' "$CONTAINER_NAME" >&2
    exit 1
fi

docker --config "$docker_config" run --detach \
    --name "$CONTAINER_NAME" \
    --label "mdgsm.disposable=true" \
    --label "mdgsm.ci-purpose=postgres18-migrations" \
    --publish 127.0.0.1:5432:5432 \
    --env POSTGRES_HOST_AUTH_METHOD=trust \
    --env POSTGRES_USER=postgres \
    --env POSTGRES_DB=postgres \
    --health-cmd "pg_isready -U postgres -d postgres" \
    --health-interval 5s \
    --health-timeout 5s \
    --health-retries 15 \
    "$POSTGRES_IMAGE"

healthy=false
for attempt in $(seq 1 90); do
    health="$(docker --config "$docker_config" inspect --format '{{.State.Health.Status}}' "$CONTAINER_NAME" 2>/dev/null || true)"
    if [[ "$health" == "healthy" ]]; then
        healthy=true
        break
    fi
    state="$(docker --config "$docker_config" inspect --format '{{.State.Status}}' "$CONTAINER_NAME" 2>/dev/null || true)"
    if [[ "$state" == "exited" || "$state" == "dead" ]]; then
        docker --config "$docker_config" logs "$CONTAINER_NAME" >&2 || true
        printf 'ERROR: PostgreSQL container entered state %s before becoming healthy.\n' "$state" >&2
        exit 1
    fi
    sleep 2
done

if [[ "$healthy" != true ]]; then
    docker --config "$docker_config" logs "$CONTAINER_NAME" >&2 || true
    printf '%s\n' "ERROR: PostgreSQL 18.6 did not become healthy within 180 seconds." >&2
    exit 1
fi

version_num="$(docker --config "$docker_config" exec "$CONTAINER_NAME" psql -XAt -U postgres -d postgres -c 'SHOW server_version_num;')"
if [[ "$version_num" != "180006" ]]; then
    printf 'ERROR: expected PostgreSQL 18.6 (180006), got server_version_num=%s.\n' "$version_num" >&2
    docker --config "$docker_config" logs "$CONTAINER_NAME" >&2 || true
    exit 1
fi

printf '%s\n' "PASS: approved PostgreSQL 18.6 image is healthy, loopback-only, disposable and verified by server_version_num=180006."
