import { createHash, createPrivateKey, createPublicKey, sign } from "node:crypto";
import { open, readFile } from "node:fs/promises";
import { parseArgs } from "node:util";

const maximumVersionComponent = 9223372036854775807n;
const integerPattern = /^(0|[1-9][0-9]*)$/u;

function parsedComponents(value, allowedLengths) {
  const parts = value?.split(".") ?? [];
  if (!allowedLengths.includes(parts.length) ||
      parts.some((part) => !integerPattern.test(part) ||
        part.length > 19 || BigInt(part) > maximumVersionComponent)) {
    return null;
  }
  return parts;
}

function positiveInteger(value, option) {
  const number = Number(value);
  if (!integerPattern.test(value ?? "") || !Number.isSafeInteger(number) || number <= 0) {
    throw new Error(`--${option} must be a positive integer`);
  }
  return number;
}

function secureURL(value, option) {
  const parts = /^https:\/\/([^/?#]+)(?:[/?].*)?$/iu.exec(value ?? "");
  if (parts && !/[\s\\#\x00-\x1f\x7f]/u.test(value) && !parts[1].includes("@")) {
    try {
      const url = new URL(value);
      if (url.hostname && url.port !== "0") return value;
    } catch {
      // The diagnostic below identifies the input field.
    }
  }
  throw new Error(`--${option} must be an HTTPS URL without credentials or a fragment`);
}

async function imageDigest(dmgPath) {
  if (!dmgPath?.endsWith(".dmg")) throw new Error("--dmg must identify the final DMG");
  const file = await open(dmgPath, "r");
  try {
    const before = await file.stat({ bigint: true });
    if (!before.isFile() || before.size < 1n || before.size > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw new Error("the DMG must be a nonempty regular file of supported size");
    }

    const hash = createHash("sha256");
    let byteCount = 0;
    for await (const chunk of file.createReadStream({ autoClose: false })) {
      byteCount += chunk.length;
      hash.update(chunk);
    }
    const after = await file.stat({ bigint: true });
    if (BigInt(byteCount) !== before.size || after.size !== before.size ||
        after.mtimeNs !== before.mtimeNs || after.ctimeNs !== before.ctimeNs) {
      throw new Error("the DMG changed while it was being read");
    }
    return { sha256: hash.digest("hex"), byteCount };
  } finally {
    await file.close();
  }
}

async function signingKey(path, expectedPublicKey) {
  if (!path) throw new Error("--key must identify a local PEM Ed25519 private key");
  if (!expectedPublicKey) throw new Error("--expected-public-key must match the key embedded in the Community app");
  let pem;
  let key;
  try {
    pem = await readFile(path);
    key = createPrivateKey({ key: pem, format: "pem" });
  } catch {
    throw new Error("unable to load the local PEM Ed25519 private key");
  } finally {
    pem?.fill(0);
  }
  if (key.asymmetricKeyType !== "ed25519") throw new Error("--key must be an Ed25519 private key");
  const { x } = createPublicKey(key).export({ format: "jwk" });
  if (Buffer.from(x, "base64url").toString("base64") !== expectedPublicKey) {
    throw new Error("the signing key does not match --expected-public-key");
  }
  return key;
}

const stringOptions = [
  "key", "dmg", "channel", "version", "release-version", "build", "minimum-macos",
  "download-url", "storage-epoch", "bundle-id", "expected-public-key",
  "release-notes-url", "release-notes-history-url", "release-notes-history-en-url"
];

async function main() {
  const { values } = parseArgs({
    options: Object.fromEntries(stringOptions.map((name) => [name, { type: "string" }]))
  });
  const { channel, version, "release-version": releaseVersion, "minimum-macos": minimumMacOS } = values;
  const bundleIdentifier = values["bundle-id"] ?? "local.selectiveremote";
  if (!/^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/u.test(bundleIdentifier)) {
    throw new Error("--bundle-id must be a reverse-DNS bundle identifier");
  }
  if (channel !== "stable" && channel !== "prerelease") {
    throw new Error("--channel must be stable or prerelease");
  }
  if (!parsedComponents(version, [3])) throw new Error("--version must have three canonical integer components");
  if (channel === "stable") {
    if (releaseVersion !== undefined && releaseVersion !== version) {
      throw new Error("stable --release-version must match --version");
    }
  } else {
    const prefix = `${version}-beta.`;
    const beta = releaseVersion?.startsWith(prefix) ? releaseVersion.slice(prefix.length) : undefined;
    if (!parsedComponents(beta, [1]) || beta === "0") {
      throw new Error("prerelease --release-version must match --version with a -beta.N suffix");
    }
  }
  if (!parsedComponents(minimumMacOS, [2, 3])) {
    throw new Error("--minimum-macos must have two or three canonical integer components");
  }

  const downloadURL = secureURL(values["download-url"], "download-url");
  if (!decodeURIComponent(new URL(downloadURL).pathname).toLowerCase().endsWith(".dmg")) {
    throw new Error("--download-url must point to a DMG");
  }
  const payload = {
    schemaVersion: 1,
    purpose: "selective-remote-community-update",
    bundleIdentifier,
    channel,
    version,
    releaseVersion,
    build: positiveInteger(values.build, "build"),
    minimumMacOS,
    downloadURL,
    storageEpoch: positiveInteger(values["storage-epoch"], "storage-epoch")
  };
  for (const [option, field] of [
    ["release-notes-url", "releaseNotesURL"],
    ["release-notes-history-url", "releaseNotesHistoryURL"],
    ["release-notes-history-en-url", "releaseNotesHistoryENURL"]
  ]) {
    if (values[option] !== undefined) payload[field] = secureURL(values[option], option);
  }

  Object.assign(payload, await imageDigest(values.dmg));
  const bytes = Buffer.from(JSON.stringify(payload), "utf8");
  const key = await signingKey(values.key, values["expected-public-key"]);
  const envelope = JSON.stringify({
    payload: bytes.toString("base64"),
    signature: sign(null, bytes, key).toString("base64")
  });
  if (Buffer.byteLength(envelope) + 1 > 64 * 1024) {
    throw new Error("the signed manifest exceeds the updater's 64 KiB feed limit");
  }
  process.stdout.write(`${envelope}\n`);
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
