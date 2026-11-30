import { stagingRegistrationEmails } from "./staging-registration.mjs";
import { isAbsolute } from "node:path";
import { loadFenceAnchorConfig } from './fence-anchor-config.mjs';
function integer(env, name, fallback, minimum, maximum) {
  const raw = env[name];
  const value = raw === undefined ? fallback : Number(raw);
  if (!Number.isInteger(value) || value < minimum || value > maximum) {
    throw new Error(`${name} must be an integer between ${minimum} and ${maximum}`);
  }
  return value;
}

function boolean(env, name, fallback) {
  const raw = env[name];
  if (raw === undefined) return fallback;
  if (raw === "true") return true;
  if (raw === "false") return false;
  throw new Error(`${name} must be true or false`);
}

export function validateSecret(name, value, required = true) {
  if (!value && !required) return null;
  if (!value || Buffer.byteLength(value) < 32 || value.toLowerCase().includes("replace-with")) {
    throw new Error(`${name} must contain at least 32 random bytes`);
  }
  return value;
}

export function validateProxySecret(value) {
  if (!/^[0-9a-f]{64}$/.test(String(value ?? ""))) {
    throw new Error("PROXY_SHARED_SECRET must contain exactly 64 lowercase hexadecimal characters");
  }
  return value;
}

function required(name, value, trim = true) {
  const raw = String(value ?? "");
  const normalized = trim ? raw.trim() : raw;
  if (!normalized || normalized.toLowerCase().includes("replace-with")) {
    throw new Error(`${name} is required`);
  }
  return normalized;
}

function loadSMTPConfig(env, requiredForRegistration) {
  const configured = ["SMTP_HOST", "SMTP_PORT", "SMTP_SECURE", "SMTP_USER", "SMTP_PASSWORD", "SMTP_FROM"]
    .some((name) => env[name] !== undefined);
  if (!configured && !requiredForRegistration) return null;

  const host = required("SMTP_HOST", env.SMTP_HOST);
  if (!/^[a-zA-Z0-9.-]+$/.test(host)) throw new Error("SMTP_HOST must be a hostname or IP address");
  const user = required("SMTP_USER", env.SMTP_USER);
  const password = required("SMTP_PASSWORD", env.SMTP_PASSWORD, false);
  if (password.length < 16) throw new Error("SMTP_PASSWORD must contain at least 16 characters");
  const from = required("SMTP_FROM", env.SMTP_FROM);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(from)) throw new Error("SMTP_FROM must be an email address");

  return Object.freeze({
    host,
    port: integer(env, "SMTP_PORT", 465, 1, 65535),
    secure: boolean(env, "SMTP_SECURE", true),
    user,
    password,
    from,
  });
}

