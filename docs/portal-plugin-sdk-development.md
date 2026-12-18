# Developing Portal plugins and SDK with NFS

This developer procedure runs the Portal plugins and SDK from your selected development checkout on RHDH 2.1. RHDH discovers the Portal host, content authoring features, and APME declarations through native frontend features. APME runs in its own Podman pod. The `make nfs-dev` workflow defaults to mock AAP authentication and supports an existing real AAP deployment with `AAP_MOCK=0`.

## SDK development scope

The plugin repository owns the Portal SDK implementation: shared manifest and launch contracts, native contribution Blueprints, host validation/rendering, frontend components and context helpers, backend operation/entitlement services, audit helpers, and push-based health aggregation. NFS is the composition and loading path for those frontend contributions, not the entire SDK feature.

Automation-portal-local supplies deployment overlays, exports, installation, configuration parity checks, and the local RHDH test environment. It does not replace the SDK implementation or require contributors to use a particular fork.

SDK libraries are not separate dynamic page plugins. Their changes are consumed through the exported host and contributor packages. Rebuild and verify those consumers together after changing shared contracts or implementations.

## Prerequisites

- Your plugin repository checkout contains the Portal SDK, the `portal-rhdh` profile adapter, AAP OIDC logout, and the current `content-development` and `content-management` workspaces. It must include the split AAP/Content catalog modules, the AAP/content-development Scaffolder modules, the AAP-owned organization resolver, and `portal-scaffolder-module` for native field validation. An upstream checkout or fork can be used. Re-export host and contributors from the same compatible revision.
- On first `make nfs-dev`, the setup wizard creates `.env` only when absent, asks for missing checkout paths, and offers to clone a repository only when its destination is absent. It never changes an existing checkout's branch.
- On macOS, if Homebrew is installed, the wizard can offer to install Podman,
  Node.js 22, and Podman Compose. It can install plugin workspace dependencies
  with Corepack/Yarn 4. The local APME profile additionally needs an APME
  checkout, `uv`, `tox`, and GNU `envsubst`; a reachable remote Gateway does
  not need those local APME tools.
- Install Git, Node.js 22 or newer with Corepack, Podman, Podman Compose, and
  curl. On platforms where the wizard does not install tools, install them
  before running the command.
- Podman must be available. On macOS, the wizard starts an existing Podman machine or asks whether to initialize and start one. The selected RHDH 2.1 image requires registry access; use Podman's normal login flow if the registry asks for authentication.
- GitHub integration credentials are configured locally if you intend to register or read GitHub repositories. Do not commit `.env` or credentials.

## Configuring the local checkouts

1. In your existing plugin checkout, verify the branch without discarding uncommitted work:

   ```bash
   cd /path/to/plugin-repository
   git branch --show-current
   ```

   The output should be `main` or your development branch containing the changes to test. No fixed integration branch is required.

   To change branches, first inspect `git status --short` and preserve any local work. Then select your branch:

   ```bash
   portal_development_branch="<development-branch>"
   git switch "$portal_development_branch"
   ```

   Replace `<development-branch>` with an existing local branch name. This guide does not require rebasing, pulling, or discarding changes.

2. The first `make nfs-dev` initializes the RHDH submodule when needed. To initialize it yourself:

   ```bash
   cd /path/to/automation-portal-local
   git submodule update --init --recursive
   ```

3. The setup wizard copies `.env.example` only if `.env` does not exist. It preserves existing values and prompts for checkout paths. To configure the main values manually:

   ```dotenv
   PLUGIN_REPO=/path/to/plugin-repository
   APME_REPO=/path/to/apme
   PORTAL_ONLY=0
   AAP_MOCK=1
   NFS_RHDH_IMAGE=registry.redhat.io/rhdh/rhdh-hub-rhel10:2.1
   ```

   Set `PLUGIN_REPO` and, when using the local APME Gateway, `APME_REPO` if you want to select existing checkouts explicitly. A remote Gateway can be used by setting `APME_BASE_URL` to a URL reachable from the RHDH container. Retain the mock defaults from `.env.example`. To use your existing AAP deployment, follow the real-AAP procedure below.

### Verifying a selected source revision

`PLUGIN_REPO` chooses an existing checkout. For a coordinated verification run,
optionally set `PLUGIN_REF` to a full 40-character commit SHA or a fully qualified
local branch such as `refs/heads/main`. The guard requires that reference to
resolve to the checkout's current HEAD and rejects tracked modifications. It
never fetches, creates a branch, switches a checkout or discards local changes.
A release branch can be selected after it has been created and checked out.

