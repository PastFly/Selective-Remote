import assert from "node:assert/strict";
import test from "node:test";
import { CloudService } from "../src/service.mjs";

class MemoryStore {
  constructor() {
    this.identity = null;
    this.sessions = new Map();
    this.revision = 0;
    this.verificationAvailable = true;
    this.lastVerificationHash = null;
    this.lastVerificationExpiry = null;
    this.replacementVerificationHash = null;
    this.passwordResetAvailable = true;
    this.replacementPasswordResetHash = null;
    this.lastPasswordResetExpiry = null;
    this.lastPasswordHash = null;
    this.deletedUserID = null;
    this.invitationRegistrationTarget = null;
  }
  async createUser(input) {
    this.lastVerificationHash = input.verificationHash;
    this.lastVerificationExpiry = input.verificationExpiresAt;
    this.identity = {
      id: "user-1",
      email: input.email,
      username: input.username,
      display_name: input.displayName,
      created_at: new Date(),
      password_hash: input.passwordHash,
      email_verified_at: null,
    };
    return this.identity;
  }
  async passwordIdentity(email) { return this.identity?.email === email ? this.identity : null; }
  async teamInvitationRegistrationTarget() { return this.invitationRegistrationTarget; }
  async usernameAvailable(username, excludingUserID) { return username !== "taken" || this.identity?.id === excludingUserID && this.identity?.username === username; }
  async updateUsername(userID, username) { if (username === "taken") throw new Error("username_exists"); this.identity.username = username; return username; }
  async changePassword(userID, sessionID, passwordHash) { this.identity.password_hash = passwordHash; this.lastPasswordHash = passwordHash; for (const [key, value] of this.sessions) if (value.session_id !== sessionID) this.sessions.delete(key); return { changed: true }; }
  async createSession(input) { this.sessions.set(input.sessionHash, { session_id: "session-2", user_id: input.userID, device_id: input.device.id, email: this.identity.email, display_name: this.identity.display_name }); }
  async session(hash) { return this.sessions.get(hash) ?? null; }
  async consumeEmailVerificationToken(hash) {
    this.lastVerificationHash = hash;
    if (!this.verificationAvailable) return null;
    this.verificationAvailable = false;
    if (this.identity) this.identity.email_verified_at = new Date();
    return { id: "user-1" };
  }
  async replaceEmailVerificationToken(input) {
    this.replacementVerificationHash = input.tokenHash;
    this.lastVerificationExpiry = input.expiresAt;
    return true;
  }
  async replacePasswordResetToken(input) {
    this.replacementPasswordResetHash = input.tokenHash;
    this.lastPasswordResetExpiry = input.expiresAt;
    return Boolean(this.identity && !this.identity.disabled_at && this.identity.email_verified_at);
  }
  async passwordResetIdentity(tokenHash) {
    if (!this.passwordResetAvailable || tokenHash !== this.replacementPasswordResetHash) return null;
    return { user_id: this.identity.id };
  }
  async consumePasswordResetToken({ userID, tokenHash, passwordHash }) {
    if (!this.passwordResetAvailable || userID !== this.identity?.id || tokenHash !== this.replacementPasswordResetHash) {
      return false;
    }
    this.passwordResetAvailable = false;
    this.lastPasswordHash = passwordHash;
    this.identity.password_hash = passwordHash;
    this.sessions.clear();
    return true;
  }
  async deleteAccount(userID) { this.deletedUserID = userID; this.sessions.clear(); return { deleted: true }; }
  async getVault() { return { id: "vault-1", revision: this.revision, envelope_version: 1, wrapped_key: null, ciphertext: null, nonce: null, auth_tag: null, content_hash: null, updated_at: new Date() }; }
  async putVault(session, envelope) {
    this.lastVaultWriteSession = session;
    if (envelope.baseRevision !== this.revision) return { conflict: true, revision: this.revision };
    this.revision += 1;
    return { conflict: false, revision: this.revision };
  }
}

const config = {
  allowRegistration: true,
  sessionPepper: "p".repeat(32),
  emailVerificationPepper: "v".repeat(32),
  passwordResetTokenPepper: "r".repeat(32),
  teamInvitationTokenPepper: "t".repeat(32),
  sessionTTLDays: 30,
  emailVerificationTTLHours: 24,
  passwordResetTTLHours: 1,
  recoveryMinimumResponseMS: 0,
};
const device = { id: "84f6c860-0d26-4ef5-8652-27cb8b991b70", name: "Test Mac", platform: "macOS", appVersion: "0.32.0" };

