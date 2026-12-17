import { execFileSync } from "node:child_process";
import { readFileSync, mkdirSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";

const [portalPath, apmePath] = process.argv.slice(2);
if (!portalPath || !apmePath) {
  throw new Error(
    "Usage: node scripts/export-apme-nfs.mjs PORTAL_CUTOVER_CHECKOUT APME_REPO",
  );
}
const portal = path.resolve(portalPath);
const apme = path.resolve(apmePath);
const output = path.join(portal, "workspaces/apme-adapters/plugins");
const readJson = (file) => JSON.parse(readFileSync(file, "utf8"));
const writeJson = (file, data) =>
  writeFileSync(file, `${JSON.stringify(data, null, 2)}\n`);
const { version } = readJson(path.join(output, "source.json"));
const sourceRequire = createRequire(path.join(apme, "package.json"));
const backendRequire = createRequire(
  path.join(portal, "workspaces/portal-core/packages/backend/package.json"),
);
const { build } = sourceRequire("esbuild");
const { loadConfigSchema } = sourceRequire("@backstage/config-loader");

const frontend = path.join(output, "backstage-apme");
execFileSync("corepack", ["yarn", "tsc", "--pretty", "false"], {
  cwd: portal,
  stdio: "inherit",
});
execFileSync(
  "corepack",
  ["yarn", "run", "-T", "rhdh-cli", "plugin", "export", "--clean"],
  {
    cwd: frontend,
    stdio: "inherit",
  },
);
const frontendManifest = path.join(frontend, "dist-dynamic/package.json");
const exported = readJson(frontendManifest);
if (exported.backstage.features?.["./alpha"] !== "@backstage/FrontendPlugin") {
  throw new Error(
    "RHDH export did not register the APME Portal frontend feature.",
  );
}
// Federation assets contain the local tarball's frontend code.
delete exported.dependencies;
writeJson(frontendManifest, exported);

const schema = (
  await loadConfigSchema({
    dependencies: [],
    packagePaths: [path.join(frontend, "package.json")],
  })
).serialize();
for (const [entry, directory] of [
  ["catalog", "catalog-backend-module-apme"],
  ["scaffolder", "scaffolder-backend-module-apme"],
]) {
  const destination = path.join(output, directory, "dist-dynamic");
  const dist = path.join(destination, "dist");
  mkdirSync(dist, { recursive: true });
  // Keep the host's Backstage services shared and embed the selected Portal SDK implementation.
  await build({
    entryPoints: [
      backendRequire.resolve(`@apme/portal-plugin-backend/${entry}`),
    ],
    outfile: path.join(dist, "index.cjs"),
    bundle: true,
    format: "cjs",
    platform: "node",
    target: "node22",
    external: [
      "@backstage/*",
      "express",
      "express-promise-router",
      "undici",
      "ajv",
    ],
    alias: {
      "@ansible/portal-plugin-node": path.join(
        portal,
        "workspaces/portal-core/plugins/portal-plugin-node/src/index.ts",
      ),
    },
  });
  writeJson(path.join(destination, "package.json"), {
    name: `@apme/portal-${entry}-backend-module-dynamic`,
    version,
    license: "Apache-2.0",
    backstage: { role: "backend-plugin-module", pluginId: entry },
    main: "dist/index.cjs",
    files: ["dist"],
    configSchema: "dist/.config-schema.json",
  });
  writeJson(path.join(dist, ".config-schema.json"), schema);
}
console.log(`Exported APME's three RHDH plugins to ${output}`);