The native workflow records the verified ref and exact source commit in the
ignored `local-plugins/portal-nfs/source*.json` file for the selected profile.
Without `PLUGIN_REF`, ordinary unpinned development remains available and those
fields are recorded as null. Keep the JSON alongside verification results. This
checks HEAD and tracked changes, not untracked files or the provenance of previously generated exports.
Do not use `SKIP_EXPORT=1` to claim a new source revision has been tested.

Use an explicit RHDH 2.1 image reference, preferably an approved immutable digest,
for reproducible runtime verification. The image above requires registry access.
Testing local source exports is separate from testing a staged plugin artifact
image. Once that image is available, record its exact digest and verify that
artifact separately before using the result as installer release evidence.

### Testing current Portal with APME-owned plugins

With sibling `ansible-backstage-plugins` and `apme` checkouts, select your APME
branch and run `./scripts/build-test-apme.sh` from Automation Portal Local.
It reuses the prebuilt `2.4.0-beta.1` Portal plugins from Quay and builds the APME
exports against the local Portal SDK. It also rebuilds Automation Content with
the APME repository overview patch. If the image is
absent, authenticate with `podman login quay.io` using an account with pull
access. The script checks the
APME frontend, Gateway and mock AAP sign-in redirect, then saves the tested paths
in `.env`. Use `--fresh` to rebuild the local APME engine as well.

Choose **Sign in using Ansible Automation Platform** and use the mock AAP
account (`user` / `password` by default). Open a test repository and select
**Start Scan**.

To build Portal itself from source as well, clear `NFS_PORTAL_ARTIFACT_DIR`
and follow these steps:

Install Portal's locked Yarn dependencies and APME's locked npm dependencies.
Use the Node version in each repo's `package.json`. Build APME's local Portal
tarballs against the current installed Portal checkout. From the APME repo, run
`APME_PORTAL_CHECKOUT="$portal_checkout" tox -e portal-pack-smoke`.

Create an isolated Portal checkout at the same commit and set
`portal_cutover_checkout` to its absolute path. Apply
`frontend/portal/patches/repository-overview.patch` from APME to that checkout
if the overview changes are absent. For older Portal checkouts that still
include `workspaces/apme`, follow the APME adapter guide's local adoption steps
with version `0.0.0-portal` and remove that workspace in the isolated checkout.
From Automation Portal Local, stage and export the adapters:

```bash
node scripts/stage-apme-nfs.mjs "$portal_cutover_checkout" "$apme_checkout" \
  "$apme_checkout/dist/portal-packages"
(cd "$portal_cutover_checkout" && corepack yarn install)
node scripts/export-apme-nfs.mjs "$portal_cutover_checkout" "$apme_checkout"
```

Start the `full` profile with the current Portal source and the three exports.
`APME_REPO` points to the engine checkout used for the local Gateway.

```bash
make nfs-dev AAP_MOCK=1 PORTAL_ONLY=0 PORTAL_PROFILE=full \
  NFS_MOCK_AAP_IDENTITY=1 \
  PLUGIN_REPO="$portal_checkout" \
  PLUGIN_REF="$portal_commit" \
  APME_DYNAMIC_DIR="$portal_cutover_checkout/workspaces/apme-adapters/plugins" \
  APME_REPO="$apme_checkout" NFS_PACKAGE_MODE=packed
```

Set `portal_commit` to the full Portal source SHA. `APME_DYNAMIC_DIR` supplies
the APME frontend, catalog module, Scaffolder module, and registration template
in both workspace and packed modes. The generated source record under
`local-plugins/portal-nfs/` includes both revisions. In mock mode,
`NFS_MOCK_AAP_IDENTITY=1` makes **Guest → Enter** use the mock account's catalog
identity so Portal can resolve its Default organization when registering
repositories. Use **Git repositories** to add a repository and open its
**Quality** view.

## Connecting RHDH to a local APME pod

With mock AAP, RHDH reaches the controller at `http://aap-mock:8099` over the
Compose network. The browser uses `AAP_PUBLIC_URL` for the mock sign-in page.

If RHDH cannot reach the local gateway through `host.containers.internal`,
attach it to the existing APME Podman network. Start APME first and inspect
its network:

```bash
make apme
podman pod inspect apme-pod --format '{{json .InfraConfig.Networks}}'
```

