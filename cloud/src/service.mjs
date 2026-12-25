import { setTimeout as delay } from "node:timers/promises";
import { randomUUID } from "node:crypto";
import {
  createEmailVerificationToken,
  createPasswordResetToken,
  createSessionToken,
  createTeamInvitationToken,
  decryptTeamInvitationLinkSecret,
  decryptOutboxPayload,
  encryptTeamInvitationLinkSecret,
  encryptOutboxPayload,
  hashEmailVerificationToken,
  hashPassword,
  hashPasswordResetToken,
  hashSessionToken,
  hashTeamInvitationToken,
  isUUID,
  normalizeEmail,
  normalizeUsername,
  validateDevicePublicKey,
  validatePassword,
  validateTeamVaultEnvelope,
  validateTeamVaultWrapper,
  validateVaultEnvelope,
  verifyPassword,
} from "./security.mjs";
import {
  validateIdempotencyKey,
  validateTeamName,
  validateTeamRole,
} from "./team-policy.mjs";

// A valid, non-secret sentinel hash ensures unknown and disabled accounts still
// perform the same scrypt verification work as known password identities.
const invalidLoginPasswordHash = "scrypt$v=1$N=131072,r=8,p=1$wgJM3R9KmuNtdSv1aGVXpDpVUJ8I_6f4DxcynEIDpEo$WgskviN1ZrV101k3zjRqYtNnGRYBFxSIsF0OciYPXgs";

export class CloudService {
  constructor(store, config, mailer = null, logger = console, passwordVerifier = verifyPassword) {
    this.store = store;
    this.config = config;
    this.mailer = mailer;
    this.logger = logger;
    this.passwordVerifier = passwordVerifier;
    this.backgroundTasks = new Set();
    this.outboxClaimOwner = randomUUID();
  }
  async getPublication(session,teamID,vaultID,operation,input={}) {
    if(!session?.user_id||!session?.device_id||!session?.session_id)throw Error("team_not_found");
    if(!["header","publisher","directory","part","inspection"].includes(operation)||!isUUID(teamID)||!isUUID(vaultID))throw Error("invalid_access_request");
    const publication=this.store.publication(this.config.publication);
    return publication[operation]({...input,actorUserID:session.user_id,actorDeviceID:session.device_id,
      sessionID:session.session_id,teamID,vaultID});
  }
  async wholePublication(session,teamID,operation,body={},args={}){
    if(!session?.user_id||!session?.device_id||!session?.session_id)throw Error('team_not_found');
    if(!isUUID(teamID)||!body||typeof body!=='object'||Array.isArray(body))throw Error('invalid_access_request');
    if(args.publicationVersion!==1||args.schemaVersion!==2||args.capability!=='resource_acl_v2')throw Error('vault_upgrade_required');
    const shapes={context:[],preview:['request'],start:['request','token'],receipt:[],readback:[],discard:[],validate:['manifests'],commit:['request','token'],
      putPart:['object'],putProjection:['projection','sidecar'],putProjectionChunk:['version','index','count','sha256','data'],
      repairDirectory:['token','request','vaultID'],repairPart:['token','request','vaultID','resourceID','part']};
    const optional={preview:['token','cursor'],putProjection:['checkpoint'],repairDirectory:['cursor']};
    if(!shapes[operation]||shapes[operation].some(k=>!Object.hasOwn(body,k))||Object.keys(body).some(k=>![...shapes[operation],...(optional[operation]??[])].includes(k)))throw Error('invalid_access_request');
    if(['receipt','readback','discard','validate','commit','putPart','putProjection','putProjectionChunk'].includes(operation)&&!isUUID(args.operationID)
      ||['readback','putPart','putProjection','putProjectionChunk'].includes(operation)&&!isUUID(args.vaultID))throw Error('invalid_access_request');
    const input={teamID,actorUserID:session.user_id,actorDeviceID:session.device_id,sessionID:session.session_id,schemaVersion:args.schemaVersion,capability:args.capability};
    const s=this.store.wholePublication(this.config.wholePublication);
    switch(operation){
      case 'context':if(args.operationID!==undefined&&!isUUID(args.operationID))throw Error('invalid_access_request');return s.context(input,args.operationID??null);
      case 'preview':return s.preview(input,body.request,{token:body.token??null,cursor:body.cursor??null});
      case 'start':return s.start(input,body.token,body.request);
      case 'receipt':return s.receipt(input,args.operationID);
      case 'readback':return s.readback(input,args.operationID,args.vaultID);
      case 'discard':return s.discard(input,args.operationID);
      case 'validate':return s.validate(input,args.operationID,body.manifests);
      case 'commit':return s.commit(input,args.operationID,body.token,body.request);
      case 'putPart':return s.putPart(input,args.operationID,args.vaultID,body.object);
      case 'putProjection':return s.putProjection(input,args.operationID,args.vaultID,body.projection,body.sidecar,body.checkpoint);
      case 'putProjectionChunk':return s.putProjectionChunk(input,args.operationID,args.vaultID,body);
      case 'repairDirectory':return s.repairDirectory(input,body.token,{request:body.request,vaultID:body.vaultID,cursor:body.cursor??null});
      case 'repairPart':return s.repairPart(input,body.token,{request:body.request,vaultID:body.vaultID,resourceID:body.resourceID,part:body.part});
    }
  }

