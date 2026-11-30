import pg from 'pg';
import { loadConfig } from '../src/config.mjs';
import { createConfiguredMigrationFence } from '../src/configured-migration-fence.mjs';
import { currentCapabilities, verifyDeploymentCompatibility } from '../src/deployment-compatibility.mjs';
import { productionAdmissionDisabled, productionAdmissionEnabled } from '../src/migration-fence-journal.mjs';
import { isUUID } from '../src/security.mjs';
import { holdV1CommitReadback } from '../src/v1-commit-fence.mjs';
import { holdV1TeamAuthorizationReadback, lockV1TeamAuthorizationWriter } from '../src/v1-team-authorization.mjs';

let pool, configured, client, unlock, inTransaction = false, releaseError;
try {
  const args = process.argv.slice(2);
  const [action, admissionID] = args;
  if (args.length !== 2 || !['enable', 'disable'].includes(action) || !isUUID(admissionID) ||
      admissionID !== admissionID.toLowerCase()) throw Error('invalid_personal_admission_arguments');

  const enable = action === 'enable';
  const config = loadConfig();
  if (!config.productionTeamEnabled || !config.deployment.anchor ||
      currentCapabilities.v1ProductionPersonalAdmissionVersion !== 1 ||
      (enable && (!config.productionPersonalWritesEnabled || currentCapabilities.v1ProductionPersonalWritesVersion !== 1))) {
    throw Error('personal_admission_environment_unavailable');
  }
  configured = createConfiguredMigrationFence(config.deployment);
  pool = new pg.Pool({ connectionString: config.databaseURL, max: 1, connectionTimeoutMillis: 5000 });
  client = await pool.connect();
  try { unlock = await lockV1TeamAuthorizationWriter(client); }
  catch (error) { releaseError = error; throw error; }
  const query = (sql, values) => client.query(sql, values);
  await query('BEGIN');
  inTransaction = true;
  await holdV1TeamAuthorizationReadback(query);
  await holdV1CommitReadback(query);

  const { fence } = configured;
  const evidence = await verifyDeploymentCompatibility({ query, fence,
    candidate: currentCapabilities, productionTeamEnabled: true });
  const active = evidence.productionPersonalAdmission;
  if (evidence.personalWritePilot || active && active.admissionID !== admissionID)
    throw Error('personal_admission_scope_unavailable');
  if (enable && !active) {
    await fence.append({ version: 2, type: productionAdmissionEnabled, admissionID });
    // An exact historical event can be deduplicated. Verify the live policy so
    // retrying a closed ID cannot accidentally report that writes are enabled.
    if ((await fence.snapshot()).productionPersonalAdmission?.admissionID !== admissionID)
      throw Error('personal_admission_id_already_used');
  } else if (!enable && active) {
    await fence.append({ version: 2, type: productionAdmissionDisabled, admissionID });
  } else if (!enable && !(await fence.readRecords()).some(event =>
    event.type === productionAdmissionDisabled && event.admissionID === admissionID)) {
    throw Error('personal_admission_not_found');
  }
  if (!enable && (await fence.snapshot()).productionPersonalAdmission)
    throw Error('personal_admission_disable_unconfirmed');

  await query('COMMIT');
  inTransaction = false;
  process.stdout.write(enable ? 'personal_admission_enabled\n' : 'personal_admission_disabled\n');
} catch (error) {
  if (inTransaction) {
    try { await client.query('ROLLBACK'); } catch (rollbackError) { releaseError = rollbackError; }
  }
  process.stderr.write((/^[a-z_]+$/.test(error?.message ?? '') ? error.message : 'personal_admission_failed') + '\n');
  process.exitCode = 1;
} finally {
  try { await unlock?.(); } catch (error) { releaseError = error; process.exitCode = 1; }
  client?.release(releaseError);
  await pool?.end();
  await configured?.close();
}