For the default APME pod network, set these non-secret values in `.env`:

```dotenv
APME_NETWORK=podman-default-kube-network
APME_BASE_URL=http://gateway:8080
```

Use the actual network name from your pod. The generator adds an external
network attachment only when APME is selected. It does not create or delete
the APME network. `gateway` is the APME pod's DNS alias, reachable inside
that network. For a remote APME service, leave `APME_NETWORK` unset and
configure its reachable URL instead. Reduced profiles do not attach the
optional network.

## Configuring real AAP

### Prerequisites

- Your AAP deployment advertises `/o/logout/` as its OIDC end-session endpoint.
- You have a registered Portal OAuth application and its client ID, client secret, and catalog API token.
- The AAP API is reachable from the RHDH container and any APME pod. Its public URL is reachable from your browser.

### Procedure

1. Update the existing `.env` with your AAP values. Preserve unrelated credentials.

   ```dotenv
   AAP_MOCK=0
   AAP_HOST_URL=https://aap.example.com
   AAP_PUBLIC_URL=https://aap.example.com
   AAP_TOKEN=<catalog-api-token>
   OAUTH_CLIENT_ID=<portal-client-id>
   OAUTH_CLIENT_SECRET=<portal-client-secret>
   ```

   Use a container-reachable `AAP_HOST_URL` and browser-facing `AAP_PUBLIC_URL`.
   They can differ. The generator retains the provider settings and organization
   policy from `overlay/app-config.portal.yaml`. It defaults an absent provider
   `tokenHost` to `${AAP_HOST_URL}`. An explicitly configured `tokenHost` is retained.
   Credentials remain environment references in the generated YAML.

2. In the same AAP OAuth application, register the redirect URI
   `http://localhost:7007/api/auth/rhaap/handler/frame`. Register
   `http://localhost:7007/` under **Post Logout Redirect URIs**.

   The logout URI must exactly match the serialized Portal base URL
   (`new URL(appBaseUrl).href`). The default RHDH `BASE_URL` is
   `http://localhost:7007`, which serializes with the trailing slash. If you
   change `BASE_URL` or override `app.baseUrl`, update both registrations.
   For a separately running source app, register its configured backend callback
   and its post-logout URI `http://localhost:3000/` in the matching application.

3. Start the selected native profile. The single command starts local APME when selected plugins require it:

   ```bash
   make nfs-dev AAP_MOCK=0 PORTAL_ONLY=0 \
     PORTAL_PROFILE=full NFS_PACKAGE_MODE=packed
   ```

   To inspect generated configuration before starting services, add
   `NFS_PREPARE_ONLY=1` to the native command. Then rerun it with
   `SKIP_EXPORT=1` instead of `NFS_PREPARE_ONLY=1`; the second invocation reuses
   the exports. This two-step inspection is optional.

   Real-AAP mode does not start or recreate `aap-mock`. An existing mock
   container is left untouched. PostgreSQL volumes and the APME pod are preserved.

### Verification

Sign in at `http://localhost:7007` using AAP. Open the account menu and verify
one **Sign out** item. Select it, confirm logout in AAP, and verify that AAP
returns you to Portal sign-in. Cancelling the confirmation leaves the AAP
browser session active even though Portal auth is cleared. This manual check
is required for your AAP instance. Automated configuration tests do not prove
that its redirect registrations or token revocation work.

## Starting the stack

Run one command from the automation-portal-local checkout:

```bash
make nfs-dev
```

On first run, the wizard creates `.env` only when absent, guides checkout selection or cloning, and offers required dependency installation. It initializes `rhdh-local`, exports the selected Portal packages, generates native overlays, and starts mock AAP plus local APME when the selected plugins need them.

Startup waits for plugin installation and for RHDH `/healthcheck` to return HTTP 200. It recreates only this checkout's RHDH and one-shot installer containers. PostgreSQL data and APME history are preserved. Stock OCI resolution can take several minutes.

For the default mock profile, open `http://localhost:7007` and choose **Guest → Enter**
to establish a local Backstage identity. To connect mock AAP for API access, go to
**Settings → Authentication Providers** and use `user/password`. With
`AAP_MOCK=0`, the native profile retains the configured AAP sign-in page. No
`portalFrontend=nfs` query parameter is required in RHDH.

## Current native host composition

