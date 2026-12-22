import { createAccessClient } from "./access-client.js";
import { createWholePublicationTransport } from "./whole-publication-api.js";
import { deriveInitialVaultWrappingKey, encryptVaultPayload, generateVaultKey, unwrapVaultKey } from "./vault-crypto.js";
import { createEmptyVaultDocument } from "./vault-model.js";
import {
  normalizeTeamDevicePublicKey,
  normalizeTeamVaultScope,
  teamDevicePublicKeyAlgorithm,
} from "./team-vault-crypto.js";

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu;
const base64URLPattern = /^[A-Za-z0-9_-]+$/u;
const envelopeKeys = ["authTag", "baseRevision", "ciphertext", "contentHash", "envelopeVersion", "nonce", "wrappedKey"];
const teamEnvelopeKeys = ["authTag", "baseRevision", "ciphertext", "contentHash", "envelopeVersion", "keyGeneration", "nonce"];
const teamWrapperKeys = [
  "authTag", "ciphertext", "contextHash", "deviceID", "ephemeralPublicKey",
  "membershipEpoch", "membershipID", "nonce", "wrapperVersion",
];

export const personalVaultScope = Object.freeze({ type: "personal", id: "self" });

function exactKeys(value, expected, code) {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error(code);
  const actual = Object.keys(value).sort();
  const wanted = [...expected].sort();
  if (actual.length !== wanted.length || actual.some((key, index) => key !== wanted[index])) {
    throw new Error(code);
  }
}

function normalizedScope(value) {
  exactKeys(value, ["id", "type"], "invalid_vault_scope");
  if (value.type !== "personal" || value.id !== "self") throw new Error("unsupported_vault_scope");
  return personalVaultScope;
}

function normalizedUUID(value, code) {
  const normalized = String(value ?? "").toLowerCase();
  if (!uuidPattern.test(normalized)) throw new Error(code);
  return normalized;
}

function normalizedIdempotencyKey(value) {
  const key = String(value ?? "");
  if (key.length < 16 || key.length > 128 || !/^[A-Za-z0-9._:-]+$/u.test(key)) {
    throw new Error("invalid_idempotency_key");
  }
  return key;
}

function normalizedTeamWrapper(value) {
  exactKeys(value, teamWrapperKeys, "invalid_team_vault_wrapper");
  if (value.wrapperVersion !== 1
    || !Number.isSafeInteger(value.membershipEpoch) || value.membershipEpoch < 1) {
    throw new Error("invalid_team_vault_wrapper");
  }
  for (const [key, length] of [["ciphertext", 43], ["nonce", 16], ["authTag", 22], ["contextHash", 43]]) {
    if (typeof value[key] !== "string" || value[key].length !== length || !base64URLPattern.test(value[key])) {
      throw new Error("invalid_team_vault_wrapper");
    }
  }
  return {
    membershipID: normalizedUUID(value.membershipID, "invalid_team_vault_wrapper"),
    membershipEpoch: value.membershipEpoch,
    deviceID: normalizedUUID(value.deviceID, "invalid_team_vault_wrapper"),
    wrapperVersion: 1,
    ephemeralPublicKey: normalizeTeamDevicePublicKey(value.ephemeralPublicKey),
    ciphertext: value.ciphertext,
    nonce: value.nonce,
    authTag: value.authTag,
    contextHash: value.contextHash,
  };
}

function normalizedTeamEnvelope(value) {
  const hasWrappers = value && Object.hasOwn(value, "wrappers");
  exactKeys(value, hasWrappers ? [...teamEnvelopeKeys, "wrappers"] : teamEnvelopeKeys, "invalid_team_vault_envelope");
  if (!Number.isSafeInteger(value.baseRevision) || value.baseRevision < 0
    || !Number.isSafeInteger(value.keyGeneration) || value.keyGeneration < 1
    || value.envelopeVersion !== 1) {
    throw new Error("invalid_team_vault_envelope");
  }
  for (const [key, length] of [["nonce", 16], ["authTag", 22], ["contentHash", 43]]) {
    if (typeof value[key] !== "string" || value[key].length !== length || !base64URLPattern.test(value[key])) {
      throw new Error("invalid_team_vault_envelope");
    }
  }
  if (typeof value.ciphertext !== "string" || value.ciphertext.length > 32 * 1024 * 1024
    || !base64URLPattern.test(value.ciphertext)) {
    throw new Error("invalid_team_vault_envelope");
  }
  if (hasWrappers && !Array.isArray(value.wrappers)) throw new Error("invalid_team_vault_envelope");
  const wrappers = hasWrappers ? value.wrappers.map(normalizedTeamWrapper) : null;
  if (hasWrappers && (wrappers.length === 0
    || new Set(wrappers.map((wrapper) => wrapper.deviceID)).size !== wrappers.length)) {
    throw new Error("invalid_team_vault_envelope");
  }
  const normalized = structuredClone(value);
  if (hasWrappers) normalized.wrappers = wrappers;
  return normalized;
}

function normalizedTeamKeyDevices(value, scope) {
  exactKeys(value, ["devices"], "invalid_team_key_devices");
  if (!Array.isArray(value.devices) || value.devices.length > 1024) throw new Error("invalid_team_key_devices");
  const devices = value.devices.map((device) => {
    exactKeys(device, ["deviceID", "hasWrapper", "membershipEpoch", "membershipID", "publicKey", "publicKeyAlgorithm"], "invalid_team_key_devices");
    if (device.publicKeyAlgorithm !== teamDevicePublicKeyAlgorithm
      || !Number.isSafeInteger(device.membershipEpoch) || device.membershipEpoch < 1
      || typeof device.hasWrapper !== "boolean") {
      throw new Error("invalid_team_key_devices");
    }
    return {
      membershipID: normalizedUUID(device.membershipID, "invalid_team_key_devices"),
      membershipEpoch: device.membershipEpoch,
      deviceID: normalizedUUID(device.deviceID, "invalid_team_key_devices"),
      publicKeyAlgorithm: teamDevicePublicKeyAlgorithm,
      publicKey: normalizeTeamDevicePublicKey(device.publicKey),
      hasWrapper: device.hasWrapper,
    };
  });
  if (new Set(devices.map((device) => device.deviceID)).size !== devices.length) {
    throw new Error("invalid_team_key_devices");
  }
  return { scope, devices };
}

function normalizedRemoteTeamVault(value, scope) {
  exactKeys(value, [
    "authTag", "ciphertext", "contentHash", "createdAt", "envelopeVersion", "id",
    "keyGeneration", "name", "nonce", "revision", "rotationRequired", "teamID", "updatedAt", "wrapper",
  ], "invalid_remote_team_vault");
  if (normalizedUUID(value.id, "invalid_remote_team_vault") !== scope.vaultID
    || normalizedUUID(value.teamID, "invalid_remote_team_vault") !== scope.teamID
    || !Number.isSafeInteger(value.revision) || value.revision < 0
    || !Number.isSafeInteger(value.keyGeneration) || value.keyGeneration < 1
    || typeof value.rotationRequired !== "boolean") {
    throw new Error("invalid_remote_team_vault");
  }
  if (value.revision === 0) {
    for (const key of ["envelopeVersion", "ciphertext", "nonce", "authTag", "contentHash", "wrapper"]) {
      if (value[key] !== null) throw new Error("invalid_remote_team_vault");
    }
  } else {
    if (value.envelopeVersion !== 1) throw new Error("invalid_remote_team_vault");
    for (const [key, length] of [["nonce", 16], ["authTag", 22], ["contentHash", 43]]) {
      if (typeof value[key] !== "string" || value[key].length !== length || !base64URLPattern.test(value[key])) {
        throw new Error("invalid_remote_team_vault");
      }
    }
    if (typeof value.ciphertext !== "string" || !base64URLPattern.test(value.ciphertext)
      || value.ciphertext.length > 32 * 1024 * 1024) {
      throw new Error("invalid_remote_team_vault");
    }
    if (value.wrapper !== null) normalizedTeamWrapper(value.wrapper);
  }
  return {
    scope,
    id: scope.vaultID,
    teamID: scope.teamID,
    name: String(value.name ?? ""),
    revision: value.revision,
    keyGeneration: value.keyGeneration,
    rotationRequired: value.rotationRequired,
    envelopeVersion: value.envelopeVersion,
    ciphertext: value.ciphertext,
    nonce: value.nonce,
    authTag: value.authTag,
    contentHash: value.contentHash,
    wrapper: value.wrapper === null ? null : normalizedTeamWrapper(value.wrapper),
    createdAt: value.createdAt,
    updatedAt: value.updatedAt,
  };
}

function normalizedAccountDevice(value) {
  exactKeys(value, [
    "app_version", "created_at", "id", "key_approved_at", "key_registered", "last_seen_at",
    "name", "platform", "public_key", "public_key_algorithm", "revoked_at",
  ], "invalid_devices");
  if (typeof value.key_registered !== "boolean"
    || (value.key_registered && value.public_key_algorithm !== teamDevicePublicKeyAlgorithm)
    || (!value.key_registered && (value.public_key !== null || value.public_key_algorithm !== null))
    || (value.key_approved_at !== null && !value.key_registered)) {
    throw new Error("invalid_devices");
  }
  let publicKey = null;
  if (value.key_registered) {
    try {
      publicKey = normalizeTeamDevicePublicKey(
        typeof value.public_key === "string" ? JSON.parse(value.public_key) : value.public_key,
      );
    } catch {
      throw new Error("invalid_devices");
    }
  }
  return {
    id: normalizedUUID(value.id, "invalid_devices"),
    name: String(value.name ?? ""),
    platform: String(value.platform ?? ""),
    appVersion: String(value.app_version ?? ""),
    createdAt: value.created_at,
    lastSeenAt: value.last_seen_at,
    revokedAt: value.revoked_at,
    keyRegistered: value.key_registered,
    keyApprovedAt: value.key_approved_at,
    publicKeyAlgorithm: value.public_key_algorithm,
    publicKey,
  };
}