  sessionExpiry() {
    return new Date(Date.now() + this.config.sessionTTLDays * 86_400_000);
  }

  emailVerificationExpiry() {
    return new Date(Date.now() + this.config.emailVerificationTTLHours * 3_600_000);
  }

  passwordResetExpiry() {
    return new Date(Date.now() + this.config.passwordResetTTLHours * 3_600_000);
  }

  teamInvitationExpiry() {
    return new Date(Date.now() + this.config.teamInvitationTTLHours * 3_600_000);
  }

  async withRecoveryResponse(operation) {
    const startedAt = Date.now();
    try {
      return await operation();
    } finally {
      const minimum = this.config.recoveryMinimumResponseMS ?? 0;
      const remaining = minimum - (Date.now() - startedAt);
      if (remaining > 0) await delay(remaining);
    }
  }

  queueRecoveryEmail(operation, failureMessage) {
    const task = Promise.resolve()
      .then(operation)
      .catch(() => this.logger.warn(JSON.stringify({ level: "warn", message: failureMessage })))
      .finally(() => this.backgroundTasks.delete(task));
    this.backgroundTasks.add(task);
  }

  async waitForBackgroundTasks() {
    await Promise.allSettled([...this.backgroundTasks]);
  }

  validateDevice(value) {
    const device = value && typeof value === "object" ? value : {};
    if (!isUUID(device.id)) throw new Error("invalid_device");
    const name = String(device.name ?? "").trim();
    const platform = String(device.platform ?? "").trim();
    if (!name || name.length > 120 || !platform || platform.length > 80) throw new Error("invalid_device");
    return {
      id: device.id.toLowerCase(),
      name,
      platform,
      appVersion: String(device.appVersion ?? "").slice(0, 40),
      publicKey: device.publicKey ? validateDevicePublicKey(device.publicKey) : null,
    };
  }

  async register(input) {
    const email = normalizeEmail(input.email);
    if (this.config.registrationEmailAllowlist && !this.config.registrationEmailAllowlist.includes(email))
      throw new Error("registration_disabled");
    if (!this.config.allowRegistration) {
      const invitationToken = String(input?.invitationToken ?? "").trim();
      if (!invitationToken) throw new Error("registration_disabled");
      const target = await this.store.teamInvitationRegistrationTarget(
        hashTeamInvitationToken(invitationToken, this.config.teamInvitationTokenPepper),
      );
      if (!target || (target.type === "email" && target.email !== email)) throw new Error("invalid_team_invitation");
    }
    if (!this.mailer) throw new Error("smtp_not_configured");
    const password = validatePassword(input.password);
    const displayName = String(input.displayName ?? "").trim().slice(0, 120);
    const username = input.username
      ? normalizeUsername(input.username)
      : `user_${randomUUID().replaceAll("-", "").slice(0, 12)}`;
    const device = this.validateDevice(input.device);
    const verificationToken = createEmailVerificationToken();
    const passwordHash = await hashPassword(password);
    try {
      await this.store.createUser({
        email,
        username,
        displayName,
        passwordHash,
        device,
        verificationHash: hashEmailVerificationToken(
          verificationToken,
          this.config.emailVerificationPepper,
        ),
        verificationExpiresAt: this.emailVerificationExpiry(),
      });
      this.queueRecoveryEmail(
        () => this.mailer.sendEmailVerification({ recipient: email, token: verificationToken }),
        "Verification email delivery failed",
      );
    } catch (error) {
      if (error?.message !== "email_exists") throw error;
    }
    return { verificationRequired: true };
  }

  async login(input) {
    const email = normalizeEmail(input.email);
    const password = validatePassword(input.password);
    const identity = await this.store.passwordIdentity(email);
    const passwordMatches = await this.passwordVerifier(
      password,
      identity?.password_hash ?? invalidLoginPasswordHash,
    );
    if (!identity || identity.disabled_at || !passwordMatches) {
      throw new Error("invalid_credentials");
    }
    if (!identity.email_verified_at) throw new Error("email_not_verified");
    const device = this.validateDevice(input.device);
    const token = createSessionToken();
    await this.store.createSession({
      userID: identity.id,
      verifiedPasswordHash: identity.password_hash,
      device,
      sessionHash: hashSessionToken(token, this.config.sessionPepper),
      expiresAt: this.sessionExpiry(),
    });
    return { token, user: publicUser(identity), deviceID: device.id };
  }

  async verifyEmail(input) {
    const tokenHash = hashEmailVerificationToken(
      input?.token,
      this.config.emailVerificationPepper,
    );
    const user = await this.store.consumeEmailVerificationToken(tokenHash);
    if (!user) throw new Error("invalid_verification_token");
    return { verified: true };
  }