The harness selects `catalog-backend-module-aap` and
`catalog-backend-module-content` instead of the retired combined catalog facade
and Content Development catalog module. The default `aap-backend` export owns
the AAP client and trusted organization resolver. Do not also install the legacy
resolver or enable host-supplied resolver mode without supplying that service.

The full and scaffolder presets include `aap-module-automation`, which owns AAP
resource pickers, the user-token form decorator and the Templates Sync Now action.
They also include the optional `portal-scaffolder-module`
frontend module alongside stock Scaffolder. It validates contributed custom
fields, including duplicate/reserved names. Self-service opens `/create`, with
task history available from the native page. Collections and Git repositories
use the Content Management page contributions. The EE Definitions tab is owned by Content Management. EE lifecycle operations target
`content-management.execution-environments`.

Exports start clean to avoid stale generated lockfiles. Three backend exports
also explicitly embed the checkout's `portal-extension-common` contract library
through their embedded dependency closures. This keeps those exports aligned
with the selected source revision. Both workspace and packed modes use the same
selected artifacts and configuration. Generated native overlays are ignored by
Git and regenerated for the selected profile.

### Native permissions with real AAP

With `AAP_MOCK=0`, generated workspace and packed configurations enable
`ansible.rhaap.enforceTemplateAccess` and pass
`ENABLE_CORE_PERMISSIONS_OVERRIDE=true` to RHDH. Use compatible AAP backend,
catalog, authentication and automation exports from the same source revision,
including the automation module's `./template-access` frontend feature.
The real-AAP `core` profile includes this package so signed-in users can
publish their Controller access for templates ingested by the AAP catalog module.

Keep permissions enabled with an active RBAC policy. Existing users need
`ansible.templates.view` with the `use` action as well as the relevant native
Catalog/Scaffolder permissions. AAP-generated templates are additionally filtered
by the signed-in user's Controller access; Git templates retain native
Catalog/Scaffolder authorization. Existing policies, administrators and discovery
entries are preserved. When the selected plugins include Automation Content's
backend, permission discovery also includes `automation-content`.

Mock mode uses Guest identity and leaves Controller template-access enforcement
and the core-permissions override disabled. Use real AAP sign-in to validate
per-user Controller visibility. Regenerate configuration for the selected sign-in
mode; generated overlays are not committed.

## Selecting development plugins

These presets test optional composition; they are not production configuration,
permissions, or SDK restrictions. Production installations select dynamic
artifacts normally. For source-app presets and `app.packages.include`, use the
plugin repository's root README, not a production configuration guide.

- `PORTAL_PROFILE=full` is the default: 22–23 Portal packages, including
  AAP integration, content authoring, content management and APME.
- `PORTAL_PROFILE=scaffolder` selects 15–16 packages and omits APME and
  the optional Ansible overview/content-management plugins.
- `PORTAL_PROFILE=core` selects ten packages in mock mode and eleven with real
  AAP. It includes authentication and core services, plus `aap-module-automation`
  for real AAP. Content Management pages are absent in this selection.
- `PORTAL_ONLY=1` remains shorthand for the scaffolder preset when no profile
  is supplied. An explicit `full` conflicts with that flag; use `PORTAL_ONLY=0`
  when selecting full explicitly.

The full and scaffolder presets include `content-development` for EE authoring
and Build whenever its source package is present. They also include
`portal-scaffolder` while its source package provides the legacy routes.
Checkouts that have retired `portal-scaffolder` use the native Scaffolder and
a separate installation directory under `rhdh-local/generated/`.

### Preparing and starting a selection

Prerequisites: install dependencies in `PLUGIN_REPO`; use the development
checkout containing the workspace-selection helper and native export scripts.

1. Generate/export and check contracts without changing services:

   ```bash
   PORTAL_PROFILE=core PORTAL_ONLY=0 NFS_PREPARE_ONLY=1 make nfs-dev
   ```

2. Start that selection after successful preparation:

   ```bash
   PORTAL_PROFILE=core PORTAL_ONLY=0 SKIP_EXPORT=1 make nfs-dev
   ```

3. Check readiness and verify that omitted contributors are absent from both
   the installed artifacts and UI, rather than only hidden from navigation.
   Without an installed landing destination, `/` shows the neutral host page.
   Use the same selection variables when running parity, packing, or cache
   refresh commands.

Each preset has a separate installation root; workspace and packed modes are
also isolated. Additional package selections add a stable selection fingerprint
to those paths. Switching selections does not delete previous roots or volumes.
The generator supplies the current native navigation and preserves entitlement
policy. Presets do not grant access. Backend health alone does not prove page permissions or logout.

