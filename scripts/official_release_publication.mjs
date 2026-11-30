import { createHash } from "node:crypto";
import { execFile as execFileCallback } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { promisify } from "node:util";
import { officialUpdateFeedPaths, resolveOfficialRelease } from "./official_release_preflight.mjs";

const RELEASE_OWNER = "PastFly";
const RELEASE_REPOSITORY = "Selective-Remote";
const execFile = promisify(execFileCallback);

async function git(repositoryPath, ...arguments_) {
  const { stdout } = await execFile("git", ["-C", repositoryPath, ...arguments_], {
    maxBuffer: 1024 * 1024,
  });
  return stdout.trim();
}

function sha256(bytes) {
  return createHash("sha256").update(bytes).digest("hex");
}

function assetNames(version) {
  const dmgName = `SelectiveRemote-${version}-arm64.dmg`;
  return { dmgName, hashName: `${dmgName}.sha256` };
}

function readChecksum(text, dmgName) {
  const match = text.match(/^([a-f0-9]{64})  ([^\r\n]+)\r?\n?$/u);
  if (!match || match[2] !== dmgName) {
    throw new Error("release checksum sidecar has an invalid name or format");
  }
  return match[1];
}

export async function validateLocalArtifacts(dmgPath, hashPath, version) {
  const { dmgName, hashName } = assetNames(version);
  if (basename(dmgPath) !== dmgName || basename(hashPath) !== hashName) {
    throw new Error("official DMG or checksum filename does not match release version");
  }
  let dmg;
  try {
    dmg = await readFile(dmgPath);
  } catch {
    throw new Error("official DMG is missing");
  }
  if (dmg.length === 0) throw new Error("official DMG is empty");
  let checksum;
  try {
    checksum = await readFile(hashPath, "utf8");
  } catch {
    throw new Error("official DMG checksum sidecar is missing");
  }
  const digest = sha256(dmg);
  if (readChecksum(checksum, dmgName) !== digest) {
    throw new Error("official DMG checksum does not match its bytes");
  }
  return { dmgPath, hashPath, dmgName, hashName, digest };
}

function validatePublishedReleaseChannel(release, releaseVersion) {
  if (!release || release.tag_name !== `v${releaseVersion}`) {
    throw new Error("release tag does not match the candidate manifest");
  }
  if (release.prerelease !== releaseVersion.includes("-beta.")) {
    throw new Error("GitHub release channel does not match the candidate manifest");
  }
}

export function validateReleaseAssets(release, checksumText, releaseVersion, localDigest) {
  validatePublishedReleaseChannel(release, releaseVersion);
  const { dmgName, hashName } = assetNames(releaseVersion);
  const assets = release.assets ?? [];
  for (const name of [dmgName, hashName]) {
    if (assets.filter((asset) => asset.name === name).length !== 1) {
      throw new Error(`missing release asset ${name}`);
    }
  }
  if (assets.length !== 2) throw new Error("release has unexpected assets");
  const dmg = assets.find((asset) => asset.name === dmgName);
  const hash = assets.find((asset) => asset.name === hashName);
  const expectedDigest = readChecksum(checksumText, dmgName);
  if (dmg.size <= 0 || dmg.digest !== `sha256:${expectedDigest}`) {
    throw new Error("published DMG digest does not match checksum sidecar");
  }
  if (hash.size !== Buffer.byteLength(checksumText)
      || hash.digest !== `sha256:${sha256(checksumText)}`) {
    throw new Error("published checksum asset does not match its bytes");
  }
  if (localDigest && localDigest !== expectedDigest) {
    throw new Error("published checksum differs from locally verified DMG");
  }
  return expectedDigest;
}

export async function runReleasePublication({ tag, version, sourceCommit, operations }) {
  const { releaseVersion, prerelease } = resolveOfficialRelease(version, tag);
  await operations.verifyTag(tag, sourceCommit);
  let release = await operations.getRelease(tag);
  if (release) validatePublishedReleaseChannel(release, releaseVersion);
  let localDigest;

  if (!release || release.draft) {
    await operations.buildOfficial();
    const local = await operations.localArtifacts(releaseVersion);
    localDigest = local.digest;
    await operations.verifyLocalArtifact(local.dmgPath);
    if (!release) await operations.createDraft(tag);
    await operations.uploadAssets(tag, local);
    release = await operations.getRelease(tag);
    if (!release?.draft) {
      throw new Error("release must remain draft until assets are verified");
    }
    validateReleaseAssets(
      release, await operations.readChecksumAsset(tag), releaseVersion, localDigest,
    );
    await operations.publishDraft(tag);
  }

  release = await operations.getRelease(tag);
  if (!release || release.draft) {
    throw new Error("official release is not published");
  }
  const publishedDigest = validateReleaseAssets(
    release, await operations.readChecksumAsset(tag), releaseVersion, localDigest,
  );
  await operations.verifyPublishedArtifact(tag, publishedDigest);
  const feedAdvanced = await operations.promoteFeed(tag, sourceCommit, prerelease);
  return { feedAdvanced };
}