  async resendEmailVerification(input) {
    if (!this.mailer) throw new Error("smtp_not_configured");
    const email = normalizeEmail(input.email);
    return this.withRecoveryResponse(async () => {
      const identity = await this.store.passwordIdentity(email);
      if (!identity || identity.disabled_at || identity.email_verified_at) {
        return { accepted: true };
      }

      const token = createEmailVerificationToken();
      const replaced = await this.store.replaceEmailVerificationToken({
        userID: identity.id,
        tokenHash: hashEmailVerificationToken(token, this.config.emailVerificationPepper),
        expiresAt: this.emailVerificationExpiry(),
      });
      if (!replaced) return { accepted: true };
      this.queueRecoveryEmail(
        () => this.mailer.sendEmailVerification({ recipient: email, token }),
        "Verification email delivery failed",
      );
      return { accepted: true };
    });
  }

  async requestPasswordReset(input) {
    if (!this.mailer) throw new Error("smtp_not_configured");
    const email = normalizeEmail(input.email);
    return this.withRecoveryResponse(async () => {
      const identity = await this.store.passwordIdentity(email);
      if (!identity || identity.disabled_at || !identity.email_verified_at) {
        return { accepted: true };
      }

      const token = createPasswordResetToken();
      const replaced = await this.store.replacePasswordResetToken({
        userID: identity.id,
        tokenHash: hashPasswordResetToken(token, this.config.passwordResetTokenPepper),
        expiresAt: this.passwordResetExpiry(),
      });
      if (!replaced) return { accepted: true };
      this.queueRecoveryEmail(
        () => this.mailer.sendPasswordReset({ recipient: email, token }),
        "Password reset email delivery failed",
      );
      return { accepted: true };
    });
  }

  async resetPassword(input) {
    const password = validatePassword(input.password);
    const tokenHash = hashPasswordResetToken(input.token, this.config.passwordResetTokenPepper);
    const identity = await this.store.passwordResetIdentity(tokenHash);
    if (!identity) throw new Error("invalid_password_reset_token");
    const passwordHash = await hashPassword(password);
    const consumed = await this.store.consumePasswordResetToken({
      userID: identity.user_id,
      tokenHash,
      passwordHash,
    });
    if (!consumed) throw new Error("invalid_password_reset_token");
    return { reset: true };
  }

  async authenticate(token) {
    if (!token || token.length > 256) return null;
    return this.store.session(hashSessionToken(token, this.config.sessionPepper));
  }

  async usernameAvailability(session, input) {
    const username = normalizeUsername(input?.username);
    return {
      username,
      available: await this.store.usernameAvailable(username, session?.user_id ?? null),
    };
  }

  async updateUsername(session, input) {
    const username = normalizeUsername(input?.username);
    await this.requireAccountPassword(session, input?.password);
    return { username: await this.store.updateUsername(session.user_id, username) };
  }

  async changePassword(session, input) {
    await this.requireAccountPassword(session, input?.currentPassword);
    validatePassword(input?.newPassword);
    // Authentication-only changes can orphan a Personal Vault, including a first
    // upload by an existing session. Keep this closed until atomic rewrap exists.
    throw new Error("personal_vault_rewrap_required");
  }

  async requireAccountPassword(session, password) {
    const identity = await this.store.passwordIdentity(session.email);
    const matches = await this.passwordVerifier(
      String(password ?? ""),
      identity?.password_hash ?? invalidLoginPasswordHash,
    );
    if (!identity || identity.id !== session.user_id || identity.disabled_at || !matches) throw new Error("invalid_credentials");
  }

  async deleteAccount(session, input) {
    const confirmedEmail = normalizeEmail(input?.email);
    if (confirmedEmail !== session.email) throw new Error("account_email_mismatch");
    const password = validatePassword(input?.password);
    const identity = await this.store.passwordIdentity(session.email);
    const passwordMatches = await this.passwordVerifier(
      password,
      identity?.password_hash ?? invalidLoginPasswordHash,
    );
    if (!identity || identity.id !== session.user_id || identity.disabled_at || !passwordMatches) {
      throw new Error("invalid_credentials");
    }
    await this.store.deleteAccount(session.user_id);
    return { deleted: true };
  }

  async getVault(session) {
    const vault = await this.store.getVault(session.user_id);
    if (!vault) throw new Error("vault_missing");
    return this.vaultResponse(vault);
  }

  async getVaultRevision(session, revision, writtenByThisDevice) {
    // Account-owned history alone is insufficient for device-specific recovery.
    // Keep that mode unavailable until independent writer provenance is verified.
    if (writtenByThisDevice) return null;
    const vault = await this.store.getVaultRevision(session.user_id, revision);
    return vault ? this.vaultResponse(vault) : null;
  }

