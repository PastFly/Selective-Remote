import { VaultMigrationStore } from './vault-migration-store.mjs';
import { VaultPublicationStore } from './vault-publication-store.mjs';
import { WholePublicationStore } from './whole-publication-store.mjs';
import { holdV1CommitFence } from './v1-commit-fence.mjs';
import { createPublicationFenceTransaction, createTeamAuthorizationTransaction } from './publication-fence-coordinator.mjs';
import { assertV1DataFloor, readV1VaultState, v1CiphertextHash } from './v1-data-fence.mjs';
import { productionAdmissionEnabled, productionPilotOpened } from './migration-fence-journal.mjs';
import { assertV1TeamAuthorization, holdV1TeamAuthorizationReadback, lockV1TeamAuthorizationWriter } from './v1-team-authorization.mjs';
import { personalWritePilotIsCurrent } from './v1-write-fence.mjs';
import pg from "pg";
import { AccessSurfaceStore } from "./access-surface-store.mjs";
import { createHash, randomUUID } from "node:crypto";
import {
  requireInvitationPermission,
  requireMembershipChange,
  requireTeamPermission,
} from "./team-policy.mjs";
import { isUUID, teamVaultWrapperContextHash } from "./security.mjs";
import { vaultFoundationCapabilities } from "./vault-format.mjs";
import {
  validateResourceCipherEnvelope,
  validateResourceKeyWrapper,
} from "../public/resource-crypto-v2.js";

const { Pool } = pg;

function passwordIdentityIsCurrent(history, userID, identityID) {
  const retained = history?.passwordIdentityIDs?.[userID];
  return !retained || retained === identityID;
}

function passwordResetIsCurrent(history, userID, resetID) {
  return !history?.revokedAccountIDs?.includes(userID)
    && (history?.writerFloor !== 1 || (isUUID(resetID) && history.passwordResetIDs?.[userID] === resetID));
}

function sessionIsCurrent(history, userID, deviceID, sessionID, identityID) {
  return !history?.revokedSessionIDs?.includes(sessionID)
    && !history?.revokedDeviceIDs?.includes(deviceID)
    && !history?.revokedAccountIDs?.includes(userID)
    && passwordIdentityIsCurrent(history, userID, identityID);
}

async function requirePersonalVaultWriteSession(client, sessionID, userID, deviceID) {
  const active = await client.query(
    `SELECT s.id, i.id AS password_identity_id FROM sessions s
     JOIN users u ON u.id = s.user_id
     JOIN devices d ON d.id = s.device_id AND d.user_id = s.user_id
     LEFT JOIN account_identities i ON i.user_id = u.id AND i.provider = 'password' AND i.subject = u.email
     WHERE s.id = $1 AND s.user_id = $2 AND s.device_id = $3
       AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()
       AND u.disabled_at IS NULL AND u.email_verified_at IS NOT NULL
       AND d.revoked_at IS NULL
     FOR SHARE OF s`,
    [sessionID, userID, deviceID],
  );
  if (!active.rows[0]) throw new Error("unauthorized");
  return active.rows[0];
}

// An empty Vault is part of the retained floor too. Its creation is journaled
// inside the same transaction as its owner and cannot be inferred from a
// missing row after an ambiguous COMMIT.
async function retainEmptyVaultCreation(fenced, client, vaultKind, ownerID, vaultID) {
  if (!fenced) return;
  const state = (await readV1VaultState((sql, values) => client.query(sql, values)))
    .find(item => item.vaultKind === vaultKind && item.vaultID === vaultID && item.ownerID === ownerID);
  if (!state || state.revision !== 0 || state.ciphertextHash !== v1CiphertextHash(null)) {
    throw Error('deployment_v1_data_mismatch');
  }
  await fenced.beforeCommit({kind:'V1',operationID:randomUUID(),vaultKind,ownerID,vaultID,
    baseRevision:-1,revision:0,ciphertextHash:state.ciphertextHash,envelopeHash:state.envelopeHash});
}
async function retainWrapperChanges(fenced,client,snapshot,teamID,vaultIDs){
  if(!fenced||vaultIDs.length===0)return;
  const before=new Map(snapshot.v1Committed.filter(row=>row.vaultKind==='TEAM'&&row.ownerID===teamID).map(row=>[row.vaultID,row]));
  const after=new Map((await readV1VaultState((sql,values)=>client.query(sql,values))).filter(row=>row.vaultKind==='TEAM'&&row.ownerID===teamID).map(row=>[row.vaultID,row]));
  const changes=[...new Set(vaultIDs)].sort().map(vaultID=>{
    const old=before.get(vaultID),current=after.get(vaultID);
    if(!old||!current||old.revision!==current.revision||old.ciphertextHash!==current.ciphertextHash||old.envelopeHash===current.envelopeHash)throw Error('deployment_v1_data_mismatch');
    return {...current,beforeEnvelopeHash:old.envelopeHash};
  });
  await fenced.beforeCommit({kind:'V1_WRAPPER_BATCH',operationID:randomUUID(),changes});
}

async function accountDeletionChanges(query, history, userID) {
  const remaining = new Map((await readV1VaultState(query))
    .map(row => [row.vaultKind + ":" + row.vaultID, row]));
  let vault = null;
  const changes = [];
  for (const previous of history.v1Committed) {
    const key = previous.vaultKind + ":" + previous.vaultID;
    const current = remaining.get(key);
    if (previous.vaultKind === "PERSONAL" && previous.ownerID === userID) {
      if (vault || current) throw new Error("deployment_v1_data_mismatch");
      vault = previous;
      continue;
    }
    if (!current || current.ownerID !== previous.ownerID || current.revision !== previous.revision
        || current.ciphertextHash !== previous.ciphertextHash) throw new Error("deployment_v1_data_mismatch");
    remaining.delete(key);
    if (current.envelopeHash === previous.envelopeHash) continue;
    if (current.vaultKind !== "TEAM") throw new Error("deployment_v1_data_mismatch");
    changes.push({ ...current, beforeEnvelopeHash: previous.envelopeHash });
  }
  if (remaining.size) throw new Error("deployment_v1_data_mismatch");
  return { userID, vault, changes };
}
const newResourceUUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/u;
const scopedUUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/u;
const resourceClasses = new Set(["folder", "secret", "general"]);
const resourceParts = new Set(["GENERAL", "METADATA", "SECRET"]);
const resourceRaceSQLStates = new Set(["40P01", "40001"]);
const maxResourceRaceRetries = 2;

function requireResourceIdentityInput({ resourceID, policyClass, parentFolderID }) {
  if (!newResourceUUID.test(resourceID)) throw new Error("invalid_resource_id");
  if (!resourceClasses.has(policyClass)) throw new Error("invalid_resource_class");
  if (parentFolderID !== null && !scopedUUID.test(parentFolderID)) {
    throw new Error("invalid_resource_parent");
  }
}

async function requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID }) {
  await client.query(
    `SELECT id FROM shared_vaults
     WHERE team_id = $1 AND id = $2 AND archived_at IS NULL FOR UPDATE`,
    [teamID, vaultID],
  );
  const result = await client.query(
    `SELECT membership.role AS registry_actor_role
     FROM team_memberships AS membership
     JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
     JOIN shared_vaults AS vault ON vault.team_id = team.id AND vault.id = $2
       AND vault.archived_at IS NULL
     JOIN devices AS device ON device.id = $4 AND device.user_id = membership.user_id
       AND device.revoked_at IS NULL AND device.public_key IS NOT NULL
       AND device.public_key_algorithm = 'p256-ecdh-v1'
     LEFT JOIN team_membership_device_admissions AS admission
       ON admission.membership_id = membership.id
      AND admission.membership_epoch = membership.epoch AND admission.device_id = device.id
     WHERE membership.team_id = $1 AND membership.user_id = $3
       AND membership.revoked_at IS NULL
       AND (device.key_approved_at IS NOT NULL OR admission.device_id IS NOT NULL)
       AND vault.format_state = 'V2_PREPARING' AND vault.format_schema_version = 2
     FOR UPDATE OF membership`,
    [teamID, vaultID, actorUserID, actorDeviceID],
  );
  const role = result.rows[0]?.registry_actor_role;
  if (!role) throw new Error("team_not_found");
  requireTeamPermission(role, "manage_vault_keys");
}

async function claimResourceMutation(client, { teamID, vaultID, idempotencyKey,
  operation, payload }) {
  if (idempotencyKey === undefined) return null;
  if (typeof idempotencyKey !== "string" || idempotencyKey.length < 1
    || idempotencyKey.length > 200) throw new Error("invalid_resource_idempotency_key");
  const digest = createHash("sha256").update(JSON.stringify({ operation, payload })).digest("hex");
  const values = [teamID, vaultID, idempotencyKey, operation, digest];
  const inserted = await client.query(
    `INSERT INTO vault_resource_mutation_receipts_v2
       (team_id, vault_id, idempotency_key, operation, request_sha256, result)
     VALUES ($1, $2, $3, $4, $5, '{}'::jsonb)
     ON CONFLICT DO NOTHING RETURNING idempotency_key`, values,
  );
  if (inserted.rows[0]) return { idempotencyKey, pending: true };
  const previous = await client.query(
    `SELECT operation, request_sha256, result
     FROM vault_resource_mutation_receipts_v2
     WHERE team_id = $1 AND vault_id = $2 AND idempotency_key = $3 FOR UPDATE`,
    values.slice(0, 3),
  );
  const row = previous.rows[0];
  if (!row || row.operation !== operation || row.request_sha256 !== digest) {
    throw new Error("resource_idempotency_conflict");
  }
  return { idempotencyKey, replay: row.result };
}

async function finishResourceMutation(client, receipt, { teamID, vaultID }, result) {
  if (!receipt?.pending) return result;
  const stable = JSON.parse(JSON.stringify(result));
  await client.query(
    `UPDATE vault_resource_mutation_receipts_v2 SET result = $4::jsonb
     WHERE team_id = $1 AND vault_id = $2 AND idempotency_key = $3`,
    [teamID, vaultID, receipt.idempotencyKey, JSON.stringify(stable)],
  );
  return stable;
}

export class PostgresStore {
  constructor(databaseURL, pool = null, { writerFence = holdV1CommitFence, v1Fence = null, retainTeamAuthorization = false } = {}) {
    this.pool = pool ?? new Pool({ connectionString: databaseURL, max: 10 });
    if (!pool) {
      this.pool.on("error", () => {
        console.error(JSON.stringify({ level: "error", message: "Idle Cloud database connection lost" }));
      });
    }
    this.access = new AccessSurfaceStore(this.pool, { v1Fence, retainTeamAuthorization });
    this.writerFence = writerFence;
    this.v1Fence = v1Fence;
    this.retainTeamAuthorization = retainTeamAuthorization;
  }

  teamAuthorizationTransaction(client, retainVaultOutcome = false) {
    return createTeamAuthorizationTransaction({
      client, fence: this.v1Fence, retainVaultOutcome, retainTeamAuthorization: this.retainTeamAuthorization,
    });
  }

  migrationFoundation(stagingConfig = {}) { return new VaultMigrationStore(this.pool, stagingConfig); }
  publication(stagingConfig = {}) { return new VaultPublicationStore(this.pool, stagingConfig); }
  wholePublication(stagingConfig = {}) {
    // The issuer's process identity must persist between requests. Replacing
    // configuration/secret intentionally invalidates outstanding previews.
    if(this.wholePublicationConfig!==stagingConfig||!this.wholePublicationInstance){
      this.wholePublicationConfig=stagingConfig;
      this.wholePublicationInstance=new WholePublicationStore(this.pool,stagingConfig);
    }
    return this.wholePublicationInstance;
  }

  async close() { await this.pool.end(); }
  async ready() { await this.pool.query("SELECT 1"); }

  async getVaultFoundationCapabilities({ session, teamID, vaultID }) {
    if (!session?.user_id || !session?.device_id) throw new Error("authentication_required");
    const result = await this.pool.query(
      `SELECT vault.format_state AS foundation_format_state, vault.format_schema_version,
         membership.role
       FROM team_memberships AS membership
       JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
       JOIN shared_vaults AS vault ON vault.team_id = team.id AND vault.id = $2
         AND vault.archived_at IS NULL
       JOIN devices AS device ON device.id = $4 AND device.user_id = membership.user_id
         AND device.revoked_at IS NULL AND device.public_key IS NOT NULL
         AND device.public_key_algorithm = 'p256-ecdh-v1'
       LEFT JOIN team_membership_device_admissions AS admission
         ON admission.membership_id = membership.id
        AND admission.membership_epoch = membership.epoch AND admission.device_id = device.id
       WHERE membership.team_id = $1 AND membership.user_id = $3
         AND membership.revoked_at IS NULL
         AND (device.key_approved_at IS NOT NULL OR admission.device_id IS NOT NULL)`,
      [teamID, vaultID, session.user_id, session.device_id],
    );
    const row = result.rows[0];
    if (!row) throw new Error("team_not_found");
    return vaultFoundationCapabilities({
      session,
      formatState: row.foundation_format_state,
      formatSchemaVersion: row.format_schema_version,
      registryRouteEligible: ["owner", "admin"].includes(row.role),
    });
  }