test("registration sends an opaque verification token and issues no session", async () => {
  const store = new MemoryStore();
  let delivery;
  const mailer = { async sendEmailVerification(value) { delivery = value; } };
  const service = new CloudService(store, config, mailer);
  const registered = await service.register({ email: "user@example.com", password: "correct horse battery", displayName: "User", device });
  assert.deepEqual(registered, { verificationRequired: true });
  assert.equal("token" in registered, false);
  await service.waitForBackgroundTasks();
  assert.equal(delivery.recipient, "user@example.com");
  assert.ok(delivery.token.length >= 40);
  assert.match(store.lastVerificationHash, /^[0-9a-f]{64}$/);
  assert.notEqual(store.lastVerificationHash, delivery.token);
  assert.ok(store.lastVerificationExpiry > new Date());
  assert.equal(store.sessions.size, 0);
  await assert.rejects(
    service.login({ email: "user@example.com", password: "correct horse battery", device }),
    /email_not_verified/,
  );

  await service.verifyEmail({ token: delivery.token });
  const loggedIn = await service.login({ email: "user@example.com", password: "correct horse battery", device });
  assert.ok(loggedIn.token.length >= 40);
  assert.equal((await service.authenticate(loggedIn.token)).user_id, "user-1");
});

test("login uses the username for an empty display name without modifying the account", async () => {
  const store = new MemoryStore();
  let delivery;
  const service = new CloudService(store, config, { async sendEmailVerification(value) { delivery = value; } });
  const credentials = { email: "user@example.com", password: "correct horse battery", device };
  await service.register({ ...credentials, username: "qa.user", displayName: "  " });
  await service.waitForBackgroundTasks();
  await service.verifyEmail({ token: delivery.token });
  assert.equal((await service.login(credentials)).user.displayName, "qa.user");
  assert.equal(store.identity.display_name, "");
  store.identity.display_name = "QA User";
  assert.equal((await service.login(credentials)).user.displayName, "QA User");
});

test("vault writes use optimistic revisions", async () => {
  const store = new MemoryStore();
  const service = new CloudService(store, config);
  const session = { session_id: "session-2", user_id: "user-1", device_id: device.id };
  const body = {
    baseRevision: 0,
    envelopeVersion: 1,
    wrappedKey: { algorithm: "test", value: "EE" },
    ciphertext: "AA",
    nonce: "B".repeat(16),
    authTag: "C".repeat(22),
    contentHash: "D".repeat(43),
  };
  assert.deepEqual(await service.putVault(session, body), { conflict: false, revision: 1 });
  assert.deepEqual(store.lastVaultWriteSession, session);
  assert.deepEqual(await service.putVault(session, body), { conflict: true, revision: 1 });
});

test("account deletion requires password reauthentication and exact account email", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1", email: "user@example.com", display_name: "User",
    password_hash: "stored-password-hash", email_verified_at: new Date(), disabled_at: null,
  };
  const verifier = async (password, hash) => password === "correct horse battery" && hash === "stored-password-hash";
  const service = new CloudService(store, config, null, console, verifier);
  const session = { user_id: "user-1", email: "user@example.com", device_id: device.id };
  await assert.rejects(
    service.deleteAccount(session, { email: "other@example.com", password: "correct horse battery" }),
    /account_email_mismatch/,
  );
  await assert.rejects(
    service.deleteAccount(session, { email: "user@example.com", password: "incorrect password" }),
    /invalid_credentials/,
  );
  assert.equal(store.deletedUserID, null);
  assert.deepEqual(
    await service.deleteAccount(session, { email: "USER@example.com", password: "correct horse battery" }),
    { deleted: true },
  );
  assert.equal(store.deletedUserID, "user-1");
});

test("account settings require reauthentication and password changes stay blocked until safe Vault rewrap", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1", email: "user@example.com", username: "owner", display_name: "User",
    password_hash: "stored-password-hash", email_verified_at: new Date(), disabled_at: null,
  };
  store.sessions.set("current", { session_id: "session-current" });
  store.sessions.set("other", { session_id: "session-other" });
  const verifier = async (password, hash) => password === "correct horse battery" && hash === "stored-password-hash";
  const service = new CloudService(store, config, null, console, verifier);
  const session = { session_id: "session-current", user_id: "user-1", email: "user@example.com", username: "owner" };

  assert.deepEqual(await service.usernameAvailability(session, { username: "New.Name" }), { username: "new.name", available: true });
  await assert.rejects(service.updateUsername(session, { username: "new.name", password: "wrong password" }), /invalid_credentials/u);
  assert.deepEqual(await service.updateUsername(session, { username: "new.name", password: "correct horse battery" }), { username: "new.name" });
  await assert.rejects(service.changePassword(session, { currentPassword: "correct horse battery", newPassword: "a completely new password" }), /personal_vault_rewrap_required/u);
  assert.equal(store.lastPasswordHash, null);
  assert.equal(store.sessions.has("current"), true);
  assert.equal(store.sessions.has("other"), true);
});