export function loadConfig(env = process.env) {
  const publicOrigin = env.CLOUD_PUBLIC_ORIGIN ?? "http://localhost:8080";
  const databaseURL = String(env.DATABASE_URL ?? "").trim();
  const allowRegistration = boolean(env, "ALLOW_REGISTRATION", false);
  const registrationEmailAllowlist = stagingRegistrationEmails(env.STAGING_REGISTRATION_EMAIL_ALLOWLIST, env.PUBLICATION_ENVIRONMENT);
  const sessionPepper = validateSecret("SESSION_TOKEN_PEPPER", env.SESSION_TOKEN_PEPPER);
  const abuseTokenPepper = validateSecret("ABUSE_TOKEN_PEPPER", env.ABUSE_TOKEN_PEPPER);
  const proxySharedSecret = validateProxySecret(env.PROXY_SHARED_SECRET);
  const passwordResetTokenPepper = validateSecret("PASSWORD_RESET_TOKEN_PEPPER", env.PASSWORD_RESET_TOKEN_PEPPER);
  const teamInvitationTokenPepper = validateSecret(
    "TEAM_INVITATION_TOKEN_PEPPER",
    env.TEAM_INVITATION_TOKEN_PEPPER,
  );
  const teamOutboxEncryptionKey = validateSecret(
    "TEAM_OUTBOX_ENCRYPTION_KEY",
    env.TEAM_OUTBOX_ENCRYPTION_KEY,
  );
  const emailVerificationPepper = validateSecret(
    "EMAIL_VERIFICATION_TOKEN_PEPPER",
    env.EMAIL_VERIFICATION_TOKEN_PEPPER,
  );
  if (new Set([
    sessionPepper,
    emailVerificationPepper,
    passwordResetTokenPepper,
    teamInvitationTokenPepper,
    teamOutboxEncryptionKey,
    abuseTokenPepper,
    proxySharedSecret,
  ]).size !== 7) {
    throw new Error("runtime security secrets must be independent");
  }
  if (!databaseURL || /replace-(?:me|with)/i.test(databaseURL)) throw new Error("DATABASE_URL is required");
  const origin = new URL(publicOrigin);
  if (origin.username || origin.password || origin.pathname !== "/" || origin.search || origin.hash) {
    throw new Error("CLOUD_PUBLIC_ORIGIN must be an origin without credentials, path, query or fragment");
  }
  if (env.NODE_ENV === "production" && origin.protocol !== "https:") {
    throw new Error("CLOUD_PUBLIC_ORIGIN must use HTTPS in production");
  }
  const publicationEnabled=boolean(env,"PUBLICATION_READER_ENABLED",false);
  const publicationEnvironment=env.PUBLICATION_ENVIRONMENT??null;
  const publicationVaultIDs=(env.PUBLICATION_ALLOWED_VAULT_IDS??"").split(",").map(v=>v.trim()).filter(Boolean);
  if(publicationVaultIDs.length>100||new Set(publicationVaultIDs).size!==publicationVaultIDs.length
    ||publicationVaultIDs.some(v=>!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(v)))throw Error("PUBLICATION_ALLOWED_VAULT_IDS must contain bounded distinct UUIDs");
  const publicationCursorSecret=validateSecret("PUBLICATION_CURSOR_SECRET",env.PUBLICATION_CURSOR_SECRET,publicationEnabled);
  if(publicationEnabled&&(publicationEnvironment!=="staging"||!publicationVaultIDs.length))throw Error("PUBLICATION_READER_ENABLED requires staging and an explicit Vault allowlist");
  if(publicationCursorSecret&&[sessionPepper,emailVerificationPepper,passwordResetTokenPepper,teamInvitationTokenPepper,
    teamOutboxEncryptionKey,abuseTokenPepper,proxySharedSecret].includes(publicationCursorSecret))throw Error("PUBLICATION_CURSOR_SECRET must be independent");
  const wholePublicationEnabled=boolean(env,'WHOLE_PUBLICATION_ENABLED',false);
  const wholePublicationSecret=validateSecret('WHOLE_PUBLICATION_PREVIEW_SECRET',env.WHOLE_PUBLICATION_PREVIEW_SECRET,wholePublicationEnabled);
  if(wholePublicationEnabled&&(!publicationEnabled||publicationEnvironment!=='staging'||!publicationVaultIDs.length))throw Error('WHOLE_PUBLICATION_ENABLED requires the staging reader and explicit Vault allowlist');
  if(wholePublicationSecret&&[sessionPepper,emailVerificationPepper,passwordResetTokenPepper,teamInvitationTokenPepper,
    teamOutboxEncryptionKey,abuseTokenPepper,proxySharedSecret,publicationCursorSecret].includes(wholePublicationSecret))throw Error('WHOLE_PUBLICATION_PREVIEW_SECRET must be independent');

  const fencePath = env.PUBLICATION_FENCE_PATH ?? null;
  if ((publicationEnabled || wholePublicationEnabled) && !fencePath
      || fencePath !== null && (typeof fencePath !== "string" || !isAbsolute(fencePath)))
    throw Error("PUBLICATION_FENCE_PATH must name the independent absolute fence");
  const anchor = loadFenceAnchorConfig(env,databaseURL);
  if (anchor && !fencePath) throw Error('invalid_deployment_anchor_configuration');
  const productionTeamEnabled = boolean(env, 'CLOUD_PRODUCTION_TEAM_ENABLED', false);
  const productionPersonalPilotEnabled = boolean(env, 'CLOUD_PRODUCTION_PERSONAL_PILOT_ENABLED', false);
  const productionPersonalWritesEnabled = boolean(env, 'CLOUD_PRODUCTION_PERSONAL_WRITES_ENABLED', false);
  if (productionPersonalPilotEnabled && !productionTeamEnabled) throw Error('invalid_production_personal_pilot_configuration');
  if (productionPersonalWritesEnabled && !productionTeamEnabled) throw Error('invalid_production_personal_writes_configuration');
  if (productionTeamEnabled && (!anchor || publicationEnvironment !== 'production' || origin.protocol !== 'https:'
      || !allowRegistration || registrationEmailAllowlist !== null || publicationEnabled || wholePublicationEnabled
      || publicationVaultIDs.length)) throw Error('invalid_production_team_configuration');

  return Object.freeze({
    deployment: Object.freeze({ fencePath, anchor }),
    productionTeamEnabled,
    productionPersonalPilotEnabled,
    productionPersonalWritesEnabled,
    host: env.CLOUD_HOST ?? "0.0.0.0",
    port: integer(env, "CLOUD_PORT", 8080, 1, 65535),
    publicOrigin: origin.origin,
    databaseURL,
    publication:Object.freeze({environment:publicationEnvironment,enabled:publicationEnabled,
      allowedVaultIDs:Object.freeze(publicationVaultIDs),cursorSecret:publicationCursorSecret}),
    wholePublication:Object.freeze({environment:publicationEnvironment,enabled:wholePublicationEnabled,
      allowedVaultIDs:Object.freeze(publicationVaultIDs),previewSecret:wholePublicationSecret}),
    sessionPepper,
    abuseTokenPepper,
    proxySharedSecret,
    passwordResetTokenPepper,
    teamInvitationTokenPepper,
    teamOutboxEncryptionKey,
    emailVerificationPepper,
    smtp: loadSMTPConfig(env, allowRegistration),
    allowRegistration,
    registrationEmailAllowlist,
    sessionTTLDays: integer(env, "SESSION_TTL_DAYS", 30, 1, 365),
    emailVerificationTTLHours: integer(env, "EMAIL_VERIFICATION_TTL_HOURS", 24, 1, 168),
    passwordResetTTLHours: integer(env, "PASSWORD_RESET_TTL_HOURS", 1, 1, 24),
    teamInvitationTTLHours: 48,
    recoveryMinimumResponseMS: integer(env, "AUTH_RECOVERY_MIN_RESPONSE_MS", 500, 250, 5_000),
    authRateLimits: Object.freeze({
      register_ip: Object.freeze({ limit: integer(env, "AUTH_REGISTER_IP_LIMIT", 5, 1, 100), windowSeconds: 3_600 }),
      register_email: Object.freeze({ limit: integer(env, "AUTH_REGISTER_EMAIL_LIMIT", 3, 1, 100), windowSeconds: 86_400 }),
      username_availability_ip: Object.freeze({ limit: integer(env, "AUTH_USERNAME_AVAILABILITY_IP_LIMIT", 30, 1, 300), windowSeconds: 300 }),
      login_ip: Object.freeze({ limit: integer(env, "AUTH_LOGIN_IP_LIMIT", 30, 1, 1_000), windowSeconds: 300 }),
      login_email: Object.freeze({ limit: integer(env, "AUTH_LOGIN_EMAIL_LIMIT", 10, 1, 1_000), windowSeconds: 900 }),
      verify_email_ip: Object.freeze({ limit: integer(env, "AUTH_VERIFY_IP_LIMIT", 30, 1, 1_000), windowSeconds: 300 }),
      resend_verification_ip: Object.freeze({ limit: integer(env, "AUTH_RESEND_IP_LIMIT", 5, 1, 100), windowSeconds: 3_600 }),
      resend_verification_email: Object.freeze({ limit: integer(env, "AUTH_RESEND_EMAIL_LIMIT", 3, 1, 100), windowSeconds: 3_600 }),
      request_password_reset_ip: Object.freeze({ limit: integer(env, "AUTH_PASSWORD_RESET_REQUEST_IP_LIMIT", 5, 1, 100), windowSeconds: 3_600 }),
      request_password_reset_email: Object.freeze({ limit: integer(env, "AUTH_PASSWORD_RESET_REQUEST_EMAIL_LIMIT", 3, 1, 100), windowSeconds: 3_600 }),
      reset_password_ip: Object.freeze({ limit: integer(env, "AUTH_PASSWORD_RESET_IP_LIMIT", 10, 1, 100), windowSeconds: 900 }),
      team_invitation_create_user: Object.freeze({ limit: integer(env, "TEAM_INVITATION_CREATE_USER_LIMIT", 50, 1, 1_000), windowSeconds: 3_600 }),
      team_invitation_accept_ip: Object.freeze({ limit: integer(env, "TEAM_INVITATION_ACCEPT_IP_LIMIT", 20, 1, 1_000), windowSeconds: 3_600 }),
      device_key_bootstrap_user: Object.freeze({ limit: integer(env, "DEVICE_KEY_BOOTSTRAP_USER_LIMIT", 5, 1, 100), windowSeconds: 900 }),
      device_key_bootstrap_ip: Object.freeze({ limit: integer(env, "DEVICE_KEY_BOOTSTRAP_IP_LIMIT", 20, 1, 1_000), windowSeconds: 900 }),
      device_trust_user: Object.freeze({ limit: integer(env, "DEVICE_TRUST_USER_LIMIT", 40, 1, 200), windowSeconds: 900 }),
      device_trust_ip: Object.freeze({ limit: integer(env, "DEVICE_TRUST_IP_LIMIT", 120, 1, 1_000), windowSeconds: 900 }),
      team_sensitive_user: Object.freeze({ limit: integer(env, "TEAM_SENSITIVE_USER_LIMIT", 10, 1, 100), windowSeconds: 900 }),
      team_sensitive_ip: Object.freeze({ limit: integer(env, "TEAM_SENSITIVE_IP_LIMIT", 30, 1, 1_000), windowSeconds: 900 }),
    }),
  });
}
