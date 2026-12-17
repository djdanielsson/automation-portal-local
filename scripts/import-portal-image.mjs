import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import path from "node:path";

const [extracted, destination, image, digest] = process.argv.slice(2);
const readJson = (file) => JSON.parse(readFileSync(file, "utf8"));
const inventory = readJson(path.join(extracted, "portal-release/release-inventory.json"));
if (inventory.profile !== "portal" || !inventory.completeProfile) {
  throw new Error(`Expected a complete Portal plugin image: ${image}`);
}
mkdirSync(destination);
for (const artifact of inventory.artifacts) {
  const name = artifact.name.replace(/^@ansible\/(?:backstage-plugin-|plugin-)?/, "");
  if (!/^[a-z0-9-]+$/.test(name) || !/^[a-z0-9-]+$/.test(artifact.directory)) {
    throw new Error(`Invalid plugin in the Portal image inventory: ${artifact.name}`);
  }
  const directory = path.join(extracted, artifact.directory);
  const manifest = readJson(path.join(directory, "package.json"));
  if (manifest.name !== artifact.package || manifest.version !== artifact.version) {
    throw new Error(`Portal plugin does not match the image inventory: ${artifact.name}`);
  }
  const plugin = path.join(destination, name);
  mkdirSync(plugin);
  renameSync(directory, path.join(plugin, "dist-dynamic"));
}
writeFileSync(path.join(destination, "source.json"), `${JSON.stringify({
  image, digest, sourceRevision: inventory.sourceRevision,
}, null, 2)}\n`);
