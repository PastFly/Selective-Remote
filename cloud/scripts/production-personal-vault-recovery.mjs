import { resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import pg from 'pg';
import { loadConfig } from '../src/config.mjs';
import { createConfiguredMigrationFence } from '../src/configured-migration-fence.mjs';
import { currentCapabilities, verifyDeploymentCompatibility } from '../src/deployment-compatibility.mjs';
import { reduceFenceEvents } from '../src/migration-fence-journal.mjs';
import { readActivePublications, readMigrationSchemaVersion } from '../src/migration-compatibility.mjs';
import { PublicationFenceCoordinator, readCommittedV1Outcome } from '../src/publication-fence-coordinator.mjs';
import { isUUID } from '../src/security.mjs';
import { holdV1CommitReadback, requireIndependentV1Anchor } from '../src/v1-commit-fence.mjs';
import { assertV1DataFloor } from '../src/v1-data-fence.mjs';
import { assertV1TeamAuthorization, holdV1TeamAuthorizationReadback, lockV1TeamAuthorizationWriter,
  teamAuthorizationSchemaFloor } from '../src/v1-team-authorization.mjs';

async function requireDurableReadback(query) {
  const { rows: [primary] } = await query(`SELECT NOT pg_catalog.pg_is_in_recovery()
    AND pg_catalog.current_setting('fsync') = 'on' AND pg_catalog.current_setting('full_page_writes') = 'on'
    AND 2 = (SELECT count(*) FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='public' AND c.relname IN ('personal_vaults','vault_revisions')
        AND c.relkind='r' AND c.relpersistence='p') AS durable`);
  if (primary?.durable !== true) throw Error('personal_recovery_primary_not_durable');

  // Readback can see a commit with synchronous_commit=off before WAL is
  // flushed. Wait for a fixed WAL position sampled after exact readback.
  const { rows: [barrier] } = await query('SELECT pg_catalog.pg_current_wal_insert_lsn() AS lsn');
  if (typeof barrier?.lsn !== 'string' || !/^[a-f\d]+\/[a-f\d]+$/i.test(barrier.lsn)) {
    throw Error('personal_recovery_wal_unflushed');
  }
  const deadline = performance.now() + 5000;
  do {
    const { rows: [wal] } = await query('SELECT pg_catalog.pg_current_wal_flush_lsn() >= $1::pg_lsn AS flushed', [barrier.lsn]);
    if (wal?.flushed === true) return;
    await delay(50);
  } while (performance.now() < deadline);
  throw Error('personal_recovery_wal_unflushed');
}

export async function recoverStandingPersonalWrite({ pool, fence, intentID }) {
  if (typeof intentID !== 'string' || !isUUID(intentID) || intentID !== intentID.toLowerCase()) {
    throw Error('invalid_personal_recovery_arguments');
  }
  requireIndependentV1Anchor(fence);
  const client = await pool.connect();
  const query = (text, values) => client.query(text, values);
  const verify = () => verifyDeploymentCompatibility({ query, fence, candidate: currentCapabilities, productionTeamEnabled: true });
  let unlock, beginDispatched = false, releaseError;
  try {
    unlock = await lockV1TeamAuthorizationWriter(client);
    beginDispatched = true;
    await query('BEGIN');
    await holdV1TeamAuthorizationReadback(query);
    await holdV1CommitReadback(query);

    // readRecords checks the same retained history against the independent anchor.
    const records = await fence.readRecords();
    const recorded = records.find(event => event.type === 'V1_PENDING_INTENT' && event.intentID === intentID);
    if (recorded?.vaultKind !== 'PERSONAL' || !recorded.admissionID || recorded.baseRevision < 0) {
      throw Error('personal_recovery_scope_unavailable');
    }
    const state = reduceFenceEvents(records);
    const terminal = state.v1Outcomes?.find(outcome => outcome.intentID === intentID);
    if (terminal) {
      if (terminal.type !== 'V1_CONFIRMED_COMMIT') throw Error('personal_recovery_scope_unavailable');
      await verify();
      return { status: 'confirmed', intentID };
    }
    const [pending] = state.v1Pending ?? [];
    if (state.pending.length || state.v1TeamAuthorization?.pending || state.v1Pending?.length !== 1
        || pending?.intentID !== intentID || state.productionPersonalAdmission?.admissionID !== recorded.admissionID) {
      throw Error('personal_recovery_scope_unavailable');
    }

    const schemaVersion = await readMigrationSchemaVersion(query);
    if (schemaVersion !== teamAuthorizationSchemaFloor || state.schemaFloor !== schemaVersion) throw Error('deployment_schema_floor');
    if ((await readActivePublications(query, schemaVersion)).length) throw Error('deployment_fence_mismatch');
    if (!await readCommittedV1Outcome({ query, intent: pending })) throw Error('deployment_fence_pending');

    // Check the complete database against the outcome before appending it. A
    // matching Vault in a different or partially restored database is insufficient.
    const projected = reduceFenceEvents([...records,
      { version: 2, type: 'V1_CONFIRMED_COMMIT', intentID, intentDigest: pending.intentDigest }]);
    await assertV1DataFloor(query, projected);
    await assertV1TeamAuthorization(query, projected.v1TeamAuthorization);
    await requireDurableReadback(query);
    const result = await new PublicationFenceCoordinator({ fence }).reconcile({
      intentID,
      readCommittedOutcome: intent => {
        if (intent.intentDigest !== pending.intentDigest) throw Error('deployment_fence_mismatch');
        return readCommittedV1Outcome({ query, intent });
      },
    });
    if (result.status !== 'confirmed') throw Error('deployment_fence_pending');
    await verify();
    return result;
  } catch (error) {
    if (!unlock) releaseError = error;
    throw error;
  } finally {
    try {
      if (beginDispatched) await query('ROLLBACK');
      await unlock?.();
    } catch (error) { releaseError = error; }
    client.release(releaseError);
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  let pool, configured;
  try {
    const [, , intentID, ...rest] = process.argv;
    if (rest.length || !intentID) throw Error('invalid_personal_recovery_arguments');
    const config = loadConfig();
    if (!config.productionTeamEnabled || config.deployment.fencePath !== '/publication-fence/journal'
        || !config.deployment.anchor || currentCapabilities.v1ProductionPersonalAdmissionVersion !== 1) {
      throw Error('personal_recovery_environment_unavailable');
    }
    configured = createConfiguredMigrationFence(config.deployment);
    pool = new pg.Pool({ connectionString: config.databaseURL, max: 1, connectionTimeoutMillis: 5000, query_timeout: 10000 });
    const result = await recoverStandingPersonalWrite({ pool, fence: configured.fence, intentID });
    process.stdout.write(JSON.stringify(result) + '\n');
  } catch (error) {
    process.stderr.write((/^[a-z_]+$/.test(error?.message ?? '') ? error.message : 'personal_recovery_failed') + '\n');
    process.exitCode = 1;
  } finally {
    await pool?.end();
    await configured?.close();
  }
}
