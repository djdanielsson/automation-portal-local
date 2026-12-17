import { execFileSync } from "node:child_process";
import {
  mkdtempSync,
  readFileSync,
  readdirSync,
  renameSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";

const [base, checkout] = process.argv.slice(2);
const content = path.join(checkout, "workspaces/content-management/plugins/automation-content");
const source = JSON.parse(readFileSync(path.join(base, "source.json"), "utf8"));

// The repository overview and its patched host menu are bundled into this frontend.
execFileSync("corepack", ["yarn", "export-dynamic", "--clean"], {
  cwd: content,
  stdio: "inherit",
});

const staging = mkdtempSync(path.join(checkout, ".portal-beta-plugins-"));
try {
  for (const entry of readdirSync(base, { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const target = entry.name === "automation-content"
      ? content
      : path.join(base, entry.name);
    symlinkSync(target, path.join(staging, entry.name), "dir");
  }
  writeFileSync(path.join(staging, "source.json"), `${JSON.stringify({
    ...source,
    localPluginOverrides: ["automation-content"],
  }, null, 2)}\n`);
  renameSync(staging, path.join(checkout, "portal-beta-plugins"));
} finally {
  rmSync(staging, { recursive: true, force: true });
}
