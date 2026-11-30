import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

const OFFICIAL_DOWNLOAD_PREFIX =
  "https://github.com/PastFly/Selective-Remote/releases/download/";
const OFFICIAL_RELEASE_PREFIX =
  "https://github.com/PastFly/Selective-Remote/releases/tag/";

function required(value, message) {
  if (typeof value !== "string" || value.trim() === "") {
    throw new Error(message);
  }
  return value.trim();
}

const maximumVersionNumber = 9223372036854775807n;

function releaseOrder(version) {
  const match = /^(0|[1-9][0-9]{0,18})\.(0|[1-9][0-9]{0,18})\.(0|[1-9][0-9]{0,18})(?:-beta\.([1-9][0-9]{0,18}))?$/u.exec(version);
  if (!match || match[0] !== version) return null;
  const order = match.slice(1).filter((component) => component !== undefined).map(BigInt);
  return order.some((number) => number > maximumVersionNumber) ? null : order;
}

export function resolveOfficialRelease(version, tag) {
  const bundleOrder = releaseOrder(version);
  if (bundleOrder?.length !== 3) {
    throw new Error("bundle version must contain three numeric components");
  }
  const releaseVersion = tag.slice(1);
  const order = tag.startsWith("v") ? releaseOrder(releaseVersion) : null;
  if (!order || bundleOrder.some((number, index) => number !== order[index])) {
    throw new Error(`tag ${tag} does not match version ${version}`);
  }
  return { releaseVersion, prerelease: order.length === 4, order };
}

export function officialUpdateFeedPaths(prerelease) {
  const stem = prerelease ? "Resources/updates.prerelease" : "Resources/updates";
  return { candidatePath: `${stem}.candidate.json`, publicPath: `${stem}.json` };
}

export function validateOfficialReleasePreflight(input) {
  const version = required(input.version, "release version is required");
  const build = Number(input.build);
  const tag = required(input.tag, "release tag is required");
  const sourceCommit = required(input.sourceCommit, "source commit is required");
  const tagCommit = required(input.tagCommit, "tag commit is required");
  const { releaseVersion, prerelease } = resolveOfficialRelease(version, tag);

  if (!Number.isSafeInteger(build) || build <= 0) {
    throw new Error("release build must be a positive integer");
  }
  if (tagCommit !== sourceCommit) {
    throw new Error(`tag ${tag} does not identify the exact source commit`);
  }
  if (input.manifestVersion !== version || Number(input.manifestBuild) !== build) {
    throw new Error("update manifest version/build does not match release metadata");
  }
  if (input.manifestReleaseVersion !== (prerelease ? releaseVersion : undefined)) {
    throw new Error("update manifest release version does not match release tag");
  }
  const expectedDownload =
    `${OFFICIAL_DOWNLOAD_PREFIX}${tag}/SelectiveRemote-${releaseVersion}-arm64.dmg`;
  if (input.manifestDownloadURL !== expectedDownload) {
    throw new Error("update manifest download URL does not match release metadata");
  }
  if (input.manifestReleaseNotesURL !== `${OFFICIAL_RELEASE_PREFIX}${tag}`) {
    throw new Error("update manifest release-notes URL does not match release metadata");
  }

  const teamID = required(input.expectedTeamID, "expected Team ID is required");
  if (!/^[A-Z0-9]{10}$/u.test(teamID)) {
    throw new Error("expected Team ID must be ten uppercase letters or digits");
  }
  const signingIdentity = required(
    input.signingIdentity,
    "Developer ID Application identity is required",
  );
  if (!signingIdentity.startsWith("Developer ID Application: ")) {
    throw new Error("Developer ID Application identity is required");
  }
  if (!signingIdentity.endsWith(`(${teamID})`)) {
    throw new Error("signing identity does not match expected Team ID");
  }

  const credentials = input.credentials ?? {};
  required(credentials.p12Base64, "Developer ID certificate is required");
  required(credentials.p12Password, "Developer ID certificate password is required");
  required(credentials.apiKeyBase64, "notarization API key is required");
  required(credentials.apiKeyID, "notarization key ID is required");
  required(credentials.apiIssuerID, "notarization issuer ID is required");

  return { version, build, tag, releaseVersion, prerelease, teamID, signingIdentity };
}

function releaseAssignment(source, name) {
  const match = source.match(new RegExp(`^${name}="([^"]+)"$`, "mu"));
  if (!match) throw new Error(`${name} is missing from scripts/build_app.sh`);
  return match[1];
}

export async function runOfficialReleasePreflight(rootURL, environment = process.env) {
  const buildScript = await readFile(new URL("scripts/build_app.sh", rootURL), "utf8");
  const version = releaseAssignment(buildScript, "VERSION");
  const tag = required(environment.TAG, "release tag is required");
  const { prerelease } = resolveOfficialRelease(version, tag);
  const { candidatePath } = officialUpdateFeedPaths(prerelease);
  const manifest = JSON.parse(await readFile(new URL(candidatePath, rootURL), "utf8"));
  return validateOfficialReleasePreflight({
    version,
    build: Number(releaseAssignment(buildScript, "BUILD_NUMBER")),
    tag,
    tagCommit: environment.TAG_COMMIT,
    sourceCommit: environment.SOURCE_COMMIT,
    manifestVersion: manifest.version,
    manifestReleaseVersion: manifest.releaseVersion,
    manifestBuild: manifest.build,
    manifestDownloadURL: manifest.downloadURL,
    manifestReleaseNotesURL: manifest.releaseNotesURL,
    expectedTeamID: environment.EXPECTED_TEAM_ID,
    signingIdentity: environment.EXPECTED_SIGNING_IDENTITY,
    credentials: {
      p12Base64: environment.P12_BASE64,
      p12Password: environment.P12_PASSWORD,
      apiKeyBase64: environment.API_KEY_BASE64,
      apiKeyID: environment.API_KEY_ID,
      apiIssuerID: environment.API_ISSUER_ID,
    },
  });
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    const result = await runOfficialReleasePreflight(
      new URL("../", import.meta.url),
    );
    process.stdout.write(
      `Official release preflight passed for ${result.tag} (${result.build}).\n`,
    );
  } catch (error) {
    process.stderr.write(`Official release preflight failed: ${error.message}\n`);
    process.exitCode = 1;
  }
}