  // Internal v2-preparation primitive. No route activates this path for v1 Vaults.
  async registerResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID,
    resourceID, policyClass, parentFolderID = null, idempotencyKey, _retryAttempt = 0 }) {
    requireResourceIdentityInput({ resourceID, policyClass, parentFolderID });
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      await requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID });
      const receipt = await claimResourceMutation(client, { teamID, vaultID, idempotencyKey,
        operation: "create_identity", payload: { actorUserID, actorDeviceID,
          resourceID, policyClass, parentFolderID } });
      if (receipt?.replay) {
        await transaction.commit();
        return receipt.replay;
      }
      const result = await client.query(
        `INSERT INTO vault_resource_registry
           (id, team_id, vault_id, policy_class, parent_folder_id)
         VALUES ($1, $2, $3, $4, $5)
         RETURNING id, team_id, vault_id, policy_class, parent_folder_id,
           schema_version, resource_version, created_at, deleted_at`,
        [resourceID, teamID, vaultID, policyClass, parentFolderID],
      );
      const stable = await finishResourceMutation(client, receipt, { teamID, vaultID }, result.rows[0]);
      await transaction.commit();
      return stable;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (resourceRaceSQLStates.has(error?.code) && _retryAttempt < maxResourceRaceRetries) {
        return this.registerResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID,
          resourceID, policyClass, parentFolderID, idempotencyKey,
          _retryAttempt: _retryAttempt + 1 });
      }
      if (error?.code === "23505" || ["resource_id_collision","tombstoned_resource_identity"].includes(error?.message)) throw new Error("resource_id_exists");
      throw error;
    } finally { await transaction.release(); }
  }

  async getResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID, resourceID }) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      await requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID });
      const result = await client.query(
        `SELECT id, team_id, vault_id, policy_class, parent_folder_id,
           schema_version, resource_version, created_at, deleted_at
         FROM vault_resource_registry
         WHERE team_id = $1 AND vault_id = $2 AND id = $3 AND deleted_at IS NULL`,
        [teamID, vaultID, resourceID],
      );
      if (!result.rows[0]) throw new Error("resource_not_found");
      await transaction.commit();
      return result.rows[0];
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      throw error;
    } finally { await transaction.release(); }
  }

  async moveResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID, resourceID,
    parentFolderID, expectedVersion, idempotencyKey, _retryAttempt = 0 }) {
    if (parentFolderID !== null && !scopedUUID.test(parentFolderID)) {
      throw new Error("invalid_resource_parent");
    }
    if (!Number.isSafeInteger(expectedVersion) || expectedVersion < 1) {
      throw new Error("invalid_resource_version");
    }
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      await requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID });
      const receipt = await claimResourceMutation(client, { teamID, vaultID, idempotencyKey,
        operation: "move_identity", payload: { actorUserID, actorDeviceID,
          resourceID, parentFolderID, expectedVersion } });
      if (receipt?.replay) {
        await transaction.commit();
        return receipt.replay;
      }
      const result = await client.query(
        `UPDATE vault_resource_registry
         SET parent_folder_id = $4, resource_version = resource_version + 1
         WHERE team_id = $1 AND vault_id = $2 AND id = $3 AND deleted_at IS NULL
           AND resource_version = $5
         RETURNING id, team_id, vault_id, policy_class, parent_folder_id,
           schema_version, resource_version, created_at, deleted_at`,
        [teamID, vaultID, resourceID, parentFolderID, expectedVersion],
      );
      if (!result.rows[0]) throw new Error("resource_version_conflict");
      const stable = await finishResourceMutation(client, receipt, { teamID, vaultID }, result.rows[0]);
      await transaction.commit();
      return stable;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (resourceRaceSQLStates.has(error?.code) && _retryAttempt < maxResourceRaceRetries) {
        return this.moveResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID,
          resourceID, parentFolderID, expectedVersion, idempotencyKey,
          _retryAttempt: _retryAttempt + 1 });
      }
      throw error;
    } finally { await transaction.release(); }
  }

  async tombstoneResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID,
    resourceID, expectedVersion, idempotencyKey, _retryAttempt = 0 }) {
    if (!Number.isSafeInteger(expectedVersion) || expectedVersion < 1) {
      throw new Error("invalid_resource_version");
    }
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      await requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID });
      const receipt = await claimResourceMutation(client, { teamID, vaultID, idempotencyKey,
        operation: "tombstone_identity", payload: { actorUserID, actorDeviceID,
          resourceID, expectedVersion } });
      if (receipt?.replay) {
        await transaction.commit();
        return receipt.replay;
      }
      const result = await client.query(
        `UPDATE vault_resource_registry
         SET deleted_at = now(), resource_version = resource_version + 1
         WHERE team_id = $1 AND vault_id = $2 AND id = $3 AND deleted_at IS NULL
           AND resource_version = $4
         RETURNING id, team_id, vault_id, policy_class, parent_folder_id,
           schema_version, resource_version, created_at, deleted_at`,
        [teamID, vaultID, resourceID, expectedVersion],
      );
      if (!result.rows[0]) throw new Error("resource_version_conflict");
      const stable = await finishResourceMutation(client, receipt, { teamID, vaultID }, result.rows[0]);
      await transaction.commit();
      return stable;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (resourceRaceSQLStates.has(error?.code) && _retryAttempt < maxResourceRaceRetries) {
        return this.tombstoneResourceIdentity({ actorUserID, actorDeviceID, teamID, vaultID,
          resourceID, expectedVersion, idempotencyKey,
          _retryAttempt: _retryAttempt + 1 });
      }
      throw error;
    } finally { await transaction.release(); }
  }

  // Dormant internal primitive: no HTTP route calls this method. Publication is one transaction.
  async publishResourceCryptoVersion({ actorUserID, actorDeviceID, teamID, vaultID,
    resourceID, expectedManifestVersion, ciphertext, wrappers, idempotencyKey,
    _retryAttempt = 0 }) {
    const scope = validateResourceCipherEnvelope(ciphertext);
    if (!scopedUUID.test(teamID) || !scopedUUID.test(vaultID) || !scopedUUID.test(resourceID)
      || scope.teamID !== teamID || scope.vaultID !== vaultID || scope.resourceID !== resourceID
      || !Number.isSafeInteger(expectedManifestVersion) || expectedManifestVersion < 0
      || scope.manifestVersion !== expectedManifestVersion + 1
      || !Array.isArray(wrappers) || wrappers.length === 0 || wrappers.length > 1000) {
      throw new Error("invalid_resource_v2_publish");
    }
    const seen = new Set();
    for (const wrapper of wrappers) {
      const target = validateResourceKeyWrapper(wrapper);
      if (target.teamID !== teamID || target.vaultID !== vaultID
        || target.resourceID !== resourceID || target.part !== scope.part
        || target.keyVersion !== scope.keyVersion) throw new Error("resource_v2_wrapper_scope_mismatch");
      const identity = `${target.membershipID}:${target.membershipEpoch}:${target.deviceID}`;
      if (seen.has(identity)) throw new Error("duplicate_resource_v2_wrapper");
      seen.add(identity);
    }
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      await requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID });
      const receipt = await claimResourceMutation(client, { teamID, vaultID, idempotencyKey,
        operation: "publish_crypto", payload: { actorUserID, actorDeviceID,
          resourceID, expectedManifestVersion, ciphertext, wrappers } });
      if (receipt?.replay) {
        await transaction.commit();
        return receipt.replay;
      }
      const resource = await client.query(
        `SELECT resource.resource_version AS crypto_resource_version
         FROM vault_resource_registry AS resource
         JOIN team_memberships AS membership
           ON membership.team_id = resource.team_id AND membership.user_id = $4
          AND membership.revoked_at IS NULL
         JOIN team_membership_device_admissions AS admission
           ON admission.membership_id = membership.id
          AND admission.membership_epoch = membership.epoch AND admission.device_id = $5
         WHERE resource.team_id = $1 AND resource.vault_id = $2 AND resource.id = $3
           AND resource.deleted_at IS NULL
         FOR UPDATE OF resource`,
        [teamID, vaultID, resourceID, actorUserID, actorDeviceID],
      );
      if (!resource.rows[0]) throw new Error("resource_v2_current_epoch_admission_required");
      if (Number(resource.rows[0].crypto_resource_version) !== scope.registryVersion) {
        throw new Error("resource_registry_version_conflict");
      }
      const existing = await client.query(
        `SELECT manifest_version AS current_manifest_version, key_version AS current_key_version
         FROM vault_resource_manifest_pointers_v2
         WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
         FOR UPDATE`,
        [teamID, vaultID, resourceID, scope.part],
      );
      const currentManifest = Number(existing.rows[0]?.current_manifest_version ?? 0);
      const currentKey = Number(existing.rows[0]?.current_key_version ?? 0);
      if (currentManifest !== expectedManifestVersion || scope.keyVersion !== currentKey + 1) {
        throw new Error("resource_manifest_conflict");
      }
      await client.query(
        `INSERT INTO vault_resource_ciphertext_versions
          (team_id, vault_id, resource_id, part, key_version, policy_version,
           registry_version, resource_version, manifest_version, nonce, ciphertext, auth_tag)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)`,
        [teamID, vaultID, resourceID, scope.part, scope.keyVersion, scope.policyVersion,
          scope.registryVersion, scope.resourceVersion, scope.manifestVersion,
          ciphertext.nonce, ciphertext.ciphertext, ciphertext.authTag],
      );
      for (const wrapper of wrappers) {
        const target = wrapper.context;
        await client.query(
          `INSERT INTO vault_resource_key_wrappers_v2
            (team_id, vault_id, resource_id, part, key_version, membership_id,
             membership_epoch, device_id, ephemeral_public_key, nonce, ciphertext, auth_tag)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)`,
          [teamID, vaultID, resourceID, scope.part, scope.keyVersion,
            target.membershipID, target.membershipEpoch, target.deviceID,
            JSON.stringify(wrapper.ephemeralPublicKey), wrapper.nonce, wrapper.ciphertext,
            wrapper.authTag],
        );
      }
      // Promotion is still invisible until COMMIT; the pointer guard rejects PREPARED.
      await client.query(
        `UPDATE vault_resource_ciphertext_versions SET lifecycle = 'PUBLISHED'
         WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
           AND key_version = $5`,
        [teamID, vaultID, resourceID, scope.part, scope.keyVersion],
      );
      let pointer;
      if (existing.rows[0]) {
        pointer = await client.query(
          `UPDATE vault_resource_manifest_pointers_v2
           SET key_version = $5, manifest_version = $6, published_at = now()
           WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
             AND manifest_version = $7
           RETURNING manifest_version`,
          [teamID, vaultID, resourceID, scope.part, scope.keyVersion,
            scope.manifestVersion, expectedManifestVersion],
        );
      } else {
        pointer = await client.query(
          `INSERT INTO vault_resource_manifest_pointers_v2
            (team_id, vault_id, resource_id, part, key_version, manifest_version)
           VALUES ($1, $2, $3, $4, $5, $6) RETURNING manifest_version`,
          [teamID, vaultID, resourceID, scope.part, scope.keyVersion, scope.manifestVersion],
        );
      }
      if (!pointer.rows[0]) throw new Error("resource_manifest_conflict");
      if (currentKey > 0) {
        await client.query(
          `UPDATE vault_resource_ciphertext_versions
           SET lifecycle = 'OBSOLETE', obsolete_at = now()
           WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
             AND key_version = $5`,
          [teamID, vaultID, resourceID, scope.part, currentKey],
        );
        await client.query(
          `UPDATE vault_resource_key_wrappers_v2 SET obsolete_at = now()
           WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
             AND key_version = $5 AND obsolete_at IS NULL`,
          [teamID, vaultID, resourceID, scope.part, currentKey],
        );
      }
      const stable = await finishResourceMutation(client, receipt, { teamID, vaultID }, pointer.rows[0]);
      await transaction.commit();
      return stable;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (resourceRaceSQLStates.has(error?.code) && _retryAttempt < maxResourceRaceRetries) {
        return this.publishResourceCryptoVersion({ actorUserID, actorDeviceID, teamID, vaultID,
          resourceID, expectedManifestVersion, ciphertext, wrappers, idempotencyKey,
          _retryAttempt: _retryAttempt + 1 });
      }
      throw error;
    } finally { await transaction.release(); }
  }

  // Internal cleanup after recipient revocation; current admitted devices retain coverage.
  async revokeResourceWrapper({ actorUserID, actorDeviceID, teamID, vaultID,
    resourceID, part, keyVersion, membershipID, membershipEpoch, deviceID,
    expectedManifestVersion, idempotencyKey, _retryAttempt = 0 }) {
    if (![teamID, vaultID, resourceID, membershipID, deviceID].every((id) => scopedUUID.test(id))
      || !resourceParts.has(part)
      || !Number.isSafeInteger(keyVersion) || keyVersion < 1
      || !Number.isSafeInteger(membershipEpoch) || membershipEpoch < 1
      || !Number.isSafeInteger(expectedManifestVersion) || expectedManifestVersion < 1) {
      throw new Error("invalid_resource_v2_wrapper_revoke");
    }
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      await requireRegistryCustodian(client, { actorUserID, actorDeviceID, teamID, vaultID });
      const receipt = await claimResourceMutation(client, { teamID, vaultID, idempotencyKey,
        operation: "revoke_wrapper", payload: { actorUserID, actorDeviceID, resourceID,
          part, keyVersion, membershipID, membershipEpoch, deviceID, expectedManifestVersion } });
      if (receipt?.replay) {
        await transaction.commit();
        return receipt.replay;
      }
      const resource = await client.query(
        `SELECT id FROM vault_resource_registry
         WHERE team_id = $1 AND vault_id = $2 AND id = $3 AND deleted_at IS NULL
         FOR UPDATE`, [teamID, vaultID, resourceID],
      );
      if (!resource.rows[0]) throw new Error("resource_not_found");
      const pointer = await client.query(
        `SELECT manifest_version, key_version FROM vault_resource_manifest_pointers_v2
         WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
         FOR UPDATE`, [teamID, vaultID, resourceID, part],
      );
      if (Number(pointer.rows[0]?.manifest_version) !== expectedManifestVersion
        || Number(pointer.rows[0]?.key_version) !== keyVersion) {
        throw new Error("resource_manifest_conflict");
      }
      const revoked = await client.query(
        `UPDATE vault_resource_key_wrappers_v2 SET obsolete_at = now()
         WHERE team_id = $1 AND vault_id = $2 AND resource_id = $3 AND part = $4
           AND key_version = $5 AND membership_id = $6 AND membership_epoch = $7
           AND device_id = $8 AND obsolete_at IS NULL
         RETURNING team_id, vault_id, resource_id, part, key_version,
           membership_id, membership_epoch, device_id, obsolete_at`,
        [teamID, vaultID, resourceID, part, keyVersion, membershipID, membershipEpoch, deviceID],
      );
      if (!revoked.rows[0]) throw new Error("resource_wrapper_not_found");
      const stable = await finishResourceMutation(client, receipt, { teamID, vaultID },
        revoked.rows[0]);
      await transaction.commit();
      return stable;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (resourceRaceSQLStates.has(error?.code) && _retryAttempt < maxResourceRaceRetries) {
        return this.revokeResourceWrapper({ actorUserID, actorDeviceID, teamID, vaultID,
          resourceID, part, keyVersion, membershipID, membershipEpoch, deviceID,
          expectedManifestVersion, idempotencyKey, _retryAttempt: _retryAttempt + 1 });
      }
      throw error;
    } finally { await transaction.release(); }
  }

  async deleteAccount(userID, _retryAttempt = 0) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client, this.retainTeamAuthorization);
    const query = (sql, values) => client.query(sql, values);
    let retry = false;
    try {
      await transaction.begin();
      let history;
      if (transaction.publication) {
        await this.writerFence(client, this.v1Fence);
        history = await this.retainedAuthorization();
        await assertV1DataFloor(query, history);
      }
      const user = await client.query(
        "SELECT id FROM users WHERE id = $1 AND disabled_at IS NULL FOR UPDATE",
        [userID],
      );
      if (!user.rows[0]) throw new Error("account_not_found");
      const ownerships = await client.query(
        `SELECT team.name FROM team_memberships AS member
         JOIN teams AS team ON team.id = member.team_id AND team.archived_at IS NULL
         WHERE member.user_id = $1 AND member.role = 'owner' AND member.revoked_at IS NULL
         ORDER BY team.id FOR UPDATE`,
        [userID],
      );
      if (ownerships.rows[0]) throw new Error("account_owns_teams");
      const memberships = await client.query(
        `SELECT member.id, member.team_id, member.role, member.epoch,
                team.archived_at IS NOT NULL AS team_archived
         FROM team_memberships AS member
         JOIN teams AS team ON team.id = member.team_id
         WHERE member.user_id = $1 AND member.revoked_at IS NULL
         ORDER BY member.team_id, member.id FOR UPDATE`,
        [userID],
      );
      for (const membership of memberships.rows) {
        await client.query(
          `UPDATE team_memberships SET revoked_at = now(), revoked_by_user_id = NULL
           WHERE id = $1 AND revoked_at IS NULL`,
          [membership.id],
        );
        if (membership.team_archived) continue;
        const affected = await client.query(
          `WITH affected AS (
             UPDATE shared_vaults SET rotation_required = true, updated_at = now()
             WHERE team_id = $1 AND archived_at IS NULL
             RETURNING id, key_generation
           )
           INSERT INTO shared_vault_rotation_tasks
             (vault_id, from_generation, removed_membership_id)
           SELECT id, key_generation, $2 FROM affected
           ON CONFLICT (vault_id, from_generation, removed_membership_id) DO NOTHING
           RETURNING vault_id AS id`,
          [membership.team_id, membership.id],
        );
        await writeTeamAudit(client, {
          teamID: membership.team_id,
          actorUserID: null,
          action: "team.member_account_deleted",
          targetUserID: userID,
          targetMembershipID: membership.id,
          metadata: { role: membership.role, epoch: Number(membership.epoch), affectedVaults: affected.rowCount },
        });
      }
      await client.query(
        `UPDATE vault_access_grants SET revoked_at = now(), updated_at = now(), version = version + 1
         WHERE principal_kind = 'USER' AND principal_id = $1 AND revoked_at IS NULL`,
        [userID],
      );
      // Retire current resource recipients before the device FK cascades.
      // Lock the affected pointers and retain at least one usable recipient.
      const orphaned = await client.query(
        `WITH affected AS MATERIALIZED (
           SELECT pointer.*
           FROM vault_resource_manifest_pointers_v2 AS pointer
           JOIN shared_vaults AS vault ON vault.id = pointer.vault_id AND vault.team_id = pointer.team_id
           WHERE vault.format_state = 'V2_PREPARING' AND vault.archived_at IS NULL
             AND EXISTS (
               SELECT 1 FROM vault_resource_key_wrappers_v2 AS wrapper
               JOIN devices AS device ON device.id = wrapper.device_id AND device.user_id = $1
               WHERE (wrapper.team_id, wrapper.vault_id, wrapper.resource_id, wrapper.part, wrapper.key_version) =
                 (pointer.team_id, pointer.vault_id, pointer.resource_id, pointer.part, pointer.key_version)
                 AND wrapper.obsolete_at IS NULL
             )
           ORDER BY pointer.team_id, pointer.vault_id, pointer.resource_id, pointer.part
           FOR UPDATE OF vault, pointer
         )
         SELECT 1 FROM affected AS pointer WHERE NOT EXISTS (
           SELECT 1 FROM vault_resource_key_wrappers_v2 AS wrapper
           JOIN team_memberships AS member ON member.id = wrapper.membership_id
             AND member.team_id = wrapper.team_id AND member.epoch = wrapper.membership_epoch
             AND member.revoked_at IS NULL
           JOIN devices AS device ON device.id = wrapper.device_id AND device.user_id = member.user_id
             AND device.revoked_at IS NULL AND device.public_key IS NOT NULL
             AND device.public_key_algorithm = 'p256-ecdh-v1'
           JOIN users AS recipient ON recipient.id = device.user_id AND recipient.id <> $1
             AND recipient.disabled_at IS NULL AND recipient.email_verified_at IS NOT NULL
           JOIN team_membership_device_admissions AS admission ON admission.membership_id = member.id
             AND admission.membership_epoch = member.epoch AND admission.device_id = device.id
           WHERE (wrapper.team_id, wrapper.vault_id, wrapper.resource_id, wrapper.part, wrapper.key_version) =
             (pointer.team_id, pointer.vault_id, pointer.resource_id, pointer.part, pointer.key_version)
             AND wrapper.obsolete_at IS NULL
           FOR SHARE OF member, device, recipient, admission
         ) LIMIT 1`,
        [userID],
      );
      if (orphaned.rows.length) throw new Error("account_team_keys_need_rotation");
      await client.query(
        `UPDATE vault_resource_key_wrappers_v2 AS wrapper SET obsolete_at = now()
         FROM devices AS device, shared_vaults AS vault
         WHERE device.user_id = $1 AND wrapper.device_id = device.id AND wrapper.obsolete_at IS NULL
           AND vault.id = wrapper.vault_id AND vault.team_id = wrapper.team_id
           AND vault.format_state = 'V2_PREPARING' AND vault.archived_at IS NULL
           AND EXISTS (SELECT 1 FROM vault_resource_manifest_pointers_v2 AS pointer
             WHERE (pointer.team_id, pointer.vault_id, pointer.resource_id, pointer.part, pointer.key_version) =
               (wrapper.team_id, wrapper.vault_id, wrapper.resource_id, wrapper.part, wrapper.key_version))`,
        [userID],
      );
      const removed = await client.query("DELETE FROM users WHERE id = $1 RETURNING id", [userID]);
      if (!removed.rows[0]) throw new Error("account_not_found");
      const accountDeletion = transaction.publication ? await accountDeletionChanges(query, history, userID) : undefined;
      if (!accountDeletion && (await this.retainedAuthorization())?.writerFloor === 1) {
        await this.v1Fence.append({ version: 2, type: "V1_ACCOUNT_REVOKED", userID });
      }
      await transaction.commit({ accountDeletion });
      return { deleted: true };
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (resourceRaceSQLStates.has(error?.code) && _retryAttempt < maxResourceRaceRetries) {
        // Deletion, membership revocation, rotation tasks and audit all rolled back.
        // Retry only the same authenticated identity; never broaden this operation.
        retry = true;
      } else {
        if (error?.code === "P0001" && ["resource_v2_last_published_wrapper",
          "resource_v2_published_wrapper_delete_forbidden"].includes(error.message)) {
          throw new Error("account_team_keys_need_rotation");
        }
        throw error;
      }
    } finally {
      await transaction.release();
    }
    if (retry) {
      await new Promise(resolve => setTimeout(resolve, 20 * (_retryAttempt + 1)));
      return this.deleteAccount(userID, _retryAttempt + 1);
    }
  }

  async createUser({ email, username, displayName, passwordHash, device, verificationHash, verificationExpiresAt }) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client, true);
    const fenced = transaction.publication;
    try {
      await transaction.begin();
      if (fenced) {
        await this.writerFence(client,this.v1Fence);
        const snapshot = await this.v1Fence.snapshot();
        if (snapshot.writerFloor !== 1) throw Error('deployment_v1_history_unavailable');
        await assertV1DataFloor((sql,values)=>client.query(sql,values),snapshot);
      }
      await client.query(
        "SELECT pg_advisory_xact_lock(hashtextextended($1::text, 0))",
        [device.id],
      );
      const existingDevice = await client.query(
        "SELECT id FROM devices WHERE id = $1",
        [device.id],
      );
      if (existingDevice.rows[0]) throw new Error("device_conflict");
      const userResult = await client.query(
        "INSERT INTO users (email, username, display_name) VALUES ($1, $2, $3) RETURNING id, email, username, display_name, created_at",
        [email, username, displayName],
      );
      const user = userResult.rows[0];
      await client.query(
        "INSERT INTO account_identities (user_id, provider, subject, password_hash) VALUES ($1, 'password', $2, $3)",
        [user.id, email, passwordHash],
      );
      await client.query(
        `INSERT INTO devices
          (id, user_id, name, platform, app_version, public_key, public_key_algorithm,
           key_registered_at, key_approved_at)
         VALUES ($1, $2, $3, $4, $5, $6,
           CASE WHEN $6::text IS NULL THEN NULL ELSE 'p256-ecdh-v1' END,
           CASE WHEN $6::text IS NULL THEN NULL ELSE now() END,
           CASE WHEN $6::text IS NULL THEN NULL ELSE now() END)`,
        [device.id, user.id, device.name, device.platform, device.appVersion, device.publicKey],
      );
      const vault = await client.query("INSERT INTO personal_vaults (user_id) VALUES ($1) RETURNING id", [user.id]);
      await client.query(
        `INSERT INTO email_verification_tokens (user_id, token_hash, expires_at)
         VALUES ($1, $2, $3)`,
        [user.id, verificationHash, verificationExpiresAt],
      );
      if (fenced) await retainEmptyVaultCreation(fenced,client,'PERSONAL',user.id,vault.rows[0].id);
      await transaction.commit();
      return user;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (error?.code === "23505" && error?.constraint === "users_username_unique") {
        throw new Error("username_exists");
      }
      if (error?.code === "23505" && error?.constraint === "users_email_unique") {
        throw new Error("email_exists");
      }
      if (error?.code === "23505" && error?.constraint === "devices_pkey") {
        throw new Error("device_conflict");
      }
      throw error;
    } finally {
      await transaction.release();
    }
  }

  async passwordIdentity(email) {
    const result = await this.pool.query(
      `SELECT u.id, u.email, u.username, u.display_name, u.created_at, u.disabled_at, u.email_verified_at, i.password_hash
       FROM users u JOIN account_identities i ON i.user_id = u.id
       WHERE i.provider = 'password' AND i.subject = $1`,
      [email],
    );
    return result.rows[0] ?? null;
  }

  async teamInvitationRegistrationTarget(tokenHash) {
    const result = await this.pool.query(
      `SELECT invitation_type AS type, invitation.email
       FROM team_invitations invitation
       JOIN teams team ON team.id = invitation.team_id
       WHERE invitation.token_hash = $1
         AND invitation.invitation_type IN ('email', 'link')
         AND invitation.accepted_at IS NULL
         AND invitation.cancelled_at IS NULL
         AND invitation.expires_at > now()
         AND team.archived_at IS NULL
       LIMIT 1`,
      [tokenHash],
    );
    return result.rows[0] ?? null;
  }


  async usernameAvailable(username, excludingUserID = null) {
    const result = await this.pool.query(
      "SELECT NOT EXISTS (SELECT 1 FROM users WHERE username = $1 AND ($2::uuid IS NULL OR id <> $2)) AS available",
      [username, excludingUserID],
    );
    return result.rows[0]?.available === true;
  }

  async updateUsername(userID, username) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      const result = await client.query(
        "UPDATE users SET username = $2, updated_at = now() WHERE id = $1 AND disabled_at IS NULL RETURNING username",
        [userID, username],
      );
      if (!result.rows[0]) throw new Error("account_not_found");
      await transaction.commit();
      return result.rows[0].username;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      if (error?.code === "23505" && error?.constraint === "users_username_unique") throw new Error("username_exists");
      throw error;
    } finally {
      await transaction.release();
    }
  }

  async changePassword(userID, sessionID, passwordHash) {
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      if ((await this.retainedAuthorization())?.writerFloor === 1) {
        throw new Error("personal_vault_rewrap_required");
      }
      const password = await client.query(
        `UPDATE account_identities SET password_hash = $2, last_used_at = now()
         WHERE user_id = $1 AND provider = 'password'
         RETURNING id`,
        [userID, passwordHash],
      );
      if (!password.rows[0]) throw new Error("password_identity_missing");
      await client.query(
        `UPDATE sessions SET revoked_at = COALESCE(revoked_at, now())
         WHERE user_id = $1 AND id <> $2`,
        [userID, sessionID],
      );
      await client.query("UPDATE users SET updated_at = now() WHERE id = $1", [userID]);
      await client.query("COMMIT");
      return { changed: true };
    } catch (error) {
      try { await client.query("ROLLBACK"); } catch {}
      throw error;
    } finally {
      client.release();
    }
  }

  async replaceEmailVerificationToken({ userID, tokenHash, expiresAt }) {
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      const owner = await client.query(
        `SELECT id FROM users
         WHERE id = $1 AND disabled_at IS NULL AND email_verified_at IS NULL
         FOR UPDATE`,
        [userID],
      );
      if (!owner.rows[0]) {
        await client.query("COMMIT");
        return false;
      }
      await client.query(
        `UPDATE email_verification_tokens SET invalidated_at = now()
         WHERE user_id = $1 AND consumed_at IS NULL AND invalidated_at IS NULL`,
        [userID],
      );
      await client.query(
        `INSERT INTO email_verification_tokens (user_id, token_hash, expires_at)
         VALUES ($1, $2, $3)`,
        [userID, tokenHash, expiresAt],
      );
      await client.query("COMMIT");
      return true;
    } catch (error) {
      try { await client.query("ROLLBACK"); } catch {}
      throw error;
    } finally {
      client.release();
    }
  }

  async consumeEmailVerificationToken(tokenHash) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      const token = await client.query(
        `UPDATE email_verification_tokens AS token SET consumed_at = now()
         FROM users AS owner
         WHERE token.token_hash = $1
           AND token.user_id = owner.id
           AND owner.disabled_at IS NULL
           AND token.consumed_at IS NULL
           AND token.invalidated_at IS NULL
           AND token.expires_at > now()
         RETURNING token.user_id`,
        [tokenHash],
      );
      if (!token.rows[0]) {
        await transaction.commit();
        return null;
      }
      const user = await client.query(
        `UPDATE users SET email_verified_at = COALESCE(email_verified_at, now()), updated_at = now()
         WHERE id = $1
         RETURNING id, email, display_name, email_verified_at, created_at`,
        [token.rows[0].user_id],
      );
      await transaction.commit();
      return user.rows[0] ?? null;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      throw error;
    } finally {
      await transaction.release();
    }
  }

  async consumeRateLimit({ scope, keyHash, limit, windowSeconds }) {
    if (!/^[a-z][a-z0-9_-]{0,63}$/.test(scope)
      || !/^[0-9a-f]{64}$/.test(keyHash)
      || !Number.isInteger(limit) || limit < 1 || limit > 10_000
      || !Number.isInteger(windowSeconds) || windowSeconds < 1 || windowSeconds > 86_400) {
      throw new Error("invalid_rate_limit_policy");
    }
    const result = await this.pool.query(
      `WITH pruned AS (
         DELETE FROM auth_rate_limits
         WHERE (scope, key_hash) IN (
           SELECT scope, key_hash FROM auth_rate_limits
           WHERE expires_at <= now()
             AND (scope <> $1 OR key_hash <> $2)
           ORDER BY expires_at
           LIMIT 100
         )
       ), upserted AS (
         INSERT INTO auth_rate_limits
           (scope, key_hash, window_started_at, request_count, expires_at)
         VALUES
           ($1, $2, now(), 1, now() + ($4 * 2) * interval '1 second')
         ON CONFLICT (scope, key_hash) DO UPDATE SET
           window_started_at = CASE
             WHEN auth_rate_limits.window_started_at + $4 * interval '1 second' <= now() THEN now()
             ELSE auth_rate_limits.window_started_at
           END,
           request_count = CASE
             WHEN auth_rate_limits.window_started_at + $4 * interval '1 second' <= now() THEN 1
             ELSE LEAST(auth_rate_limits.request_count + 1, $3::bigint + 1)
           END,
           expires_at = now() + ($4 * 2) * interval '1 second'
         RETURNING request_count, window_started_at
       )
       SELECT request_count <= $3 AS allowed,
         GREATEST(1, CEIL(EXTRACT(EPOCH FROM
           (window_started_at + $4 * interval '1 second' - now())
         )))::integer AS retry_after_seconds
       FROM upserted`,
      [scope, keyHash, limit, windowSeconds],
    );
    const row = result.rows[0];
    return {
      allowed: row?.allowed === true,
      retryAfterSeconds: Math.max(1, Number(row?.retry_after_seconds ?? windowSeconds)),
    };
  }

  async replacePasswordResetToken({ userID, tokenHash, expiresAt }) {
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      const owner = await client.query(
        `SELECT id FROM users
         WHERE id = $1 AND disabled_at IS NULL AND email_verified_at IS NOT NULL
         FOR NO KEY UPDATE`,
        [userID],
      );
      const history = await this.retainedAuthorization();
      if (!owner.rows[0] || history?.revokedAccountIDs?.includes(userID)) {
        await client.query("COMMIT");
        return false;
      }
      await client.query(
        `UPDATE password_reset_tokens SET invalidated_at = now()
         WHERE user_id = $1 AND consumed_at IS NULL AND invalidated_at IS NULL`,
        [userID],
      );
      const reset = await client.query(
        `INSERT INTO password_reset_tokens (user_id, token_hash, expires_at)
         VALUES ($1, $2, $3) RETURNING id`,
        [userID, tokenHash, expiresAt],
      );
      if (history?.writerFloor === 1) {
        await this.v1Fence.append({ version: 2, type: "V1_PASSWORD_RESET_ISSUED", userID, resetID: reset.rows[0].id });
      }
      await client.query("COMMIT");
      return true;
    } catch (error) {
      try { await client.query("ROLLBACK"); } catch {}
      throw error;
    } finally {
      client.release();
    }
  }

  async passwordResetIdentity(tokenHash) {
    const result = await this.pool.query(
      `SELECT token.user_id, token.id AS reset_id
       FROM password_reset_tokens AS token
       JOIN users AS owner ON owner.id = token.user_id
       WHERE token.token_hash = $1
         AND owner.disabled_at IS NULL
         AND owner.email_verified_at IS NOT NULL
         AND token.consumed_at IS NULL
         AND token.invalidated_at IS NULL
         AND token.expires_at > now()`,
      [tokenHash],
    );
    const token = result.rows[0];
    if (!token || !passwordResetIsCurrent(await this.retainedAuthorization(), token.user_id, token.reset_id)) return null;
    return { user_id: token.user_id };
  }

  async consumePasswordResetToken({ userID, tokenHash, passwordHash }) {
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      // Serialize recovery-link issuance and consumption for this account.
      const owner = await client.query(
        `SELECT id FROM users WHERE id = $1 AND disabled_at IS NULL
         AND email_verified_at IS NOT NULL FOR NO KEY UPDATE`, [userID],
      );
      if (!owner.rows[0]) {
        await client.query("ROLLBACK");
        return false;
      }
      const history = await this.retainedAuthorization();
      const consumed = await client.query(
        `UPDATE password_reset_tokens AS token SET consumed_at = now()
         FROM users AS owner
         WHERE token.token_hash = $1 AND token.user_id = $2
           AND token.user_id = owner.id
           AND owner.disabled_at IS NULL AND owner.email_verified_at IS NOT NULL
           AND token.consumed_at IS NULL AND token.invalidated_at IS NULL
           AND token.expires_at > clock_timestamp()
         RETURNING token.user_id, token.id AS reset_id`,
        [tokenHash, userID],
      );
      const token = consumed.rows[0];
      if (!token || !passwordResetIsCurrent(history, userID, token.reset_id)) {
        await client.query("ROLLBACK");
        return false;
      }
      const protectedReset = history?.writerFloor === 1;
      const password = await client.query(
        `UPDATE account_identities SET password_hash = $2, last_used_at = NULL,
           id = COALESCE($3::uuid, id)
         WHERE user_id = $1 AND provider = 'password'
         RETURNING id`,
        [userID, passwordHash, protectedReset ? randomUUID() : null],
      );
      if (password.rows.length !== 1) throw new Error("password_identity_missing");
      const revoked = await client.query(
        `UPDATE sessions SET revoked_at = COALESCE(revoked_at, now()) WHERE user_id = $1
         RETURNING id, expires_at > clock_timestamp() AS unexpired`,
        [userID],
      );
      await client.query("UPDATE users SET updated_at = now() WHERE id = $1", [userID]);
      if (protectedReset) {
        await this.v1Fence.append({
          version: 2, type: "V1_PASSWORD_RESET_COMPLETED", userID, resetID: token.reset_id,
          identityID: password.rows[0].id, sessionIDs: revoked.rows.filter(row => row.unexpired).map(row => row.id),
        });
      }
      await client.query("COMMIT");
      return true;
    } catch (error) {
      try { await client.query("ROLLBACK"); } catch {}
      throw error;
    } finally {
      client.release();
    }
  }

  async createSession({ userID, verifiedPasswordHash, device, sessionHash, expiresAt }) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      // Password verification happens before this transaction. Hold the
      // identity lock through session insertion so a concurrent reset either
      // invalidates this login or subsequently revokes the new session.
      // Take the user's key lock first: account deletion locks that row before
      // cascading into identities. It remains compatible with password reset.
      const user = await client.query(
        `SELECT id FROM users WHERE id = $1 AND disabled_at IS NULL
         AND email_verified_at IS NOT NULL FOR KEY SHARE`, [userID],
      );
      if (!user.rows[0]) throw new Error("invalid_credentials");
      const identity = await client.query(
        `SELECT id FROM account_identities WHERE user_id = $1
         AND provider = 'password' AND password_hash = $2 FOR UPDATE`,
        [userID, verifiedPasswordHash],
      );
      if (!identity.rows[0]) throw new Error("invalid_credentials");
      const deviceResult = await client.query(
        `INSERT INTO devices
          (id, user_id, name, platform, app_version, public_key, public_key_algorithm, key_registered_at)
         VALUES ($1, $2, $3, $4, $5, $6,
           CASE WHEN $6::text IS NULL THEN NULL ELSE 'p256-ecdh-v1' END,
           CASE WHEN $6::text IS NULL THEN NULL ELSE now() END)
         ON CONFLICT (id) DO UPDATE SET
           name = EXCLUDED.name, platform = EXCLUDED.platform,
           app_version = EXCLUDED.app_version,
           public_key = CASE WHEN devices.public_key_algorithm IS NULL AND EXCLUDED.public_key IS NOT NULL
             THEN EXCLUDED.public_key ELSE devices.public_key END,
           public_key_algorithm = CASE WHEN devices.public_key_algorithm IS NULL AND EXCLUDED.public_key IS NOT NULL
             THEN EXCLUDED.public_key_algorithm ELSE devices.public_key_algorithm END,
           key_registered_at = CASE WHEN devices.public_key_algorithm IS NULL AND EXCLUDED.public_key IS NOT NULL
             THEN EXCLUDED.key_registered_at ELSE devices.key_registered_at END,
           last_seen_at = now()
         WHERE devices.user_id = EXCLUDED.user_id
           AND devices.revoked_at IS NULL
           AND (devices.public_key_algorithm IS NULL OR EXCLUDED.public_key IS NULL
             OR devices.public_key = EXCLUDED.public_key)
         RETURNING id`,
        [device.id, userID, device.name, device.platform, device.appVersion, device.publicKey],
      );
      if (!deviceResult.rows[0]) {
        const owner = await client.query("SELECT user_id FROM devices WHERE id = $1", [device.id]);
        // Only a confirmed cross-account ID collision permits the browser's bounded retry.
        // Revocation and key mismatches within this account remain invalid_device.
        if (owner.rows[0] && owner.rows[0].user_id !== userID) throw new Error("device_conflict");
        throw new Error("invalid_device");
      }
      const history = await this.retainedAuthorization();
      if (history?.revokedAccountIDs?.includes(userID) ||
        !passwordIdentityIsCurrent(history, userID, identity.rows[0].id)) throw new Error("invalid_credentials");
      if (history?.revokedDeviceIDs?.includes(device.id)) throw new Error("invalid_device");
      await client.query(
        `WITH admitted AS (
           INSERT INTO team_membership_device_admissions
             (membership_id, membership_epoch, device_id)
           SELECT membership.id, membership.epoch, device.id
           FROM team_memberships AS membership
           JOIN teams AS team
             ON team.id = membership.team_id AND team.archived_at IS NULL
            AND team.automatic_device_admission = true
           JOIN devices AS device
             ON device.id = $2 AND device.user_id = $1 AND device.revoked_at IS NULL
            AND device.public_key IS NOT NULL
            AND device.public_key_algorithm = 'p256-ecdh-v1'
           WHERE membership.user_id = $1 AND membership.revoked_at IS NULL
           ON CONFLICT (membership_id, membership_epoch, device_id) DO NOTHING
           RETURNING membership_id, membership_epoch, device_id
         )
         INSERT INTO team_audit_events
           (team_id, actor_user_id, action, target_user_id, target_membership_id, metadata)
         SELECT membership.team_id, $1, 'team.member_device_auto_admitted',
           $1, membership.id,
           jsonb_build_object(
             'membershipEpoch', admitted.membership_epoch,
             'deviceID', admitted.device_id,
             'source', 'session'
           )
         FROM admitted
         JOIN team_memberships AS membership
           ON membership.id = admitted.membership_id
          AND membership.epoch = admitted.membership_epoch`,
        [userID, device.id],
      );
      await client.query(
        "INSERT INTO sessions (user_id, device_id, token_hash, expires_at) VALUES ($1, $2, $3, $4)",
        [userID, device.id, sessionHash, expiresAt],
      );
      await client.query("UPDATE account_identities SET last_used_at = now() WHERE user_id = $1 AND provider = 'password'", [userID]);
      await transaction.commit();
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      throw error;
    } finally {
      await transaction.release();
    }
  }

  async retainedAuthorization() {
    return this.v1Fence?.anchor ? this.v1Fence.snapshot() : null;
  }

  async session(tokenHash) {
    const result = await this.pool.query(
      `SELECT s.id AS session_id, s.user_id, s.device_id, u.email, u.username, u.display_name,
              i.id AS password_identity_id
       FROM sessions s JOIN users u ON u.id = s.user_id
       JOIN devices d ON d.id = s.device_id AND d.user_id = s.user_id
       LEFT JOIN account_identities i ON i.user_id = u.id AND i.provider = 'password' AND i.subject = u.email
       WHERE s.token_hash = $1 AND s.revoked_at IS NULL AND s.expires_at > now()
         AND u.disabled_at IS NULL AND u.email_verified_at IS NOT NULL AND d.revoked_at IS NULL`,
      [tokenHash],
    );
    const session = result.rows[0];
    if (!session) return null;
    const { password_identity_id: identityID, ...authenticated } = session;
    if (!sessionIsCurrent(await this.retainedAuthorization(), session.user_id, session.device_id, session.session_id, identityID)) return null;
    await this.pool.query("UPDATE sessions SET last_used_at = now() WHERE id = $1", [session.session_id]);
    return authenticated;
  }

  async revokeSession(sessionID) {
    const revoke = "UPDATE sessions SET revoked_at = COALESCE(revoked_at, now()) WHERE id = $1";
    if (!this.v1Fence?.anchor) {
      await this.pool.query(revoke, [sessionID]);
      return;
    }
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      // Serialize logout against any Personal Vault commit holding the session.
      await client.query("SELECT id FROM sessions WHERE id = $1 FOR UPDATE", [sessionID]);
      const history = await this.v1Fence.snapshot();
      if (history.writerFloor === 1) {
        // Persist the denial before acknowledging the update in the primary DB.
        await this.v1Fence.append({ version: 2, type: "V1_SESSION_REVOKED", sessionID });
      }
      await client.query(revoke, [sessionID]);
      await client.query("COMMIT");
    } catch (error) {
      try { await client.query("ROLLBACK"); } catch {}
      throw error;
    } finally {
      client.release();
    }
  }

  async listDevices(userID) {
    const result = await this.pool.query(
      `SELECT id, name, platform, app_version, created_at, last_seen_at, revoked_at,
         public_key_algorithm = 'p256-ecdh-v1' AND public_key IS NOT NULL AS key_registered,
         public_key_algorithm,
         CASE WHEN public_key_algorithm = 'p256-ecdh-v1' THEN public_key ELSE NULL END AS public_key,
         key_approved_at
       FROM devices WHERE user_id = $1 ORDER BY last_seen_at DESC`,
      [userID],
    );
    return result.rows;
  }

  async revokeDevice(userID, deviceID, actorDeviceID = null) {
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client);
    try {
      await transaction.begin();
      if (actorDeviceID !== null) {
        const actor = await client.query(
          `SELECT id FROM devices
           WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
             AND public_key IS NOT NULL AND public_key_algorithm = 'p256-ecdh-v1'
             AND key_approved_at IS NOT NULL
           FOR UPDATE`,
          [actorDeviceID, userID],
        );
        if (!actor.rows[0]) throw new Error("device_approval_required");
      }
      const result = await client.query(
        `UPDATE devices SET revoked_at = now()
         WHERE user_id = $1 AND id = $2 AND revoked_at IS NULL
         RETURNING id, key_approved_at`,
        [userID, deviceID],
      );
      if (!result.rows[0]) {
        await transaction.commit();
        return false;
      }
      await client.query(
        "UPDATE sessions SET revoked_at = now() WHERE user_id = $1 AND device_id = $2 AND revoked_at IS NULL",
        [userID, deviceID],
      );
      const wrapper = await client.query(
        "SELECT 1 FROM shared_vault_key_wrappers WHERE device_id = $1 LIMIT 1",
        [deviceID],
      );
      if (result.rows[0].key_approved_at || wrapper.rows[0]) {
        await client.query(
          `WITH affected AS (
             UPDATE shared_vaults AS vault SET rotation_required = true, updated_at = now()
             FROM team_memberships AS membership
             WHERE membership.user_id = $1 AND membership.revoked_at IS NULL
               AND vault.team_id = membership.team_id AND vault.archived_at IS NULL
             RETURNING vault.id, vault.key_generation
           )
           INSERT INTO shared_vault_rotation_tasks
             (vault_id, from_generation, removed_device_id)
           SELECT id, key_generation, $2 FROM affected
           ON CONFLICT (vault_id, from_generation, removed_device_id)
             WHERE removed_device_id IS NOT NULL DO NOTHING`,
          [userID, deviceID],
        );
      }
      const history = await this.retainedAuthorization();
      if (history?.writerFloor === 1) {
        await this.v1Fence.append({ version: 2, type: "V1_DEVICE_REVOKED", deviceID });
      }
      await transaction.commit();
      return true;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      throw error;
    } finally {
      await transaction.release();
    }
  }

  async approveDeviceKey({ actorUserID, actorDeviceID, deviceID, expectedPublicKey, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "device.key.approve", idempotencyKey, async (client) => {
      const actor = await client.query(
        `SELECT id FROM devices
         WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
           AND public_key IS NOT NULL AND public_key_algorithm = 'p256-ecdh-v1'
           AND key_approved_at IS NOT NULL
         FOR UPDATE`,
        [actorDeviceID, actorUserID],
      );
      if (!actor.rows[0]) throw new Error("device_approval_required");
      const target = await client.query(
        `SELECT id, public_key FROM devices
         WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
           AND public_key IS NOT NULL AND public_key_algorithm = 'p256-ecdh-v1'
         FOR UPDATE`,
        [deviceID, actorUserID],
      );
      if (!target.rows[0]) throw new Error("device_not_found");
      if (target.rows[0].public_key !== expectedPublicKey) throw new Error("device_public_key_mismatch");
      const approved = await client.query(
        `UPDATE devices SET key_approved_at = COALESCE(key_approved_at, now()),
           key_approved_by_device_id = COALESCE(key_approved_by_device_id, $1)
         WHERE id = $2 AND user_id = $3
         RETURNING id, key_approved_at`,
        [actorDeviceID, deviceID, actorUserID],
      );
      return { approved: true, deviceID: approved.rows[0].id };
    });
  }

  async bootstrapDeviceKey({ actorUserID, actorDeviceID, expectedPublicKey, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "device.key.bootstrap", idempotencyKey, async (client) => {
      const owner = await client.query(
        "SELECT id FROM users WHERE id = $1 AND disabled_at IS NULL FOR UPDATE",
        [actorUserID],
      );
      if (!owner.rows[0]) throw new Error("invalid_device");
      const target = await client.query(
        `SELECT id, public_key, public_key_algorithm, key_approved_at
         FROM devices
         WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
         FOR UPDATE`,
        [actorDeviceID, actorUserID],
      );
      const device = target.rows[0];
      if (!device) throw new Error("invalid_device");
      if (device.public_key_algorithm !== "p256-ecdh-v1" || device.public_key !== expectedPublicKey) {
        throw new Error("device_public_key_mismatch");
      }
      if (device.key_approved_at) {
        return { approved: true, deviceID: device.id, bootstrapped: false };
      }
      const approved = await client.query(
        `SELECT id FROM devices
         WHERE user_id = $1 AND revoked_at IS NULL AND key_approved_at IS NOT NULL
         LIMIT 1`,
        [actorUserID],
      );
      if (approved.rows[0]) throw new Error("device_approval_required");
      await client.query(
        `UPDATE devices SET key_approved_at = now(), key_approved_by_device_id = NULL
         WHERE id = $1 AND user_id = $2`,
        [actorDeviceID, actorUserID],
      );
      return { approved: true, deviceID: device.id, bootstrapped: true };
    });
  }

  async getVault(userID) {
    const result = await this.pool.query(
      `SELECT id, revision, envelope_version, wrapped_key, ciphertext, nonce, auth_tag, content_hash, updated_at
       FROM personal_vaults WHERE user_id = $1`,
      [userID],
    );
    return result.rows[0] ?? null;
  }

  async getVaultRevision(userID, revision) {
    const result = await this.pool.query(
      `SELECT v.id, r.revision, r.envelope_version, r.wrapped_key, r.ciphertext,
              r.nonce, r.auth_tag, r.content_hash, r.created_at AS updated_at
       FROM personal_vaults v JOIN vault_revisions r ON r.vault_id = v.id
       WHERE v.user_id = $1 AND r.revision = $2 AND r.revision <= v.revision`,
      [userID, revision],
    );
    return result.rows[0] ?? null;
  }

  async personalVaultMatchesScope(userID, vaultID) {
    const result = await this.pool.query(
      'SELECT 1 FROM personal_vaults WHERE user_id = $1 AND ($2::uuid IS NULL OR id = $2)', [userID, vaultID],
    );
    return result.rowCount === 1;
  }

  async putVault(session, envelope, { pilotID = null, pilotType = 'V1_PERSONAL_PILOT_OPENED', admissionID = null } = {}) {
    const { session_id: sessionID, user_id: userID, device_id: deviceID } = session ?? {};
    if (![sessionID, userID, deviceID].every(isUUID)) throw new Error("unauthorized");
    if (admissionID !== null && pilotID !== null) throw Error('vault_write_temporarily_unavailable');
    const client = await this.pool.connect();
    const fenced=this.v1Fence?createPublicationFenceTransaction({query:(sql,values)=>client.query(sql,values),fence:this.v1Fence}):null;
    let pilot, unlock, releaseError;
    const production = pilotType === productionPilotOpened || admissionID !== null;
    const query = (sql, values) => client.query(sql, values);
    try {
      if (production) {
        if (!fenced || (pilotID === null && admissionID === null)) throw Error('vault_write_temporarily_unavailable');
        try { unlock = await lockV1TeamAuthorizationWriter(client); }
        catch (error) { releaseError = error; throw error; }
      }
      await client.query("BEGIN");
      if (production) await holdV1TeamAuthorizationReadback(query);
      await this.writerFence(client, this.v1Fence);
      // Check history after acquiring the session lock. A concurrent logout
      // can retain its denial even when the primary database update fails.
      const active = await requirePersonalVaultWriteSession(client, sessionID, userID, deviceID);
      if(fenced){
        const snapshot=await this.v1Fence.snapshot();
        if(snapshot.writerFloor!==1)throw Error('deployment_v1_history_unavailable');
        if(!sessionIsCurrent(snapshot,userID,deviceID,sessionID,active.password_identity_id))throw new Error("unauthorized");
        pilot = snapshot.personalWritePilot;
        if (production) {
          if (snapshot.v1TeamAuthorization?.protocol !== 2) throw Error('vault_write_temporarily_unavailable');
          await assertV1TeamAuthorization(query, snapshot.v1TeamAuthorization);
        }
        if (admissionID !== null) {
          const admission = snapshot.productionPersonalAdmission;
          if (admission?.type !== productionAdmissionEnabled || admission.admissionID !== admissionID || pilot) {
            throw Error('vault_write_temporarily_unavailable');
          }
        } else if (snapshot.productionPersonalAdmission || (snapshot.productionPersonalAdmissionVersion === 1 && pilotID === null)) {
          throw Error('vault_write_temporarily_unavailable');
        }
        if (pilot?.type === productionPilotOpened && !production) throw Error('vault_write_temporarily_unavailable');
        await assertV1DataFloor((sql,values)=>client.query(sql,values),snapshot);
      }
      const locked = await client.query("SELECT id, revision FROM personal_vaults WHERE user_id = $1 FOR UPDATE", [userID]);
      const vault = locked.rows[0];
      if (!vault) throw new Error("vault_missing");
      if (pilotID !== null && (!personalWritePilotIsCurrent(pilot) || pilot.type !== pilotType || pilot.pilotID !== pilotID
          || pilot.ownerID !== userID || pilot.vaultID !== vault.id)) {
        throw new Error("vault_write_temporarily_unavailable");
      }
      if (Number(vault.revision) !== envelope.baseRevision) {
        await client.query("ROLLBACK");
        return { conflict: true, revision: Number(vault.revision) };
      }
      const revision = envelope.baseRevision + 1;
      await client.query(
        `INSERT INTO vault_revisions
          (vault_id, revision, envelope_version, wrapped_key, ciphertext, nonce, auth_tag, content_hash, updated_by_device_id)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
        [vault.id, revision, envelope.envelopeVersion, envelope.wrappedKey ?? null, envelope.ciphertext,
          envelope.nonce, envelope.authTag, envelope.contentHash, deviceID],
      );
      await client.query(
        `UPDATE personal_vaults SET revision=$2, envelope_version=$3, wrapped_key=$4, ciphertext=$5,
          nonce=$6, auth_tag=$7, content_hash=$8, updated_by_device_id=$9, updated_at=now() WHERE id=$1`,
        [vault.id, revision, envelope.envelopeVersion, envelope.wrappedKey ?? null, envelope.ciphertext,
          envelope.nonce, envelope.authTag, envelope.contentHash, deviceID],
      );
      if(fenced){
        const committed=(await readV1VaultState((sql,values)=>client.query(sql,values))).find(row=>row.vaultKind==='PERSONAL'&&row.vaultID===vault.id);
        if(!committed)throw Error('deployment_v1_data_mismatch');
        await fenced.beforeCommit({kind:'V1',operationID:randomUUID(),vaultKind:'PERSONAL',ownerID:userID,vaultID:vault.id,
          baseRevision:envelope.baseRevision,revision,ciphertextHash:v1CiphertextHash(envelope.ciphertext),envelopeHash:committed.envelopeHash,
          ...(pilotID === null ? {} : { pilotID }), ...(admissionID === null ? {} : { admissionID })});
      }
      // The session can expire while the Vault lock or durable intent is pending.
      await requirePersonalVaultWriteSession(client, sessionID, userID, deviceID);
      if (pilotID !== null && !personalWritePilotIsCurrent(pilot)) {
        throw new Error("vault_write_temporarily_unavailable");
      }
      if(fenced){
        await fenced.commit();
        await fenced.confirm();
      }else await client.query("COMMIT");
      return { conflict: false, revision };
    } catch (error) {
      try { if(fenced)await fenced.rollback();else await client.query("ROLLBACK"); }
      catch (rollbackError) { releaseError = rollbackError; }
      throw error;
    } finally {
      try { await unlock?.(); } catch (error) { releaseError = error; }
      client.release(releaseError);
    }
  }

  async listTeams(userID) {
    const result = await this.pool.query(
      `SELECT team.id, team.name, membership.id AS membership_id,
         membership.role, membership.epoch, team.created_at, team.updated_at
       FROM team_memberships AS membership
       JOIN teams AS team ON team.id = membership.team_id
       WHERE membership.user_id = $1 AND membership.revoked_at IS NULL
         AND team.archived_at IS NULL
       ORDER BY lower(team.name), team.id`,
      [userID],
    );
    return result.rows;
  }

  async createTeam({ actorUserID, actorDeviceID = null, name, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.create", idempotencyKey, async (client) => {
      const teamResult = await client.query(
        `INSERT INTO teams (name, created_by_user_id)
         VALUES ($1, $2)
         RETURNING id, name, created_at, updated_at`,
        [name, actorUserID],
      );
      const team = teamResult.rows[0];
      const membershipResult = await client.query(
        `INSERT INTO team_memberships (team_id, user_id, role)
         VALUES ($1, $2, 'owner')
         RETURNING id, role, epoch, joined_at`,
        [team.id, actorUserID],
      );
      const membership = membershipResult.rows[0];
      // Login can only admit devices to memberships that already exist. The
      // creator's new membership needs the same policy-scoped admission here.
      await client.query(
        `WITH admitted AS (
           INSERT INTO team_membership_device_admissions
             (membership_id, membership_epoch, device_id)
           SELECT membership.id, membership.epoch, device.id
           FROM team_memberships AS membership
           JOIN teams AS team
             ON team.id = membership.team_id AND team.archived_at IS NULL
            AND team.automatic_device_admission = true
           JOIN devices AS device
             ON device.id = $4 AND device.user_id = membership.user_id
            AND device.revoked_at IS NULL AND device.public_key IS NOT NULL
            AND device.public_key_algorithm = 'p256-ecdh-v1'
           WHERE membership.team_id = $1 AND membership.id = $2
             AND membership.user_id = $3 AND membership.revoked_at IS NULL
           ON CONFLICT (membership_id, membership_epoch, device_id) DO NOTHING
           RETURNING membership_id, membership_epoch, device_id
         )
         INSERT INTO team_audit_events
           (team_id, actor_user_id, action, target_user_id, target_membership_id, metadata)
         SELECT $1, $3, 'team.member_device_auto_admitted', $3, admitted.membership_id,
           jsonb_build_object(
             'membershipEpoch', admitted.membership_epoch,
             'deviceID', admitted.device_id,
             'source', 'team.create'
           )
         FROM admitted`,
        [team.id, membership.id, actorUserID, actorDeviceID],
      );
      await writeTeamAudit(client, {
        teamID: team.id,
        actorUserID,
        action: "team.created",
        targetUserID: actorUserID,
        targetMembershipID: membership.id,
      });
      return { team, membership };
    });
  }

  async getTeamDeviceAdmissionPolicy(teamID, actorUserID) {
    const result = await this.pool.query(
      `SELECT team.automatic_device_admission, actor.role
       FROM team_memberships AS actor
       JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
       WHERE actor.team_id = $1 AND actor.user_id = $2 AND actor.revoked_at IS NULL`,
      [teamID, actorUserID],
    );
    if (!result.rows[0]) throw new Error("team_not_found");
    return result.rows[0];
  }

  async updateTeamDeviceAdmissionPolicy({
    actorUserID, teamID, automaticDeviceAdmission, idempotencyKey,
  }) {
    return this.withTeamMutation(
      actorUserID,
      "team.device.admission.policy.update",
      idempotencyKey,
      async (client) => {
        const actor = await lockTeamActor(client, teamID, actorUserID);
        if (!actor) throw new Error("team_not_found");
        requireTeamPermission(actor.role, "manage_device_admission_policy");
        const updated = await client.query(
          `UPDATE teams
           SET automatic_device_admission = $2, updated_at = now()
           WHERE id = $1 AND archived_at IS NULL
           RETURNING automatic_device_admission`,
          [teamID, automaticDeviceAdmission],
        );
        if (!updated.rows[0]) throw new Error("team_not_found");
        let admittedDevices = 0;
        if (automaticDeviceAdmission) {
          const admitted = await client.query(
            `INSERT INTO team_membership_device_admissions
              (membership_id, membership_epoch, device_id)
             SELECT membership.id, membership.epoch, device.id
             FROM team_memberships AS membership
             JOIN devices AS device
               ON device.user_id = membership.user_id AND device.revoked_at IS NULL
              AND device.public_key IS NOT NULL
              AND device.public_key_algorithm = 'p256-ecdh-v1'
             WHERE membership.team_id = $1 AND membership.revoked_at IS NULL
             ON CONFLICT (membership_id, membership_epoch, device_id) DO NOTHING`,
            [teamID],
          );
          admittedDevices = admitted.rowCount;
        }
        await writeTeamAudit(client, {
          teamID,
          actorUserID,
          action: "team.device_admission_policy_updated",
          metadata: { automaticDeviceAdmission, admittedDevices },
        });
        return { automaticDeviceAdmission, admittedDevices };
      },
    );
  }

  async renameTeam({ actorUserID, teamID, name, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.rename", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      if (!actor) throw new Error("team_not_found");
      requireTeamPermission(actor.role, "rename_team");
      const result = await client.query(
        `UPDATE teams SET name = $2, updated_at = now()
         WHERE id = $1 AND archived_at IS NULL
         RETURNING id, name, created_at, updated_at`,
        [teamID, name],
      );
      const team = result.rows[0];
      if (!team) throw new Error("team_not_found");
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.renamed",
        metadata: { previousName: actor.team_name, name },
      });
      return { team, membership: actor };
    });
  }

  async transferTeamOwnership({ actorUserID, teamID, membershipID, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.ownership.transfer", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      const target = await lockTeamMembership(client, teamID, membershipID);
      if (!actor || !target) throw new Error("team_not_found");
      requireTeamPermission(actor.role, "transfer_ownership");
      if (actor.id === target.id) throw new Error("team_access_denied");
      await client.query(
        `UPDATE team_memberships SET role = 'owner'
         WHERE id = $1 AND team_id = $2 AND revoked_at IS NULL`,
        [target.id, teamID],
      );
      await client.query(
        `UPDATE team_memberships SET role = 'admin'
         WHERE id = $1 AND team_id = $2 AND revoked_at IS NULL`,
        [actor.id, teamID],
      );
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.ownership_transferred",
        targetUserID: target.user_id,
        targetMembershipID: target.id,
        metadata: { previousRole: target.role, previousOwnerRole: actor.role, previousOwnerNextRole: "admin" },
      });
      return {
        transferred: true,
        teamID,
        previousOwnerMembershipID: actor.id,
        ownerMembershipID: target.id,
      };
    });
  }

  async archiveTeam({ actorUserID, teamID, expectedName, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.archive", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      if (!actor) throw new Error("team_not_found");
      requireTeamPermission(actor.role, "archive_team");
      if (actor.team_name !== expectedName) throw new Error("team_name_mismatch");

      await client.query(
        `WITH cancelled AS (
           UPDATE team_invitations SET cancelled_at = now(), cancelled_by_user_id = $2
           WHERE team_id = $1 AND accepted_at IS NULL AND cancelled_at IS NULL
           RETURNING id
         )
         UPDATE team_outbox_jobs AS job
         SET delivered_at = now(), claimed_at = NULL, claim_owner = NULL
         FROM cancelled WHERE job.aggregate_id = cancelled.id AND job.delivered_at IS NULL`,
        [teamID, actorUserID],
      );
      await client.query(
        `UPDATE shared_vault_rotation_tasks AS task SET status = 'cancelled', completed_at = NULL
         FROM shared_vaults AS vault
         WHERE task.vault_id = vault.id AND vault.team_id = $1 AND task.status = 'pending'`,
        [teamID],
      );
      await client.query(
        `UPDATE shared_vaults SET archived_at = now(), updated_at = now()
         WHERE team_id = $1 AND archived_at IS NULL`,
        [teamID],
      );
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.archived",
        metadata: { name: actor.team_name },
      });
      const archived = await client.query(
        `UPDATE teams SET archived_at = now(), updated_at = now()
         WHERE id = $1 AND archived_at IS NULL RETURNING id`,
        [teamID],
      );
      if (!archived.rows[0]) throw new Error("team_not_found");
      return { archived: true, teamID };
    });
  }

  async listTeamMembers(teamID, actorUserID, page = null) {
    if (page !== null) return this.listTeamMembersPage(teamID, actorUserID, page);
    const result = await this.pool.query(
      `SELECT member.id, member.user_id, member.role, member.epoch,
         member.joined_at, account.username, account.display_name
       FROM team_memberships AS actor
       JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
       JOIN team_memberships AS member ON member.team_id = team.id AND member.revoked_at IS NULL
       JOIN users AS account ON account.id = member.user_id AND account.disabled_at IS NULL
       WHERE actor.team_id = $1 AND actor.user_id = $2 AND actor.revoked_at IS NULL
       ORDER BY CASE member.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 WHEN 'editor' THEN 2 ELSE 3 END,
         lower(account.username), member.id`,
      [teamID, actorUserID],
    );
    if (result.rows.length === 0) throw new Error("team_not_found");
    return result.rows;
  }

  async listTeamAuditEvents(teamID, actorUserID, { limit = 50, cursor = null } = {}) {
    const result = await this.pool.query(
      `SELECT event.id::text, event.action, event.created_at,
         account.username, account.display_name
       FROM team_memberships AS actor
       JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
       JOIN team_audit_events AS event ON event.team_id = team.id
       LEFT JOIN users AS account ON account.id = event.actor_user_id
       WHERE actor.team_id = $1 AND actor.user_id = $2 AND actor.revoked_at IS NULL
         AND ($3::bigint IS NULL OR event.id < $3::bigint)
       ORDER BY event.id DESC
       LIMIT $4`,
      [teamID, actorUserID, cursor, limit + 1],
    );
    if (result.rows.length === 0) {
      const actor = await this.pool.query(
        `SELECT 1 FROM team_memberships AS membership
         JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
         WHERE membership.team_id = $1 AND membership.user_id = $2 AND membership.revoked_at IS NULL`,
        [teamID, actorUserID],
      );
      if (!actor.rows[0]) throw new Error("team_not_found");
    }
    const hasMore = result.rows.length > limit;
    const rows = result.rows.slice(0, limit);
    return { rows, nextCursor: hasMore ? rows.at(-1).id : null };
  }

  async listTeamMembersPage(teamID, actorUserID, { search, role, limit, cursor }) {
    const result = await this.pool.query(
      `WITH filtered AS (
         SELECT member.id, member.user_id, member.role, member.epoch,
           member.joined_at, account.username, account.display_name,
           CASE member.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1
             WHEN 'editor' THEN 2 ELSE 3 END AS role_rank,
           lower(account.username) AS sort_username
         FROM team_memberships AS actor
         JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
         JOIN team_memberships AS member ON member.team_id = team.id AND member.revoked_at IS NULL
         JOIN users AS account ON account.id = member.user_id AND account.disabled_at IS NULL
         WHERE actor.team_id = $1 AND actor.user_id = $2 AND actor.revoked_at IS NULL
           AND ($3::text IS NULL OR strpos(lower(account.username), $3) > 0
             OR strpos(lower(account.display_name), $3) > 0)
           AND ($4::text IS NULL OR member.role = $4)
       ), cursor_position AS (
         SELECT role_rank, sort_username, id FROM filtered WHERE id = $5::uuid
       )
       SELECT id, user_id, role, epoch, joined_at, username, display_name,
         (SELECT count(*)::integer FROM filtered) AS filtered_total
       FROM filtered
       WHERE $5::uuid IS NULL OR (role_rank, sort_username, id) >
         (SELECT role_rank, sort_username, id FROM cursor_position)
       ORDER BY role_rank, sort_username, id
       LIMIT $6`,
      [teamID, actorUserID, search, role, cursor, limit + 1],
    );
    if (result.rows.length === 0) {
      const actor = await this.pool.query(
        `SELECT 1 FROM team_memberships AS membership
         JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
         WHERE membership.team_id = $1 AND membership.user_id = $2
           AND membership.revoked_at IS NULL`,
        [teamID, actorUserID],
      );
      if (!actor.rows[0]) throw new Error("team_not_found");
      return { rows: [], nextCursor: null, total: 0 };
    }
    const total = Number(result.rows[0].filtered_total);
    const hasMore = result.rows.length > limit;
    const rows = result.rows.slice(0, limit).map((row) => {
      const member = { ...row };
      delete member.filtered_total;
      return member;
    });
    return { rows, nextCursor: hasMore ? rows.at(-1).id : null, total };
  }

  async listTeamMembershipDevices(teamID, membershipID, actorUserID, actorDeviceID) {
    const access = await this.pool.query(
      `SELECT actor.id, actor.user_id, actor.role, actor.epoch,
         target.id AS target_id, target.user_id AS target_user_id,
         target.role AS target_role, target.epoch AS target_epoch,
         (actor_device.key_approved_at IS NOT NULL OR actor_admission.device_id IS NOT NULL)
           AS actor_device_authorized
       FROM team_memberships AS actor
       JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
       JOIN team_memberships AS target
         ON target.team_id = team.id AND target.id = $2 AND target.revoked_at IS NULL
       JOIN devices AS actor_device
         ON actor_device.id = $4 AND actor_device.user_id = actor.user_id
        AND actor_device.revoked_at IS NULL
        AND actor_device.public_key IS NOT NULL
        AND actor_device.public_key_algorithm = 'p256-ecdh-v1'
       LEFT JOIN team_membership_device_admissions AS actor_admission
         ON actor_admission.membership_id = actor.id
        AND actor_admission.membership_epoch = actor.epoch
        AND actor_admission.device_id = actor_device.id
       WHERE actor.team_id = $1 AND actor.user_id = $3 AND actor.revoked_at IS NULL`,
      [teamID, membershipID, actorUserID, actorDeviceID],
    );
    const row = access.rows[0];
    if (!row) throw new Error("team_not_found");
    if (!row.actor_device_authorized) throw new Error("device_approval_required");
    requireMembershipChange(
      { id: row.id, user_id: row.user_id, role: row.role, epoch: row.epoch },
      { id: row.target_id, user_id: row.target_user_id, role: row.target_role, epoch: row.target_epoch },
    );
    const result = await this.pool.query(
      `SELECT device.id, device.name, device.platform, device.app_version,
         device.public_key_algorithm, device.public_key,
         device.key_approved_at IS NOT NULL AS account_key_approved,
         admission.device_id IS NOT NULL AS admitted
       FROM devices AS device
       LEFT JOIN team_membership_device_admissions AS admission
         ON admission.membership_id = $1
        AND admission.membership_epoch = $2
        AND admission.device_id = device.id
       WHERE device.user_id = $3 AND device.revoked_at IS NULL
         AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
       ORDER BY device.last_seen_at DESC, device.id`,
      [membershipID, Number(row.target_epoch), row.target_user_id],
    );
    return result.rows;
  }

  async admitTeamMembershipDevice({
    actorUserID, actorDeviceID, teamID, membershipID, deviceID, expectedPublicKey, idempotencyKey,
  }) {
    return this.withTeamMutation(actorUserID, "team.member.device.admit", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      const target = await lockTeamMembership(client, teamID, membershipID);
      if (!actor || !target) throw new Error("team_not_found");
      requireMembershipChange(actor, target);
      const actorDeviceResult = await client.query(
        `SELECT device.id,
           (device.key_approved_at IS NOT NULL OR admission.device_id IS NOT NULL) AS authorized
         FROM devices AS device
         LEFT JOIN team_membership_device_admissions AS admission
           ON admission.membership_id = $1
          AND admission.membership_epoch = $2
          AND admission.device_id = device.id
         WHERE device.id = $3 AND device.user_id = $4 AND device.revoked_at IS NULL
           AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
         FOR UPDATE OF device`,
        [actor.id, Number(actor.epoch), actorDeviceID, actorUserID],
      );
      if (actorDeviceResult.rows[0]?.authorized !== true) throw new Error("device_approval_required");
      const deviceResult = await client.query(
        `SELECT id, public_key FROM devices
         WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
           AND public_key IS NOT NULL AND public_key_algorithm = 'p256-ecdh-v1'
         FOR UPDATE`,
        [deviceID, target.user_id],
      );
      const device = deviceResult.rows[0];
      if (!device) throw new Error("device_not_found");
      if (device.public_key !== expectedPublicKey) throw new Error("device_public_key_mismatch");
      await client.query(
        `INSERT INTO team_membership_device_admissions
          (membership_id, membership_epoch, device_id)
         VALUES ($1, $2, $3)
         ON CONFLICT (membership_id, membership_epoch, device_id) DO NOTHING`,
        [target.id, Number(target.epoch), deviceID],
      );
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.member_device_admitted",
        targetUserID: target.user_id,
        targetMembershipID: target.id,
        metadata: { membershipEpoch: Number(target.epoch), deviceID },
      });
      return { admitted: true, membershipID: target.id, deviceID };
    });
  }

  async listTeamInvitations(teamID, actorUserID) {
    const result = await this.pool.query(
      `SELECT actor.role AS actor_role, invitation.id, invitation.team_id,
         invitation.invitation_type, invitation.role, invitation.created_at,
         invitation.expires_at, target.username AS target_username, team.name AS team_name
       FROM team_memberships AS actor
       JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
       LEFT JOIN team_invitations AS invitation
         ON invitation.team_id = team.id
        AND invitation.accepted_at IS NULL AND invitation.cancelled_at IS NULL
        AND invitation.expires_at > now()
       LEFT JOIN users AS target
         ON target.id = invitation.target_user_id
       WHERE actor.team_id = $1 AND actor.user_id = $2 AND actor.revoked_at IS NULL
       ORDER BY invitation.created_at, invitation.id`,
      [teamID, actorUserID],
    );
    const actor = result.rows[0];
    if (!actor) throw new Error("team_not_found");
    requireTeamPermission(actor.actor_role, "invite_member");
    return result.rows.filter((row) => {
      if (!row.id) return false;
      try {
        requireInvitationPermission(actor.actor_role, row.role);
        return true;
      } catch {
        return false;
      }
    });
  }

  async listPendingTeamInvitations(actorUserID) {
    const result = await this.pool.query(
      `SELECT invitation.id, invitation.team_id, invitation.invitation_type,
         invitation.role, invitation.created_at, invitation.expires_at,
         target.username AS target_username, team.name AS team_name
       FROM team_invitations AS invitation
       JOIN teams AS team ON team.id = invitation.team_id AND team.archived_at IS NULL
       JOIN users AS target
         ON target.id = invitation.target_user_id AND target.disabled_at IS NULL
       WHERE invitation.invitation_type = 'username'
         AND invitation.target_user_id = $1
         AND invitation.accepted_at IS NULL AND invitation.cancelled_at IS NULL
         AND (invitation.wrapper_preprovision_required = false
           OR invitation.wrappers_ready_at IS NOT NULL)
         AND invitation.expires_at > now()
       ORDER BY invitation.created_at, invitation.id`,
      [actorUserID],
    );
    return result.rows;
  }

  async createTeamInvitation({
    actorUserID,
    teamID,
    invitationType,
    email,
    username,
    preprovisionWrappers = false,
    role,
    tokenHash,
    expiresAt,
    outboxEnvelope,
    linkSecretEnvelope,
    idempotencyKey,
  }) {
    return this.withTeamMutation(actorUserID, "team.invitation.create", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      if (!actor) throw new Error("team_not_found");
      requireInvitationPermission(actor.role, role);

      if (!["email", "username", "link"].includes(invitationType)) {
        throw new Error("invalid_team_invitation");
      }

      let targetUser = null;
      let reservedMembershipEpoch = null;
      if (invitationType === "username") {
        const targetResult = await client.query(
          `SELECT id, username FROM users
           WHERE username = $1 AND disabled_at IS NULL AND email_verified_at IS NOT NULL
           FOR UPDATE`,
          [username],
        );
        targetUser = targetResult.rows[0] ?? null;
        if (!targetUser) throw new Error("account_not_found");
        const priorMemberships = await client.query(
          `SELECT id, epoch, revoked_at FROM team_memberships
           WHERE team_id = $1 AND user_id = $2
           ORDER BY epoch DESC FOR UPDATE`,
          [teamID, targetUser.id],
        );
        if (priorMemberships.rows.some((row) => row.revoked_at === null)) {
          throw new Error("team_member_exists");
        }
        reservedMembershipEpoch = priorMemberships.rows.reduce(
          (maximum, row) => Math.max(maximum, Number(row.epoch)),
          0,
        ) + 1;
      }

      if (invitationType === "email") {
        const existingMember = await client.query(
          `SELECT membership.id FROM team_memberships AS membership
           JOIN users AS account ON account.id = membership.user_id
           WHERE membership.team_id = $1 AND membership.revoked_at IS NULL
             AND (($2::uuid IS NOT NULL AND account.id = $2)
               OR ($3::text IS NOT NULL AND account.email = $3))
           FOR UPDATE OF membership`,
          [teamID, targetUser?.id ?? null, email],
        );
        if (existingMember.rows[0]) throw new Error("team_member_exists");
      }

      if (invitationType === "email") {
        await client.query(
          `WITH cancelled AS (
             UPDATE team_invitations SET cancelled_at = now(), cancelled_by_user_id = $3
             WHERE team_id = $1 AND invitation_type = 'email' AND email = $2
               AND accepted_at IS NULL AND cancelled_at IS NULL
             RETURNING id
           )
           UPDATE team_outbox_jobs AS job SET delivered_at = now(), claimed_at = NULL, claim_owner = NULL
           FROM cancelled WHERE job.aggregate_id = cancelled.id AND job.delivered_at IS NULL`,
          [teamID, email, actorUserID],
        );
      } else if (invitationType === "username") {
        await client.query(
          `UPDATE team_invitations SET cancelled_at = now(), cancelled_by_user_id = $3
           WHERE team_id = $1 AND invitation_type = 'username' AND target_user_id = $2
             AND accepted_at IS NULL AND cancelled_at IS NULL`,
          [teamID, targetUser.id, actorUserID],
        );
      }
      const invitationResult = await client.query(
        `INSERT INTO team_invitations
          (team_id, invitation_type, email, target_user_id, role, token_hash,
           invited_by_user_id, expires_at, reserved_membership_id, reserved_membership_epoch)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8,
           CASE WHEN $2 = 'username' THEN gen_random_uuid() END, $9)
         RETURNING id, team_id, invitation_type, role, created_at, expires_at,
           reserved_membership_id, reserved_membership_epoch`,
        [teamID, invitationType, email, targetUser?.id ?? null, role, tokenHash,
          actorUserID, expiresAt, reservedMembershipEpoch],
      );
      const invitation = {
        ...invitationResult.rows[0],
        target_username: targetUser?.username ?? null,
        team_name: actor.team_name,
      };
      if (invitationType === "email") {
        await client.query(
          `INSERT INTO team_outbox_jobs
            (kind, aggregate_id, idempotency_key, payload_ciphertext, nonce, auth_tag)
           VALUES ('team_invitation_email', $1, $2, $3, $4, $5)`,
          [invitation.id, `team-invitation:${invitation.id}`, outboxEnvelope.ciphertext,
            outboxEnvelope.nonce, outboxEnvelope.authTag],
        );
      } else if (invitationType === "link") {
        await client.query(
          `INSERT INTO team_invitation_link_secrets
            (invitation_id, payload_ciphertext, nonce, auth_tag)
           VALUES ($1, $2, $3, $4)`,
          [invitation.id, linkSecretEnvelope.ciphertext,
            linkSecretEnvelope.nonce, linkSecretEnvelope.authTag],
        );
      }
      let preprovisioning = null;
      if (invitationType === "username" && preprovisionWrappers
        && actor.automatic_device_admission === true) {
        const devices = await client.query(
          `SELECT id AS device_id, public_key_algorithm, public_key
           FROM devices
           WHERE user_id = $1 AND revoked_at IS NULL
             AND public_key IS NOT NULL AND public_key_algorithm = 'p256-ecdh-v1'
           ORDER BY id FOR UPDATE`,
          [targetUser.id],
        );
        const vaults = await client.query(
          `SELECT id AS vault_id, key_generation, rotation_required
           FROM shared_vaults
           WHERE team_id = $1 AND archived_at IS NULL AND revision > 0
             AND format_state = 'V1_ACTIVE'
           ORDER BY id FOR UPDATE`,
          [teamID],
        );
        if (vaults.rows.some((vault) => vault.rotation_required === true)) {
          throw new Error("team_vault_rotation_required");
        }
        if (devices.rows.length * vaults.rows.length > 1_024) {
          throw new Error("invalid_team_vault_wrappers");
        }
        if (devices.rows.length > 0 && vaults.rows.length > 0) {
          for (const device of devices.rows) {
            await client.query(
              `INSERT INTO team_invitation_wrapper_devices (invitation_id, device_id)
               VALUES ($1, $2)`,
              [invitation.id, device.device_id],
            );
          }
          for (const vault of vaults.rows) {
            await client.query(
              `INSERT INTO team_invitation_wrapper_vaults
                (invitation_id, vault_id, key_generation)
               VALUES ($1, $2, $3)`,
              [invitation.id, vault.vault_id, vault.key_generation],
            );
          }
          await client.query(
            `UPDATE team_invitations SET wrapper_preprovision_required = true
             WHERE id = $1`,
            [invitation.id],
          );
          preprovisioning = {
            membershipID: invitation.reserved_membership_id,
            membershipEpoch: Number(invitation.reserved_membership_epoch),
            devices: devices.rows,
            vaults: vaults.rows,
          };
        }
      }
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.invitation_created",
        targetUserID: targetUser?.id ?? null,
        metadata: { role, invitationType },
      });
      return {
        invitation,
        linkSecretEnvelope: invitationType === "link" ? linkSecretEnvelope : null,
        preprovisioning,
      };
    });
  }

  async preprovisionTeamInvitationWrappers({
    actorUserID,
    actorDeviceID,
    teamID,
    invitationID,
    wrappers,
    idempotencyKey,
  }) {
    return this.withTeamMutation(
      actorUserID,
      "team.invitation.wrappers.preprovision",
      idempotencyKey,
      async (client) => {
        const actor = await lockTeamActor(client, teamID, actorUserID);
        if (!actor) throw new Error("team_not_found");
        requireTeamPermission(actor.role, "manage_vault_keys");
        const invitationResult = await client.query(
          `SELECT id, reserved_membership_id, reserved_membership_epoch
           FROM team_invitations
           WHERE id = $1 AND team_id = $2 AND invitation_type = 'username'
             AND wrapper_preprovision_required = true
             AND accepted_at IS NULL AND cancelled_at IS NULL AND expires_at > now()
           FOR UPDATE`,
          [invitationID, teamID],
        );
        const invitation = invitationResult.rows[0];
        if (!invitation) throw new Error("invalid_team_invitation");
        const expectedResult = await client.query(
          `SELECT invitation_vault.vault_id, invitation_vault.key_generation,
             invitation_device.device_id,
             vault.key_generation AS current_key_generation, vault.rotation_required,
             actor_wrapper.device_id IS NOT NULL AS actor_has_wrapper
           FROM team_invitation_wrapper_vaults AS invitation_vault
           JOIN team_invitation_wrapper_devices AS invitation_device
             ON invitation_device.invitation_id = invitation_vault.invitation_id
           JOIN shared_vaults AS vault
             ON vault.id = invitation_vault.vault_id AND vault.team_id = $2
              AND vault.archived_at IS NULL AND vault.format_state = 'V1_ACTIVE'
           JOIN team_memberships AS actor_membership
             ON actor_membership.team_id = $2 AND actor_membership.user_id = $3
              AND actor_membership.revoked_at IS NULL
           LEFT JOIN shared_vault_key_wrappers AS actor_wrapper
             ON actor_wrapper.vault_id = vault.id
              AND actor_wrapper.key_generation = vault.key_generation
              AND actor_wrapper.membership_id = actor_membership.id
              AND actor_wrapper.membership_epoch = actor_membership.epoch
              AND actor_wrapper.device_id = $4
           WHERE invitation_vault.invitation_id = $1
           ORDER BY invitation_vault.vault_id, invitation_device.device_id
           FOR UPDATE OF vault, actor_membership`,
          [invitationID, teamID, actorUserID, actorDeviceID],
        );
        if (expectedResult.rows.length === 0 || expectedResult.rows.length !== wrappers.length) {
          throw new Error("incomplete_team_vault_wrappers");
        }
        const supplied = new Map(wrappers.map((entry) => [
          `${entry.vaultID}:${entry.wrapper.deviceID}`,
          entry,
        ]));
        for (const row of expectedResult.rows) {
          if (row.actor_has_wrapper !== true
            || row.rotation_required === true
            || Number(row.current_key_generation) !== Number(row.key_generation)) {
            throw new Error("team_vault_key_unavailable");
          }
          const entry = supplied.get(`${row.vault_id}:${row.device_id}`);
          if (!entry || entry.keyGeneration !== Number(row.key_generation)
            || entry.wrapper.membershipID !== invitation.reserved_membership_id
            || entry.wrapper.membershipEpoch !== Number(invitation.reserved_membership_epoch)
            || entry.wrapper.deviceID !== row.device_id) {
            throw new Error("incomplete_team_vault_wrappers");
          }
          requireWrapperContextHashes(teamID, row.vault_id, entry.keyGeneration, [entry.wrapper]);
        }
        await client.query(
          "DELETE FROM team_invitation_vault_wrappers WHERE invitation_id = $1",
          [invitationID],
        );
        for (const entry of wrappers) {
          const wrapper = entry.wrapper;
          await client.query(
            `INSERT INTO team_invitation_vault_wrappers
              (invitation_id, vault_id, key_generation, membership_id, membership_epoch,
               device_id, wrapper_version, ephemeral_public_key, ciphertext, nonce,
               auth_tag, context_hash, created_by_device_id)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb,$9,$10,$11,$12,$13)`,
            [invitationID, entry.vaultID, entry.keyGeneration, wrapper.membershipID,
              wrapper.membershipEpoch, wrapper.deviceID, wrapper.wrapperVersion,
              JSON.stringify(wrapper.ephemeralPublicKey), wrapper.ciphertext, wrapper.nonce,
              wrapper.authTag, wrapper.contextHash, actorDeviceID],
          );
        }
        await client.query(
          "UPDATE team_invitations SET wrappers_ready_at = now() WHERE id = $1",
          [invitationID],
        );
        await writeTeamAudit(client, {
          teamID,
          actorUserID,
          action: "team.invitation_wrappers_preprovisioned",
          metadata: { invitationID, wrappers: wrappers.length },
        });
        return { ready: true, wrappers: wrappers.length };
      },
    );
  }

  async acceptTeamInvitation({
    actorUserID,
    actorDeviceID,
    actorEmail,
    invitationID,
    tokenHash,
    idempotencyKey,
  }) {
    return this.withTeamMutation(actorUserID, "team.invitation.accept", idempotencyKey, async (client,fenced,snapshot) => {
      const invitationResult = await client.query(
        `SELECT invitation.id, invitation.team_id, invitation.invitation_type, invitation.role,
           invitation.reserved_membership_id, invitation.reserved_membership_epoch,
           invitation.wrapper_preprovision_required, invitation.wrappers_ready_at,
           account.username, account.display_name
         FROM team_invitations AS invitation
         JOIN teams AS team ON team.id = invitation.team_id
         JOIN users AS account
           ON account.id = $4 AND account.disabled_at IS NULL
          AND account.email_verified_at IS NOT NULL
         WHERE (
             ($1::text IS NOT NULL AND invitation.token_hash = $1
               AND (invitation.invitation_type = 'link'
                 OR (invitation.invitation_type = 'email' AND invitation.email = $3)))
             OR ($2::uuid IS NOT NULL AND invitation.id = $2
               AND invitation.invitation_type = 'username'
               AND invitation.target_user_id = $4)
           )
           AND invitation.accepted_at IS NULL AND invitation.cancelled_at IS NULL
           AND invitation.expires_at > now() AND team.archived_at IS NULL
         FOR UPDATE OF invitation, team`,
        [tokenHash, invitationID, actorEmail, actorUserID],
      );
      const invitation = invitationResult.rows[0];
      if (!invitation) throw new Error("invalid_team_invitation");
      if (invitation.wrapper_preprovision_required === true && !invitation.wrappers_ready_at) {
        throw new Error("team_invitation_not_ready");
      }

      const deviceResult = await client.query(
        `SELECT id FROM devices
         WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
           AND public_key IS NOT NULL AND public_key_algorithm = 'p256-ecdh-v1'
         FOR UPDATE`,
        [actorDeviceID, actorUserID],
      );
      if (!deviceResult.rows[0]) throw new Error("device_approval_required");

      const priorResult = await client.query(
        `SELECT id, epoch, revoked_at FROM team_memberships
         WHERE team_id = $1 AND user_id = $2
         ORDER BY epoch DESC FOR UPDATE`,
        [invitation.team_id, actorUserID],
      );
      if (priorResult.rows.some((row) => row.revoked_at === null)) {
        throw new Error("invalid_team_invitation");
      }
      const nextEpoch = priorResult.rows.reduce((maximum, row) => Math.max(maximum, Number(row.epoch)), 0) + 1;
      if (invitation.invitation_type === "username"
        && (invitation.reserved_membership_id === null
          || Number(invitation.reserved_membership_epoch) !== nextEpoch)) {
        throw new Error("invalid_team_invitation");
      }
      const membershipResult = await client.query(
        `INSERT INTO team_memberships (id, team_id, user_id, role, epoch)
         VALUES (COALESCE($5, gen_random_uuid()), $1, $2, $3, $4)
         RETURNING id, team_id, user_id, role, epoch, joined_at`,
        [invitation.team_id, actorUserID, invitation.role, nextEpoch,
          invitation.invitation_type === "username" ? invitation.reserved_membership_id : null],
      );
      const membership = {
        ...membershipResult.rows[0],
        username: invitation.username,
        display_name: invitation.display_name,
      };
      await client.query(
        `INSERT INTO team_membership_device_admissions
          (membership_id, membership_epoch, device_id, invitation_id)
         VALUES ($1, $2, $3, $4)`,
        [membership.id, nextEpoch, actorDeviceID, invitation.id],
      );
      if (invitation.wrapper_preprovision_required === true) {
        const acceptingDeviceReady = await client.query(
          `SELECT count(*)::integer AS count
           FROM team_invitation_wrapper_vaults AS vault
           JOIN team_invitation_vault_wrappers AS wrapper
             ON wrapper.invitation_id = vault.invitation_id
              AND wrapper.vault_id = vault.vault_id
              AND wrapper.key_generation = vault.key_generation
              AND wrapper.device_id = $2
           JOIN shared_vaults AS current
             ON current.id = vault.vault_id AND current.key_generation = vault.key_generation
              AND current.archived_at IS NULL AND current.rotation_required = false
           WHERE vault.invitation_id = $1`,
          [invitation.id, actorDeviceID],
        );
        const vaultCount = await client.query(
          "SELECT count(*)::integer AS count FROM team_invitation_wrapper_vaults WHERE invitation_id = $1",
          [invitation.id],
        );
        if (Number(acceptingDeviceReady.rows[0]?.count) !== Number(vaultCount.rows[0]?.count)) {
          throw new Error("team_invitation_not_ready");
        }
        await client.query(
          `INSERT INTO team_membership_device_admissions
            (membership_id, membership_epoch, device_id, invitation_id)
           SELECT $2, $3, device_id, $1
           FROM team_invitation_wrapper_devices
           WHERE invitation_id = $1
           ON CONFLICT (membership_id, membership_epoch, device_id) DO NOTHING`,
          [invitation.id, membership.id, nextEpoch],
        );
        const newWrappers=await client.query(
          `INSERT INTO shared_vault_key_wrappers
            (vault_id, key_generation, membership_id, membership_epoch, device_id,
             wrapper_version, ephemeral_public_key, ciphertext, nonce, auth_tag,
             context_hash, created_by_device_id, created_at)
           SELECT staged.vault_id, staged.key_generation, $2, $3, staged.device_id,
             staged.wrapper_version, staged.ephemeral_public_key, staged.ciphertext,
             staged.nonce, staged.auth_tag, staged.context_hash,
             staged.created_by_device_id, staged.created_at
           FROM team_invitation_vault_wrappers AS staged
           JOIN shared_vaults AS vault ON vault.id = staged.vault_id
             AND vault.format_state = 'V1_ACTIVE'
           WHERE staged.invitation_id = $1 RETURNING vault_id`,
          [invitation.id, membership.id, nextEpoch],
        );
        await retainWrapperChanges(fenced,client,snapshot,invitation.team_id,newWrappers.rows.map(row=>row.vault_id));
        await client.query(
          "DELETE FROM team_invitation_vault_wrappers WHERE invitation_id = $1",
          [invitation.id],
        );
      }
      const accepted = await client.query(
        `UPDATE team_invitations SET accepted_at = now(), accepted_by_user_id = $2
         WHERE id = $1 AND accepted_at IS NULL AND cancelled_at IS NULL
         RETURNING id`,
        [invitation.id, actorUserID],
      );
      if (!accepted.rows[0]) throw new Error("invalid_team_invitation");
      await client.query(
        "DELETE FROM team_invitation_link_secrets WHERE invitation_id = $1",
        [invitation.id],
      );
      await writeTeamAudit(client, {
        teamID: invitation.team_id,
        actorUserID,
        action: "team.invitation_accepted",
        targetUserID: actorUserID,
        targetMembershipID: membership.id,
        metadata: {
          role: membership.role,
          epoch: nextEpoch,
          acceptingDeviceID: actorDeviceID,
          deviceAdmittedByInvitation: true,
        },
      });
      return { membership };
    });
  }

  async cancelTeamInvitation({ actorUserID, teamID, invitationID, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.invitation.cancel", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      if (!actor) throw new Error("team_not_found");
      const invitationResult = await client.query(
        `SELECT id, role FROM team_invitations
         WHERE id = $1 AND team_id = $2 AND accepted_at IS NULL AND cancelled_at IS NULL
         FOR UPDATE`,
        [invitationID, teamID],
      );
      const invitation = invitationResult.rows[0];
      if (!invitation) throw new Error("team_not_found");
      requireInvitationPermission(actor.role, invitation.role);
      await client.query(
        `UPDATE team_invitations SET cancelled_at = now(), cancelled_by_user_id = $3
         WHERE id = $1 AND team_id = $2 AND accepted_at IS NULL AND cancelled_at IS NULL`,
        [invitationID, teamID, actorUserID],
      );
      await client.query(
        `UPDATE team_outbox_jobs SET delivered_at = now(), claimed_at = NULL, claim_owner = NULL
         WHERE aggregate_id = $1 AND delivered_at IS NULL`,
        [invitationID],
      );
      await client.query(
        "DELETE FROM team_invitation_link_secrets WHERE invitation_id = $1",
        [invitationID],
      );
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.invitation_cancelled",
        metadata: { role: invitation.role },
      });
      return { cancelled: true };
    });
  }

  async updateTeamMembershipRole({ actorUserID, teamID, membershipID, role, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.membership.role", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      const target = await lockTeamMembership(client, teamID, membershipID);
      if (!actor || !target) throw new Error("team_not_found");
      requireMembershipChange(actor, target, role);
      if (target.role === "owner" && role !== "owner") await requireAnotherOwner(client, teamID, target.id);
      const updated = await client.query(
        `UPDATE team_memberships SET role = $3
         WHERE id = $1 AND team_id = $2 AND revoked_at IS NULL
         RETURNING id, team_id, user_id, role, epoch, joined_at`,
        [membershipID, teamID, role],
      );
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.membership_role_changed",
        targetUserID: target.user_id,
        targetMembershipID: target.id,
        metadata: { previousRole: target.role, role },
      });
      return { membership: updated.rows[0] };
    });
  }

  async revokeTeamMembership({ actorUserID, teamID, membershipID, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.membership.revoke", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      const target = await lockTeamMembership(client, teamID, membershipID);
      if (!actor || !target) throw new Error("team_not_found");
      requireMembershipChange(actor, target);
      if (target.role === "owner") await requireAnotherOwner(client, teamID, target.id);
      const revoked = await client.query(
        `UPDATE team_memberships SET revoked_at = now(), revoked_by_user_id = $3
         WHERE id = $1 AND team_id = $2 AND revoked_at IS NULL
         RETURNING id, user_id, role, epoch, revoked_at`,
        [membershipID, teamID, actorUserID],
      );
      if (!revoked.rows[0]) throw new Error("team_not_found");
      const affectedVaults = await client.query(
        `WITH affected AS (
           UPDATE shared_vaults SET rotation_required = true, updated_at = now()
           WHERE team_id = $1 AND archived_at IS NULL
           RETURNING id, key_generation
         )
         INSERT INTO shared_vault_rotation_tasks
           (vault_id, from_generation, removed_membership_id)
         SELECT id, key_generation, $2 FROM affected
         ON CONFLICT (vault_id, from_generation, removed_membership_id) DO NOTHING
         RETURNING vault_id AS id`,
        [teamID, target.id],
      );
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.membership_revoked",
        targetUserID: target.user_id,
        targetMembershipID: target.id,
        metadata: { role: target.role, epoch: Number(target.epoch), affectedVaults: affectedVaults.rowCount },
      });
      return { revoked: true, rotationRequiredVaults: affectedVaults.rowCount };
    });
  }

  async listSharedVaults(teamID, actorUserID) {
    const result = await this.pool.query(
      `SELECT vault.id, vault.team_id, vault.name, vault.revision, vault.key_generation,
         vault.rotation_required, vault.created_at, vault.updated_at
       FROM team_memberships AS actor
       JOIN teams AS team ON team.id = actor.team_id AND team.archived_at IS NULL
       JOIN shared_vaults AS vault ON vault.team_id = team.id AND vault.archived_at IS NULL
         AND vault.format_state = 'V1_ACTIVE'
       WHERE actor.team_id = $1 AND actor.user_id = $2 AND actor.revoked_at IS NULL
       ORDER BY lower(vault.name), vault.id`,
      [teamID, actorUserID],
    );
    const access = await this.pool.query(
      `SELECT 1 FROM team_memberships AS membership
       JOIN teams AS team ON team.id = membership.team_id
       WHERE membership.team_id = $1 AND membership.user_id = $2
         AND membership.revoked_at IS NULL AND team.archived_at IS NULL`,
      [teamID, actorUserID],
    );
    if (!access.rows[0]) throw new Error("team_not_found");
    return result.rows;
  }

  async createSharedVault({ actorUserID, teamID, name, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.vault.create", idempotencyKey, async (client, fenced) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      if (!actor) throw new Error("team_not_found");
      requireTeamPermission(actor.role, "create_vault");
      let vault;
      try {
        const result = await client.query(
          `INSERT INTO shared_vaults (team_id, name, created_by_user_id)
           VALUES ($1, $2, $3)
           RETURNING id, team_id, name, revision, key_generation, rotation_required, created_at, updated_at`,
          [teamID, name, actorUserID],
        );
        vault = result.rows[0];
      } catch (error) {
        if (error?.code === "23505") throw new Error("shared_vault_exists");
        throw error;
      }
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.vault_created",
        targetVaultID: vault.id,
      });
      await retainEmptyVaultCreation(fenced,client,'TEAM',teamID,vault.id);
      return { vault };
    });
  }

  async renameSharedVault({ actorUserID, teamID, vaultID, name, idempotencyKey }) {
    return this.withTeamMutation(actorUserID, "team.vault.rename", idempotencyKey, async (client) => {
      const actor = await lockTeamActor(client, teamID, actorUserID);
      if (!actor) throw new Error("team_not_found");
      requireTeamPermission(actor.role, "rename_vault");
      let vault;
      try {
        const result = await client.query(
          `UPDATE shared_vaults SET name = $3, updated_at = now()
           WHERE id = $1 AND team_id = $2 AND archived_at IS NULL
             AND format_state = 'V1_ACTIVE'
           RETURNING id, team_id, name, revision, key_generation, rotation_required,
             created_at, updated_at`,
          [vaultID, teamID, name],
        );
        vault = result.rows[0];
      } catch (error) {
        if (error?.code === "23505") throw new Error("shared_vault_exists");
        throw error;
      }
      if (!vault) throw new Error("team_not_found");
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.vault_renamed",
        targetVaultID: vaultID,
        metadata: { name },
      });
      return { vault };
    });
  }

  async listTeamKeyDevices(teamID, vaultID, actorUserID, actorDeviceID) {
    const access = await this.pool.query(
      `SELECT membership.role,
         (device.key_approved_at IS NOT NULL OR actor_admission.device_id IS NOT NULL)
           AS actor_key_authorized,
         actor_wrapper.device_id IS NOT NULL AS actor_has_wrapper
       FROM team_memberships AS membership
       JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
       JOIN shared_vaults AS vault ON vault.team_id = team.id AND vault.archived_at IS NULL
         AND vault.format_state = 'V1_ACTIVE'
       JOIN devices AS device ON device.id = $4 AND device.user_id = membership.user_id
         AND device.revoked_at IS NULL
         AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
       LEFT JOIN team_membership_device_admissions AS actor_admission
         ON actor_admission.membership_id = membership.id
        AND actor_admission.membership_epoch = membership.epoch
        AND actor_admission.device_id = device.id
       LEFT JOIN shared_vault_key_wrappers AS actor_wrapper
         ON actor_wrapper.vault_id = vault.id
        AND actor_wrapper.key_generation = vault.key_generation
        AND actor_wrapper.membership_id = membership.id
        AND actor_wrapper.membership_epoch = membership.epoch
        AND actor_wrapper.device_id = device.id
       WHERE membership.team_id = $1 AND vault.id = $2 AND membership.user_id = $3
         AND membership.revoked_at IS NULL`,
      [teamID, vaultID, actorUserID, actorDeviceID],
    );
    if (!access.rows[0]) {
      await this.requireLegacyPublication(teamID, vaultID, actorUserID);
      throw new Error("team_not_found");
    }
    if (!access.rows[0].actor_key_authorized) throw new Error("device_approval_required");
    if (!access.rows[0].actor_has_wrapper) {
      try {
        requireTeamPermission(access.rows[0].role, "manage_vault_keys");
      } catch {
        throw new Error("team_vault_key_unavailable");
      }
    }
    const result = await this.pool.query(
      `SELECT membership.id AS membership_id, membership.epoch AS membership_epoch,
         device.id AS device_id, device.public_key_algorithm, device.public_key,
         wrapper.device_id IS NOT NULL AS has_wrapper
       FROM team_memberships AS membership
       JOIN devices AS device ON device.user_id = membership.user_id
       LEFT JOIN team_membership_device_admissions AS admission
         ON admission.membership_id = membership.id
        AND admission.membership_epoch = membership.epoch
        AND admission.device_id = device.id
       JOIN shared_vaults AS vault ON vault.id = $2 AND vault.team_id = membership.team_id
         AND vault.archived_at IS NULL AND vault.format_state = 'V1_ACTIVE'
       LEFT JOIN shared_vault_key_wrappers AS wrapper
         ON wrapper.vault_id = vault.id AND wrapper.key_generation = vault.key_generation
         AND wrapper.membership_id = membership.id AND wrapper.membership_epoch = membership.epoch
         AND wrapper.device_id = device.id
       WHERE membership.team_id = $1 AND membership.revoked_at IS NULL
         AND device.revoked_at IS NULL
         AND (device.key_approved_at IS NOT NULL OR admission.device_id IS NOT NULL)
         AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
       ORDER BY membership.id, device.id`,
      [teamID, vaultID],
    );
    return result.rows;
  }

  async requireLegacyPublication(teamID, vaultID, actorUserID, client = this.pool) {
    const result = await client.query(`SELECT v.active_publication_attempt_id FROM shared_vaults v
      JOIN teams t ON t.id=v.team_id AND t.archived_at IS NULL
      JOIN team_memberships m ON m.team_id=t.id AND m.user_id=$3 AND m.revoked_at IS NULL
      JOIN users u ON u.id=m.user_id AND u.disabled_at IS NULL
      WHERE v.team_id=$1 AND v.id=$2 AND v.archived_at IS NULL
        AND v.active_publication_attempt_id IS NOT NULL`, [teamID,vaultID,actorUserID]);
    if (result.rows.some(row => row.active_publication_attempt_id != null)) throw new Error("vault_upgrade_required");
  }

  async getSharedVault(teamID, vaultID, actorUserID, actorDeviceID) {
    const result = await this.pool.query(
      `SELECT vault.id, vault.team_id, vault.name, vault.revision, vault.key_generation,
         vault.rotation_required, vault.envelope_version, vault.ciphertext, vault.nonce,
         vault.auth_tag, vault.content_hash, vault.created_at, vault.updated_at,
         membership.id AS membership_id, membership.epoch AS membership_epoch,
         device.id AS device_id,
         (device.key_approved_at IS NOT NULL OR actor_admission.device_id IS NOT NULL)
           AS device_key_authorized,
         wrapper.wrapper_version, wrapper.ephemeral_public_key,
         wrapper.ciphertext AS wrapper_ciphertext, wrapper.nonce AS wrapper_nonce,
         wrapper.auth_tag AS wrapper_auth_tag, wrapper.context_hash
       FROM team_memberships AS membership
       JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
       JOIN shared_vaults AS vault ON vault.team_id = team.id AND vault.archived_at IS NULL
         AND vault.format_state = 'V1_ACTIVE'
       JOIN devices AS device ON device.id = $4 AND device.user_id = membership.user_id
         AND device.revoked_at IS NULL
         AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
       LEFT JOIN team_membership_device_admissions AS actor_admission
         ON actor_admission.membership_id = membership.id
        AND actor_admission.membership_epoch = membership.epoch
        AND actor_admission.device_id = device.id
       LEFT JOIN shared_vault_key_wrappers AS wrapper
         ON wrapper.vault_id = vault.id AND wrapper.key_generation = vault.key_generation
         AND wrapper.membership_id = membership.id AND wrapper.membership_epoch = membership.epoch
         AND wrapper.device_id = device.id
       WHERE membership.team_id = $1 AND vault.id = $2 AND membership.user_id = $3
         AND membership.revoked_at IS NULL`,
      [teamID, vaultID, actorUserID, actorDeviceID],
    );
    const row = result.rows[0];
    if (!row) { await this.requireLegacyPublication(teamID, vaultID, actorUserID); throw new Error("team_not_found"); }
    if (!row.device_key_authorized) throw new Error("device_approval_required");
    return row;
  }

  async putSharedVault({
    actorUserID,
    actorDeviceID,
    teamID,
    vaultID,
    envelope,
    idempotencyKey,
  }) {
    return this.withTeamMutation(actorUserID, "team.vault.put", idempotencyKey, async (client, fenced) => {
      if(!fenced)await this.writerFence(client, this.v1Fence);
      const context = await lockSharedVaultActor(client, teamID, vaultID, actorUserID, actorDeviceID);
      if (!context) { await this.requireLegacyPublication(teamID, vaultID, actorUserID, client); throw new Error("team_not_found"); }
      if (!context.device_key_authorized) throw new Error("device_approval_required");
      requireTeamPermission(context.role, "write_vault");
      const currentRevision = Number(context.revision);
      const currentGeneration = Number(context.key_generation);
      if (currentRevision !== envelope.baseRevision) {
        return { conflict: true, revision: currentRevision, keyGeneration: currentGeneration };
      }

      const initializing = currentRevision === 0;
      const rotating = context.rotation_required === true;
      if (initializing || rotating) requireTeamPermission(context.role, "manage_vault_keys");
      if (rotating && envelope.keyGeneration !== currentGeneration + 1) {
        throw new Error("invalid_key_generation");
      }
      if (!rotating && envelope.keyGeneration !== currentGeneration) {
        throw new Error("invalid_key_generation");
      }
      if ((initializing || rotating) !== (envelope.wrappers !== null)) {
        throw new Error(initializing || rotating ? "incomplete_team_vault_wrappers" : "unexpected_team_vault_wrappers");
      }
      if (!initializing && !rotating) {
        const actorWrapper = await client.query(
          `SELECT 1 FROM shared_vault_key_wrappers
           WHERE vault_id = $1 AND key_generation = $2 AND membership_id = $3
             AND membership_epoch = $4 AND device_id = $5`,
          [vaultID, currentGeneration, context.membership_id, context.epoch, actorDeviceID],
        );
        if (!actorWrapper.rows[0]) throw new Error("team_vault_key_unavailable");
      }

      const nextGeneration = envelope.keyGeneration;
      if (envelope.wrappers) {
        const eligible = await lockEligibleTeamDevices(client, teamID);
        requireCompleteWrapperSet(eligible, envelope.wrappers);
        requireWrapperContextHashes(teamID, vaultID, nextGeneration, envelope.wrappers);
        await insertSharedVaultWrappers(
          client,
          vaultID,
          nextGeneration,
          actorDeviceID,
          envelope.wrappers,
        );
      }

      const revision = currentRevision + 1;
      await client.query(
        `INSERT INTO shared_vault_revisions
          (vault_id, revision, key_generation, envelope_version, ciphertext, nonce,
           auth_tag, content_hash, updated_by_device_id)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
        [vaultID, revision, nextGeneration, envelope.envelopeVersion, envelope.ciphertext,
          envelope.nonce, envelope.authTag, envelope.contentHash, actorDeviceID],
      );
      await client.query(
        `UPDATE shared_vaults SET revision = $2, key_generation = $3, envelope_version = $4,
           ciphertext = $5, nonce = $6, auth_tag = $7, content_hash = $8,
           updated_by_device_id = $9, rotation_required = false, updated_at = now()
         WHERE id = $1`,
        [vaultID, revision, nextGeneration, envelope.envelopeVersion, envelope.ciphertext,
          envelope.nonce, envelope.authTag, envelope.contentHash, actorDeviceID],
      );
      if (rotating) {
        await client.query(
          `UPDATE shared_vault_rotation_tasks SET status = 'completed', completed_at = now()
           WHERE vault_id = $1 AND from_generation = $2 AND status = 'pending'`,
          [vaultID, currentGeneration],
        );
      }
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: rotating ? "team.vault_rotated" : "team.vault_revision_created",
        targetVaultID: vaultID,
        metadata: { revision, keyGeneration: nextGeneration },
      });
      if(fenced){
        const committed=(await readV1VaultState((sql,values)=>client.query(sql,values))).find(row=>row.vaultKind==='TEAM'&&row.vaultID===vaultID);
        if(!committed)throw Error('deployment_v1_data_mismatch');
        await fenced.beforeCommit({kind:'V1',operationID:randomUUID(),vaultKind:'TEAM',ownerID:teamID,vaultID,
          baseRevision:currentRevision,revision,ciphertextHash:v1CiphertextHash(envelope.ciphertext),envelopeHash:committed.envelopeHash});
      }
      return { conflict: false, revision, keyGeneration: nextGeneration, rotationCompleted: rotating };
    });
  }

  async grantSharedVaultWrapper({
    actorUserID,
    actorDeviceID,
    teamID,
    vaultID,
    wrapper,
    keyGeneration,
    idempotencyKey,
  }) {
    return this.withTeamMutation(actorUserID, "team.vault.wrapper.grant", idempotencyKey, async (client,fenced,snapshot) => {
      const context = await lockSharedVaultActor(client, teamID, vaultID, actorUserID, actorDeviceID);
      if (!context) { await this.requireLegacyPublication(teamID, vaultID, actorUserID, client); throw new Error("team_not_found"); }
      if (!context.device_key_authorized) throw new Error("device_approval_required");
      if (!Number.isSafeInteger(keyGeneration) || keyGeneration !== Number(context.key_generation)
        || Number(context.revision) === 0 || context.rotation_required === true) {
        throw new Error("invalid_key_generation");
      }
      const actorWrapper = await client.query(
        `SELECT 1 FROM shared_vault_key_wrappers
         WHERE vault_id = $1 AND key_generation = $2 AND membership_id = $3
           AND membership_epoch = $4 AND device_id = $5
         FOR UPDATE`,
        [vaultID, keyGeneration, context.membership_id, context.epoch, actorDeviceID],
      );
      if (!actorWrapper.rows[0]) throw new Error("team_vault_key_unavailable");
      const eligible = await lockEligibleTeamDevices(client, teamID);
      const target = eligible.find((row) => row.device_id === wrapper.deviceID);
      if (!target || target.membership_id !== wrapper.membershipID
        || Number(target.membership_epoch) !== wrapper.membershipEpoch) {
        throw new Error("team_not_found");
      }
      requireWrapperContextHashes(teamID, vaultID, keyGeneration, [wrapper]);
      const inserted = await insertSharedVaultWrapperIdempotently(
        client,
        vaultID,
        keyGeneration,
        actorDeviceID,
        wrapper,
      );
      if (!inserted) {
        return { granted: true, keyGeneration, deviceID: wrapper.deviceID };
      }
      await retainWrapperChanges(fenced,client,snapshot,teamID,[vaultID]);
      await writeTeamAudit(client, {
        teamID,
        actorUserID,
        action: "team.vault_wrapper_granted",
        targetMembershipID: wrapper.membershipID,
        targetVaultID: vaultID,
        metadata: { deviceID: wrapper.deviceID, keyGeneration },
      });
      return { granted: true, keyGeneration, deviceID: wrapper.deviceID };
    });
  }

  async claimTeamInvitationOutbox(claimOwner) {
    const result = await this.pool.query(
      `WITH candidate AS (
         SELECT id FROM team_outbox_jobs
         WHERE delivered_at IS NULL AND attempts < 25 AND available_at <= now()
           AND (claimed_at IS NULL OR claimed_at < now() - interval '5 minutes')
         ORDER BY available_at, created_at
         LIMIT 1 FOR UPDATE SKIP LOCKED
       )
       UPDATE team_outbox_jobs AS job SET
         claimed_at = now(), claim_owner = $1, attempts = attempts + 1
       FROM candidate WHERE job.id = candidate.id
       RETURNING job.*`,
      [claimOwner],
    );
    return result.rows[0] ?? null;
  }

  async completeTeamInvitationOutbox(jobID, claimOwner) {
    const result = await this.pool.query(
      `UPDATE team_outbox_jobs SET delivered_at = now(), claimed_at = NULL, claim_owner = NULL
       WHERE id = $1 AND claim_owner = $2 AND delivered_at IS NULL RETURNING id`,
      [jobID, claimOwner],
    );
    return result.rowCount === 1;
  }

  async retryTeamInvitationOutbox(jobID, claimOwner, retrySeconds) {
    const result = await this.pool.query(
      `UPDATE team_outbox_jobs SET claimed_at = NULL, claim_owner = NULL,
         available_at = now() + $3 * interval '1 second'
       WHERE id = $1 AND claim_owner = $2 AND delivered_at IS NULL RETURNING id`,
      [jobID, claimOwner, retrySeconds],
    );
    return result.rowCount === 1;
  }

  async withTeamMutation(actorUserID, operation, idempotencyKey, mutation) {
    const retainVaultOutcome = ['team.vault.put','team.vault.create','team.vault.wrapper.grant','team.invitation.accept'].includes(operation);
    const client = await this.pool.connect();
    const transaction = this.teamAuthorizationTransaction(client, retainVaultOutcome);
    const fenced = transaction.publication;
    try {
      await transaction.begin();
      let snapshot=null;
      if(fenced){
        await this.writerFence(client, this.v1Fence);
        snapshot=await this.v1Fence.snapshot();
        if(snapshot.writerFloor!==1)throw Error('deployment_v1_history_unavailable');
        await assertV1DataFloor((sql,values)=>client.query(sql,values),snapshot);
      }
      const reservation = await client.query(
        `INSERT INTO team_mutation_receipts (actor_user_id, operation, idempotency_key, response)
         VALUES ($1, $2, $3, '{}'::jsonb)
         ON CONFLICT (actor_user_id, operation, idempotency_key) DO NOTHING
         RETURNING actor_user_id`,
        [actorUserID, operation, idempotencyKey],
      );
      if (!reservation.rows[0]) {
        const replay = await client.query(
          `SELECT response FROM team_mutation_receipts
           WHERE actor_user_id = $1 AND operation = $2 AND idempotency_key = $3`,
          [actorUserID, operation, idempotencyKey],
        );
        await transaction.commit();
        return replay.rows[0]?.response ?? {};
      }
      const response = await mutation(client,fenced,snapshot);
      await client.query(
        `UPDATE team_mutation_receipts SET response = $4::jsonb
         WHERE actor_user_id = $1 AND operation = $2 AND idempotency_key = $3`,
        [actorUserID, operation, idempotencyKey, JSON.stringify(response)],
      );
      await transaction.commit();
      return response;
    } catch (error) {
      try { await transaction.rollback(); } catch {}
      throw error;
    } finally {
      await transaction.release();
    }
  }
}

