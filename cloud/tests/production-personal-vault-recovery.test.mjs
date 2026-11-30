import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { recoverStandingPersonalWrite } from '../scripts/production-personal-vault-recovery.mjs';
import { currentCapabilities, verifyDeploymentCompatibility } from '../src/deployment-compatibility.mjs';
import { productionAdmissionEnabled } from '../src/migration-fence-journal.mjs';
import { PostgresStore } from '../src/postgres-store.mjs';
import { installV1CommitFence } from '../src/v1-commit-fence.mjs';
import { readV1VaultState } from '../src/v1-data-fence.mjs';
import { installV1TeamAuthorizationFence, readV1TeamAuthorizationDigest } from '../src/v1-team-authorization.mjs';
import { isolatedPublicationDatabase, publicationRuntimeFixture } from './publication-runtime-fixture.mjs';
import { syntheticHttpAnchor, syntheticHttpAnchorAvailable } from './synthetic-http-anchor-fixture.mjs';

const testOptions = { skip: !process.env.TEST_DATABASE_URL || !syntheticHttpAnchorAvailable, timeout: 60_000 };

for (const committed of [true, false]) {
  test(`standalone standing Personal recovery ${committed ? 'confirms exact SQL readback once' : 'keeps absent readback pending'}`,
    testOptions, async () => {
      const db = await isolatedPublicationDatabase(process.env.TEST_DATABASE_URL);
      let fixture, independent;
      try {
        const query = (sql, values) => db.pool.query(sql, values);
        const userID = randomUUID(), deviceID = randomUUID(), sessionID = randomUUID();
        await query(`INSERT INTO users(id,email,username,email_verified_at)
          VALUES($1,'recover-personal@example.test','recover_personal_test',now())`, [userID]);
        await query("INSERT INTO devices(id,user_id,name,platform) VALUES($1,$2,'test','web')", [deviceID, userID]);
        const vaultID = (await query('INSERT INTO personal_vaults(user_id) VALUES($1) RETURNING id', [userID])).rows[0].id;
        await query(`INSERT INTO sessions(id,user_id,device_id,token_hash,expires_at)
          VALUES($1,$2,$3,$4,now()+interval '1 day')`, [sessionID, userID, deviceID, randomUUID()]);
        fixture = await publicationRuntimeFixture(db.databaseURL);
        independent = await syntheticHttpAnchor(fixture.path);
        const { fence } = independent;
        await installV1CommitFence(db.pool);
        await fence.append({ version: 2, type: 'V1_BASELINE', baselineID: randomUUID(), vaults: await readV1VaultState(query) });
        await fence.append({ version: 2, type: 'V1_WRITER_FLOOR', writerProtocol: 1 });
        await installV1TeamAuthorizationFence(db.pool);
        await fence.append({ version: 2, type: 'V1_TEAM_AUTHORIZATION_BASELINE', authorizationProtocol: 2,
          digest: await readV1TeamAuthorizationDigest(query) });
        const admissionID = randomUUID();
        await fence.append({ version: 2, type: productionAdmissionEnabled, admissionID });

        // A disposable PostgreSQL transaction determines whether COMMIT reached
        // the server. No fault switch is present in the application or controller.
        const pool = { async connect() {
          const client = await db.pool.connect();
          return { async query(sql, values) {
            if (sql !== 'COMMIT') return client.query(sql, values);
            if (committed) await client.query(sql, values);
            throw Error('synthetic_lost_commit_reply');
          }, release(error) { client.release(error); } };
        } };
        const store = new PostgresStore(null, pool, { v1Fence: fence });
        const session = { session_id: sessionID, user_id: userID, device_id: deviceID };
        await assert.rejects(store.putVault(session, { baseRevision: 0, envelopeVersion: 1, wrappedKey: { algorithm: 'synthetic' },
          ciphertext: 'bmV3', nonce: 'bm9uY2U', authTag: 'dGFn', contentHash: 'aGFzaA' }, { admissionID }), /synthetic_lost_commit_reply/);
        const pending = (await fence.snapshot()).v1Pending;
        assert.equal(pending.length, 1);
        assert.equal(pending[0].admissionID, admissionID);
        assert.equal(pending[0].vaultID, vaultID);
        const before = await fence.anchor.read();
        const verify = () => verifyDeploymentCompatibility({ query, fence, candidate: currentCapabilities, productionTeamEnabled: true });
        await assert.rejects(verify, /deployment_fence_pending/);
        await assert.rejects(recoverStandingPersonalWrite({ pool: db.pool, fence, intentID: randomUUID() }), /personal_recovery_scope_unavailable/);
        assert.deepEqual(await fence.anchor.read(), before);

        const intentID = pending[0].intentID;
        const recover = () => recoverStandingPersonalWrite({ pool: db.pool, fence, intentID });
        if (committed) {
          const substituteReadback = (select, rows) => ({ async connect() {
            const client = await db.pool.connect();
            return { async query(sql, values) {
              if (sql.includes(select)) return { rows };
              return client.query(sql, values);
            }, release(error) { client.release(error); } };
          } });
          // The target revision matches, but the whole-data readback differs.
          const partialRestore = substituteReadback('WITH vaults AS', []);
          await assert.rejects(recoverStandingPersonalWrite({ pool: partialRestore, fence, intentID }), /deployment_v1_data_mismatch/);
          assert.deepEqual(await fence.anchor.read(), before);
          const unflushed = substituteReadback('pg_current_wal_flush_lsn', [{ flushed: false }]);
          await assert.rejects(recoverStandingPersonalWrite({ pool: unflushed, fence, intentID }), /personal_recovery_wal_unflushed/);
          assert.deepEqual(await fence.anchor.read(), before);
          assert.equal((await fence.snapshot()).v1Pending[0].intentID, intentID);
          const expected = { status: 'confirmed', intentID };
          assert.deepEqual(await recover(), expected);
          const recovered = await fence.anchor.read();
          assert.equal(recovered.position, before.position + 1);
          assert.deepEqual(await recover(), expected);
          assert.deepEqual(await fence.anchor.read(), recovered);
          assert.equal((await verify()).productionPersonalAdmission.admissionID, admissionID);
          assert.equal((await fence.snapshot()).v1Pending.length, 0);
          assert.equal((await query('SELECT ciphertext FROM personal_vaults WHERE id=$1', [vaultID])).rows[0].ciphertext, 'bmV3');
        } else {
          await assert.rejects(recover, /deployment_fence_pending/);
          assert.deepEqual(await fence.anchor.read(), before);
          assert.equal((await fence.snapshot()).v1Pending[0].intentID, intentID);
          await assert.rejects(verify, /deployment_fence_pending/);
        }
      } finally {
        await independent?.cleanup();
        await fixture?.cleanup();
        await db.cleanup();
      }
    });
}
