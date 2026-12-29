// Round-trips the site's QR encoder through a decoder.
//
// The encoder is pure JavaScript with no dependencies; the decoder used here is
// the reference implementation from jsQR, fetched once into a temporary
// directory. Without network access the check reports that it could not run and
// exits 0, so an offline build is not a failing build.
import { spawnSync } from "node:child_process";
import { mkdtempSync, cpSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = resolve(import.meta.dirname, "..", "..");
const qrPath = join(root, "docs", "website", "assets", "qr.js");

const scratch = mkdtempSync(join(tmpdir(), "kagistore-qr-"));
const install = spawnSync("npm", ["install", "--silent", "--no-fund", "--no-audit",
  "jsqr@1.4.0"], { cwd: scratch, encoding: "utf8" });
if (install.status !== 0) {
  console.log("qr round trip skipped: jsqr is not available offline");
  process.exit(0);
}

const jsQRModule = await import(pathToFileURL(join(scratch, "node_modules", "jsqr", "dist", "jsQR.js")).href);
const jsQR = jsQRModule.default || jsQRModule;

await import(pathToFileURL(qrPath).href);
const KagiQR = globalThis.KagiQR;
if (!KagiQR) {
  console.error("the site's QR module did not expose KagiQR");
  process.exit(1);
}

function decode(text) {
  const matrix = KagiQR.matrix(text);
  if (!matrix) { return "ENCODE-FAIL"; }
  const scale = 4;
  const quiet = 4;
  const dimension = matrix.length + quiet * 2;
  const width = dimension * scale;
  const pixels = new Uint8ClampedArray(width * width * 4).fill(255);
  for (let y = 0; y < width; y += 1) {
    for (let x = 0; x < width; x += 1) {
      const gx = Math.floor(x / scale) - quiet;
      const gy = Math.floor(y / scale) - quiet;
      const dark = gx >= 0 && gy >= 0 && gx < matrix.length && gy < matrix.length
        && matrix[gy][gx] === 1;
      const index = (y * width + x) * 4;
      const value = dark ? 0 : 255;
      pixels[index] = value;
      pixels[index + 1] = value;
      pixels[index + 2] = value;
      pixels[index + 3] = 255;
    }
  }
  const result = jsQR(pixels, width, width);
  return result ? result.data : "DECODE-FAIL";
}

const samples = [
  "a",
  "https://iyanmahbub.github.io/KagiStore/install.html",
  "https://iyanmahbub.github.io/KagiStore/ota/",
  "https://iyanmahbub.github.io/KagiStore/bootstrap/install.sh",
  "kagistore://source?url=https%3A%2F%2Fiyanmahbub.github.io%2FKagiStore%2Fapp-repo.json",
  "kagistore://install?url=https%3A%2F%2Fexample.com%2FApp.ipa&lc=1",
  "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fmanifest.plist",
];
for (let length = 4; length <= 200; length += 12) {
  samples.push("k".repeat(length));
}

let failures = 0;
for (const sample of samples) {
  const decoded = decode(sample);
  if (decoded !== sample) {
    failures += 1;
    console.error(`round trip failed at version ${KagiQR.version(sample)}: ${sample.slice(0, 40)}`);
  }
}
if (failures > 0) {
  process.exit(1);
}
console.log(`all round trips decoded (${samples.length} samples)`);