async function lockTeamActor(client, teamID, actorUserID) {
  const result = await client.query(
    `SELECT membership.id, membership.user_id, membership.role, membership.epoch,
       team.name AS team_name, team.automatic_device_admission
     FROM team_memberships AS membership
     JOIN teams AS team ON team.id = membership.team_id
     WHERE membership.team_id = $1 AND membership.user_id = $2
       AND membership.revoked_at IS NULL AND team.archived_at IS NULL
     FOR UPDATE OF membership, team`,
    [teamID, actorUserID],
  );
  return result.rows[0] ?? null;
}

async function lockTeamMembership(client, teamID, membershipID) {
  const result = await client.query(
    `SELECT id, user_id, role, epoch FROM team_memberships
     WHERE team_id = $1 AND id = $2 AND revoked_at IS NULL FOR UPDATE`,
    [teamID, membershipID],
  );
  return result.rows[0] ?? null;
}

async function lockSharedVaultActor(client, teamID, vaultID, actorUserID, actorDeviceID) {
  const result = await client.query(
    `SELECT membership.id AS membership_id, membership.role, membership.epoch,
       (device.key_approved_at IS NOT NULL OR actor_admission.device_id IS NOT NULL)
         AS device_key_authorized,
       vault.revision, vault.key_generation, vault.rotation_required
     FROM team_memberships AS membership
     JOIN teams AS team ON team.id = membership.team_id AND team.archived_at IS NULL
     JOIN shared_vaults AS vault ON vault.team_id = team.id AND vault.archived_at IS NULL
       AND vault.format_state = 'V1_ACTIVE'
     JOIN devices AS device ON device.id = $4 AND device.user_id = membership.user_id
       AND device.revoked_at IS NULL
       AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
     LEFT JOIN team_membership_device_admissions AS actor_admission
       ON actor_admission.membership_id = membership.id
      AND actor_admission.membership_epoch = membership.epoch
      AND actor_admission.device_id = device.id
     WHERE membership.team_id = $1 AND vault.id = $2 AND membership.user_id = $3
       AND membership.revoked_at IS NULL
     FOR UPDATE OF membership, team, vault, device`,
    [teamID, vaultID, actorUserID, actorDeviceID],
  );
  return result.rows[0] ?? null;
}