### Adding other workspace plugins

Register packages in `PLUGIN_REPO` under `workspaces/<workspace>/plugins/<name>`.
Select package names, not directory paths or URLs:

```bash
PORTAL_PROFILE=core PORTAL_ONLY=0 \
PORTAL_EXTRA_PLUGINS='@ansible/plugin-example,@ansible/plugin-example-backend' \
NFS_PREPARE_ONLY=1 make nfs-dev
```

The same selection drives export, workspace overlays, packed overlays, parity,
and installation. Replace the example names with real workspace packages;
then omit `NFS_PREPARE_ONLY=1` to start them. An extra package needs a frontend
or backend plugin/module Backstage role and an `export-dynamic` script using
the RHDH CLI. Frontend packages also need a native `./alpha` export. SDK
libraries are bundled dependencies, not standalone plugin selections. Shared
artifact directory basenames must be unique. APME's current frontend still
requires portal-scaffolder's repository pages.

`PORTAL_EXTRA_PLUGINS` accepts comma- or whitespace-separated names. It does not
require editing the preset inventory or publishing to npm. Unlike installation
selection, `EXPORT_PLUGINS` only limits incremental rebuilds: it never adds or
removes installed plugins. Keep all selected exports current after SDK changes.

## Validating SDK changes

### Prerequisites

- The plugin checkout is on the branch containing the changes to verify.
- Dependencies are installed for that checkout.
- The local RHDH/APME configuration above is available for integration checks.

### Procedure

1. Validate source changes in the plugin repository:

   ```bash
   cd /path/to/plugin-repository
   yarn tsc
   yarn lint:all
   yarn test
   yarn test:composition
   ```

   These checks cover the SDK and its consumers; successful dynamic discovery
   alone does not prove operation authorization or backend behavior.

   In automation-portal-local, validate selection, generated overlays, and
   bounded startup behavior with temporary command doubles:

   ```bash
   PLUGIN_REPO=/path/to/plugin-repository node --test scripts/nfs-composition.test.mjs
   ```

   For a Portal checkout using the separately built APME adapters, also set
   `APME_DYNAMIC_DIR` to the adapter export directory.

   These tests do not replace live RHDH or real-AAP acceptance.

2. Re-export the full installed package set after shared SDK, contract, or
   dependency changes:

   ```bash
   cd /path/to/automation-portal-local
   make nfs-dev
   ```

   Exports use RHDH CLI’s `--clean` option to regenerate dynamic output and its
   embedded-package lockfile. This prevents stale generated hashes from failing
   Yarn’s immutable install after source changes. The source lockfile is retained.

   Do not use `SKIP_EXPORT=1` after a branch switch or SDK change unless every
   affected export has already been rebuilt. Limit `EXPORT_PLUGINS` only when
   you know which host/contributor packages consume the changed code.

### Verification

Use the UI and parity checks below for native contributions. For backend SDK
changes, verify the affected registered operation's authorization, current
subject, organization, and entitlement behavior. Check backend health through
`/api/portal-health/status`; this is a backend aggregator, not a new UI page.

See the plugin checkout's `docs/next/portal-plugin-factory-implementation-guide.md`
and `docs/next/portal-sdk-nfs-composition.md` for the current contract and
remaining architecture work. This runbook does not claim content extraction
or full multi-organization session support is complete.

## Refreshing changed plugins

For frontend host or contribution changes, refresh the paired host/contributor builds:

```bash
cd /path/to/automation-portal-local
EXPORT_PLUGINS='portal-core portal-scaffolder backstage-apme' make nfs-dev
```

For a navigation-only change:

```bash
EXPORT_PLUGINS='portal-core' make nfs-dev
```

Only skip exports when all installed `dist-dynamic` artifacts are current:

```bash
SKIP_EXPORT=1 make nfs-dev
```

To install packed exports instead of workspace directories on the same image:

```bash
SKIP_EXPORT=1 NFS_PACKAGE_MODE=packed make nfs-dev
```

This packs current exports into `local-plugins/portal-nfs` and uses a separate packed installation directory. Existing legacy archives and database volumes are preserved. Return to workspace mode with `SKIP_EXPORT=1 make nfs-dev` (omit `NFS_PACKAGE_MODE=packed`).

Use the native script rather than assuming legacy `make dev`, `make reload`, or `make start` select the native overlays.