test("registration can be disabled until SMTP is configured", async () => {
  const service = new CloudService(new MemoryStore(), { ...config, allowRegistration: false });
  await assert.rejects(service.register({ email: "user@example.com", password: "correct horse battery", device }), /registration_disabled/);
});

test("closed registration accepts only a valid email or link invitation", async () => {
  const store = new MemoryStore();
  const mailer = { async sendEmailVerification() {} };
  const service = new CloudService(store, { ...config, allowRegistration: false }, mailer);
  store.invitationRegistrationTarget = { type: "email", email: "invited@example.com" };
  await assert.rejects(service.register({ email: "other@example.com", password: "correct horse battery", device, invitationToken: "invite-token" }), /invalid_team_invitation/u);
  assert.deepEqual(await service.register({ email: "invited@example.com", password: "correct horse battery", device, invitationToken: "invite-token" }), { verificationRequired: true });
  store.invitationRegistrationTarget = { type: "link", email: null };
  assert.deepEqual(await service.register({ email: "link-user@example.com", password: "correct horse battery", device, invitationToken: "link-token" }), { verificationRequired: true });
});

test("registration fails closed when SMTP delivery is unavailable", async () => {
  const service = new CloudService(new MemoryStore(), config);
  await assert.rejects(
    service.register({ email: "user@example.com", password: "correct horse battery", device }),
    /smtp_not_configured/,
  );
});

test("registration hides existing accounts and mail transport failures", async () => {
  const mailer = { async sendEmailVerification() { throw new Error("provider-secret-response"); } };
  const warnings = [];
  const service = new CloudService(new MemoryStore(), config, mailer, { warn(value) { warnings.push(value); } });
  assert.deepEqual(
    await service.register({ email: "user@example.com", password: "correct horse battery", device }),
    { verificationRequired: true },
  );
  await service.waitForBackgroundTasks();
  assert.equal(warnings.length, 1);
  assert.equal(warnings[0].includes("provider-secret-response"), false);
  assert.equal(warnings[0].includes("user@example.com"), false);

  let duplicateDelivered = false;
  const duplicateStore = new MemoryStore();
  duplicateStore.createUser = async () => { throw new Error("email_exists"); };
  const duplicateService = new CloudService(duplicateStore, config, {
    async sendEmailVerification() { duplicateDelivered = true; },
  });
  assert.deepEqual(
    await duplicateService.register({ email: "user@example.com", password: "correct horse battery", device }),
    { verificationRequired: true },
  );
  await duplicateService.waitForBackgroundTasks();
  assert.equal(duplicateDelivered, false);
});

test("registration never masks a device collision or another storage failure as accepted", async () => {
  for (const code of ["device_conflict", "unexpected_registration_constraint"]) {
    let delivered = false;
    const store = new MemoryStore();
    store.createUser = async () => { throw new Error(code); };
    const service = new CloudService(store, config, {
      async sendEmailVerification() { delivered = true; },
    });

    await assert.rejects(
      service.register({ email: "new@example.com", password: "correct horse battery", device }),
      new RegExp(code, "u"),
    );
    await service.waitForBackgroundTasks();
    assert.equal(delivered, false);
  }
});

test("login performs password verification for unknown and disabled identities", async () => {
  const calls = [];
  const verifier = async (password, encoded) => { calls.push({ password, encoded }); return false; };
  const unknownService = new CloudService(new MemoryStore(), config, null, console, verifier);
  await assert.rejects(
    unknownService.login({ email: "unknown@example.com", password: "correct horse battery", device }),
    /invalid_credentials/,
  );
  assert.equal(calls.length, 1);
  assert.match(calls[0].encoded, /^scrypt\$v=1\$/);

  const disabledStore = new MemoryStore();
  disabledStore.identity = {
    id: "user-1",
    email: "disabled@example.com",
    password_hash: "stored-password-hash",
    email_verified_at: new Date(),
    disabled_at: new Date(),
  };
  const disabledService = new CloudService(disabledStore, config, null, console, verifier);
  await assert.rejects(
    disabledService.login({ email: "disabled@example.com", password: "correct horse battery", device }),
    /invalid_credentials/,
  );
  assert.equal(calls.length, 2);
  assert.equal(calls[1].encoded, "stored-password-hash");
});

