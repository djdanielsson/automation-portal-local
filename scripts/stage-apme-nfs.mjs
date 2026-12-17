import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  cpSync,
  existsSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";

const [portalPath, apmePath, artifactsPath] = process.argv.slice(2);
if (!portalPath || !apmePath || !artifactsPath) {
  throw new Error(
    "Usage: node scripts/stage-apme-nfs.mjs PORTAL_CUTOVER_CHECKOUT APME_REPO PACKED_ARTIFACTS",
  );
}
const portal = path.resolve(portalPath);
const apme = path.resolve(apmePath);
const artifacts = path.resolve(artifactsPath);
const readJson = (file) => JSON.parse(readFileSync(file, "utf8"));
const writeJson = (file, data) =>
  writeFileSync(file, `${JSON.stringify(data, null, 2)}\n`);
const revision = (checkout) =>
  execFileSync("git", ["-C", checkout, "rev-parse", "HEAD"], {
    encoding: "utf8",
  }).trim();

const workspace = "workspaces/apme-adapters";
const output = path.join(portal, workspace, "plugins");
const manifestFile = path.join(portal, "package.json");
const manifest = readJson(manifestFile);
const app = readJson(
  path.join(portal, "workspaces/portal-core/packages/app/package.json"),
);
const backend = readJson(
  path.join(portal, "workspaces/portal-core/packages/backend/package.json"),
);
if (
  existsSync(path.join(portal, "workspaces/apme")) ||
  !app.dependencies["@apme/portal-plugin"] ||
  !backend.dependencies["@apme/portal-plugin-backend"]
) {
  throw new Error(
    "Apply the APME adoption patch and remove workspaces/apme in an isolated Portal checkout first.",
  );
}

const release = readJson(path.join(artifacts, "manifest.json"));
const version = release.version;
const portalCommit = revision(portal);
const frontendPackage = "@apme/portal-plugin";
const adapterDependencies = new Map([
  [frontendPackage, app.dependencies[frontendPackage]],
  ["@apme/portal-plugin-backend", backend.dependencies["@apme/portal-plugin-backend"]],
]);
if (
  release.dependencyMode !== "local-verification" ||
  !version ||
  release.commit !== revision(apme)
) {
  throw new Error(
    "Build the local APME Portal tarballs with portal-pack-smoke first.",
  );
}
for (const artifact of release.artifacts) {
  const file = path.join(artifacts, artifact.file);
  const sha256 = createHash("sha256").update(readFileSync(file)).digest("hex");
  if (sha256 !== artifact.sha256)
    throw new Error(`APME archive checksum mismatch: ${artifact.file}`);
  if (adapterDependencies.has(artifact.name)) {
    if (adapterDependencies.get(artifact.name) !== `file:${file}`) {
      throw new Error(`The cutover checkout must import ${file}.`);
    }
    const build = JSON.parse(
      execFileSync("tar", ["-xOf", file, "package/dist/build.json"], {
        encoding: "utf8",
      }),
    );
    if (build.portalRevision !== portalCommit) {
      throw new Error(
        `Build ${artifact.file} against Portal ${portalCommit} before importing it.`,
      );
    }
    adapterDependencies.delete(artifact.name);
  }
}
if (adapterDependencies.size) throw new Error("Both APME Portal adapters are required.");

const frontend = path.join(output, "backstage-apme");
mkdirSync(path.join(frontend, "src"), { recursive: true });
writeJson(path.join(frontend, "package.json"), {
  name: "@apme/portal-rhdh",
  version,
  license: "Apache-2.0",
  backstage: { role: "frontend-plugin", pluginId: "apme" },
  main: "src/index.ts",
  types: "src/index.ts",
  exports: { ".": "./src/index.ts", "./alpha": "./src/alpha.ts" },
  files: ["dist"],
  configSchema: "config.d.ts",
  dependencies: { [frontendPackage]: app.dependencies[frontendPackage] },
  peerDependencies: {
    "@ansible/portal-extension-api": "workspace:^",
    "@ansible/portal-extension-host": "workspace:^",
    react: "^18.3.1",
    "react-dom": "^18.3.1",
    "react-router-dom": "^6.30.6",
  },
});
writeFileSync(
  path.join(frontend, "src/index.ts"),
  `export { apmeManifest } from '${frontendPackage}/manifest';\n`,
);
writeFileSync(
  path.join(frontend, "src/alpha.ts"),
  `export { default } from '${frontendPackage}/alpha';\n`,
);
const adapterSource = path.join(apme, "frontend/portal");
cpSync(
  path.join(adapterSource, "config.d.ts"),
  path.join(frontend, "config.d.ts"),
);
cpSync(
  path.join(adapterSource, "templates"),
  path.join(frontend, "templates"),
  { recursive: true },
);

const workspaceGlob = `${workspace}/plugins/*`;
if (!manifest.workspaces.packages.includes(workspaceGlob)) {
  manifest.workspaces.packages.push(workspaceGlob);
}
// D3 transitions extend the selection prototype. Keep the graph's D3
// packages on the APME lockfile versions so they share that prototype in RHDH.
const apmeLock = readJson(path.join(apme, "package-lock.json"));
for (const dependency of ["d3-selection", "d3-transition", "d3-zoom"]) {
  const locked = apmeLock.packages[`node_modules/${dependency}`]?.version;
  if (locked) (manifest.resolutions ??= {})[dependency] = locked;
}
writeJson(manifestFile, manifest);
const tsconfigFile = path.join(portal, "tsconfig.json");
const tsconfig = readJson(tsconfigFile);
const sourceGlob = `${workspaceGlob}/src`;
if (!tsconfig.include.includes(sourceGlob)) {
  tsconfig.include.push(sourceGlob);
  writeJson(tsconfigFile, tsconfig);
}
writeJson(path.join(output, "source.json"), {
  commit: release.commit,
  portalCommit,
  version,
});