## Sidebar configuration

### Native header integration

All three local selections install `@ansible/portal-rhdh` for profile-menu
contributions. The global Create button is removed. Page-specific actions stay
with their owning page and do not use a global Create contribution API.

For real AAP (`AAP_MOCK=0`), the generator applies these native extension settings:

```yaml
app:
  extensions:
    - gh-component:global-header/self-service-button: false
    - gh-menu-item:global-header/logout: false
    - app-profile-menu-item:app/aap-logout: true
```

AAP logout is opt-in in the AAP auth module. Mock mode instead enables stock
`gh-menu-item:global-header/logout` and disables the AAP contribution because
the mock has no OIDC end-session endpoint. Stock logout clears Portal auth.
The global Create button is disabled in both modes. The source app uses its
own header and does not install this RHDH-specific adapter.

The generic `gh-menu-item:portal-rhdh/profile` attachment renders accepted
`AppProfileMenuItemBlueprint` navigation and lazy UI actions. New plugin items
require no edits to the adapter. Profile actions declare either authenticated
UI access or a required permission; backend mutations still use registered
operations. The host checks visibility before loading action code and isolates
failures from sibling items.

Enable the AAP-owned `app-profile-menu-item:app/aap-logout` entry above and rebuild
the host, adapter, and auth artifacts together. `portal-rhdh` has no AAP dependency.
Keep stock logout when not opting in to AAP logout. The source app uses its own
generic profile renderer and explicitly installs the AAP profile declaration.
For real AAP logout, the deployment must advertise `/o/logout/` as its OIDC
end-session endpoint. Register the serialized Portal `app.baseUrl`
(`new URL(appBaseUrl).href`) in the OAuth application's **Post Logout Redirect
URIs**: `http://localhost:7007/` for RHDH,
and `http://localhost:3000/` for the source app. The field accepts space-separated
URLs. Keep the configured OAuth environment's public `host` and `clientId`
aligned with that application; the private token host and client secret are not
exposed by the frontend auth schema. Restart/re-export after schema changes.
Sign out clears Portal auth, opens AAP's confirmation screen, and returns to
Portal sign-in after confirmation. Cancelling does not end the AAP browser
session. The mock-backed preset does not certify this real-AAP flow. Neither
the SDK nor this harness modifies gateway-wide logout allowlists.

### Sidebar layout

`scripts/prepare-nfs.mjs` owns the generated `overlay/app-config.portal.nfs.yaml`. Edit the generator rather than a generated file that will be overwritten on the next start.

The complete navigation override is:

```yaml
app:
  extensions:
    - nav-content:app/sidebar: false
    - nav-content:app/portal: true
portal:
  navigation:
    topOffset: 64
    items:
      - id: ansible
        page: page:ansible
        title: Ansible
      - id: templates
        path: /create
        title: Self-service
      - id: execution-environments
        page: page:automation-content/ee
        title: Execution Environments
      - id: collections
        page: page:automation-content/collections
        title: Collections
      - id: repositories
        page: page:automation-content/repositories
        title: Git repositories
      - id: administration
        title: Administration
        placement: bottom
        children:
          - id: rbac
            path: /rbac
            title: RBAC
      - id: settings
        path: /settings
        title: Settings
        placement: bottom
```

Disabling the stock attachment is necessary because the native navigation content input accepts one component. The generated top offset is 64px to clear the fixed RHDH header. Without a landing override, the app root redirects to Self-service only when installed; otherwise it shows the neutral host fallback. The host selects discovered navigation items by exact route or page extension ID in configured order; it does not invent missing entries or grant permissions. Unlisted routes and their APIs remain installed. The duplicate `/portal/catalog`, `/portal/entity/...`, and `/portal/start` routes are removed, not merely hidden.

For a minimal direct Administration link, use:

```yaml
portal:
  navigation:
    items:
      - id: administration
        path: /rbac
        title: Administration
        placement: bottom
```

To switch a group to a direct link, remove `children` and supply exactly one `path` or `page` selector. Groups require a title and child links; they cannot also specify a route. Missing child pages are omitted, and empty groups are hidden. IDs and route targets must be unique. The older `paths` and `bottomPaths` settings remain a fallback only when `items` is absent. Icons come from native page declarations; the restored self-service icons match the legacy sidebar. Group icons currently inherit the first available child icon, and icon overrides are not a navigation config field.

## Verification

