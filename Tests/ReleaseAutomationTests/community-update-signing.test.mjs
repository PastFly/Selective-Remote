import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash, generateKeyPairSync, verify } from "node:crypto";
import { copyFile, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { delimiter, dirname, join } from "node:path";
import test, { after, before } from "node:test";
import { fileURLToPath } from "node:url";

const buildScript = new URL("../../scripts/build_app.sh", import.meta.url);
const signer = fileURLToPath(new URL("../../scripts/sign_community_update.mjs", import.meta.url));
const { publicKey, privateKey } = generateKeyPairSync("ed25519");
const rawKey = (key) => Buffer.from(key.export({ format: "jwk" }).x, "base64url").toString("base64");
const publicKeyBase64 = rawKey(publicKey);
const testImageBytes = Buffer.alloc(1_048_577, 42);
let directory;
let imagePath;
let keyPath;
let buildCopy;
let packagingPath;

before(async () => {
  directory = await mkdtemp(join(tmpdir(), "selective-remote-signed-update-"));
  imagePath = join(directory, "unit-test.dmg");
  keyPath = join(directory, "test-key.pem");
  const bin = join(directory, "bin");
  const scripts = join(directory, "scripts");
  await Promise.all([mkdir(bin), mkdir(scripts)]);
  buildCopy = join(scripts, "build_app.sh");
  packagingPath = [bin, dirname(process.execPath), process.env.PATH].join(delimiter);
  await Promise.all([
    writeFile(imagePath, testImageBytes),
    writeFile(keyPath, privateKey.export({ format: "pem", type: "pkcs8" }), { mode: 0o600 }),
    copyFile(buildScript, buildCopy),
    writeFile(join(bin, "brew"), "#!/bin/sh\nexit 0\n", { mode: 0o755 }),
    writeFile(join(bin, "swift"), "#!/bin/sh\necho 'Reached build command' >&2\nexit 87\n", { mode: 0o755 })
  ]);
});

after(async () => {
  if (directory) await rm(directory, { force: true, recursive: true });
});

function signFixture(overrides = {}) {
  const options = {
    key: keyPath,
    dmg: imagePath,
    channel: "stable",
    version: "0.32.13",
    build: "176",
    "minimum-macos": "15.0",
    "download-url": "https://updates.example.test:8443/download/SelectiveRemote-0.32.13-arm64.dmg",
    "storage-epoch": "1",
    "expected-public-key": publicKeyBase64,
    ...overrides
  };
  return spawnSync(process.execPath, [
    signer,
    ...Object.entries(options).filter(([, value]) => value !== undefined).flatMap(([key, value]) => [`--${key}`, value])
  ], { encoding: "utf8" });
}

function checkedPayload(result) {
  assert.equal(result.status, 0, result.stderr);
  const envelope = JSON.parse(result.stdout);
  assert.deepEqual(Object.keys(envelope), ["payload", "signature"]);
  const bytes = Buffer.from(envelope.payload, "base64");
  const signature = Buffer.from(envelope.signature, "base64");
  assert.equal(signature.length, 64);
  assert.equal(verify(null, bytes, publicKey, signature), true);
  return JSON.parse(bytes);
}

test("offline signer binds the final image and the manifest metadata to the Ed25519 key", () => {
  const payload = checkedPayload(signFixture({
    "release-notes-url": "https://updates.example.test/notes"
  }));
  assert.deepEqual(payload, {
    schemaVersion: 1,
    purpose: "selective-remote-community-update",
    bundleIdentifier: "local.selectiveremote",
    channel: "stable",
    version: "0.32.13",
    build: 176,
    minimumMacOS: "15.0",
    downloadURL: "https://updates.example.test:8443/download/SelectiveRemote-0.32.13-arm64.dmg",
    storageEpoch: 1,
    releaseNotesURL: "https://updates.example.test/notes",
    sha256: createHash("sha256").update(testImageBytes).digest("hex"),
    byteCount: testImageBytes.length
  });
});

test("offline signer preserves prerelease label and refuses invalid trust or release metadata", () => {
  const payload = checkedPayload(signFixture({ channel: "prerelease", "release-version": "0.32.13-beta.1" }));
  assert.equal(payload.channel, "prerelease");
  assert.equal(payload.releaseVersion, "0.32.13-beta.1");
  for (const [options, error] of [
    [{ "expected-public-key": undefined }, /--expected-public-key/],
    [{ "expected-public-key": rawKey(generateKeyPairSync("ed25519").publicKey) }, /does not match/],
    [{ channel: "prerelease", "release-version": "0.32.14-beta.1" }, /-beta.N suffix/],
    [{ "release-version": "0.32.13-beta.1" }, /stable --release-version/],
    [{ "storage-epoch": "0" }, /positive integer/],
    [{ "download-url": "https://user@updates.example.test/update.dmg" }, /HTTPS URL/],
    [{ "download-url": "https://updates.example.test/manifest" }, /point to a DMG/]
  ]) {
    const result = signFixture(options);
    assert.equal(result.status, 1, result.stderr);
    assert.equal(result.stdout, "");
    assert.match(result.stderr, error);
  }
});

function packagingPreflight(overrides = {}) {
  return spawnSync("bash", [buildCopy], {
    env: {
      PATH: packagingPath,
      SELECTIVEREMOTE_RELEASE_MODE: "community",
      ...overrides
    },
    encoding: "utf8"
  });
}

test("Community packaging validates opt-in metadata before Swift work starts", () => {
  const configured = {
    SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY: publicKeyBase64,
    SELECTIVEREMOTE_COMMUNITY_UPDATE_FEED_URL: "https://updates.example.test:8443/community-stable.json",
    SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH: "1"
  };

  for (const options of [
    {},
    configured,
    { ...configured, SELECTIVEREMOTE_COMMUNITY_PRERELEASE_UPDATE_FEED_URL: "https://updates.example.test/beta.json" }
  ]) {
    const result = packagingPreflight(options);
    assert.equal(result.status, 87, result.stderr);
    assert.match(result.stderr, /Reached build command/);
  }

  for (const options of [
    { SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY: publicKeyBase64 },
    { ...configured, SELECTIVEREMOTE_RELEASE_MODE: "official" },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY: "invalid=" },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH: "0" },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH: "9007199254740992" },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_UPDATE_FEED_URL: "https://user@updates.example.test/stable.json" },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_PRERELEASE_UPDATE_FEED_URL: "http://updates.example.test/beta.json" },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_PRERELEASE_UPDATE_FEED_URL: configured.SELECTIVEREMOTE_COMMUNITY_UPDATE_FEED_URL },
    { ...configured, SELECTIVEREMOTE_COMMUNITY_PRERELEASE_UPDATE_FEED_URL: "" }
  ]) {
    const result = packagingPreflight(options);
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, /Ошибка/);
    assert.doesNotMatch(result.stderr, /Reached build command/);
  }
});