  vaultResponse(vault) {
    return {
      id: vault.id,
      revision: Number(vault.revision),
      envelopeVersion: vault.envelope_version,
      wrappedKey: vault.wrapped_key,
      ciphertext: vault.ciphertext,
      nonce: vault.nonce,
      authTag: vault.auth_tag,
      contentHash: vault.content_hash,
      updatedAt: vault.updated_at,
    };
  }

  async putVault(session, input, options) {
    return this.store.putVault(session, validateVaultEnvelope(input), options);
  }

  async listTeams(session) {
    const rows = await this.store.listTeams(session.user_id);
    return { teams: rows.map(publicTeam) };
  }

  async createTeam(session, input, idempotencyKey) {
    const result = await this.store.createTeam({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      name: validateTeamName(input?.name),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    return { team: publicTeam({
      ...result.team,
      membership_id: result.membership.id,
      role: result.membership.role,
      epoch: result.membership.epoch,
    }) };
  }

  async previewAccessChange(session, teamID, vaultID, input) {
    return this.store.access.previewAccessChange({
      actorUserID: session.user_id, actorDeviceID: session.device_id,
      teamID, vaultID, request: input?.request, cursor: input?.cursor,
      sessionSecret: this.config.sessionPepper,
    });
  }

  async commitAccessChange(session, teamID, vaultID, input, idempotencyKey) {
    return this.store.access.commitAccessChange({
      actorUserID: session.user_id, actorDeviceID: session.device_id,
      teamID, vaultID, request: input?.request, token: input?.token,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
      sessionSecret: this.config.sessionPepper,
    });
  }

  async listAccessGroups(session, teamID, { limit = 50, cursor = null, search = "" } = {}) {
    return this.store.access.listAccessGroups({ actorUserID: session.user_id,
      actorDeviceID: session.device_id, teamID, limit: Number(limit), cursor, search });
  }

  // Original public mutation routes are retired: the signed group commit is mandatory.
  async createAccessGroup() { throw new Error("access_preview_conflict"); }
  async renameAccessGroup() { throw new Error("access_preview_conflict"); }
  async deleteAccessGroup() { throw new Error("access_preview_conflict"); }
  async addAccessGroupMember() { throw new Error("access_preview_conflict"); }
  async removeAccessGroupMember() { throw new Error("access_preview_conflict"); }

  async listAccessVaults(session, teamID, {limit = 50, cursor = null} = {}) {
    return this.store.access.listAccessVaults({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,limit:Number(limit),cursor});
  }
  async getAccessContext(session, teamID, vaultID) {
    const capabilities = await this.store.getVaultFoundationCapabilities({session,teamID,vaultID});
    const policyMutationAvailable = capabilities.resource_registry_v2;
    const blockers = capabilities.formatState === "V1_ACTIVE" ? ["access_v2_preparing_required"]
      : ["V2_READY","V2_ACTIVE"].includes(capabilities.formatState) ? ["crypto_publication_required"]
        : policyMutationAvailable ? [] : ["team_permission_denied"];
    const groupMutationAvailable = policyMutationAvailable
      && await this.store.access.groupMutationAvailable({actorUserID:session.user_id,
        actorDeviceID:session.device_id,teamID});
    if (policyMutationAvailable && !groupMutationAvailable) blockers.push("crypto_publication_required");
    return {...capabilities,policyMutationAvailable,groupMutationAvailable,blockers};
  }
  async listAccessResources(session, teamID, vaultID, {limit = 50,cursor = null,kind = null} = {}) {
    return this.store.access.listAccessResources({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,vaultID,limit:Number(limit),cursor,kind});
  }
  async getAccessResource(session, teamID, vaultID, resourceID) {
    return this.store.access.getAccessResource({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,vaultID,resourceID});
  }
  async listAccessDevices(session, teamID, vaultID, {subjectUserID,limit = 50,cursor = null} = {}) {
    return this.store.access.listAccessDevices({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,vaultID,subjectUserID,limit:Number(limit),cursor});
  }
  async listAccessGroupMembers(session, teamID, groupID, {limit = 50,cursor = null} = {}) {
    return this.store.access.listAccessGroupMembers({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,groupID,limit:Number(limit),cursor});
  }
  async previewAccessGroupChange(session, teamID, vaultID, input) {
    return this.store.access.previewAccessGroupChange({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,vaultID,request:input?.request,cursor:input?.cursor,
      sessionSecret:this.config.sessionPepper});
  }
  async commitAccessGroupChange(session, teamID, vaultID, input, idempotencyKey) {
    return this.store.access.commitAccessGroupChange({actorUserID:session.user_id,
      actorDeviceID:session.device_id,teamID,vaultID,request:input?.request,token:input?.token,
      idempotencyKey:validateIdempotencyKey(idempotencyKey),sessionSecret:this.config.sessionPepper});
  }

  async listAccessGrants(session, teamID, vaultID, { limit = 50, cursor = null } = {}) {
    return this.store.access.listAccessGrants({ actorUserID: session.user_id,
      actorDeviceID: session.device_id, teamID, vaultID,
      limit: Number(limit), cursor });
  }

  async getEffectiveAccess(session, teamID, vaultID, resourceID, subjectUserID,
    subjectDeviceID = null) {
    if (!isUUID(subjectUserID)
      || (subjectDeviceID !== null && !isUUID(subjectDeviceID))) {
      throw new Error("invalid_access_request");
    }
    return this.store.access.getEffectiveAccess({ actorUserID: session.user_id,
      actorDeviceID: session.device_id, teamID, vaultID, resourceID,
      subjectUserID, subjectDeviceID });
  }

  async listWhoHasAccess(session, teamID, vaultID, resourceID, page = {}) {
    return this.store.access.listWhoHasAccess({ actorUserID: session.user_id,
      actorDeviceID: session.device_id, teamID, vaultID, resourceID,
      limit: Number(page.limit ?? 50), cursor: page.cursor ?? null });
  }

  async listResourcesByPrincipal(session, teamID, vaultID, principalKind,
    principalID, page = {}) {
    return this.store.access.listResourcesByPrincipal({ actorUserID: session.user_id,
      actorDeviceID: session.device_id, teamID, vaultID, principalKind,
      principalID, limit: Number(page.limit ?? 50), cursor: page.cursor ?? null });
  }

  async renameTeam(session, teamID, input, idempotencyKey) {
    const result = await this.store.renameTeam({
      actorUserID: session.user_id,
      teamID,
      name: validateTeamName(input?.name),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    return { team: publicTeam({
      ...result.team,
      membership_id: result.membership.id,
      role: result.membership.role,
      epoch: result.membership.epoch,
    }) };
  }

  async getTeamDeviceAdmissionPolicy(session, teamID) {
    const policy = await this.store.getTeamDeviceAdmissionPolicy(teamID, session.user_id);
    return {
      automaticDeviceAdmission: policy.automatic_device_admission === true,
      editable: policy.role === "owner",
    };
  }

  async updateTeamDeviceAdmissionPolicy(session, teamID, input, idempotencyKey) {
    if (typeof input?.automaticDeviceAdmission !== "boolean") {
      throw new Error("invalid_team_device_admission_policy");
    }
    return this.store.updateTeamDeviceAdmissionPolicy({
      actorUserID: session.user_id,
      teamID,
      automaticDeviceAdmission: input.automaticDeviceAdmission,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async transferTeamOwnership(session, teamID, input, idempotencyKey) {
    await this.requirePasswordReauthentication(session, input?.password);
    if (!isUUID(input?.membershipID)) throw new Error("team_not_found");
    return this.store.transferTeamOwnership({
      actorUserID: session.user_id,
      teamID,
      membershipID: input.membershipID.toLowerCase(),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async archiveTeam(session, teamID, input, idempotencyKey) {
    await this.requirePasswordReauthentication(session, input?.password);
    const expectedName = validateTeamName(input?.expectedName);
    if (input?.expectedName !== expectedName) throw new Error("team_name_mismatch");
    return this.store.archiveTeam({
      actorUserID: session.user_id,
      teamID,
      expectedName,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async listTeamMembers(session, teamID, input = null) {
    if (input === null) {
      const rows = await this.store.listTeamMembers(teamID, session.user_id);
      return { members: rows.map(publicTeamMember) };
    }
    const page = await this.store.listTeamMembers(
      teamID,
      session.user_id,
      validateTeamMemberListQuery(input),
    );
    return {
      members: page.rows.map(publicTeamMember),
      nextCursor: page.nextCursor,
      total: page.total,
    };
  }

  async listTeamAuditEvents(session, teamID, input = {}) {
    const limit = Number(input?.limit ?? 50);
    const cursorValue = input?.cursor;
    const cursor = cursorValue === null || cursorValue === undefined || cursorValue === ""
      ? null : String(cursorValue);
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > 100
      || (cursor !== null && !/^[1-9][0-9]{0,18}$/u.test(cursor))) {
      throw new Error("invalid_team_activity_query");
    }
    const page = await this.store.listTeamAuditEvents(teamID, session.user_id, { limit, cursor });
    return {
      events: page.rows.map((row) => ({
        id: String(row.id), action: String(row.action), createdAt: row.created_at,
        actor: { username: String(row.username ?? "deleted-user"), displayName: String(row.display_name ?? "Удалённый аккаунт") },
      })),
      nextCursor: page.nextCursor,
    };
  }

  async listTeamInvitations(session, teamID) {
    const rows = await this.store.listTeamInvitations(teamID, session.user_id);
    return { invitations: rows.map((row) => publicTeamInvitation(row)) };
  }

  async listPendingTeamInvitations(session) {
    const rows = await this.store.listPendingTeamInvitations(session.user_id);
    return { invitations: rows.map((row) => publicTeamInvitation(row)) };
  }

  async createTeamInvitation(session, teamID, input, idempotencyKey) {
    const hasUsername = typeof input?.username === "string";
    const hasEmail = typeof input?.email === "string";
    const linkRequested = input?.type === "link";
    if (Number(hasUsername) + Number(hasEmail) + Number(linkRequested) !== 1) {
      throw new Error("invalid_team_invitation");
    }
    const invitationType = linkRequested ? "link" : hasUsername ? "username" : "email";
    if (input?.type !== undefined && input.type !== invitationType) {
      throw new Error("invalid_team_invitation");
    }
    if (invitationType === "email" && !this.mailer) throw new Error("smtp_not_configured");
    const preprovisionWrappers = input?.preprovisionWrappers === true;
    if (input?.preprovisionWrappers !== undefined
      && (typeof input.preprovisionWrappers !== "boolean" || invitationType !== "username")) {
      throw new Error("invalid_team_invitation");
    }
    const email = invitationType === "email" ? normalizeEmail(input.email) : null;
    const username = invitationType === "username" ? normalizeUsername(input.username) : null;
    const role = validateTeamRole(input?.role, { invitation: true });
    const token = createTeamInvitationToken();
    const expiresAt = this.teamInvitationExpiry();
    const invitationTeam = invitationType === "email"
      ? (await this.store.listTeams(session.user_id)).find((team) => team.id === teamID)
      : null;
    if (invitationType === "email" && !invitationTeam) throw new Error("team_not_found");
    const outboxEnvelope = invitationType === "email" ? encryptOutboxPayload(
      {
        recipient: email,
        token,
        teamID,
        teamName: invitationTeam.name,
        invitedBy: session.username,
        role,
        expiresAt: expiresAt.toISOString(),
      },
      this.config.teamOutboxEncryptionKey,
    ) : null;
    const linkSecretEnvelope = invitationType === "link" ? encryptTeamInvitationLinkSecret(
      {
        token,
        teamID,
        role,
        expiresAt: expiresAt.toISOString(),
      },
      this.config.teamOutboxEncryptionKey,
    ) : null;
    const result = await this.store.createTeamInvitation({
      actorUserID: session.user_id,
      teamID,
      invitationType,
      email,
      username,
      preprovisionWrappers,
      role,
      tokenHash: hashTeamInvitationToken(token, this.config.teamInvitationTokenPepper),
      expiresAt,
      outboxEnvelope,
      linkSecretEnvelope,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    let acceptanceURL = null;
    if (result.invitation?.invitation_type === "link") {
      const linkSecret = decryptTeamInvitationLinkSecret(
        result.linkSecretEnvelope,
        this.config.teamOutboxEncryptionKey,
      );
      if (linkSecret?.teamID !== result.invitation.team_id
          || linkSecret?.role !== result.invitation.role
          || linkSecret?.expiresAt !== new Date(result.invitation.expires_at).toISOString()) {
        throw new Error("invalid_team_invitation_link_secret");
      }
      acceptanceURL = teamInvitationURL(this.config.publicOrigin, linkSecret.token);
    }
    return {
      invitation: publicTeamInvitation(result.invitation, acceptanceURL),
      preprovisioning: publicTeamInvitationPreprovisioning(result.preprovisioning),
    };
  }

  async acceptTeamInvitation(session, input, idempotencyKey) {
    const hasToken = typeof input?.token === "string";
    const hasInvitationID = typeof input?.invitationID === "string";
    if (Number(hasToken) + Number(hasInvitationID) !== 1) throw new Error("invalid_team_invitation");
    const invitationID = hasInvitationID && isUUID(input.invitationID)
      ? input.invitationID.toLowerCase()
      : null;
    if (hasInvitationID && !invitationID) throw new Error("invalid_team_invitation");
    const result = await this.store.acceptTeamInvitation({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      actorEmail: session.email,
      invitationID,
      tokenHash: hasToken
        ? hashTeamInvitationToken(input.token, this.config.teamInvitationTokenPepper)
        : null,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    return { membership: publicTeamMember(result.membership) };
  }

  async preprovisionTeamInvitationWrappers(session, teamID, invitationID, input, idempotencyKey) {
    if (!isUUID(invitationID)) throw new Error("invalid_team_invitation");
    const values = Array.isArray(input?.wrappers) ? input.wrappers : null;
    if (!values || values.length < 1 || values.length > 1_024) {
      throw new Error("invalid_team_vault_wrappers");
    }
    const wrappers = values.map((entry) => {
      if (!entry || typeof entry !== "object" || Array.isArray(entry)
        || !isUUID(entry.vaultID)
        || !Number.isSafeInteger(entry.keyGeneration) || entry.keyGeneration < 1) {
        throw new Error("invalid_team_vault_wrappers");
      }
      return {
        vaultID: entry.vaultID.toLowerCase(),
        keyGeneration: entry.keyGeneration,
        wrapper: validateTeamVaultWrapper(entry.wrapper),
      };
    });
    if (new Set(wrappers.map((entry) => `${entry.vaultID}:${entry.wrapper.deviceID}`)).size
      !== wrappers.length) {
      throw new Error("invalid_team_vault_wrappers");
    }
    return this.store.preprovisionTeamInvitationWrappers({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      teamID,
      invitationID: invitationID.toLowerCase(),
      wrappers,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async cancelTeamInvitation(session, teamID, invitationID, idempotencyKey) {
    return this.store.cancelTeamInvitation({
      actorUserID: session.user_id,
      teamID,
      invitationID,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async updateTeamMembershipRole(session, teamID, membershipID, input, idempotencyKey) {
    const result = await this.store.updateTeamMembershipRole({
      actorUserID: session.user_id,
      teamID,
      membershipID,
      role: validateTeamRole(input?.role),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    return { membership: publicTeamMember(result.membership) };
  }

  async revokeTeamMembership(session, teamID, membershipID, idempotencyKey) {
    return this.store.revokeTeamMembership({
      actorUserID: session.user_id,
      teamID,
      membershipID,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async listSharedVaults(session, teamID) {
    const rows = await this.store.listSharedVaults(teamID, session.user_id);
    return { vaults: rows.map(publicSharedVault) };
  }

  async createSharedVault(session, teamID, input, idempotencyKey) {
    const result = await this.store.createSharedVault({
      actorUserID: session.user_id,
      teamID,
      name: validateTeamName(input?.name, "invalid_shared_vault"),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    return { vault: publicSharedVault(result.vault) };
  }

  async renameSharedVault(session, teamID, vaultID, input, idempotencyKey) {
    const result = await this.store.renameSharedVault({
      actorUserID: session.user_id,
      teamID,
      vaultID,
      name: validateTeamName(input?.name, "invalid_shared_vault"),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
    return { vault: publicSharedVault(result.vault) };
  }

  async approveDeviceKey(session, deviceID, input, idempotencyKey) {
    return this.store.approveDeviceKey({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      deviceID,
      expectedPublicKey: validateDevicePublicKey(input?.publicKey),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async bootstrapDeviceKey(session, input, idempotencyKey) {
    await this.requirePasswordReauthentication(session, input?.password);
    return this.store.bootstrapDeviceKey({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      expectedPublicKey: validateDevicePublicKey(input?.publicKey),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async listTeamMembershipDevices(session, teamID, membershipID) {
    const rows = await this.store.listTeamMembershipDevices(
      teamID,
      membershipID,
      session.user_id,
      session.device_id,
    );
    return { devices: rows.map(publicTeamMembershipDevice) };
  }

  async admitTeamMembershipDevice(session, teamID, membershipID, deviceID, input, idempotencyKey) {
    return this.store.admitTeamMembershipDevice({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      teamID,
      membershipID,
      deviceID,
      expectedPublicKey: validateDevicePublicKey(input?.publicKey),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async requirePasswordReauthentication(session, value) {
    const password = validatePassword(value);
    const identity = await this.store.passwordIdentity(session.email);
    const passwordMatches = await this.passwordVerifier(
      password,
      identity?.password_hash ?? invalidLoginPasswordHash,
    );
    if (!identity || identity.id !== session.user_id || identity.disabled_at || !passwordMatches) {
      throw new Error("invalid_credentials");
    }
  }

  async listTeamKeyDevices(session, teamID, vaultID) {
    const rows = await this.store.listTeamKeyDevices(
      teamID,
      vaultID,
      session.user_id,
      session.device_id,
    );
    return { devices: rows.map(publicTeamKeyDevice) };
  }

  async getSharedVault(session, teamID, vaultID) {
    const row = await this.store.getSharedVault(
      teamID,
      vaultID,
      session.user_id,
      session.device_id,
    );
    return publicSharedVaultEnvelope(row);
  }

  async putSharedVault(session, teamID, vaultID, input, idempotencyKey) {
    return this.store.putSharedVault({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      teamID,
      vaultID,
      envelope: validateTeamVaultEnvelope(input),
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async grantSharedVaultWrapper(session, teamID, vaultID, input, idempotencyKey) {
    return this.store.grantSharedVaultWrapper({
      actorUserID: session.user_id,
      actorDeviceID: session.device_id,
      teamID,
      vaultID,
      wrapper: validateTeamVaultWrapper(input?.wrapper),
      keyGeneration: input?.keyGeneration,
      idempotencyKey: validateIdempotencyKey(idempotencyKey),
    });
  }

  async dispatchTeamInvitationOutbox() {
    if (!this.mailer) return false;
    const job = await this.store.claimTeamInvitationOutbox(this.outboxClaimOwner);
    if (!job) return false;
    try {
      const payload = decryptOutboxPayload(job, this.config.teamOutboxEncryptionKey);
      await this.mailer.sendTeamInvitation(payload);
      await this.store.completeTeamInvitationOutbox(job.id, this.outboxClaimOwner);
      return true;
    } catch {
      const retrySeconds = Math.min(3_600, 15 * (2 ** Math.min(Number(job.attempts ?? 1) - 1, 8)));
      await this.store.retryTeamInvitationOutbox(job.id, this.outboxClaimOwner, retrySeconds);
      this.logger.warn(JSON.stringify({ level: "warn", message: "Team invitation delivery failed" }));
      return false;
    }
  }

  queueTeamInvitationOutboxDispatch() {
    const task = this.dispatchTeamInvitationOutbox()
      .finally(() => this.backgroundTasks.delete(task));
    this.backgroundTasks.add(task);
    return task;
  }
}

// Installed Mac clients require a nonempty label. Keep the optional stored name unchanged.
export function publicDisplayName(row) {
  return row.display_name?.trim() ? row.display_name : row.username;
}

function publicUser(row) {
  return {
    id: row.id,
    email: row.email,
    username: row.username,
    displayName: publicDisplayName(row),
    createdAt: row.created_at,
  };
}

function publicTeam(row) {
  return {
    id: row.id,
    name: row.name,
    membershipID: row.membership_id ?? row.id,
    role: row.role,
    membershipEpoch: Number(row.epoch),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function publicTeamMember(row) {
  return {
    id: row.id,
    userID: row.user_id,
    username: row.username,
    displayName: publicDisplayName(row),
    role: row.role,
    epoch: Number(row.epoch),
    joinedAt: row.joined_at,
  };
}

function validateTeamMemberListQuery(input) {
  const search = String(input?.search ?? "").trim().toLowerCase();
  if (search.length > 120) throw new Error("invalid_team_member_query");
  const role = String(input?.role ?? "").trim().toLowerCase();
  if (role && !["owner", "admin", "editor", "viewer"].includes(role)) {
    throw new Error("invalid_team_member_query");
  }
  const rawLimit = String(input?.limit ?? "50").trim();
  if (!/^\d{1,3}$/.test(rawLimit)) throw new Error("invalid_team_member_query");
  const limit = Number(rawLimit);
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > 100) {
    throw new Error("invalid_team_member_query");
  }
  const cursor = String(input?.cursor ?? "").trim().toLowerCase();
  if (cursor && !isUUID(cursor)) throw new Error("invalid_team_member_query");
  return { search: search || null, role: role || null, limit, cursor: cursor || null };
}

function publicTeamInvitation(row, acceptanceURL = null) {
  return {
    id: row.id,
    teamID: row.team_id,
    teamName: row.team_name ?? null,
    type: row.invitation_type ?? "email",
    targetUsername: row.target_username ?? null,
    role: row.role,
    status: "pending",
    createdAt: row.created_at,
    expiresAt: row.expires_at,
    acceptanceURL,
  };
}

function publicTeamInvitationPreprovisioning(value) {
  if (!value) return null;
  return {
    membershipID: value.membershipID,
    membershipEpoch: value.membershipEpoch,
    devices: value.devices.map((device) => ({
      deviceID: device.device_id,
      publicKeyAlgorithm: device.public_key_algorithm,
      publicKey: JSON.parse(device.public_key),
    })),
    vaults: value.vaults.map((vault) => ({
      vaultID: vault.vault_id,
      keyGeneration: Number(vault.key_generation),
    })),
  };
}

function teamInvitationURL(publicOrigin, token) {
  const invitationURL = new URL("/", publicOrigin);
  invitationURL.hash = `accept-team-invitation?${new URLSearchParams({ token })}`;
  return invitationURL.toString();
}

function publicSharedVault(row) {
  return {
    id: row.id,
    teamID: row.team_id,
    name: row.name,
    revision: Number(row.revision),
    keyGeneration: Number(row.key_generation),
    rotationRequired: row.rotation_required === true,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function publicTeamKeyDevice(row) {
  return {
    membershipID: row.membership_id,
    membershipEpoch: Number(row.membership_epoch),
    deviceID: row.device_id,
    publicKeyAlgorithm: row.public_key_algorithm,
    publicKey: JSON.parse(row.public_key),
    hasWrapper: row.has_wrapper === true,
  };
}

function publicTeamMembershipDevice(row) {
  return {
    id: row.id,
    name: row.name,
    platform: row.platform,
    appVersion: row.app_version,
    publicKeyAlgorithm: row.public_key_algorithm,
    publicKey: JSON.parse(row.public_key),
    accountKeyApproved: row.account_key_approved === true,
    admitted: row.admitted === true,
  };
}

function publicSharedVaultEnvelope(row) {
  return {
    ...publicSharedVault(row),
    envelopeVersion: row.envelope_version,
    ciphertext: row.ciphertext,
    nonce: row.nonce,
    authTag: row.auth_tag,
    contentHash: row.content_hash,
    wrapper: row.wrapper_ciphertext ? {
      wrapperVersion: Number(row.wrapper_version),
      membershipID: row.membership_id,
      membershipEpoch: Number(row.membership_epoch),
      deviceID: row.device_id,
      ephemeralPublicKey: row.ephemeral_public_key,
      ciphertext: row.wrapper_ciphertext,
      nonce: row.wrapper_nonce,
      authTag: row.wrapper_auth_tag,
      contextHash: row.context_hash,
    } : null,
    updatedAt: row.updated_at,
  };
}
