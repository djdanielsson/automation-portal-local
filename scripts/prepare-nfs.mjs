import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import {
  resolveProfile,
  deploymentPlugins,
  profilePaths,
  platformEntriesFor,
  usesAapMock,
  usesGuestSignIn,
  requiresApme,
  verifyPluginRef,
  pluginSourceDir,
} from "./nfs-composition.mjs";
import {
  configureMockAap,
  configureNfsNavigation,
  mockAapInternalUrl,
  mockAapServiceEnvironment,
} from "./nfs-config.mjs";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const repo = process.env.PLUGIN_REPO;
const packedMode = process.env.NFS_PACKAGE_MODE === "packed";
const mockAap = usesAapMock();
const guestSignIn = usesGuestSignIn();
const platformEntries = platformEntriesFor();
if (!repo || !fs.existsSync(path.join(repo, "workspaces")))
  throw new Error(
    "PLUGIN_REPO must point to the development workspace checkout"
  );
const require = createRequire(path.join(repo, "package.json"));
const yaml = require("js-yaml");
export const profile = resolveProfile();
export const plugins = deploymentPlugins();
const source = verifyPluginRef();
const paths = profilePaths(profile, packedMode);
const withApme = requiresApme(plugins);
const portalImage = process.env.NFS_PORTAL_ARTIFACT_DIR
  ? JSON.parse(fs.readFileSync(path.join(process.env.NFS_PORTAL_ARTIFACT_DIR, "source.json"), "utf8"))
  : undefined;
const apmeSource = withApme && process.env.APME_DYNAMIC_DIR
  ? JSON.parse(fs.readFileSync(path.join(process.env.APME_DYNAMIC_DIR, "source.json"), "utf8"))
  : undefined;
if (apmeSource && source && apmeSource.portalCommit !== source.commit) {
  throw new Error(`The APME exports were built against Portal ${apmeSource.portalCommit}; rebuild them against ${source.commit}.`);
}
const apmeNetwork = withApme ? process.env.APME_NETWORK : undefined;
const dump = (value) => yaml.dump(value, { lineWidth: -1, noRefs: true });
const save = (relative, value) =>
  fs.writeFileSync(path.join(root, relative), dump(value));
const portalCompose = yaml.load(
  fs.readFileSync(path.join(root, "overlay/compose.portal.yaml"), "utf8")
);
// Podman supplies host.containers.internal itself. An explicit host-gateway
// entry can fail when Podman Machine resolves that hostname through DNS.
delete portalCompose.services.rhdh.extra_hosts;
save("overlay/compose.portal.nfs-base.yaml", portalCompose);
const config = yaml.load(
  fs.readFileSync(path.join(root, "overlay/app-config.portal.yaml"), "utf8")
);
// RHDH 2.1 discovers frontend features, not legacy routes/mountPoints/API factories.
delete config.dynamicPlugins;
delete config.auth.signInPage;
const configuredApmeBaseUrl =
  process.env.APME_BASE_URL ||
  config.ansible.apme?.baseUrl ||
  "http://host.containers.internal:8080";
const normalizedApmeBaseUrl = configuredApmeBaseUrl.replace(/\/+$/, "");
// Loopback resolves inside the RHDH container, not on the host running APME.
const apmeBaseUrlForRhdh = [
  "http://localhost:8080",
  "http://127.0.0.1:8080",
].includes(normalizedApmeBaseUrl)
  ? "http://host.containers.internal:8080"
  : configuredApmeBaseUrl;