async function lockEligibleTeamDevices(client, teamID) {
  const result = await client.query(
    `SELECT membership.id AS membership_id, membership.epoch AS membership_epoch,
       device.id AS device_id
     FROM team_memberships AS membership
     JOIN devices AS device ON device.user_id = membership.user_id
     LEFT JOIN team_membership_device_admissions AS admission
       ON admission.membership_id = membership.id
      AND admission.membership_epoch = membership.epoch
      AND admission.device_id = device.id
     WHERE membership.team_id = $1 AND membership.revoked_at IS NULL
       AND device.revoked_at IS NULL
       AND (device.key_approved_at IS NOT NULL OR admission.device_id IS NOT NULL)
       AND device.public_key IS NOT NULL AND device.public_key_algorithm = 'p256-ecdh-v1'
     ORDER BY membership.id, device.id
     FOR UPDATE OF membership, device`,
    [teamID],
  );
  return result.rows;
}

function requireCompleteWrapperSet(eligible, wrappers) {
  if (eligible.length === 0 || wrappers.length !== eligible.length) {
    throw new Error("incomplete_team_vault_wrappers");
  }
  const byDevice = new Map(wrappers.map((wrapper) => [wrapper.deviceID, wrapper]));
  for (const row of eligible) {
    const wrapper = byDevice.get(row.device_id);
    if (!wrapper || wrapper.membershipID !== row.membership_id
      || wrapper.membershipEpoch !== Number(row.membership_epoch)) {
      throw new Error("incomplete_team_vault_wrappers");
    }
  }
}

