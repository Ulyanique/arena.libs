// Minimal Node.js smoke test: ESM, crypto, fs, timers.
import { createHash } from "node:crypto";
import { writeFileSync, rmSync } from "node:fs";

const digest = createHash("sha256").update("arena").digest("hex").slice(0, 12);
const tmp = "/tmp/arena-node-smoke.txt";
writeFileSync(tmp, digest);
rmSync(tmp);

console.log(
  JSON.stringify({ node: process.version, platform: process.platform, sha256: digest })
);