async function readPublishedFeed(repositoryPath, ref, path, optional) {
  if (optional && !(await git(repositoryPath, "ls-tree", ref, "--", path))) return null;
  return JSON.parse(await git(repositoryPath, "show", `${ref}:${path}`));
}

function manifestReleaseOrder(manifest, prerelease) {
  const { version, releaseVersion = version } = manifest;
  const release = resolveOfficialRelease(version, `v${releaseVersion}`);
  if (release.prerelease !== prerelease) {
    throw new Error("update manifest release version does not match its channel");
  }
  return release.order;
}

export async function verifyPublicFeedCandidate({ repositoryPath, tagCommit, prerelease = false }) {
  const { candidatePath, publicPath } = officialUpdateFeedPaths(prerelease);
  const candidateText = await readFile(join(repositoryPath, candidatePath), "utf8");
  const candidate = JSON.parse(candidateText);
  const candidateOrder = manifestReleaseOrder(candidate, prerelease);
  await git(repositoryPath, "fetch", "origin", "main");
  const mainHead = await git(repositoryPath, "rev-parse", "origin/main");
  const publicManifest = await readPublishedFeed(repositoryPath, mainHead, publicPath, prerelease);
  if (JSON.stringify(publicManifest) === JSON.stringify(candidate)) return null;
  if (mainHead !== tagCommit) {
    throw new Error("main changed after the release tag; public feed was not advanced");
  }
  const taggedPublic = await readPublishedFeed(repositoryPath, tagCommit, publicPath, prerelease);
  if (JSON.stringify(publicManifest) !== JSON.stringify(taggedPublic)) {
    throw new Error("public feed changed after the release tag");
  }
  if (publicManifest) {
    const previousOrder = manifestReleaseOrder(publicManifest, prerelease);
    const change = previousOrder.findIndex((number, index) => number !== candidateOrder[index]);
    if (change >= 0 && candidateOrder[change] < previousOrder[change]) {
      throw new Error("candidate feed version regresses within its channel");
    }
  }
  const otherPath = officialUpdateFeedPaths(!prerelease).publicPath;
  const otherManifest = await readPublishedFeed(repositoryPath, mainHead, otherPath, !prerelease);
  const publishedBuilds = [publicManifest, otherManifest].filter(Boolean).map((manifest) => manifest.build);
  if (!Number.isSafeInteger(candidate.build) || candidate.build <= 0
      || publishedBuilds.some((build) => !Number.isSafeInteger(build) || candidate.build <= build)) {
    throw new Error("candidate feed does not advance the public release");
  }
  return { candidate, candidateText, publicPath };
}

export async function promotePublicFeed({ repositoryPath, tagCommit, prerelease = false }) {
  const promotion = await verifyPublicFeedCandidate({ repositoryPath, tagCommit, prerelease });
  if (!promotion) return false;
  const { candidate, candidateText, publicPath } = promotion;
  const tempRoot = await mkdtemp(join(tmpdir(), "sr-publish-feed-"));
  const worktree = join(tempRoot, "worktree");
  let added = false;
  try {
    await git(repositoryPath, "worktree", "add", "--detach", worktree, tagCommit);
    added = true;
    await writeFile(join(worktree, publicPath), candidateText);
    await git(worktree, "add", publicPath);
    await git(worktree,
      "-c", "user.name=github-actions[bot]",
      "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
      "commit", "-m", `Publish verified ${candidate.releaseVersion ?? candidate.version} update feed`);
    await git(worktree, "push", "origin", "HEAD:refs/heads/main");
  } finally {
    if (added) await git(repositoryPath, "worktree", "remove", worktree);
    await rm(tempRoot, { recursive: true, force: true });
  }
  return true;
}

export const releaseRepository = `${RELEASE_OWNER}/${RELEASE_REPOSITORY}`;