1. Check RHDH readiness:

   ```bash
   curl -fsS http://localhost:7007/healthcheck
   ```

   Expected: HTTP 200 after initialization.

2. Verify the dev/tarball configuration contract:

   ```bash
   PLUGIN_REPO=/path/to/plugin-repository node scripts/check-nfs-parity.mjs
   ```

   Expected: the selected profile's dev/tarball contracts match. The full profile includes 22–23 Portal packages depending on the checkout.

3. After sign-in, verify the full-profile sidebar order is Ansible, Self-service, Execution Environments, Collections, Git repositories, then Administration and Settings at the bottom. Administration expands to show RBAC; Settings remains separate. Verify the old `/portal` routes show the standard not-found page and the header logo leads to Self-service.
4. Open the repository catalog and verify Add repository, Quality, Quality settings, and Violations. Open a supported repository to verify Quality, Quality activity, Dependencies, and the overview card.
5. Inspect a registration workflow without submitting it unless you intend to create Catalog data. Open task history through the native Self-service Tasks tab and verify task details at `/create/tasks/:taskId`. The legacy History route and its compatibility exports are not installed.

## Removal behavior

Confirmed deregistration removes a manually registered Catalog entry, not the underlying Git repository or APME project/history. Catalog cleanup is asynchronous. The native action retries Catalog reads before refreshing the list or leaving the entity page. If cleanup remains pending or the verification read fails, Check catalog removal repeats only the reads; it does not resubmit the mutation. Do not treat a permissions or transport error as confirmed absence.

## Troubleshooting

**App startup reports multiple navigation content attachments**

Enable only the Portal navigation attachment and disable `nav-content:app/sidebar`, as shown above. Regenerate the overlay and restart RHDH.

**The first sidebar link is hidden or clicks the header logo**

Set the fixed-header clearance with `portal.navigation.topOffset: 64` in the local generator. Other hosts without a fixed header can omit it.

**A new native bundle fails despite a successful export**

Inspect `/tmp/anstrat-rhdh-export-<plugin>.log` and the installer:

```bash
podman logs --tail 80 rhdh-plugins-installer
```

Re-export the host and contributor together. Reproducible installer timestamps can produce stale weak ETags for same-sized Module Federation metadata. The native start script runs `scripts/refresh-nfs-cache.mjs`; use that existing cache-validator step rather than clearing data volumes.

**RHDH restart fails because its installer dependency is stopped**

Podman Compose retains the one-shot installer as a runtime dependency. The native script validates container ownership, recreates only this checkout's app/installer runtime containers, waits for a successful installer exit, refreshes metadata, and starts RHDH. It refuses containers owned by another checkout. Verify health and the displayed navigation rather than relying on export success.

**Configured navigation is empty**

Nested navigation configuration must be frontend-visible. The host schema uses `@deepVisibility frontend` for `portal.navigation.items`. Re-export portal-core after a schema change, and restart the source dev server after changing config or schemas. A browser refresh alone does not reload the dev server's cached configuration.

**APME scan submission succeeds but no assessment completes**

Inspect APME engine/dependency logs. The previously observed scan aborted on unavailable collection dependencies. That is distinct from native discovery or operation submission. The current mock Galaxy HTTP URL is also incompatible with the gateway's HTTPS-only server validation; do not disable that validation to make acceptance pass.

## Scope and safety

Validation targets `next-2.1` only. Earlier packed content checks used mock AAP authentication, native registration/deregistration and existing APME project preservation. Separately, the source NFS app was exercised with real AAP login and completed scan-only operations on the existing `my-ns-my-col` test repository. Its persisted scan count increased from two to four with one finding, and the selected Quality summary refreshed automatically. No remediation, branch, or PR was applied.

Earlier manual real-AAP overrides exercised sign-in and a single native Sign out item before this generator support was added. The current profile-only header and generated real-AAP mode require fresh live acceptance. Configuration and startup regression tests run without contacting AAP or changing containers. Intermittent token-exchange/revocation transport errors were observed in earlier checks. A browser redirect alone is not proof that server-side revocation succeeded. These checks are not evidence of a successful scan of every repository.

Content extraction/query/write/picker migration is not delivered by NFS composition. The source development app defaults to NFS and retains `?portalFrontend=legacy` as an explicit fallback; that selector does not apply to the RHDH container's app shell.

Keep services running for manual verification. Do not use `make clean`, volume deletion, or APME wipe commands as a refresh mechanism.