function requireWrapperContextHashes(teamID, vaultID, keyGeneration, wrappers) {
  for (const wrapper of wrappers) {
    const expected = teamVaultWrapperContextHash({
      teamID,
      vaultID,
      keyGeneration,
      membershipID: wrapper.membershipID,
      membershipEpoch: wrapper.membershipEpoch,
      deviceID: wrapper.deviceID,
    });
    if (wrapper.contextHash !== expected) throw new Error("invalid_team_vault_wrapper_context");
  }
}

async function insertSharedVaultWrapperIdempotently(
  client,
  vaultID,
  keyGeneration,
  actorDeviceID,
  wrapper,
) {
  const result = await client.query(
    `INSERT INTO shared_vault_key_wrappers
      (vault_id, key_generation, membership_id, membership_epoch, device_id,
       wrapper_version, ephemeral_public_key, ciphertext, nonce, auth_tag,
       context_hash, created_by_device_id)
     VALUES ($1,$2,$3,$4,$5,$6,$7::jsonb,$8,$9,$10,$11,$12)
     ON CONFLICT (vault_id, key_generation, device_id) DO NOTHING
     RETURNING device_id`,
    [vaultID, keyGeneration, wrapper.membershipID, wrapper.membershipEpoch,
      wrapper.deviceID, wrapper.wrapperVersion, JSON.stringify(wrapper.ephemeralPublicKey),
      wrapper.ciphertext, wrapper.nonce, wrapper.authTag, wrapper.contextHash, actorDeviceID],
  );
  return Boolean(result.rows[0]);
}