test("verification resend rotates the hash and always returns an accepted response", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1",
    email: "user@example.com",
    password_hash: "unused",
    email_verified_at: null,
    disabled_at: null,
  };
  let delivery;
  const service = new CloudService(store, config, {
    async sendEmailVerification(value) { delivery = value; },
  });

  assert.deepEqual(await service.resendEmailVerification({ email: "USER@example.com" }), { accepted: true });
  await service.waitForBackgroundTasks();
  assert.equal(delivery.recipient, "user@example.com");
  assert.ok(delivery.token.length >= 40);
  assert.match(store.replacementVerificationHash, /^[0-9a-f]{64}$/);
  assert.notEqual(store.replacementVerificationHash, delivery.token);
  assert.ok(store.lastVerificationExpiry > new Date());

  const unknownStore = new MemoryStore();
  let unknownDelivered = false;
  const unknownService = new CloudService(unknownStore, config, {
    async sendEmailVerification() { unknownDelivered = true; },
  });
  assert.deepEqual(await unknownService.resendEmailVerification({ email: "unknown@example.com" }), { accepted: true });
  assert.equal(unknownDelivered, false);

  unknownStore.identity = {
    id: "user-2",
    email: "verified@example.com",
    password_hash: "unused",
    email_verified_at: new Date(),
    disabled_at: null,
  };
  assert.deepEqual(await unknownService.resendEmailVerification({ email: "verified@example.com" }), { accepted: true });
  assert.equal(unknownDelivered, false);
});

test("verification resend hides mail provider failures", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1",
    email: "user@example.com",
    password_hash: "unused",
    email_verified_at: null,
    disabled_at: null,
  };
  const warnings = [];
  const service = new CloudService(store, config, {
    async sendEmailVerification() { throw new Error("private-provider-detail"); },
  }, { warn(value) { warnings.push(value); } });

  assert.deepEqual(await service.resendEmailVerification({ email: "user@example.com" }), { accepted: true });
  await service.waitForBackgroundTasks();
  assert.equal(warnings.length, 1);
  assert.equal(warnings[0].includes("private-provider-detail"), false);
  assert.equal(warnings[0].includes("user@example.com"), false);
});

test("email verification consumes an HMAC hash exactly once", async () => {
  const store = new MemoryStore();
  const service = new CloudService(store, config);
  const token = "opaque-email-verification-token-value";

  assert.deepEqual(await service.verifyEmail({ token }), { verified: true });
  assert.match(store.lastVerificationHash, /^[0-9a-f]{64}$/);
  assert.notEqual(store.lastVerificationHash, token);
  await assert.rejects(service.verifyEmail({ token }), /invalid_verification_token/);
  await assert.rejects(service.verifyEmail({ token: "" }), /invalid_verification_token/);
});

test("password reset request stores only a hash and returns one generic response", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1",
    email: "user@example.com",
    password_hash: "old-password-hash",
    email_verified_at: new Date(),
    disabled_at: null,
  };
  let delivery;
  const service = new CloudService(store, config, {
    async sendPasswordReset(value) { delivery = value; },
  });

  assert.deepEqual(await service.requestPasswordReset({ email: "USER@example.com" }), { accepted: true });
  await service.waitForBackgroundTasks();
  assert.equal(delivery.recipient, "user@example.com");
  assert.ok(delivery.token.length >= 40);
  assert.match(store.replacementPasswordResetHash, /^[0-9a-f]{64}$/);
  assert.notEqual(store.replacementPasswordResetHash, delivery.token);
  assert.ok(store.lastPasswordResetExpiry > new Date());

  const unknownStore = new MemoryStore();
  let unknownDelivered = false;
  const unknownService = new CloudService(unknownStore, config, {
    async sendPasswordReset() { unknownDelivered = true; },
  });
  assert.deepEqual(await unknownService.requestPasswordReset({ email: "unknown@example.com" }), { accepted: true });
  assert.equal(unknownDelivered, false);

  unknownStore.identity = {
    id: "user-2",
    email: "pending@example.com",
    password_hash: "unused",
    email_verified_at: null,
    disabled_at: null,
  };
  assert.deepEqual(await unknownService.requestPasswordReset({ email: "pending@example.com" }), { accepted: true });
  assert.equal(unknownDelivered, false);
});

