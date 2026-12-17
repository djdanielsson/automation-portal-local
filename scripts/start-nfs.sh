#!/usr/bin/env bash
set -euo pipefail

TASK_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$TASK_ROOT"
source "$TASK_ROOT/scripts/setup-nfs.sh"

export AAP_MOCK
AAP_MOCK="$(node --input-type=module -e 'import {usesAapMock} from "./scripts/nfs-composition.mjs"; console.log(usesAapMock() ? "1" : "0")')"
COMPOSE_PROFILES=""
if [ "$AAP_MOCK" = 1 ]; then COMPOSE_PROFILES=mock; fi
export COMPOSE_PROFILES

selected_plugins="$(node scripts/nfs-composition.mjs)"
compose_overlay="$(node --input-type=module -e 'import {resolveProfile,profilePaths} from "./scripts/nfs-composition.mjs"; console.log(profilePaths(resolveProfile()).compose)')"
with_apme=0
if printf '%s\n' "$selected_plugins" | grep -q '^apme/'; then with_apme=1; fi

NFS_RHDH_IMAGE="${NFS_RHDH_IMAGE:-registry.redhat.io/rhdh/rhdh-hub-rhel10:2.1}"
RHDH_IMAGE="$NFS_RHDH_IMAGE"
export NFS_RHDH_IMAGE RHDH_IMAGE

# prepare-nfs writes its installer marker beneath rhdh-local, so initialize
# the submodule before either exports or generated files are written there.
make --no-print-directory _submodule

if [ "${SKIP_EXPORT:-0}" != 1 ]; then
  echo "Preparing plugin workspace type declarations (log: /tmp/anstrat-rhdh-tsc.log)"
  if ! (
    cd "$PLUGIN_REPO"
    NODE_TLS_REJECT_UNAUTHORIZED=1 corepack yarn tsc --pretty false
  ) > /tmp/anstrat-rhdh-tsc.log 2>&1; then
    echo "Workspace typecheck reported diagnostics; continuing with selected plugin exports. See /tmp/anstrat-rhdh-tsc.log."
  fi

  for item in $selected_plugins; do
    name="${item##*/}"
    if [ "${item%/*}" = apme ] && [ -n "${APME_DYNAMIC_DIR:-}" ]; then continue; fi
    if [ -n "${EXPORT_PLUGINS:-}" ]; then
      case " $EXPORT_PLUGINS " in *" $name "*) ;; *) continue ;; esac
    fi
    source_dir="$PLUGIN_REPO/workspaces/${item%/*}/plugins/$name"
    echo "Exporting $name (log: /tmp/anstrat-rhdh-export-$name.log)"
    (
      cd "$source_dir"
      set -- --clean
      case "$name" in
        automation-content-backend|catalog-backend-module-automation-content|scaffolder-backend-module-content-development)
          set -- "$@" --embed-package @ansible/portal-extension-common ;;
      esac
      NODE_TLS_REJECT_UNAUTHORIZED=1 corepack yarn run export-dynamic "$@"
    ) > "/tmp/anstrat-rhdh-export-$name.log" 2>&1 || {
      tail -40 "/tmp/anstrat-rhdh-export-$name.log"
      exit 1
    }
  done
fi

node scripts/prepare-nfs.mjs
node scripts/check-nfs-parity.mjs
if [ "${NFS_PREPARE_ONLY:-0}" = 1 ]; then
  echo "Native configuration prepared and parity checked; no services changed."
  exit 0
fi
if [ "${NFS_PACKAGE_MODE:-workspace}" = packed ]; then
  node scripts/pack-nfs.mjs
fi

# Re-enter Make after setup so it reads any newly created .env values. The
# NFS-specific image is passed as RHDH_IMAGE without changing legacy modes.
make --no-print-directory _overlays _env-files \
  AAP_MOCK="$AAP_MOCK" \
  PLUGIN_REPO="$PLUGIN_REPO" \
  PORTAL_ONLY="${PORTAL_ONLY:-0}" \
  APME_BASE_URL="${APME_BASE_URL:-http://host.containers.internal:8080}" \
  RHDH_IMAGE="$RHDH_IMAGE"

cd "$TASK_ROOT/rhdh-local"

nfs_fail() {
  echo "ERROR: $*" >&2
  exit 1
}

nfs_compose_base() {
  podman compose -f compose.yaml -f ../overlay/compose.portal.nfs-base.yaml "$@"
}

nfs_compose_profile() {
  nfs_compose_base -f "../$compose_overlay" "$@"
}