async function insertSharedVaultWrappers(client, vaultID, keyGeneration, actorDeviceID, wrappers) {
  for (const wrapper of wrappers) {
    await client.query(
      `INSERT INTO shared_vault_key_wrappers
        (vault_id, key_generation, membership_id, membership_epoch, device_id,
         wrapper_version, ephemeral_public_key, ciphertext, nonce, auth_tag,
         context_hash, created_by_device_id)
       VALUES ($1,$2,$3,$4,$5,$6,$7::jsonb,$8,$9,$10,$11,$12)`,
      [vaultID, keyGeneration, wrapper.membershipID, wrapper.membershipEpoch,
        wrapper.deviceID, wrapper.wrapperVersion, JSON.stringify(wrapper.ephemeralPublicKey),
        wrapper.ciphertext, wrapper.nonce, wrapper.authTag, wrapper.contextHash, actorDeviceID],
    );
  }
}

async function requireAnotherOwner(client, teamID, excludedMembershipID) {
  const result = await client.query(
    `SELECT id FROM team_memberships
     WHERE team_id = $1 AND role = 'owner' AND revoked_at IS NULL AND id <> $2
     ORDER BY id FOR UPDATE`,
    [teamID, excludedMembershipID],
  );
  if (!result.rows[0]) throw new Error("team_last_owner");
}

async function writeTeamAudit(client, {
  teamID,
  actorUserID,
  action,
  targetUserID = null,
  targetMembershipID = null,
  targetVaultID = null,
  metadata = {},
}) {
  await client.query(
    `INSERT INTO team_audit_events
      (team_id, actor_user_id, action, target_user_id, target_membership_id, target_vault_id, metadata)
     VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb)`,
    [teamID, actorUserID, action, targetUserID, targetMembershipID, targetVaultID, JSON.stringify(metadata)],
  );
}