function normalizedTeamMembershipDevice(value) {
  exactKeys(value, [
    "accountKeyApproved", "admitted", "appVersion", "id", "name", "platform",
    "publicKey", "publicKeyAlgorithm",
  ], "invalid_team_member_device");
  if (value.publicKeyAlgorithm !== teamDevicePublicKeyAlgorithm
    || typeof value.accountKeyApproved !== "boolean" || typeof value.admitted !== "boolean") {
    throw new Error("invalid_team_member_device");
  }
  return {
    id: normalizedUUID(value.id, "invalid_team_member_device"),
    name: String(value.name ?? ""),
    platform: String(value.platform ?? ""),
    appVersion: String(value.appVersion ?? ""),
    publicKeyAlgorithm: teamDevicePublicKeyAlgorithm,
    publicKey: normalizeTeamDevicePublicKey(value.publicKey),
    accountKeyApproved: value.accountKeyApproved,
    admitted: value.admitted,
  };
}

function normalizedTeam(value) {
  exactKeys(value, ["createdAt", "id", "membershipEpoch", "membershipID", "name", "role", "updatedAt"], "invalid_team");
  if (!["owner", "admin", "editor", "viewer"].includes(value.role)
    || !Number.isSafeInteger(value.membershipEpoch) || value.membershipEpoch < 1) {
    throw new Error("invalid_team");
  }
  return {
    id: normalizedUUID(value.id, "invalid_team"),
    name: String(value.name ?? ""),
    membershipID: normalizedUUID(value.membershipID, "invalid_team"),
    role: value.role,
    membershipEpoch: value.membershipEpoch,
    createdAt: value.createdAt,
    updatedAt: value.updatedAt,
  };
}

function normalizedTeamMember(value) {
  exactKeys(value, ["displayName", "epoch", "id", "joinedAt", "role", "userID", "username"], "invalid_team_member");
  if (!["owner", "admin", "editor", "viewer"].includes(value.role)
    || !Number.isSafeInteger(value.epoch) || value.epoch < 1) {
    throw new Error("invalid_team_member");
  }
  return {
    id: normalizedUUID(value.id, "invalid_team_member"),
    userID: normalizedUUID(value.userID, "invalid_team_member"),
    username: String(value.username ?? ""),
    displayName: String(value.displayName ?? ""),
    role: value.role,
    epoch: value.epoch,
    joinedAt: value.joinedAt,
  };
}

function normalizedTeamActivityEvent(value) {
  exactKeys(value, ["action", "actor", "createdAt", "id"], "invalid_team_activity");
  exactKeys(value.actor, ["displayName", "username"], "invalid_team_activity");
  const id = String(value.id ?? "");
  const action = String(value.action ?? "");
  const createdAt = String(value.createdAt ?? "");
  const username = String(value.actor.username ?? "");
  const displayName = String(value.actor.displayName ?? "");
  if (!/^[1-9][0-9]{0,18}$/u.test(id) || !/^[a-z][a-z0-9_.-]{0,63}$/u.test(action)
    || Number.isNaN(Date.parse(createdAt)) || username.length > 64 || displayName.length > 120) {
    throw new Error("invalid_team_activity");
  }
  return { id, action, createdAt, actor: { username, displayName } };
}

function normalizedTeamInvitation(value) {
  exactKeys(value, [
    "acceptanceURL", "createdAt", "expiresAt", "id", "role", "status",
    "targetUsername", "teamID", "teamName", "type",
  ], "invalid_team_invitation");
  const type = String(value.type ?? "");
  const targetUsername = value.targetUsername === null ? null : String(value.targetUsername ?? "");
  const acceptanceURL = value.acceptanceURL === null ? null : String(value.acceptanceURL ?? "");
  if (!["email", "username", "link"].includes(type)
    || !["admin", "editor", "viewer"].includes(value.role)
    || value.status !== "pending"
    || (type === "username" && !/^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$/.test(targetUsername ?? ""))
    || (type !== "username" && targetUsername !== null)
    || (acceptanceURL !== null && type !== "link")) {
    throw new Error("invalid_team_invitation");
  }
  if (acceptanceURL !== null) {
    let parsed;
    try { parsed = new URL(acceptanceURL); } catch { throw new Error("invalid_team_invitation"); }
    const fragmentPrefix = "#accept-team-invitation?token=";
    const token = parsed.hash.startsWith(fragmentPrefix)
      ? parsed.hash.slice(fragmentPrefix.length)
      : "";
    if (!/^https?:$/.test(parsed.protocol)
      || parsed.username || parsed.password || parsed.pathname !== "/" || parsed.search
      || !/^[A-Za-z0-9_-]{43}$/.test(token)
      || (globalThis.location?.origin && parsed.origin !== globalThis.location.origin)) {
      throw new Error("invalid_team_invitation");
    }
  }
  const teamName = value.teamName === null ? null : String(value.teamName ?? "");
  if ((teamName !== null && (!teamName || teamName.length > 120))
    || typeof value.createdAt !== "string" || !value.createdAt
    || typeof value.expiresAt !== "string" || !value.expiresAt) {
    throw new Error("invalid_team_invitation");
  }
  return {
    id: normalizedUUID(value.id, "invalid_team_invitation"),
    teamID: normalizedUUID(value.teamID, "invalid_team_invitation"),
    teamName,
    type,
    targetUsername,
    role: value.role,
    status: value.status,
    createdAt: value.createdAt,
    expiresAt: value.expiresAt,
    acceptanceURL,
  };
}

function normalizedTeamInvitationPreprovisioning(value) {
  if (value === null || value === undefined) return null;
  exactKeys(value, ["devices", "membershipEpoch", "membershipID", "vaults"], "invalid_team_invitation");
  if (!Number.isSafeInteger(value.membershipEpoch) || value.membershipEpoch < 1
    || !Array.isArray(value.devices) || !Array.isArray(value.vaults)
    || value.devices.length > 1_024 || value.vaults.length > 256) {
    throw new Error("invalid_team_invitation");
  }
  const membershipID = normalizedUUID(value.membershipID, "invalid_team_invitation");
  const devices = value.devices.map((device) => {
    exactKeys(device, ["deviceID", "publicKey", "publicKeyAlgorithm"], "invalid_team_invitation");
    if (device.publicKeyAlgorithm !== teamDevicePublicKeyAlgorithm) {
      throw new Error("invalid_team_invitation");
    }
    return {
      deviceID: normalizedUUID(device.deviceID, "invalid_team_invitation"),
      publicKeyAlgorithm: teamDevicePublicKeyAlgorithm,
      publicKey: normalizeTeamDevicePublicKey(device.publicKey),
    };
  });
  const vaults = value.vaults.map((vault) => {
    exactKeys(vault, ["keyGeneration", "vaultID"], "invalid_team_invitation");
    if (!Number.isSafeInteger(vault.keyGeneration) || vault.keyGeneration < 1) {
      throw new Error("invalid_team_invitation");
    }
    return {
      vaultID: normalizedUUID(vault.vaultID, "invalid_team_invitation"),
      keyGeneration: vault.keyGeneration,
    };
  });
  if (new Set(devices.map((device) => device.deviceID)).size !== devices.length
    || new Set(vaults.map((vault) => vault.vaultID)).size !== vaults.length) {
    throw new Error("invalid_team_invitation");
  }
  return { membershipID, membershipEpoch: value.membershipEpoch, devices, vaults };
}

function normalizedSharedVault(value, teamID) {
  exactKeys(value, [
    "createdAt", "id", "keyGeneration", "name", "revision", "rotationRequired", "teamID", "updatedAt",
  ], "invalid_shared_vault");
  if (normalizedUUID(value.teamID, "invalid_shared_vault") !== teamID
    || !Number.isSafeInteger(value.revision) || value.revision < 0
    || !Number.isSafeInteger(value.keyGeneration) || value.keyGeneration < 1
    || typeof value.rotationRequired !== "boolean") {
    throw new Error("invalid_shared_vault");
  }
  return {
    id: normalizedUUID(value.id, "invalid_shared_vault"),
    teamID,
    name: String(value.name ?? ""),
    revision: value.revision,
    keyGeneration: value.keyGeneration,
    rotationRequired: value.rotationRequired,
    createdAt: value.createdAt,
    updatedAt: value.updatedAt,
  };
}

function normalizedTeamName(value, code = "invalid_team") {
  const name = String(value ?? "").trim();
  if (!name || name.length > 120) throw new Error(code);
  return name;
}

function normalizedPassword(value) {
  const password = String(value ?? "");
  if (password.length < 12 || password.length > 1024) throw new Error("invalid_password");
  return password;
}

function confirmedTeamName(value) {
  const name = String(value ?? "");
  if (name !== normalizedTeamName(name) || /[\u0000-\u001f\u007f]/u.test(name)) {
    throw new Error("team_name_mismatch");
  }
  return name;
}

