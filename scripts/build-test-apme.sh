#!/usr/bin/env bash
set -euo pipefail

case "${1:-}" in
  '') fresh=0 ;;
  --fresh) fresh=1 ;;
  -h|--help)
    echo 'Usage: build-test-apme.sh [--fresh]'
    echo 'Test the checked-out APME revision on the prebuilt Portal beta with mock AAP.'
    echo 'Use --fresh to also rebuild and restart the local APME engine.'
    exit 0
    ;;
  *) echo 'Usage: build-test-apme.sh [--fresh]' >&2; exit 2 ;;
esac
if (( $# > 1 )); then
  echo 'Usage: build-test-apme.sh [--fresh]' >&2
  exit 2
fi

portal_local=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
workspace=$(dirname "$portal_local")
portal=$(cd "${PLUGIN_REPO:-$workspace/ansible-backstage-plugins}" && pwd -P)
apme=$(cd "${APME_REPO:-$workspace/apme}" && pwd -P)

node_is_compatible() {
  node -e 'const [major, minor] = process.versions.node.split(".").map(Number); process.exit(major === 24 && minor >= 15 ? 0 : 1)' 2>/dev/null
}
if ! node_is_compatible && command -v mise >/dev/null; then
  if node_home=$(mise where node@24 2>/dev/null); then
    export PATH="$node_home/bin:$PATH"
  fi
fi
if ! node_is_compatible; then
  echo 'Use Node.js 24.15 or newer within Node 24, with Corepack available.' >&2
  exit 1
fi

portal_commit=$(git -C "$portal" rev-parse HEAD)
apme_commit=$(git -C "$apme" rev-parse HEAD)
if ! git -C "$portal" diff --quiet HEAD --; then
  echo 'Select a Portal checkout without tracked changes so both builds use the same Portal revision.' >&2
  exit 1
fi
if ! git -C "$apme" diff --quiet HEAD --; then
  echo 'APME has tracked edits. The build includes those edits and records the current HEAD.' >&2
fi

build_id="${apme_commit:0:8}.$(date -u +%Y%m%d%H%M%S).$$"
version="0.0.0-portal.g$build_id"
artifacts="$apme/dist/portal-packages-$build_id"
cutover="$workspace/.portal-apme-integration-$build_id"
beta_image=${PORTAL_BETA_IMAGE:-quay.io/aap/ansible-automation-platform/automation-portal:2.4.0-beta.1}
if ! podman image exists "$beta_image"; then
  podman pull "$beta_image"
fi
beta_digest=$(podman image inspect --format '{{.Digest}}' "$beta_image")
cache="$portal_local/local-plugins/portal-nfs"
beta_dir="$cache/beta-${beta_digest#sha256:}"
if [[ ! -f "$beta_dir/source.json" ]]; then
  (
    mkdir -p "$cache"
    staging=$(mktemp -d "$cache/.portal-beta.XXXXXXXX")
    container=
    trap 'if [[ -n "$container" ]]; then podman rm "$container" >/dev/null; fi; rm -rf -- "$staging"' EXIT
    container=$(podman create "$beta_image" /unused)
    mkdir "$staging/rootfs"
    podman export "$container" | tar -xf - --no-same-owner -C "$staging/rootfs"
    node "$portal_local/scripts/import-portal-image.mjs" \
      "$staging/rootfs" "$staging/plugins" "$beta_image" "$beta_digest"
    node -e 'require("node:fs").renameSync(process.argv[1], process.argv[2])' \
      "$staging/plugins" "$beta_dir"
  )
fi

echo "Using prebuilt Portal plugins from $beta_image ($beta_digest)"
echo "Building APME $apme_commit against the Portal SDK at $portal_commit"
(cd "$portal" && corepack yarn install --immutable)
(
  cd "$apme"
  npm ci --prefer-offline --no-audit --no-fund
  APME_PORTAL_CHECKOUT="$portal" tox -e portal-pack -- \
    --local --version "$version" --output "$artifacts"
)

git -C "$portal" worktree add --detach "$cutover" "$portal_commit"
if git -C "$cutover" cat-file -e "$portal_commit:workspaces/apme" 2>/dev/null; then
  patch="$artifacts/portal-adoption.patch"
  node "$apme/frontend/portal/scripts/prepare-adoption.mjs" \
    --portal-checkout "$cutover" --version "$version" \
    --artifacts "$artifacts" --output "$patch"
  git -C "$cutover" apply "$patch"
  git -C "$cutover" rm -rq -- workspaces/apme
else
  overview_patch="$apme/frontend/portal/patches/repository-overview.patch"
  if ! git -C "$cutover" apply --reverse --check "$overview_patch" 2>/dev/null; then
    git -C "$cutover" apply "$overview_patch"
  fi
fi

cd "$portal_local"
node scripts/stage-apme-nfs.mjs "$cutover" "$apme" "$artifacts"
(cd "$cutover" && corepack yarn install)
node scripts/export-apme-nfs.mjs "$cutover" "$apme"
node scripts/overlay-portal-overview.mjs "$beta_dir" "$cutover"

export_dir="$cutover/workspaces/apme-adapters/plugins"
settings=(
  "PLUGIN_REPO=$portal" "PLUGIN_REF=$portal_commit"
  "APME_REPO=$apme" "APME_DYNAMIC_DIR=$export_dir"
  "NFS_PORTAL_ARTIFACT_DIR=$cutover/portal-beta-plugins" NFS_PACKAGE_MODE=workspace
  AAP_MOCK=1 PORTAL_ONLY=0 PORTAL_PROFILE=full NFS_MOCK_AAP_SIGN_IN=1
)
make nfs-dev "${settings[@]}" NFS_PREPARE_ONLY=0 FRESH="$fresh"
podman exec --env NODE_OPTIONS= rhdh node -e '
  const url = (process.env.APME_BASE_URL || "http://host.containers.internal:8080").replace(/\/$/, "");
  fetch(`${url}/docs`, { signal: AbortSignal.timeout(10000) }).then(response => {
    if (!response.ok) throw new Error(`APME Gateway returned HTTP ${response.status}`);
  }).catch(error => { console.error(error); process.exitCode = 1; });
'

node --input-type=module - "${settings[@]}" <<'NODE'
import { readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { setTimeout } from 'node:timers/promises';

const base = 'http://localhost:7007';

async function waitForApmeFrontend() {
  // RHDH can report ready before registering its dynamic frontend plugins.
  for (let attempt = 0; attempt < 30; attempt += 1) {
    const remotes = await fetch(`${base}/.backstage/dynamic-features/remotes`, {
      signal: AbortSignal.timeout(10000),
    });
    if (remotes.ok && (await remotes.text()).includes('@apme/portal-rhdh-dynamic')) return;
    await setTimeout(1000);
  }
  throw new Error('Portal did not advertise the downstream APME frontend within 30 seconds');
}
await waitForApmeFrontend();
const query = new URLSearchParams({ env: 'development', origin: base, flow: 'popup' });
const signIn = await fetch(`${base}/api/auth/rhaap/start?${query}`, {
  redirect: 'manual',
  signal: AbortSignal.timeout(10000),
});
const location = signIn.headers.get('location');
if (signIn.status !== 302 || !location || new URL(location, base).pathname !== '/o/authorize/') {
  throw new Error(`Mock AAP sign-in failed to redirect (HTTP ${signIn.status})`);
}
console.log('APME frontend, Gateway, and mock AAP sign-in checks passed.');

const settings = new Map(process.argv.slice(2).map(entry => {
  const split = entry.indexOf('=');
  return [entry.slice(0, split), entry.slice(split + 1)];
}));
const existing = readFileSync('.env', 'utf8').trimEnd().split(/\r?\n/);
const retained = existing.filter(line => !settings.has(line.split('=', 1)[0]));
const updated = [...retained, ...Array.from(settings, ([key, value]) => `${key}=${value}`)];
const temporary = `.env.apme-${process.pid}`;
writeFileSync(temporary, `${updated.join('\n')}\n`, { mode: 0o600, flag: 'wx' });
try {
  renameSync(temporary, '.env');
} catch (error) {
  unlinkSync(temporary);
  throw error;
}
NODE

echo 'Saved the tested build for future Portal restarts.'
echo 'Open http://localhost:7007/self-service/repositories and sign in with mock AAP.'
echo 'Open a test repository, select Overview → Start Scan, and check Scan history and Dependencies.'
