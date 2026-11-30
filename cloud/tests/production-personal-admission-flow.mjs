import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';
import { decryptVaultEnvelope, encryptVaultPayload, generateVaultKey, wrapVaultKey } from '../public/vault-crypto.js';
import { productionAdmissionDisabled, productionAdmissionEnabled } from '../src/migration-fence-journal.mjs';
import { lockV1TeamAuthorizationWriter } from '../src/v1-team-authorization.mjs';

const run = promisify(execFile);

export async function verifyStandingPersonalAdmission({ cwd, production, startServer, fetchValue, call, tokens, fence, db, teamPath }) {
  const enabled = { ...production, CLOUD_PRODUCTION_PERSONAL_WRITES_ENABLED: 'true' };
  const availability = '/v1/vault/write-availability';
  const activate = admissionID => fence.append({ version: 2, type: productionAdmissionEnabled, admissionID });
  const deactivate = admissionID => fence.append({ version: 2, type: productionAdmissionDisabled, admissionID });
  const operator = (env, action, admissionID) => run(process.execPath, ['scripts/production-personal-vault-writes.mjs', action, admissionID],
    { cwd, env, timeout: 20_000, encoding: 'utf8' });
  const write = (token, envelope) => call(token, '/v1/vault', 'PUT', { protocol: 'framed-v1', envelope });

  await startServer(enabled);
  assert.equal((await call(tokens[0], availability)).status, 503);
  const admissionID = randomUUID();
  await assert.rejects(operator(production, 'enable', admissionID), error => error.stderr.trim() === 'personal_admission_environment_unavailable');
  await operator(enabled, 'enable', admissionID);
  await operator(enabled, 'enable', admissionID);
  const meta = await fetchValue('/v1/meta');
  assert.equal(meta.headers.get('x-selective-personal-vault-write-status'), 'pilot');
  assert.equal(meta.headers.get('x-selective-v1-write-fence'), '1');
  assert.equal((await meta.json()).registrationEnabled, true);
  assert.equal((await fetchValue(availability)).status, 401);
  assert.equal((await call(tokens[1], teamPath + '/members')).status, 200);

  const writes = [];
  for (const [index, token] of tokens.entries()) {
    assert.equal((await call(token, availability)).status, 204);
    const initial = await (await call(token, '/v1/vault')).json();
    const vaultKey = await generateVaultKey();
    const wrappedKey = await wrapVaultKey(vaultKey, randomUUID() + randomUUID());
    const payload = { schemaVersion: 1, records: [{ id: randomUUID(), type: 'host', title: `Synthetic standing write ${index}` }],
      tombstones: [] };
    const envelope = await encryptVaultPayload({ vaultKey, wrappedKey, payload, baseRevision: initial.revision });
    assert.equal((await fetchValue('/v1/vault', {
      method: 'PUT', headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
      body: JSON.stringify({ protocol: 'framed-v1', envelope }),
    })).status, 426);
    assert.equal((await write(token, envelope)).status, 200);
    assert.equal((await write(token, envelope)).status, 409);
    writes.push({ token, vaultID: initial.id, revision: initial.revision + 1, vaultKey, wrappedKey, payload });
  }

  await startServer(production);
  for (const { token, revision, vaultKey, payload } of writes) {
    assert.equal((await call(token, availability)).status, 503);
    const stored = await (await call(token, '/v1/vault')).json();
    assert.equal(stored.revision, revision);
    assert.deepEqual(await decryptVaultEnvelope(vaultKey, stored), payload);
  }
  await startServer(enabled);
  assert.equal((await call(tokens[0], availability)).status, 204);
  assert.equal((await call(tokens[1], availability)).status, 204);

  // Submit through HTTP while disable holds the same writer lock used at commit.
  // A request that has read the old admission must fail even if a new one is active when it resumes.
  const first = writes[0];
  const envelope = await encryptVaultPayload({ vaultKey: first.vaultKey, wrappedKey: first.wrappedKey, payload: first.payload,
    baseRevision: first.revision });
  const lock = await db.pool.connect();
  let unlock, pendingWrite;
  const successorID = randomUUID();
  try {
    unlock = await lockV1TeamAuthorizationWriter(lock);
    pendingWrite = write(first.token, envelope);
    let waiting = false;
    const deadline = Date.now() + 5000;
    while (!waiting && Date.now() < deadline) {
      const result = await db.pool.query(`SELECT 1 FROM pg_stat_activity WHERE datname = current_database()
        AND wait_event_type = 'Lock' AND query LIKE 'SELECT pg_catalog.pg_advisory_lock%'`);
      waiting = result.rowCount > 0;
      if (!waiting) await delay(15);
    }
    assert.ok(waiting, 'writer reached the protected lock with the original admission');
    await deactivate(admissionID);
    await activate(successorID);
  } finally {
    try { await unlock?.(); } finally { lock.release(); }
  }
  assert.equal((await pendingWrite).status, 503);
  assert.equal((await call(first.token, availability)).status, 204);
  assert.equal((await call(first.token, '/v1/vault')).status, 200);
  await operator(production, 'disable', successorID);
  await operator(production, 'disable', successorID);
  await assert.rejects(operator(enabled, 'enable', admissionID), error => error.stderr.trim() === 'personal_admission_id_already_used');
  assert.equal((await call(first.token, availability)).status, 503);
  assert.equal((await write(first.token, envelope)).status, 503);
  assert.equal((await call(tokens[1], teamPath + '/members')).status, 200);

  const state = await fence.snapshot();
  assert.equal(state.productionPersonalAdmission, undefined);
  assert.equal(state.productionPersonalAdmissionVersion, 1);
  assert.equal(state.v1Pending.length, 0);
  for (const { vaultID, revision } of writes) {
    assert.equal(state.v1Committed.find(item => item.vaultID === vaultID).revision, revision);
  }
  const records = await fence.readRecords();
  assert.equal(records.filter(row => row.type === productionAdmissionEnabled && row.admissionID === admissionID).length, 1);
  assert.equal(records.filter(row => row.type === productionAdmissionDisabled && row.admissionID === successorID).length, 1);
  const intents = records.filter(row => row.type === 'V1_PENDING_INTENT' && row.admissionID === admissionID);
  assert.deepEqual(intents.map(row => row.vaultID).sort(), writes.map(row => row.vaultID).sort());
  assert.ok(intents.every(row => !Object.hasOwn(row, 'pilotID')));
}