nfs_show_logs() {
  local container="$1"
  echo "Recent logs for $container:"
  podman logs --tail 80 "$container" 2>&1 || true
}

nfs_wait_for_health() {
  local container="$1" timeout="$2" description="$3"
  local deadline=$((SECONDS + timeout)) status=""
  while [ "$SECONDS" -lt "$deadline" ]; do
    status="$(podman inspect --format '{{.State.Health.Status}}' "$container" 2>/dev/null || true)"
    case "$status" in
      healthy) return 0 ;;
      unhealthy)
        nfs_show_logs "$container"
        nfs_fail "$description became unhealthy."
        ;;
    esac
    sleep 2
  done
  nfs_show_logs "$container"
  nfs_fail "Timed out waiting for $description to become healthy after ${timeout}s (last status: ${status:-missing})."
}

nfs_wait_for_apme() {
  local probe_url="$1" timeout="$2"
  local deadline=$((SECONDS + timeout))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if curl -fsS --connect-timeout 2 --max-time 3 "${probe_url%/}/docs" >/dev/null 2>&1; then
      return 0
    fi
    sleep 3
  done
  podman pod ps || true
  nfs_fail "APME Gateway did not become ready at $probe_url within ${timeout}s."
}

nfs_start_local_apme() {
  local build_log
  build_log="$(mktemp "${TMPDIR:-/tmp}/nfs-apme-build.XXXXXX")"

  if make --no-print-directory -C "$TASK_ROOT" apme APME_REPO="$APME_REPO" PORTAL_ONLY=0 2>&1 | tee "$build_log"; then
    rm -f "$build_log"
    return 0
  fi

  if grep -q "manifest unknown" "$build_log" && \
    grep -q "quay.io/rhdh-community/rhdh@sha256:" "$build_log"; then
    echo "APME's pinned RHDH base image is no longer available; rebuilding its UI from the current RHDH 2.1 image…"
    if (
      cd "$APME_REPO"
      podman build -t apme-ui:latest \
        --build-arg RHDH_IMAGE=quay.io/rhdh-community/rhdh:2.1.0 \
        -f containers/rhdh/Dockerfile . && \
        bash containers/podman/up.sh
    ); then
      rm -f "$build_log"
      return 0
    fi
  fi

  rm -f "$build_log"
  return 1
}

nfs_ensure_apme() {
  [ "$with_apme" = 1 ] || {
    echo "Selected plugins do not require APME."
    return
  }

  local configured_url="${APME_BASE_URL:-http://host.containers.internal:8080}"
  local probe_url="" local_apme=0
  configured_url="${configured_url%/}"
  case "$configured_url" in
    http://host.containers.internal:8080|http://localhost:8080|http://127.0.0.1:8080|http://gateway:8080|"")
      local_apme=1
      probe_url=http://localhost:8080
      ;;
    *)
      probe_url="$configured_url"
      ;;
  esac

  if [ "$configured_url" = http://gateway:8080 ] && [ -z "${APME_NETWORK:-}" ]; then
    nfs_fail "APME_BASE_URL=http://gateway:8080 requires APME_NETWORK to attach RHDH to the local APME network."
  fi

  if [ "$local_apme" = 1 ]; then
    if ! curl -fsS --connect-timeout 2 --max-time 3 "${probe_url%/}/docs" >/dev/null 2>&1 || \
      [ "${FRESH:-0}" = 1 ]; then
      echo "Starting local APME using the existing make apme workflow…"
      nfs_start_local_apme || nfs_fail "Local APME failed to start; see the build output above."
    else
      echo "Local APME Gateway is already reachable at $probe_url."
    fi
    nfs_wait_for_apme "$probe_url" "${NFS_APME_TIMEOUT_SECONDS:-300}"
  elif curl -fsS --connect-timeout 3 --max-time 5 "${probe_url%/}/docs" >/dev/null 2>&1; then
    echo "Configured remote APME endpoint is reachable from the host at $probe_url."
  else
    echo "Could not verify remote APME from the host at $probe_url; continuing. Ensure the RHDH container can reach this URL."
  fi

  if [ -n "${APME_NETWORK:-}" ] && ! podman network exists "$APME_NETWORK"; then
    nfs_fail "APME_NETWORK '$APME_NETWORK' does not exist. Start APME and use its Podman network name."
  fi
}