function generatedIdempotencyKey(prefix) {
  const id = globalThis.crypto?.randomUUID?.();
  if (!id) throw new Error("idempotency_unavailable");
  return `${prefix}:${id}`;
}

function normalizedEnvelope(value, expectedBaseRevision = null) {
  exactKeys(value, envelopeKeys, "invalid_remote_vault");
  if (!Number.isSafeInteger(value.baseRevision) || value.baseRevision < 0) throw new Error("invalid_remote_vault");
  if (expectedBaseRevision !== null && value.baseRevision !== expectedBaseRevision) {
    throw new Error("invalid_remote_vault");
  }
  if (value.envelopeVersion !== 1) throw new Error("invalid_remote_vault");
  for (const key of ["ciphertext", "nonce", "authTag", "contentHash"]) {
    if (typeof value[key] !== "string" || !base64URLPattern.test(value[key])) {
      throw new Error("invalid_remote_vault");
    }
  }
  if (!value.wrappedKey || typeof value.wrappedKey !== "object" || Array.isArray(value.wrappedKey)) {
    throw new Error("invalid_remote_vault");
  }
  return structuredClone(value);
}

function normalizedRemoteVault(value) {
  exactKeys(value, ["authTag", "ciphertext", "contentHash", "envelopeVersion", "id", "nonce", "revision", "updatedAt", "wrappedKey"], "invalid_remote_vault");
  if (!uuidPattern.test(String(value.id ?? ""))) throw new Error("invalid_remote_vault");
  if (!Number.isSafeInteger(value.revision) || value.revision < 0) throw new Error("invalid_remote_vault");
  if (value.revision === 0) {
    for (const key of ["wrappedKey", "ciphertext", "nonce", "authTag", "contentHash"]) {
      if (value[key] !== null) throw new Error("invalid_remote_vault");
    }
    return { id: value.id.toLowerCase(), revision: 0, envelope: null, updatedAt: value.updatedAt };
  }
  return {
    id: value.id.toLowerCase(),
    revision: value.revision,
    envelope: normalizedEnvelope({
      baseRevision: value.revision - 1,
      envelopeVersion: value.envelopeVersion,
      wrappedKey: value.wrappedKey,
      ciphertext: value.ciphertext,
      nonce: value.nonce,
      authTag: value.authTag,
      contentHash: value.contentHash,
    }, value.revision - 1),
    updatedAt: value.updatedAt,
  };
}

async function responseJSON(response, code) {
  try {
    const value = await response.json();
    if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error(code);
    return value;
  } catch {
    throw new Error(code);
  }
}

export async function registerWithDeviceConflictRetry({
  input,
  accountDevices,
  ensureIdentity,
  register,
} = {}) {
  if (!input || typeof accountDevices?.deviceID !== "function"
      || typeof accountDevices?.remember !== "function"
      || typeof accountDevices?.accepted !== "function"
      || typeof accountDevices?.replaceAfterConflict !== "function"
      || typeof ensureIdentity !== "function" || typeof register !== "function") {
    throw new Error("invalid_registration_device_flow");
  }
  const email = String(input.email ?? "").trim();
  let deviceID = await accountDevices.deviceID(email);
  deviceID = await accountDevices.remember(email, deviceID);
  for (let attempt = 0; attempt < 2; attempt += 1) {
    const identity = await ensureIdentity(deviceID);
    try {
      const result = await register({ ...input, deviceID, publicKey: identity?.publicKey ?? null });
      try { await accountDevices.accepted(email, deviceID); } catch {}
      return result;
    } catch (error) {
      if (attempt !== 0 || error?.message !== "device_conflict") throw error;
      const replacement = await accountDevices.replaceAfterConflict(email, deviceID);
      if (replacement === null) return { verificationRequired: true };
      deviceID = replacement;
    }
  }
  throw new Error("registration_failed");
}

export async function loginWithDeviceConflictRetry({
  input,
  accountDevices,
  ensureIdentity,
  login,
} = {}) {
  if (!input || typeof accountDevices?.deviceID !== "function"
      || typeof accountDevices?.remember !== "function"
      || typeof accountDevices?.accepted !== "function"
      || typeof accountDevices?.replaceAfterConflict !== "function"
      || typeof ensureIdentity !== "function" || typeof login !== "function") {
    throw new Error("invalid_login_device_flow");
  }
  const email = String(input.email ?? "").trim();
  let deviceID = await accountDevices.remember(email, await accountDevices.deviceID(email));
  for (let attempt = 0; attempt < 2; attempt += 1) {
    let identity = null;
    try { identity = await ensureIdentity(deviceID); } catch {
      // Team keys remain optional for Personal Vault login.
    }
    try {
      const user = await login({ ...input, deviceID, publicKey: identity?.publicKey ?? null });
      try { await accountDevices.accepted(email, deviceID); } catch {}
      return { user, identity };
    } catch (error) {
      if (attempt !== 0 || error?.message !== "device_conflict") throw error;
      const replacement = await accountDevices.replaceAfterConflict(email, deviceID);
      if (replacement === null || replacement === deviceID) throw error;
      deviceID = replacement;
    }
  }
  throw new Error("login_failed");
}