config.ansible.apme = {
  ...config.ansible.apme,
  enabled: withApme,
  baseUrl: apmeBaseUrlForRhdh,
};
if (mockAap) {
  configureMockAap(config);
  config.catalog.providers.rhaap.development.orgs = ["Default"];
  config.catalog.providers.rhaap.development.multiOrgEnabled = false;
} else {
  // Keep real credentials as environment references and retain organization policy.
  for (const provider of Object.values(config.auth.providers.rhaap)) {
    provider.tokenHost ??= "${AAP_HOST_URL}";
  }
}
// Null masks the Guest provider inherited from rhdh-local's base config.
if (!guestSignIn) config.auth.providers.guest = null;
config.app.extensions = [
  // Backstage checks the first sign-in attachment when deciding to require login.
  ...(guestSignIn
    ? [{ "sign-in-page:app": true }, { "sign-in-page:app/rhaap": false }]
    : [{ "sign-in-page:app/rhaap": true }, { "sign-in-page:app": false }]),
  { "nav-content:app/sidebar": false },
  { "nav-content:app/portal": true },
  { "sub-page:automation-content/images": true },
  { "sub-page:automation-content/ee-definitions": true },
  { "sub-page:scaffolder/actions": false },
  { "sub-page:scaffolder/editor": false },
  { "sub-page:scaffolder/templating-extensions": false },
  // The mock has no OIDC end-session endpoint, so retain stock Portal-only logout.
  { "gh-component:global-header/self-service-button": false },
  { "gh-menu-item:global-header/logout": mockAap },
  { "app-profile-menu-item:app/aap-logout": !mockAap },
];
if (
  plugins.some(([, name]) => name === "content-development") &&
  !plugins.some(([, name]) => name === "portal-scaffolder") &&
  plugins.some(([, name]) => name === "portal-scaffolder-module")
) {
  config.app.routes ??= {};
  config.app.routes.bindings ??= {};
  // Move registration from the stock Scaffolder button to the Portal header action.
  config.app.routes.bindings["scaffolder.registerComponent"] =
    "portal.disabledScaffolderRegistration";
  config.app.extensions.push(
    { "page:scaffolder/legacy-self-service": true },
    { "plugin-header-action:scaffolder/register-existing-component": true }
  );
}
config.portal = {
  ...config.portal,
  entitlements: config.portal?.entitlements ?? {
    grants: withApme
      ? [{ id: "apme.scanning", organizations: ["default"] }]
      : [],
  },
};
// Filter navigation only: preserve platform APIs and direct compatibility routes.
configureNfsNavigation(config);
if (portalImage && !plugins.some(([, name]) => name === "backstage-rhaap")) {
  config.portal.navigation.items = config.portal.navigation.items.filter(({ id }) => id !== "ansible");
}
// EE lifecycle operations must use the owner of the split catalog provider.
config.ansible.ee = {
  ...config.ansible.ee,
  catalogProviderId: "content-management.execution-environments",
};
// Enforce caller-specific Controller access with real AAP.
config.ansible.rhaap.enforceTemplateAccess = !mockAap;
config.permission.rbac.pluginsWithPermission = [
  ...new Set([
    ...(config.permission.rbac.pluginsWithPermission ?? []),
    "catalog",
    "scaffolder",
    "permission",
    "portal-operations",
    ...(plugins.some(([, name]) => name === "automation-content-backend")
      ? ["automation-content"]
      : []),
  ]),
];
if (!withApme) {
  config.catalog.locations = (config.catalog.locations ?? []).filter(
    (location) => !location.target?.includes("apme-register-git-repository")
  );
}
fs.mkdirSync(path.dirname(path.join(root, paths.source)), { recursive: true });
fs.writeFileSync(
  path.join(root, paths.source),
  `${JSON.stringify(
    {
      profile,
      expectedRef: source?.ref ?? null,
      commit: source?.commit ?? null,
      ...(portalImage ? { portalImage } : {}),
      ...(apmeSource ? { apme: apmeSource } : {}),
    },
    null,
    2
  )}\n`
);
save(paths.config, config);
const mounts = plugins.map(([workspace, name]) => {
  const source = workspace === "apme" && process.env.APME_DYNAMIC_DIR
    ? `\${APME_DYNAMIC_DIR}/${name}`
    : workspace !== "apme" && process.env.NFS_PORTAL_ARTIFACT_DIR
      ? `\${NFS_PORTAL_ARTIFACT_DIR}/${name}`
      : `\${PLUGIN_REPO}/workspaces/${workspace}/plugins/${name}`;
  return `${source}/dist-dynamic:/opt/app-root/src/local-plugins/portal-nfs/${name}:ro,z`;
});
// Distinct installation roots prevent omitted plugins surviving a profile change.
const installed = `./${paths.installed}`;
const services = {
  ...(mockAap
    ? {
        "aap-mock": {
          environment: mockAapServiceEnvironment(),
        },
      }
    : {}),
  "install-dynamic-plugins": {
    environment: { NODE_TLS_REJECT_UNAUTHORIZED: "1" },
    volumes: [
      `${installed}:/dynamic-plugins-root:z`,
      `../${
        packedMode ? paths.packed : paths.dev
      }:/opt/app-root/src/configs/dynamic-plugins/dynamic-plugins.override.yaml:ro,z`,
      ...(packedMode
        ? [
            `../${paths.artifacts}:/opt/app-root/src/local-plugins/portal:ro,z`,
          ]
        : mounts),
    ],
  },
  rhdh: {
    depends_on: {
      db: { condition: "service_healthy" },
      ...(mockAap ? { "aap-mock": { condition: "service_healthy" } } : {}),
    },
    networks: ["default", ...(apmeNetwork ? ["apme"] : [])],
    environment: {
      NODE_TLS_REJECT_UNAUTHORIZED: "1",
      ENABLE_CORE_PERMISSIONS_OVERRIDE: String(!mockAap),
      AAP_PUBLIC_URL: mockAap
        ? "${AAP_PUBLIC_URL:-http://localhost:8099}"
        : "${AAP_PUBLIC_URL}",
      AAP_HOST_URL: mockAap ? mockAapInternalUrl() : "${AAP_HOST_URL}",
      AAP_TOKEN: mockAap ? "${AAP_TOKEN:-local-mock-token}" : "${AAP_TOKEN}",
      OAUTH_CLIENT_ID: mockAap
        ? "${OAUTH_CLIENT_ID:-portal-local-mock}"
        : "${OAUTH_CLIENT_ID}",
      OAUTH_CLIENT_SECRET: mockAap
        ? "${OAUTH_CLIENT_SECRET:-portal-local-mock-secret}"
        : "${OAUTH_CLIENT_SECRET}",
    },
    volumes: [
      `${installed}:/opt/app-root/src/dynamic-plugins-root:z`,
      `../${paths.config}:/opt/app-root/src/configs/app-config/app-config.local.yaml:ro,z`,
      ...(packedMode ? [] : mounts),
    ],
  },
};
save(paths.compose, {
  services,
  networks: {
    default: {},
    ...(apmeNetwork ? { apme: { external: true, name: apmeNetwork } } : {}),
  },
});
const entries = plugins.map(([, name]) => ({
  package: `./local-plugins/portal-nfs/${name}`,
  disabled: false,
}));
entries[0].sharedPackages = [
  "@ansible/portal-extension-api",
  "@ansible/portal-extension-host",
];
// Stock RHDH RBAC provides its own native frontend feature. Keep the existing
// permission policy/admin identities; installing the UI does not add grants.
const dev = {
  includes: ["dynamic-plugins.default.yaml"],
  plugins: [...entries, ...platformEntries],
};
save(paths.dev, dev);
const packed = entries.map((entry) => {
  const name = entry.package.split("/").at(-1);
  const [workspace] = plugins.find(([, plugin]) => plugin === name);
  const pkg = JSON.parse(
    fs.readFileSync(
      path.join(
        pluginSourceDir(workspace, name),
        "dist-dynamic/package.json"
      )
    )
  );
  return {
    ...entry,
    package: `./local-plugins/portal/${pkg.name
      .replace(/^@/, "")
      .replaceAll("/", "-")}-${pkg.version}.tgz`,
  };
});
save(paths.packed, {
  ...dev,
  plugins: [...packed, ...platformEntries],
});
fs.mkdirSync(path.join(root, "rhdh-local", installed), { recursive: true });
const marker = path.join(
  root,
  "rhdh-local",
  installed,
  "app-config.dynamic-plugins.yaml"
);
if (!fs.existsSync(marker)) fs.writeFileSync(marker, "{}\n");
if (withApme) {
  const template = path.join(
    pluginSourceDir("apme", "backstage-apme"),
    "templates/apme-register-git-repository"
  );
  fs.cpSync(
    template,
    path.join(root, "rhdh-local/configs/catalog/apme-register-git-repository"),
    { recursive: true }
  );
}
console.log(
  `Prepared ${profile} native deployment configuration and matching dev/tarball contracts; no catalog or APME data removed.`
);