test("password reset request hides mail provider failures", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1",
    email: "user@example.com",
    password_hash: "old-password-hash",
    email_verified_at: new Date(),
    disabled_at: null,
  };
  const warnings = [];
  const service = new CloudService(store, config, {
    async sendPasswordReset() { throw new Error("private-provider-detail"); },
  }, { warn(value) { warnings.push(value); } });

  assert.deepEqual(await service.requestPasswordReset({ email: "user@example.com" }), { accepted: true });
  await service.waitForBackgroundTasks();
  assert.equal(warnings.length, 1);
  assert.equal(warnings[0].includes("private-provider-detail"), false);
  assert.equal(warnings[0].includes("user@example.com"), false);
});

test("password reset consumes its token once and revokes existing sessions", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1",
    email: "user@example.com",
    password_hash: "old-password-hash",
    email_verified_at: new Date(),
    disabled_at: null,
  };
  store.sessions.set("old-session", { user_id: "user-1" });
  let delivery;
  const service = new CloudService(store, config, {
    async sendPasswordReset(value) { delivery = value; },
  });

  await service.requestPasswordReset({ email: "user@example.com" });
  await service.waitForBackgroundTasks();
  assert.deepEqual(await service.resetPassword({ token: delivery.token, password: "a new secure password" }), { reset: true });
  assert.match(store.lastPasswordHash, /^scrypt\$v=1\$/);
  assert.equal(store.sessions.size, 0);
  await assert.rejects(
    service.resetPassword({ token: delivery.token, password: "another secure password" }),
    /invalid_password_reset_token/,
  );
  await assert.rejects(
    service.resetPassword({ token: "", password: "another secure password" }),
    /invalid_password_reset_token/,
  );
});

test("recovery responses do not wait for SMTP and enforce a common minimum delay", async () => {
  const store = new MemoryStore();
  store.identity = {
    id: "user-1",
    email: "user@example.com",
    password_hash: "old-password-hash",
    email_verified_at: new Date(),
    disabled_at: null,
  };
  let releaseDelivery;
  const blockedDelivery = new Promise((resolve) => { releaseDelivery = resolve; });
  const service = new CloudService(store, { ...config, recoveryMinimumResponseMS: 25 }, {
    async sendPasswordReset() { await blockedDelivery; },
  });

  const startedAt = Date.now();
  assert.deepEqual(await service.requestPasswordReset({ email: "user@example.com" }), { accepted: true });
  const elapsed = Date.now() - startedAt;
  assert.ok(elapsed >= 20, `response completed too early: ${elapsed}ms`);
  assert.equal(service.backgroundTasks.size, 1);

  releaseDelivery();
  await service.waitForBackgroundTasks();
  assert.equal(service.backgroundTasks.size, 0);
});

test("username availability works before registration and preserves account self-exclusion", async () => {
  const service = new CloudService(new MemoryStore(), config);
  assert.deepEqual(
    await service.usernameAvailability(null, { username: "Fresh.User" }),
    { username: "fresh.user", available: true },
  );
  assert.deepEqual(
    await service.usernameAvailability(null, { username: "taken" }),
    { username: "taken", available: false },
  );
  const store = new MemoryStore();
  store.identity = { id: "owner-user", username: "taken" };
  const ownerService = new CloudService(store, config);
  assert.deepEqual(
    await ownerService.usernameAvailability({ user_id: "owner-user" }, { username: "taken" }),
    { username: "taken", available: true },
  );
  await assert.rejects(
    service.usernameAvailability(null, { username: "bad username" }),
    /invalid_username/,
  );
});

test('restricted staging registration rejects unlisted users before password, invitation or mail work',async()=>{
  let accessed=false;
  const store={teamInvitationRegistrationTarget:async()=>{accessed=true;throw Error('unexpected access');}};
  for(const allowRegistration of [false,true]){
    const service=new CloudService(store,{...config,allowRegistration,registrationEmailAllowlist:['first@example.test','second@example.test']});
    await assert.rejects(service.register({email:'outside@example.test',invitationToken:'not-a-bypass'}),/registration_disabled/);
  }
  assert.equal(accessed,false);
  const allowed=new CloudService(new MemoryStore(),{...config,registrationEmailAllowlist:['first@example.test','second@example.test']});
  await assert.rejects(allowed.register({email:'FIRST@example.test'}),/smtp_not_configured/);
});