export function createAuthenticatedVaultClient({ fetchValue = globalThis.fetch, sessionStorageValue = undefined } = {}) {
  if (typeof fetchValue !== "function") throw new Error("invalid_fetch");
  let bindingStorage = sessionStorageValue;
  if (bindingStorage === undefined) {
    try { bindingStorage = globalThis.sessionStorage ?? null; } catch { bindingStorage = null; }
  }
  const bindingStorageKey = "selective-remote:browser-session-binding:v1";
  function readStoredBinding() {
    try { return bindingStorage?.getItem(bindingStorageKey) ?? null; } catch { return null; }
  }
  function writeStoredBinding(binding) {
    try {
      if (binding) bindingStorage?.setItem(bindingStorageKey, binding);
      else bindingStorage?.removeItem(bindingStorageKey);
    } catch { /* A memory-only session remains usable until this tab closes. */ }
  }
  let user = null;
  let currentDeviceID = null;
  let cookieSessionBinding = null;
  let sessionEpoch = 0;
  const identityListeners = new Set();
  function invalidateIdentity(cause = undefined) { sessionEpoch++; for (const listener of identityListeners) listener(cause); }

  async function requireV1WriteFence({ personal = false } = {}) {
    const epoch = sessionEpoch, account = user?.id, device = currentDeviceID;
    if (!account) throw new Error("authentication_required");
    const requireCurrent = () => {
      if (sessionEpoch !== epoch || user?.id !== account || currentDeviceID !== device) throw new Error("authentication_required");
    };
    const response = await fetchValue("/v1/meta", { headers: { Accept: "application/json" },
      cache: "no-store", credentials: "same-origin", referrerPolicy: "no-referrer" });
    requireCurrent();
    const personalPilot = personal && response.headers?.get("x-selective-personal-vault-write-status") === "pilot";
    if (response.ok && !personalPilot && response.headers?.get("x-selective-v1-write-status") === "vault_write_temporarily_unavailable") {
      throw new Error("vault_write_temporarily_unavailable");
    }
    if (!response.ok || response.headers?.get("x-selective-v1-write-fence") !== "1") {
      throw new Error("vault_client_upgrade_required");
    }
    if (personalPilot) {
      const availability = await authorizedRequest("/v1/vault/write-availability");
      requireCurrent();
      if (availability.status !== 204) throw new Error("vault_write_temporarily_unavailable");
    }
    return requireCurrent;
  }

  async function authorizedRequest(path, options = {}, { reauthenticationErrors = [] } = {}) {
    const requestEpoch = sessionEpoch;
    const requestHadUser = Boolean(user?.id);
    const response = await fetchValue(path, {
      ...options,
      headers: {
        ...(options.headers ?? {}),
        Accept: "application/json",
        ...(cookieSessionBinding ? { "X-Selective-Session-Binding": cookieSessionBinding } : {}),
        ...(options.body ? { "Content-Type": "application/json" } : {}),
      },
      cache: "no-store",
      credentials: "same-origin",
      mode: "same-origin",
      redirect: "error",
      referrerPolicy: "strict-origin",
    });
    if (response.status === 401 || response.status === 409) {
      const result = await response.clone().json().catch(() => null);
      if (response.status === 409 && result?.error !== "browser_session_changed") return response;
      if (reauthenticationErrors.includes(result?.error)) return response;
      const error = new Error("authentication_required");
      if (requestEpoch === sessionEpoch) {
        // Local receipt identifies the request that actually retired authentication.
        error.invalidatedSessionEpoch = String(requestEpoch);
        error.retiredAuthenticatedSession = requestHadUser;
        user = null;
        currentDeviceID = null;
        cookieSessionBinding = null;
        invalidateIdentity(error);
      }
      throw error;
    }
    return response;
  }

  return {
    async register({ displayName, username, email, password, deviceID, publicKey = null, invitationToken = null }) {
      const normalizedDeviceID = String(deviceID ?? "").toLowerCase();
      if (!uuidPattern.test(normalizedDeviceID)) throw new Error("invalid_device");
      const normalizedName = String(displayName ?? "").trim();
      if (!normalizedName || normalizedName.length > 120) throw new Error("invalid_display_name");
      const normalizedUsername = String(username ?? "").trim().toLowerCase();
      if (!/^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$/.test(normalizedUsername)) {
        throw new Error("invalid_username");
      }
      const normalizedPublicKey = publicKey === null ? null : normalizeTeamDevicePublicKey(publicKey);
      const response = await fetchValue("/v1/auth/register", {
        method: "POST",
        headers: { Accept: "application/json", "Content-Type": "application/json" },
        body: JSON.stringify({
          displayName: normalizedName,
          username: normalizedUsername,
          email: String(email ?? "").trim(),
          password: normalizedPassword(password),
          ...(invitationToken ? { invitationToken: String(invitationToken).trim() } : {}),
          device: {
            id: normalizedDeviceID,
            name: "Web browser",
            platform: "web",
            appVersion: "0.32",
            publicKey: normalizedPublicKey,
          },
        }),
        cache: "no-store",
        credentials: "omit",
        referrerPolicy: "no-referrer",
      });
      const result = await responseJSON(response, "registration_failed");
      if (!response.ok) {
        const code = ["registration_disabled", "invalid_team_invitation", "rate_limited", "smtp_not_configured", "device_conflict"].includes(result.error)
          ? result.error : "registration_failed";
        throw new Error(code);
      }
      if (result.verificationRequired !== true || Object.keys(result).length !== 1) {
        throw new Error("registration_failed");
      }
      return { verificationRequired: true };
    },

    async requestPasswordReset(email) {
      const response = await fetchValue("/v1/auth/request-password-reset", {
        method: "POST",
        headers: { Accept: "application/json", "Content-Type": "application/json" },
        body: JSON.stringify({ email: String(email ?? "").trim() }),
        cache: "no-store",
        credentials: "omit",
        referrerPolicy: "no-referrer",
      });
      const result = await responseJSON(response, "recovery_failed");
      if (!response.ok || result.accepted !== true) throw new Error("recovery_failed");
      return { accepted: true };
    },

    async login({ email, password, deviceID, publicKey = null }) {
      invalidateIdentity();
      const loginEpoch = sessionEpoch;
      user = null;
      currentDeviceID = null;
      cookieSessionBinding = null;
      writeStoredBinding(null);
      const normalizedDeviceID = String(deviceID ?? "").toLowerCase();
      if (!uuidPattern.test(normalizedDeviceID)) throw new Error("invalid_device");
      const normalizedPublicKey = publicKey === null ? null : normalizeTeamDevicePublicKey(publicKey);
      const response = await fetchValue("/v1/auth/browser/login", {
        method: "POST",
        headers: { Accept: "application/json", "Content-Type": "application/json" },
        body: JSON.stringify({
          email: String(email ?? "").trim(),
          password: String(password ?? ""),
          device: {
            id: normalizedDeviceID,
            name: "Web browser",
            platform: "web",
            appVersion: "0.32",
            publicKey: normalizedPublicKey,
          },
        }),
        cache: "no-store",
        credentials: "same-origin",
        mode: "same-origin",
        redirect: "error",
        referrerPolicy: "strict-origin",
      });
      const result = await responseJSON(response, "login_failed");
      if (loginEpoch !== sessionEpoch) throw new Error("authentication_required");
      if (!response.ok) {
        const deviceError = response.status === 409 && result.error === "device_conflict"
          || response.status === 400 && result.error === "invalid_device";
        const code = deviceError || ["invalid_credentials", "email_not_verified", "rate_limited", "cloud_upgrade_required"].includes(result.error)
          ? result.error : "login_failed";
        const error = new Error(code);
        // A legacy route can return a generic denial. Only an explicit upgrade
        // code identifies a version mismatch. Keep the existing login error.
        if (code === "login_failed" && (response.status === 426 ||
            (response.status === 401 && result.error === "unauthorized"))) {
          error.refreshLoginPage = true;
        }
        throw error;
      }
      if (Object.keys(result).some(key => key !== "user" && key !== "deviceID")) {
        throw new Error("login_failed");
      }
      if (!result.user || typeof result.user !== "object" || !uuidPattern.test(String(result.user.id ?? ""))) {
        throw new Error("login_failed");
      }
      if (String(result.deviceID ?? "").toLowerCase() !== normalizedDeviceID) throw new Error("login_failed");
      const loginBinding = response.headers.get("X-Selective-Session-Binding");
      if (!uuidPattern.test(String(loginBinding ?? ""))) throw new Error("cloud_upgrade_required");
      cookieSessionBinding = String(loginBinding).toLowerCase();
      writeStoredBinding(cookieSessionBinding);
      currentDeviceID = normalizedDeviceID;
      user = {
        id: String(result.user.id).toLowerCase(),
        email: String(result.user.email ?? ""),
        username: String(result.user.username ?? ""),
        displayName: String(result.user.displayName ?? ""),
      };
      return structuredClone(user);
    },

    async restoreSession() {
      invalidateIdentity();
      const restoreEpoch = sessionEpoch;
      user = null;
      currentDeviceID = null;
      cookieSessionBinding = null;
      const response = await authorizedRequest("/v1/me");
      if (!response.ok) throw new Error("authentication_required");
      const result = await responseJSON(response, "authentication_required");
      const binding = response.headers.get("X-Selective-Session-Binding");
      if (restoreEpoch !== sessionEpoch) throw new Error("authentication_required");
      if (!uuidPattern.test(String(binding ?? ""))) throw new Error("cloud_upgrade_required");
      if (String(readStoredBinding() ?? "").toLowerCase() !== String(binding).toLowerCase()) {
        throw new Error("authentication_required");
      }
      if (!uuidPattern.test(String(result.id ?? "")) || !uuidPattern.test(String(result.deviceID ?? ""))) {
        throw new Error("authentication_required");
      }
      cookieSessionBinding = String(binding).toLowerCase();
      currentDeviceID = String(result.deviceID).toLowerCase();
      user = {
        id: String(result.id).toLowerCase(),
        email: String(result.email ?? ""),
        username: String(result.username ?? ""),
        displayName: String(result.displayName ?? ""),
      };
      return structuredClone(user);
    },

    publicationIdentity(endpoint = globalThis.location?.origin) {
      return user ? {endpoint, accountID:user.id, deviceID:currentDeviceID, sessionEpoch:String(sessionEpoch)} : null;
    },
    sessionGeneration() { return String(sessionEpoch); },
    subscribePublicationIdentity(listener) { identityListeners.add(listener); return () => identityListeners.delete(listener); },
    publicationTransport() {
      async function json(scope, route, query = null) {
        if (!user || !currentDeviceID) throw new Error("authentication_required");
        const teamID=normalizedUUID(scope.teamID,'invalid_team'),vaultID=normalizedUUID(scope.vaultID,'invalid_vault');
        const parameters=new URLSearchParams();
        for(const [key,value] of Object.entries(query ?? {})) if(value!==null && value!==undefined && key!=='header' && key!=='inventory') parameters.set(key,String(value));
        let response;
        try { response=await authorizedRequest(`/v1/teams/${teamID}/vaults/${vaultID}/publication/${route}${parameters.size?'?'+parameters:''}`, {headers:{'x-vault-schema-version':'2','x-vault-capability':'resource_acl_v2','x-publication-version':'1'}}); }
        catch(error) { if(error instanceof TypeError) throw new Error('publication_network_unavailable'); throw error; }
        const result=await responseJSON(response,'publication_response_invalid');
        if(!response.ok) { const error=new Error(typeof result.error==='string'?result.error:'publication_request_failed');error.status=response.status;throw error; }
        return result;
      }
      return {header:scope=>json(scope,'header'),inspection:(scope,q)=>json(scope,'inspection',q),publisher:(scope,q)=>json(scope,'publisher',q),directory:(scope,q)=>json(scope,'directory',q),part:(scope,q)=>{
        const {resourceID,part,...pin}=q;
        if(!['GENERAL','METADATA','SECRET'].includes(part))throw new Error('invalid_resource_part');
        return json(scope,`resources/${normalizedUUID(resourceID,'invalid_resource')}/parts/${part}`,pin);
      }};
    },
    accessClient() {
      return createAccessClient({ request: authorizedRequest, currentUserID: () => user?.id ?? null,
        currentDeviceID: () => currentDeviceID });
    },
    wholePublicationTransport(teamID) {
      return createWholePublicationTransport({ request: authorizedRequest, teamID,
        getIdentity: () => user ? { accountID: user.id, deviceID: currentDeviceID, sessionEpoch: String(sessionEpoch) } : null, inspectionTransport: this.publicationTransport() });
    },

    session() {
      return user ? structuredClone(user) : null;
    },

    deviceID() {
      return currentDeviceID;
    },

    async usernameAvailability(username) {
      const normalized = String(username ?? "").trim().toLowerCase();
      if (!/^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$/.test(normalized)) throw new Error("invalid_username");
      const response = await authorizedRequest(`/v1/account/username-availability?username=${encodeURIComponent(normalized)}`);
      const result = await responseJSON(response, "username_check_failed");
      if (!response.ok || result.username !== normalized || typeof result.available !== "boolean") throw new Error("username_check_failed");
      return result;
    },

    async updateUsername({ username, password }) {
      if (!user) throw new Error("authentication_required");
      const updateEpoch = sessionEpoch;
      const sourceUser = structuredClone(user);
      const response = await authorizedRequest("/v1/account/username", {
        method: "PATCH", body: JSON.stringify({ username, password: String(password ?? "") }),
      });
      const result = await responseJSON(response, "username_update_failed");
      if (!response.ok) throw new Error(["invalid_username", "username_exists", "invalid_credentials"].includes(result.error) ? result.error : "username_update_failed");
      const updatedUsername = String(result.username ?? "");
      if (sessionEpoch !== updateEpoch) return { ...sourceUser, username: updatedUsername, sessionChanged: true };
      user.username = updatedUsername;
      return structuredClone(user);
    },

    async changePassword({ currentPassword, newPassword }) {
      const response = await authorizedRequest("/v1/account/password", {
        method: "PATCH",
        body: JSON.stringify({ currentPassword: String(currentPassword ?? ""), newPassword: normalizedPassword(newPassword) }),
      });
      const result = await responseJSON(response, "password_change_failed");
      if (!response.ok) throw new Error(["invalid_password", "invalid_credentials", "personal_vault_rewrap_required"].includes(result.error) ? result.error : "password_change_failed");
      if (result.changed !== true) throw new Error("password_change_failed");
      return { changed: true };
    },

    async logout() {
      const logoutBinding = cookieSessionBinding;
      user = null;
      currentDeviceID = null;
      cookieSessionBinding = null;
      writeStoredBinding(null);
      invalidateIdentity();
      const response = await authorizedRequest("/v1/auth/logout", { method: "POST",
        headers: logoutBinding ? { "X-Selective-Session-Binding": logoutBinding } : {} });
      if (response.status !== 204) throw new Error("logout_unconfirmed");
    },

    async deleteAccount({ email, password }) {
      const deletionEpoch = sessionEpoch;
      const response = await authorizedRequest("/v1/me", {
        method: "DELETE",
        body: JSON.stringify({ email: String(email ?? "").trim(), password: normalizedPassword(password) }),
      });
      const result = await responseJSON(response, "account_delete_failed");
      if (!response.ok) {
        const code = ["invalid_credentials", "account_email_mismatch", "account_owns_teams"].includes(result.error)
          ? result.error : "account_delete_failed";
        throw new Error(code);
      }
      if (result.deleted !== true || Object.keys(result).length !== 1) throw new Error("account_delete_failed");
      // A 2xx response confirms the original deletion even if another login
      // has replaced its session while the request was in flight.
      if (sessionEpoch !== deletionEpoch) return { deleted: true, sessionChanged: true };
      user = null;
      currentDeviceID = null;
      cookieSessionBinding = null;
      writeStoredBinding(null);
      invalidateIdentity();
      return { deleted: true };
    },

    async listDevices() {
      const response = await authorizedRequest("/v1/devices");
      const result = await responseJSON(response, "devices_download_failed");
      if (!response.ok || !Array.isArray(result.devices) || result.devices.length > 1_000) {
        throw new Error("devices_download_failed");
      }
      return result.devices.map(normalizedAccountDevice);
    },

    async deviceTrustSnapshot() {
      const response = await authorizedRequest("/v1/device-trust");
      if (response.status === 404) throw new Error("device_trust_unsupported");
      const result = await responseJSON(response, "device_trust_download_failed");
      if (!response.ok || !["UNINITIALIZED", "ROOT_PUBLISHED"].includes(result?.state)) {
        throw new Error("device_trust_download_failed");
      }
      return result;
    },

    async deviceTrustRequests() {
      const response = await authorizedRequest("/v1/device-trust/requests");
      if (response.status === 404) throw new Error("device_trust_unsupported");
      const result = await responseJSON(response, "device_trust_download_failed");
      if (!response.ok || !Array.isArray(result?.requests) || result.requests.length > 100) {
        throw new Error("device_trust_download_failed");
      }
      return result.requests;
    },

    async deviceTrustMutation(path, body, idempotencyKey) {
      const response = await authorizedRequest(path, {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        ...(body === null ? {} : { body: JSON.stringify(body) }),
      });
      const result = await responseJSON(response, "device_trust_update_failed");
      if (!response.ok) throw new Error(result?.error || "device_trust_update_failed");
      return result;
    },

    async deviceTrustChallenge(requestID, challengeID) {
      const request = normalizedUUID(requestID, "device_trust_invalid");
      const challenge = normalizedUUID(challengeID, "device_trust_invalid");
      const response = await authorizedRequest(
        `/v1/device-trust/requests/${request}/challenges/${challenge}`);
      const result = await responseJSON(response, "device_trust_download_failed");
      if (!response.ok || !result?.challenge) throw new Error("device_trust_download_failed");
      return result;
    },

    async revokeDevice(deviceID) {
      const normalizedDeviceID = normalizedUUID(deviceID, "invalid_device");
      const response = await authorizedRequest(`/v1/devices/${normalizedDeviceID}`, { method: "DELETE" });
      if (response.status !== 204) throw new Error("device_revoke_failed");
      return { revoked: true, deviceID: normalizedDeviceID };
    },

    async listTeams() {
      const response = await authorizedRequest("/v1/teams");
      const result = await responseJSON(response, "teams_download_failed");
      if (!response.ok || !Array.isArray(result.teams) || result.teams.length > 1_000) {
        throw new Error("teams_download_failed");
      }
      return result.teams.map(normalizedTeam);
    },

    async createTeam({ name, idempotencyKey = generatedIdempotencyKey("web:team:create") }) {
      const response = await authorizedRequest("/v1/teams", {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({ name: normalizedTeamName(name) }),
      });
      const result = await responseJSON(response, "team_create_failed");
      if (!response.ok || !result.team) throw new Error("team_create_failed");
      return normalizedTeam(result.team);
    },

    async renameTeam({ teamID, name, idempotencyKey = generatedIdempotencyKey("web:team:rename") }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}`, {
        method: "PATCH",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({ name: normalizedTeamName(name) }),
      });
      const result = await responseJSON(response, "team_rename_failed");
      if (!response.ok || !result.team) throw new Error("team_rename_failed");
      return normalizedTeam(result.team);
    },

    async transferTeamOwnership({
      teamID,
      membershipID,
      password,
      idempotencyKey = generatedIdempotencyKey("web:team:ownership"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedMembershipID = normalizedUUID(membershipID, "invalid_team_member");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/ownership-transfer`, {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({ membershipID: normalizedMembershipID, password: normalizedPassword(password) }),
      });
      const result = await responseJSON(response, "team_ownership_transfer_failed");
      if (!response.ok || result.transferred !== true
        || normalizedUUID(result.teamID, "team_ownership_transfer_failed") !== normalizedTeamID
        || normalizedUUID(result.previousOwnerMembershipID, "team_ownership_transfer_failed") === normalizedMembershipID
        || normalizedUUID(result.ownerMembershipID, "team_ownership_transfer_failed") !== normalizedMembershipID) {
        throw new Error("team_ownership_transfer_failed");
      }
      return {
        transferred: true,
        teamID: normalizedTeamID,
        previousOwnerMembershipID: result.previousOwnerMembershipID.toLowerCase(),
        ownerMembershipID: normalizedMembershipID,
      };
    },

    async archiveTeam({
      teamID,
      expectedName,
      password,
      idempotencyKey = generatedIdempotencyKey("web:team:archive"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}`, {
        method: "DELETE",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({
          expectedName: confirmedTeamName(expectedName),
          password: normalizedPassword(password),
        }),
      }, { reauthenticationErrors: ["invalid_credentials"] });
      const result = await responseJSON(response, "team_archive_failed");
      if (!response.ok) {
        const code = ["invalid_credentials", "team_name_mismatch"].includes(result.error)
          ? result.error : "team_archive_failed";
        throw new Error(code);
      }
      if (result.archived !== true
        || normalizedUUID(result.teamID, "team_archive_failed") !== normalizedTeamID) {
        throw new Error("team_archive_failed");
      }
      return { archived: true, teamID: normalizedTeamID };
    },

    async listTeamMembers(teamID) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/members`);
      const result = await responseJSON(response, "team_members_download_failed");
      if (!response.ok || !Array.isArray(result.members) || result.members.length > 10_000) {
        throw new Error("team_members_download_failed");
      }
      return result.members.map(normalizedTeamMember);
    },

    async listTeamActivity(teamID, { limit = 50, cursor = null } = {}) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      if (!Number.isSafeInteger(limit) || limit < 1 || limit > 100
        || (cursor !== null && !/^[1-9][0-9]{0,18}$/u.test(String(cursor)))) {
        throw new Error("invalid_team_activity_query");
      }
      const query = new URLSearchParams({ limit: String(limit) });
      if (cursor !== null) query.set("cursor", String(cursor));
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/activity?${query}`);
      const result = await responseJSON(response, "team_activity_download_failed");
      if (!response.ok || !Array.isArray(result.events) || result.events.length > limit
        || (result.nextCursor !== null && !/^[1-9][0-9]{0,18}$/u.test(String(result.nextCursor)))) {
        throw new Error("team_activity_download_failed");
      }
      return {
        events: result.events.map(normalizedTeamActivityEvent),
        nextCursor: result.nextCursor === null ? null : String(result.nextCursor),
      };
    },

    async listTeamMembersPage(teamID, { search = "", role = "", limit = 50, cursor = null } = {}) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedSearch = String(search ?? "").trim().toLowerCase();
      const normalizedRole = String(role ?? "").trim().toLowerCase();
      if (normalizedSearch.length > 120
        || (normalizedRole && !["owner", "admin", "editor", "viewer"].includes(normalizedRole))
        || !Number.isSafeInteger(limit) || limit < 1 || limit > 100) {
        throw new Error("invalid_team_member_query");
      }
      const normalizedCursor = cursor === null ? null : normalizedUUID(cursor, "invalid_team_member_query");
      const query = new URLSearchParams({ limit: String(limit) });
      if (normalizedSearch) query.set("search", normalizedSearch);
      if (normalizedRole) query.set("role", normalizedRole);
      if (normalizedCursor) query.set("cursor", normalizedCursor);
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/members?${query}`);
      const result = await responseJSON(response, "team_members_download_failed");
      if (response.ok && Array.isArray(result.members)
        && !("nextCursor" in result) && !("total" in result)) {
        const filtered = result.members.map(normalizedTeamMember).filter((member) => (
          (!normalizedSearch
            || member.username.toLowerCase().includes(normalizedSearch)
            || member.displayName.toLowerCase().includes(normalizedSearch))
          && (!normalizedRole || member.role === normalizedRole)
        ));
        const cursorIndex = normalizedCursor
          ? filtered.findIndex((member) => member.id === normalizedCursor)
          : -1;
        const start = normalizedCursor ? cursorIndex + 1 : 0;
        if (normalizedCursor && cursorIndex < 0) throw new Error("team_members_download_failed");
        const members = filtered.slice(start, start + limit);
        return {
          members,
          nextCursor: start + members.length < filtered.length ? members.at(-1)?.id ?? null : null,
          total: filtered.length,
        };
      }
      if (!response.ok || !Array.isArray(result.members) || result.members.length > limit
        || !Number.isSafeInteger(result.total) || result.total < result.members.length
        || (result.nextCursor !== null && !uuidPattern.test(String(result.nextCursor ?? "")))) {
        throw new Error("team_members_download_failed");
      }
      return {
        members: result.members.map(normalizedTeamMember),
        nextCursor: result.nextCursor,
        total: result.total,
      };
    },

    async listTeamInvitations(teamID) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/invitations`);
      const result = await responseJSON(response, "team_invitations_download_failed");
      if (!response.ok || !Array.isArray(result.invitations) || result.invitations.length > 10_000) {
        throw new Error("team_invitations_download_failed");
      }
      const invitations = result.invitations.map(normalizedTeamInvitation);
      if (new Set(invitations.map((value) => value.id)).size !== invitations.length
        || invitations.some((value) => value.teamID !== normalizedTeamID)) {
        throw new Error("team_invitations_download_failed");
      }
      return invitations;
    },

    async listPendingTeamInvitations() {
      const response = await authorizedRequest("/v1/team-invitations");
      const result = await responseJSON(response, "team_invitations_download_failed");
      if (!response.ok || !Array.isArray(result.invitations) || result.invitations.length > 10_000) {
        throw new Error("team_invitations_download_failed");
      }
      const invitations = result.invitations.map(normalizedTeamInvitation);
      if (new Set(invitations.map((value) => value.id)).size !== invitations.length
        || invitations.some((value) => value.type !== "username"
          || value.targetUsername !== user?.username)) {
        throw new Error("team_invitations_download_failed");
      }
      return invitations;
    },

    async inviteTeamMember({
      teamID,
      username = null,
      email = null,
      type = username !== null ? "username" : email !== null ? "email" : "link",
      role,
      idempotencyKey = generatedIdempotencyKey("web:team:invite"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedRole = String(role ?? "");
      if (!["admin", "editor", "viewer"].includes(normalizedRole)) throw new Error("invalid_team_role");
      const invitationType = String(type ?? "");
      let body;
      if (invitationType === "username") {
        const normalizedUsername = String(username ?? "").trim().toLowerCase().replace(/^@/u, "");
        if (!/^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$/.test(normalizedUsername)) {
          throw new Error("invalid_username");
        }
        body = { username: normalizedUsername, role: normalizedRole, preprovisionWrappers: true };
      } else if (invitationType === "link") {
        body = { type: "link", role: normalizedRole };
      } else if (invitationType === "email") {
        const normalizedEmail = String(email ?? "").trim().toLowerCase();
        if (!normalizedEmail || normalizedEmail.length > 254) throw new Error("invalid_email");
        body = { email: normalizedEmail, role: normalizedRole };
      } else {
        throw new Error("invalid_team_invitation");
      }
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/invitations`, {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify(body),
      });
      const result = await responseJSON(response, "team_invitation_failed");
      if (!response.ok) {
        const code = [
          "team_vault_rotation_required",
          "team_vault_key_unavailable",
          "team_member_exists",
          "team_access_denied",
          "invalid_username",
          "invalid_team_role",
        ].includes(result.error) ? result.error : "team_invitation_failed";
        throw new Error(code);
      }
      if (!result.invitation || "token" in result.invitation) {
        throw new Error("team_invitation_failed");
      }
      const invitation = normalizedTeamInvitation(result.invitation);
      if (invitation.type !== invitationType
        || (invitationType === "username" && invitation.targetUsername !== body.username)
        || (invitationType === "link" && !invitation.acceptanceURL)) {
        throw new Error("team_invitation_failed");
      }
      invitation.preprovisioning = normalizedTeamInvitationPreprovisioning(result.preprovisioning);
      return invitation;
    },

    async preprovisionTeamInvitationWrappers({
      teamID,
      invitationID,
      wrappers,
      idempotencyKey = generatedIdempotencyKey("web:team:invite:wrappers"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedInvitationID = normalizedUUID(invitationID, "invalid_team_invitation");
      if (!Array.isArray(wrappers) || wrappers.length < 1 || wrappers.length > 1_024) {
        throw new Error("invalid_team_vault_wrappers");
      }
      const normalizedWrappers = wrappers.map((entry) => {
        if (!entry || typeof entry !== "object" || Array.isArray(entry)
          || !Number.isSafeInteger(entry.keyGeneration) || entry.keyGeneration < 1) {
          throw new Error("invalid_team_vault_wrappers");
        }
        return {
          vaultID: normalizedUUID(entry.vaultID, "invalid_team_vault_wrappers"),
          keyGeneration: entry.keyGeneration,
          wrapper: normalizedTeamWrapper(entry.wrapper),
        };
      });
      const response = await authorizedRequest(
        `/v1/teams/${normalizedTeamID}/invitations/${normalizedInvitationID}/wrappers`,
        {
          method: "POST",
          headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
          body: JSON.stringify({ wrappers: normalizedWrappers }),
        },
      );
      const result = await responseJSON(response, "team_invitation_wrapper_preprovision_failed");
      if (!response.ok || result.ready !== true
        || !Number.isSafeInteger(result.wrappers) || result.wrappers !== normalizedWrappers.length) {
        throw new Error("team_invitation_wrapper_preprovision_failed");
      }
      return { ready: true, wrappers: result.wrappers };
    },

    async acceptTeamInvitation({
      token: invitationToken = null,
      invitationID = null,
      idempotencyKey = generatedIdempotencyKey("web:team:accept"),
    }) {
      const hasToken = invitationToken !== null;
      const hasInvitationID = invitationID !== null;
      if (hasToken === hasInvitationID) throw new Error("invalid_team_invitation");
      const body = hasToken
        ? { token: String(invitationToken ?? "").trim() }
        : { invitationID: normalizedUUID(invitationID, "invalid_team_invitation") };
      if (hasToken && (body.token.length < 32 || body.token.length > 512)) {
        throw new Error("invalid_team_invitation");
      }
      const response = await authorizedRequest("/v1/team-invitations/accept", {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify(body),
      });
      const result = await responseJSON(response, "team_invitation_accept_failed");
      if (!response.ok || !result.membership) throw new Error("team_invitation_accept_failed");
      return normalizedTeamMember(result.membership);
    },

    async cancelTeamInvitation({
      teamID,
      invitationID,
      idempotencyKey = generatedIdempotencyKey("web:team:invite:cancel"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedInvitationID = normalizedUUID(invitationID, "invalid_team_invitation");
      const response = await authorizedRequest(
        `/v1/teams/${normalizedTeamID}/invitations/${normalizedInvitationID}`,
        {
          method: "DELETE",
          headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        },
      );
      const result = await responseJSON(response, "team_invitation_cancel_failed");
      if (!response.ok || result.cancelled !== true || Object.keys(result).length !== 1) {
        throw new Error("team_invitation_cancel_failed");
      }
      return { cancelled: true };
    },

    async updateTeamMemberRole({ teamID, membershipID, role, idempotencyKey = generatedIdempotencyKey("web:team:role") }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedMembershipID = normalizedUUID(membershipID, "invalid_team_member");
      const normalizedRole = String(role ?? "");
      if (!["owner", "admin", "editor", "viewer"].includes(normalizedRole)) throw new Error("invalid_team_role");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/members/${normalizedMembershipID}`, {
        method: "PATCH",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({ role: normalizedRole }),
      });
      const result = await responseJSON(response, "team_member_role_failed");
      if (!response.ok || !result.membership) throw new Error("team_member_role_failed");
      return normalizedTeamMember(result.membership);
    },

    async revokeTeamMember({ teamID, membershipID, idempotencyKey = generatedIdempotencyKey("web:team:revoke") }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedMembershipID = normalizedUUID(membershipID, "invalid_team_member");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/members/${normalizedMembershipID}`, {
        method: "DELETE",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
      });
      const result = await responseJSON(response, "team_member_revoke_failed");
      if (!response.ok || result.revoked !== true || !Number.isSafeInteger(result.rotationRequiredVaults)) {
        throw new Error("team_member_revoke_failed");
      }
      return { revoked: true, rotationRequiredVaults: result.rotationRequiredVaults };
    },

    async listTeamMembershipDevices({ teamID, membershipID }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedMembershipID = normalizedUUID(membershipID, "invalid_team_member");
      const response = await authorizedRequest(
        `/v1/teams/${normalizedTeamID}/members/${normalizedMembershipID}/devices`,
      );
      const result = await responseJSON(response, "team_member_devices_download_failed");
      if (!response.ok || !Array.isArray(result.devices) || result.devices.length > 1_000) {
        throw new Error("team_member_devices_download_failed");
      }
      const memberDevices = result.devices.map(normalizedTeamMembershipDevice);
      if (new Set(memberDevices.map((device) => device.id)).size !== memberDevices.length) {
        throw new Error("team_member_devices_download_failed");
      }
      return memberDevices;
    },

    async getTeamDeviceAdmissionPolicy(teamID) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(
        `/v1/teams/${normalizedTeamID}/device-admission-policy`,
      );
      const result = await responseJSON(response, "team_device_admission_policy_download_failed");
      if (!response.ok || typeof result.automaticDeviceAdmission !== "boolean"
        || typeof result.editable !== "boolean") {
        throw new Error("team_device_admission_policy_download_failed");
      }
      return {
        automaticDeviceAdmission: result.automaticDeviceAdmission,
        editable: result.editable,
      };
    },

    async updateTeamDeviceAdmissionPolicy({
      teamID,
      automaticDeviceAdmission,
      idempotencyKey = generatedIdempotencyKey("web:team:device:policy"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      if (typeof automaticDeviceAdmission !== "boolean") {
        throw new Error("invalid_team_device_admission_policy");
      }
      const response = await authorizedRequest(
        `/v1/teams/${normalizedTeamID}/device-admission-policy`,
        {
          method: "PUT",
          headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
          body: JSON.stringify({ automaticDeviceAdmission }),
        },
      );
      const result = await responseJSON(response, "team_device_admission_policy_update_failed");
      if (!response.ok || result.automaticDeviceAdmission !== automaticDeviceAdmission
        || !Number.isSafeInteger(result.admittedDevices) || result.admittedDevices < 0) {
        throw new Error("team_device_admission_policy_update_failed");
      }
      return {
        automaticDeviceAdmission: result.automaticDeviceAdmission,
        admittedDevices: result.admittedDevices,
      };
    },

    async admitTeamMembershipDevice({
      teamID, membershipID, deviceID, publicKey,
      idempotencyKey = generatedIdempotencyKey("web:team:device:admit"),
    }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const normalizedMembershipID = normalizedUUID(membershipID, "invalid_team_member");
      const normalizedDeviceID = normalizedUUID(deviceID, "invalid_device");
      const response = await authorizedRequest(
        `/v1/teams/${normalizedTeamID}/members/${normalizedMembershipID}/devices/${normalizedDeviceID}`,
        {
          method: "POST",
          headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
          body: JSON.stringify({ publicKey: normalizeTeamDevicePublicKey(publicKey) }),
        },
      );
      const result = await responseJSON(response, "team_member_device_admission_failed");
      if (!response.ok || result.admitted !== true
        || normalizedUUID(result.membershipID, "team_member_device_admission_failed") !== normalizedMembershipID
        || normalizedUUID(result.deviceID, "team_member_device_admission_failed") !== normalizedDeviceID) {
        throw new Error("team_member_device_admission_failed");
      }
      return { admitted: true, membershipID: normalizedMembershipID, deviceID: normalizedDeviceID };
    },

    async listSharedVaults(teamID) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/vaults`);
      const result = await responseJSON(response, "shared_vaults_download_failed");
      if (!response.ok || !Array.isArray(result.vaults) || result.vaults.length > 10_000) {
        throw new Error("shared_vaults_download_failed");
      }
      return result.vaults.map((vault) => normalizedSharedVault(vault, normalizedTeamID));
    },

    async createSharedVault({ teamID, name, idempotencyKey = generatedIdempotencyKey("web:team:vault:create") }) {
      const normalizedTeamID = normalizedUUID(teamID, "invalid_team");
      const response = await authorizedRequest(`/v1/teams/${normalizedTeamID}/vaults`, {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({ name: normalizedTeamName(name, "invalid_shared_vault") }),
      });
      const result = await responseJSON(response, "shared_vault_create_failed");
      if (!response.ok || !result.vault) throw new Error("shared_vault_create_failed");
      return normalizedSharedVault(result.vault, normalizedTeamID);
    },

    async getVault(scope = personalVaultScope) {
      normalizedScope(scope);
      const response = await authorizedRequest("/v1/vault");
      if (!response.ok) throw new Error("vault_download_failed");
      return normalizedRemoteVault(await responseJSON(response, "vault_download_failed"));
    },

    async preflightPersonalVaultWrite() {
      const requireCurrent = await requireV1WriteFence({ personal: true });
      requireCurrent();
    },

    async putVault(scope = personalVaultScope, envelope) {
      normalizedScope(scope);
      const normalized = normalizedEnvelope(envelope);
      const requireCurrent = await requireV1WriteFence({ personal: true });
      requireCurrent();
      const response = await authorizedRequest("/v1/vault", {
        method: "PUT",
        headers: {
          "X-Selective-V1-Write-Fence": "1",
          "X-Selective-Personal-Vault-Writer": "migration-checkpoint-v1",
        },
        body: JSON.stringify({ protocol: "framed-v1", envelope: normalized }),
      });
      const result = await responseJSON(response, "vault_upload_failed");
      if (response.status === 503 && result?.error === "vault_write_temporarily_unavailable") {
        throw new Error("vault_write_temporarily_unavailable");
      }
      if (response.status === 426 || (response.status === 400 && result?.error === "invalid_vault_envelope")) {
        throw new Error("vault_client_upgrade_required");
      }
      if (response.status === 409) {
        if (result.conflict !== true || !Number.isSafeInteger(result.revision) || result.revision < 0) {
          throw new Error("vault_upload_failed");
        }
        return { conflict: true, revision: result.revision };
      }
      if (!response.ok || result.conflict !== false || !Number.isSafeInteger(result.revision) || result.revision < 1) {
        throw new Error("vault_upload_failed");
      }
      return { conflict: false, revision: result.revision };
    },

    async approveDeviceKey({ deviceID, publicKey, idempotencyKey }) {
      const normalizedDeviceID = normalizedUUID(deviceID, "invalid_device");
      const response = await authorizedRequest(`/v1/devices/${normalizedDeviceID}`, {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({ publicKey: normalizeTeamDevicePublicKey(publicKey) }),
      });
      const result = await responseJSON(response, "device_approval_failed");
      if (!response.ok || result.approved !== true
        || normalizedUUID(result.deviceID, "device_approval_failed") !== normalizedDeviceID) {
        throw new Error("device_approval_failed");
      }
      return { approved: true, deviceID: normalizedDeviceID };
    },

    async bootstrapDeviceKey({ password, publicKey, idempotencyKey }) {
      if (!currentDeviceID) throw new Error("authentication_required");
      const response = await authorizedRequest("/v1/devices/bootstrap-key", {
        method: "POST",
        headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
        body: JSON.stringify({
          password: String(password ?? ""),
          publicKey: normalizeTeamDevicePublicKey(publicKey),
        }),
      });
      const result = await responseJSON(response, "device_key_bootstrap_failed");
      if (!response.ok || result.approved !== true || typeof result.bootstrapped !== "boolean"
        || normalizedUUID(result.deviceID, "device_key_bootstrap_failed") !== currentDeviceID) {
        throw new Error("device_key_bootstrap_failed");
      }
      return { approved: true, deviceID: currentDeviceID, bootstrapped: result.bootstrapped };
    },

    async listTeamKeyDevices(scope) {
      const normalized = normalizeTeamVaultScope(scope);
      const response = await authorizedRequest(
        `/v1/teams/${normalized.teamID}/vaults/${normalized.vaultID}/key-devices`,
      );
      if (!response.ok) throw new Error("team_key_devices_failed");
      return normalizedTeamKeyDevices(
        await responseJSON(response, "team_key_devices_failed"),
        normalized,
      );
    },

    async getTeamVault(scope) {
      const normalized = normalizeTeamVaultScope(scope);
      const response = await authorizedRequest(
        `/v1/teams/${normalized.teamID}/vaults/${normalized.vaultID}`,
      );
      if (response.status === 403 || response.status === 404) throw new Error("team_vault_access_denied");
      if (!response.ok) throw new Error("team_vault_download_failed");
      return normalizedRemoteTeamVault(
        await responseJSON(response, "team_vault_download_failed"),
        normalized,
      );
    },

    async putTeamVault(scope, envelope, idempotencyKey) {
      const normalized = normalizeTeamVaultScope(scope);
      const requireCurrent = await requireV1WriteFence();
      requireCurrent();
      const response = await authorizedRequest(
        `/v1/teams/${normalized.teamID}/vaults/${normalized.vaultID}`,
        {
          method: "PUT",
          headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey), "X-Selective-V1-Write-Fence": "1" },
          body: JSON.stringify({ protocol: "framed-v1", envelope: normalizedTeamEnvelope(envelope) }),
        },
      );
      const result = await responseJSON(response, "team_vault_upload_failed");
      if (response.status === 503 && result?.error === "vault_write_temporarily_unavailable") {
        throw new Error("vault_write_temporarily_unavailable");
      }
      if (response.status === 426 || (response.status === 400 && result?.error === "invalid_vault_envelope")) {
        throw new Error("vault_client_upgrade_required");
      }
      if (response.status === 409) {
        if (result.conflict !== true || !Number.isSafeInteger(result.revision) || result.revision < 0
          || !Number.isSafeInteger(result.keyGeneration) || result.keyGeneration < 1) {
          throw new Error("team_vault_upload_failed");
        }
        return { conflict: true, revision: result.revision, keyGeneration: result.keyGeneration };
      }
      if (!response.ok || result.conflict !== false
        || !Number.isSafeInteger(result.revision) || result.revision < 1
        || !Number.isSafeInteger(result.keyGeneration) || result.keyGeneration < 1
        || typeof result.rotationCompleted !== "boolean") {
        throw new Error("team_vault_upload_failed");
      }
      return {
        conflict: false,
        revision: result.revision,
        keyGeneration: result.keyGeneration,
        rotationCompleted: result.rotationCompleted,
      };
    },

    async grantTeamVaultWrapper(scope, { keyGeneration, wrapper }, idempotencyKey) {
      const normalized = normalizeTeamVaultScope(scope);
      if (!Number.isSafeInteger(keyGeneration) || keyGeneration < 1) throw new Error("invalid_key_generation");
      const normalizedWrapper = normalizedTeamWrapper(wrapper);
      const response = await authorizedRequest(
        `/v1/teams/${normalized.teamID}/vaults/${normalized.vaultID}/wrappers`,
        {
          method: "POST",
          headers: { "Idempotency-Key": normalizedIdempotencyKey(idempotencyKey) },
          body: JSON.stringify({ keyGeneration, wrapper: normalizedWrapper }),
        },
      );
      const result = await responseJSON(response, "team_vault_wrapper_grant_failed");
      if (!response.ok || result.granted !== true || result.keyGeneration !== keyGeneration
        || normalizedUUID(result.deviceID, "team_vault_wrapper_grant_failed") !== normalizedWrapper.deviceID) {
        throw new Error("team_vault_wrapper_grant_failed");
      }
      return { granted: true, keyGeneration, deviceID: normalizedWrapper.deviceID };
    },
  };
}

export function capturePersonalVaultSession(client) {
  const session = client?.session();
  if (!session?.id) throw new Error("authentication_required");
  const identity = typeof client.publicationIdentity === "function" ? client.publicationIdentity() : null;
  if (typeof client.publicationIdentity === "function" && (!identity || identity.accountID !== session.id
      || !uuidPattern.test(String(identity.deviceID ?? "")) || typeof identity.sessionEpoch !== "string"
      || !identity.sessionEpoch)) {
    throw new Error("authentication_required");
  }
  return {
    accountID: session.id,
    requireCurrent() {
      if (client.session()?.id !== session.id) throw new Error("authentication_required");
      if (identity) {
        const current = client.publicationIdentity();
        if (!current || current.accountID !== identity.accountID || current.deviceID !== identity.deviceID
            || current.sessionEpoch !== identity.sessionEpoch) throw new Error("authentication_required");
      }
    },
  };
}

export async function prepareInitialPersonalVaultEnrollment({ client, vault, vaultID, passphrase }) {
  const session = capturePersonalVaultSession(client);
  const wrappingKey = await deriveInitialVaultWrappingKey({ accountID: session.accountID, vaultID, passphrase });
  session.requireCurrent();
  return initialPersonalVaultEnrollment({ client, vault, vaultID, session, wrappingKey });
}

function initialPersonalVaultEnrollment({ client, vault, vaultID, session, wrappingKey }) {
  let running = false;
  let cancelled = false;
  const requireCurrent = () => {
    if (cancelled) throw new Error("authentication_required");
    session.requireCurrent();
  };
  return {
    cancel() { cancelled = true; },
    async resume(interactivePassphrase = null) {
      requireCurrent();
      if (running) return { status: "enrollment_pending" };
      running = true;
      try {
        let remote = await client.getVault(personalVaultScope);
        requireCurrent();
        if (remote.id !== vaultID) throw new Error("initial_vault_reauthentication_required");
        let status = "downloaded";
        if (remote.revision === 0) {
          await client.preflightPersonalVaultWrite();
          requireCurrent();
          const key = await generateVaultKey();
          const envelope = await encryptVaultPayload({
            vaultKey: key,
            payload: createEmptyVaultDocument(),
            baseRevision: 0,
            wrappedKey: await wrappingKey.wrap(key),
          });
          requireCurrent();
          const result = await client.putVault(personalVaultScope, envelope);
          requireCurrent();
          if (!result.conflict && result.revision === 1) {
            remote = { id: vaultID, revision: 1, envelope };
            status = "uploaded";
          } else {
            remote = await client.getVault(personalVaultScope);
            requireCurrent();
            if (remote.id !== vaultID) throw new Error("initial_vault_reauthentication_required");
            if (remote.revision < 1) return { status: "enrollment_pending" };
          }
        }
        // Persist only the committed envelope, including when another client won r1.
        await vault.importRemote(remote, null, {
          async unwrapKey(value) {
            try { return await wrappingKey.unwrap(value); } catch (error) {
              if (!interactivePassphrase || error?.message !== "initial_vault_reauthentication_required") throw error;
              return unwrapVaultKey(value, interactivePassphrase);
            }
          },
          requireCurrent,
        });
        requireCurrent();
        return { status, revision: remote.revision };
      } catch (error) {
        if (error?.message !== "vault_write_temporarily_unavailable") throw error;
        requireCurrent();
        return { status: "enrollment_pending" };
      } finally {
        running = false;
      }
    },
  };
}

async function uploadCurrent(client, vault, scope, baseRevision, requireCurrentSession) {
  const prepared = await vault.prepareUpload(baseRevision);
  requireCurrentSession();
  if (typeof vault.requireConfirmedSyncHistory === "function") await vault.requireConfirmedSyncHistory({ remoteRevision: baseRevision });
  requireCurrentSession();
  if ((await vault.syncState()).localRevision !== prepared.localRevision) throw new Error("local_vault_changed");
  requireCurrentSession();
  const result = await client.putVault(scope, prepared.envelope);
  requireCurrentSession();
  if (result.conflict) return { status: "remote_changed", remoteRevision: result.revision };
  if (result.revision !== baseRevision + 1) throw new Error("invalid_remote_revision");
  const state = await vault.markSynced({
    serverRevision: result.revision,
    localRevision: prepared.localRevision,
    serverContentHash: prepared.envelope.contentHash,
    requireCurrent: requireCurrentSession,
  });
  requireCurrentSession();
  return { status: state.dirty ? "uploaded_with_new_local_changes" : "uploaded", revision: result.revision };
}

export async function synchronizeVault({
  client,
  vault,
  scope = personalVaultScope,
  recoveryPassphrase = null,
} = {}) {
  normalizedScope(scope);
  const session = capturePersonalVaultSession(client);
  const requireCurrentSession = () => session.requireCurrent();
  if (!vault || typeof vault.status !== "function") throw new Error("invalid_local_vault");

  const remote = await client.getVault(scope);
  requireCurrentSession();
  const localStatus = await vault.status();
  requireCurrentSession();
  if (localStatus === "empty") {
    if (remote.revision === 0) return { status: "empty", vaultID: remote.id };
    if (!recoveryPassphrase) throw new Error("recovery_passphrase_required");
    await vault.importRemote(remote, recoveryPassphrase);
    requireCurrentSession();
    return { status: "downloaded", revision: remote.revision };
  }
  if (localStatus !== "unlocked") throw new Error("local_vault_locked");

  const state = await vault.syncState();
  requireCurrentSession();
  if (remote.revision < state.serverRevision) throw new Error("remote_revision_regressed");
  if (remote.revision === 0) {
    if (typeof vault.hasAccountOwnership !== "function" || !await vault.hasAccountOwnership(session.accountID)) {
      throw new Error("local_vault_owner_unverified");
    }
    requireCurrentSession();
    return uploadCurrent(client, vault, scope, 0, requireCurrentSession);
  }
  if (typeof vault.requireConfirmedSyncHistory !== "function") throw new Error("invalid_local_vault");
  await vault.requireConfirmedSyncHistory({ remoteRevision: remote.revision });
  requireCurrentSession();
  if (typeof vault.verifyRemoteWrapper !== "function") throw new Error("invalid_local_vault");
  vault.verifyRemoteWrapper(remote);
  if (remote.revision === state.serverRevision) {
    if (typeof vault.verifySameRevisionRemote !== "function") throw new Error("invalid_local_vault");
    await vault.verifySameRevisionRemote(remote, { dirty: state.dirty, requireCurrent: requireCurrentSession });
    requireCurrentSession();
    return state.dirty
      ? uploadCurrent(client, vault, scope, remote.revision, requireCurrentSession)
      : { status: "up_to_date", revision: remote.revision };
  }

  const merged = await vault.mergeRemote(remote);
  requireCurrentSession();
  if (merged.conflicts.length > 0) {
    return { status: "conflict", revision: remote.revision, conflicts: merged.conflicts };
  }
  if (merged.matchesRemote) {
    const confirmed = await vault.markSynced({ serverRevision: remote.revision, localRevision: merged.localRevision,
      serverContentHash: remote.envelope.contentHash, requireCurrent: requireCurrentSession });
    requireCurrentSession();
    return { status: confirmed.dirty ? "downloaded_with_new_local_changes" : "downloaded", revision: remote.revision };
  }
  return uploadCurrent(client, vault, scope, remote.revision, requireCurrentSession);
}