nfs_wait_for_installer() {
  local timeout="${NFS_INSTALL_TIMEOUT_SECONDS:-900}"
  local deadline=$((SECONDS + timeout)) state="" exit_code=""
  while [ "$SECONDS" -lt "$deadline" ]; do
    if ! podman container exists rhdh-plugins-installer; then
      nfs_fail "Plugin installer container disappeared before reporting an exit status."
    fi
    state="$(podman inspect --format '{{.State.Status}}' rhdh-plugins-installer)"
    if [ "$state" = exited ] || [ "$state" = stopped ]; then
      exit_code="$(podman inspect --format '{{.State.ExitCode}}' rhdh-plugins-installer)"
      if [ "$exit_code" != 0 ]; then
        nfs_show_logs rhdh-plugins-installer
        nfs_fail "Plugin installation failed with exit code $exit_code."
      fi
      return 0
    fi
    sleep 2
  done
  nfs_show_logs rhdh-plugins-installer
  nfs_fail "Plugin installation did not finish within ${timeout}s (state: ${state:-unknown})."
}

nfs_wait_for_rhdh() {
  local timeout="${NFS_RHDH_TIMEOUT_SECONDS:-900}"
  local deadline=$((SECONDS + timeout))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if curl -fsS --connect-timeout 2 --max-time 5 http://localhost:7007/healthcheck >/dev/null 2>&1; then
      return 0
    fi
    sleep 3
  done
  nfs_show_logs rhdh
  nfs_fail "RHDH did not return a healthy response from /healthcheck within ${timeout}s."
}

# Refuse to manage fixed-name containers owned by another checkout.
owned_containers="db rhdh rhdh-plugins-installer"
if [ "$AAP_MOCK" = 1 ]; then owned_containers="$owned_containers aap-mock"; fi
for container in $owned_containers; do
  if podman container exists "$container"; then
    container_directory="$(podman inspect "$container" --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}')"
    test "$container_directory" = "$TASK_ROOT/rhdh-local" || \
      nfs_fail "Refusing to manage $container owned by $container_directory."
  fi
done

if ! podman image exists "$RHDH_IMAGE"; then
  echo "Pulling RHDH image ${RHDH_IMAGE}…"
  pull_log="$(mktemp "${TMPDIR:-/tmp}/nfs-rhdh-pull.XXXXXX")"
  if podman pull "$RHDH_IMAGE" 2>&1 | tee "$pull_log"; then
    :
  elif { [ "$(uname -m)" = arm64 ] || [ "$(uname -m)" = aarch64 ]; } && \
    grep -q "no image found in image index" "$pull_log"; then
    echo "This image has no native ARM64 variant; retrying linux/amd64 with Podman emulation…"
    if ! podman pull --platform linux/amd64 "$RHDH_IMAGE"; then
      rm -f "$pull_log"
      echo "If this registry requires authentication, run podman login for its host and rerun make nfs-dev." >&2
      exit 1
    fi
  else
    rm -f "$pull_log"
    echo "If this registry requires authentication, run podman login for its host and rerun make nfs-dev." >&2
    exit 1
  fi
  rm -f "$pull_log"
fi

for container in rhdh rhdh-plugins-installer; do
  if podman container exists "$container"; then podman rm --force "$container"; fi
done

# Start the database and mock before APME. The NFS overlay may reference an
# external Podman network created by the local APME pod.
nfs_compose_base up -d db
nfs_wait_for_health db "${NFS_DB_TIMEOUT_SECONDS:-90}" "Portal database"
if [ "$AAP_MOCK" = 1 ]; then
  nfs_compose_base up -d --no-deps aap-mock
  nfs_wait_for_health aap-mock "${NFS_AAP_TIMEOUT_SECONDS:-90}" "mock AAP"
fi
nfs_ensure_apme

if [ "$AAP_MOCK" = 1 ]; then
  nfs_compose_profile up -d --no-deps aap-mock
  nfs_wait_for_health aap-mock "${NFS_AAP_TIMEOUT_SECONDS:-90}" "mock AAP"
fi
nfs_compose_profile up -d --no-deps install-dynamic-plugins
nfs_wait_for_installer

node "$TASK_ROOT/scripts/refresh-nfs-cache.mjs"
nfs_compose_profile up -d --no-deps --no-recreate rhdh
nfs_wait_for_rhdh

echo
echo "Portal is ready: http://localhost:7007"
if [ "$AAP_MOCK" = 1 ]; then
  echo "Mock AAP is ready: http://localhost:8099"
  if [ "${NFS_MOCK_AAP_SIGN_IN:-0}" = 1 ]; then
    echo "Portal identity: sign in with mock AAP."
  else
    echo "Portal identity: choose Guest → Enter."
  fi
  echo "Mock AAP API credentials: user / password (override with AAP_MOCK_USERNAME and AAP_MOCK_PASSWORD in .env)."
fi
