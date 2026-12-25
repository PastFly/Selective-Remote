// Exercise the actual Cloud application in Edge using disposable PostgreSQL databases.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes, randomUUID, X509Certificate } from "node:crypto";
import { readFile, mkdir, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { chromium } from "playwright-core";
import { hashPassword } from "../../src/security.mjs";
import { accountVaultPassphrase } from "../../public/app.js";
import { armV1CommitFence } from "../../src/v1-commit-fence.mjs";
import {
  isolatedPublicationDatabase, loopbackHTTPSProxy, publicationRuntimeFixture, stopPublicationRuntime,
} from "../publication-runtime-fixture.mjs";
import { syntheticHttpAnchor, syntheticHttpAnchorAvailable } from "../synthetic-http-anchor-fixture.mjs";

const orders = ["upload-first", "password-first"];
const requestedOrder = process.env.PASSWORD_UPLOAD_ORDER;
if (requestedOrder !== undefined) assert.ok(orders.includes(requestedOrder), "Invalid PASSWORD_UPLOAD_ORDER");
const enabled = Boolean(process.env.TEST_DATABASE_URL && syntheticHttpAnchorAvailable);
const cloudDirectory = fileURLToPath(new URL("../../", import.meta.url));

for (const order of requestedOrder ? [requestedOrder] : orders) {
  test(`Edge preserves the Personal Vault when changing the password is refused (${order})`, {
    skip: !enabled && "requires disposable PostgreSQL and a TLS fence anchor",
    timeout: 90_000,
  }, async () => {
    const db = await isolatedPublicationDatabase(process.env.TEST_DATABASE_URL);
    let journal, anchor, proxy, runtime, browser;
    try {
      const userID = randomUUID(), vaultID = randomUUID(), oldPassword = randomUUID(), newPassword = randomUUID();
      const email = "password-preservation@example.test";
      const oldPassphrase = accountVaultPassphrase(oldPassword);
      const passwordHash = await hashPassword(oldPassword);
      await db.pool.query("INSERT INTO users(id,email,username,email_verified_at) VALUES($1,$2,'password_fixture',now())",
        [userID, email]);
      await db.pool.query(
        "INSERT INTO account_identities(user_id,provider,subject,password_hash) VALUES($1,'password',$2,$3)",
        [userID, email, passwordHash],
      );
      await db.pool.query("INSERT INTO personal_vaults(id,user_id) VALUES($1,$2)", [vaultID, userID]);

      journal = await publicationRuntimeFixture(db.databaseURL);
      anchor = await syntheticHttpAnchor(journal.path);
      await armV1CommitFence({ pool: db.pool, fence: anchor.fence });
      proxy = await loopbackHTTPSProxy(dirname(journal.path));
      const { origin, cloudPort, fetchValue } = proxy;
      const env = {
        PATH: process.env.PATH, DATABASE_URL: db.databaseURL, CLOUD_HOST: "127.0.0.1",
        CLOUD_PORT: String(cloudPort), CLOUD_PUBLIC_ORIGIN: origin, NODE_ENV: "production",
        PUBLICATION_ENVIRONMENT: "staging", PUBLICATION_FENCE_PATH: journal.path, ...anchor.env,
        SESSION_TOKEN_PEPPER: randomBytes(32).toString("hex"),
        EMAIL_VERIFICATION_TOKEN_PEPPER: randomBytes(32).toString("hex"),
        PASSWORD_RESET_TOKEN_PEPPER: randomBytes(32).toString("hex"),
        TEAM_INVITATION_TOKEN_PEPPER: randomBytes(32).toString("hex"),
        TEAM_OUTBOX_ENCRYPTION_KEY: randomBytes(32).toString("hex"),
        ABUSE_TOKEN_PEPPER: randomBytes(32).toString("hex"),
        PROXY_SHARED_SECRET: randomBytes(32).toString("hex"),
      };
      const pilotID = randomUUID();
      function pilot(...args) {
        const result = spawnSync(process.execPath, ["scripts/staging-personal-vault-pilot.mjs", ...args],
          { cwd: cloudDirectory, env, stdio: "ignore", timeout: 30_000 });
        assert.equal(result.status, 0, `Could not ${args[0]} the disposable Personal Vault pilot`);
      }
      pilot("open", pilotID, userID, vaultID, "5");
      runtime = { child: spawn(process.execPath, ["src/server.mjs"], { cwd: cloudDirectory, env, stdio: "ignore" }) };
      for (let i = 0; i < 100; i++) {
        if (runtime.child.exitCode !== null) throw Error("password_fixture_cloud_exited");
        if (await fetchValue("/readyz").then(response => response.ok, () => false)) break;
        if (i === 99) throw Error("password_fixture_cloud_not_ready");
        await delay(50);
      }

      // Trust only this fixture's ephemeral TLS key in the temporary browser process.
      const cert = new X509Certificate(await readFile(join(dirname(journal.path), "server.crt")));
      const spki = createHash("sha256").update(cert.publicKey.export({ type: "spki", format: "der" })).digest("base64");
      browser = await chromium.launch({
        headless: true, executablePath: process.env.CHROMIUM_PATH, chromiumSandbox: true,
        args: [`--ignore-certificate-errors-spki-list=${spki}`, "--disable-background-networking"],
      });
      const openContext = async () => {
        const context = await browser.newContext();
        await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
        const page = await context.newPage();
        assert.equal((await page.goto(origin + "/healthz")).status(), 200);
        return { context, page };
      };

      const source = await openContext();
      await source.page.evaluate(async ({ email, oldPassword, oldPassphrase }) => {
        const { createAuthenticatedVaultClient } = await import("/vault-sync.js");
        const { createLocalVaultController } = await import("/vault-local.js");
        const client = createAuthenticatedVaultClient();
        await client.login({ email, password: oldPassword, deviceID: crypto.randomUUID() });
        let snapshot, sync;
        const vault = createLocalVaultController({ repository: {
          load: async () => snapshot, save: async value => { snapshot = structuredClone(value); },
          loadSync: async () => sync, saveSync: async value => { sync = structuredClone(value); },
        } });
        await vault.create(oldPassphrase);
        await vault.upsert({ type: "snippet", data: { title: "Synthetic preservation marker", body: "synthetic vault content" } });
        globalThis.passwordFixture = { client, envelope: (await vault.prepareUpload(0)).envelope };
      }, { email, oldPassword, oldPassphrase });
      const upload = () => source.page.evaluate(async () => {
        const { personalVaultScope } = await import("/vault-sync.js");
        return passwordFixture.client.putVault(personalVaultScope, passwordFixture.envelope);
      });
      if (order === "upload-first") assert.deepEqual(await upload(), { conflict: false, revision: 1 });

      const before = await accountState(db.pool, userID);
      const change = await source.page.evaluate(async ({ oldPassword, newPassword }) => {
        try {
          await passwordFixture.client.changePassword({ currentPassword: oldPassword, newPassword });
          return "accepted";
        } catch (error) {
          return error.message;
        }
      }, { oldPassword, newPassword });
      assert.equal(change, "personal_vault_rewrap_required");
      const after = await accountState(db.pool, userID);
      // Compare without dumping synthetic credentials or Vault rows on assertion failure.
      assert.equal(after.passwordHash === passwordHash && after.passwordHash === before.passwordHash, true);
      assert.equal(JSON.stringify(after.sessions) === JSON.stringify(before.sessions), true, "Password rejection revoked a session");
      assert.equal(JSON.stringify(after.vault) === JSON.stringify(before.vault), true, "Password rejection changed the Vault");
      if (order === "password-first") assert.deepEqual(await upload(), { conflict: false, revision: 1 });
      await source.context.close();

      const fresh = await openContext();
      const recovered = await fresh.page.evaluate(async ({ email, oldPassword, newPassword, oldPassphrase }) => {
        const { createAuthenticatedVaultClient } = await import("/vault-sync.js");
        const { createLocalVaultController } = await import("/vault-local.js");
        const client = createAuthenticatedVaultClient(), deviceID = crypto.randomUUID();
        let newLogin = "accepted";
        try { await client.login({ email, password: newPassword, deviceID }); }
        catch (error) { newLogin = error.message; }
        await client.login({ email, password: oldPassword, deviceID });
        const remote = await client.getVault();
        let snapshot, sync;
        const vault = createLocalVaultController({ repository: {
          load: async () => snapshot, save: async value => { snapshot = structuredClone(value); },
          loadSync: async () => sync, saveSync: async value => { sync = structuredClone(value); },
        } });
        await vault.importRemote(remote, oldPassphrase);
        const records = (await vault.document()).records;
        return {
          newLogin, revision: remote.revision, status: await vault.status(),
          markerPreserved: records.length === 1 && records[0].data.title === "Synthetic preservation marker"
            && records[0].data.body === "synthetic vault content",
        };
      }, { email, oldPassword, newPassword, oldPassphrase });
      assert.deepEqual(recovered, { newLogin: "invalid_credentials", revision: 1, status: "unlocked", markerPreserved: true });
      const cookie = (await fresh.context.cookies(origin)).find(item => item.name === "sr_session");
      assert.ok(cookie?.secure && cookie.httpOnly && cookie.sameSite === "Strict");
      await fresh.context.close();

      const snapshot = await anchor.fence.snapshot();
      assert.equal(snapshot.writerFloor, 1);
      assert.equal(snapshot.v1Committed.filter(row => row.vaultID === vaultID).length, 1);
      assert.equal(snapshot.v1Pending.length, 0);
      pilot("close", pilotID);
      const output = process.env.PASSWORD_QA_OUTPUT;
      if (output) {
        await mkdir(output, { recursive: true });
        await writeFile(join(output, `fixed-${order}.json`), JSON.stringify({
          mode: "LOCAL_SYNTHETIC_FRESH_BROWSER", authenticatedStaging: false, uploadOrder: order,
          change, fresh: recovered, writerFloor: 1, committedWrites: 1, vaultEnvelopePreserved: true,
        }, null, 2) + "\n");
      }
    } finally {
      await browser?.close();
      await stopPublicationRuntime(runtime);
      await proxy?.close();
      await anchor?.cleanup();
      await journal?.cleanup();
      await db.cleanup();
    }
  });
}

async function accountState(pool, userID) {
  const password = await pool.query("SELECT password_hash FROM account_identities WHERE user_id=$1 AND provider='password'", [userID]);
  const sessions = await pool.query("SELECT id, revoked_at FROM sessions WHERE user_id=$1 ORDER BY id", [userID]);
  const vault = await pool.query(
    "SELECT revision, wrapped_key, ciphertext, nonce, auth_tag, content_hash FROM personal_vaults WHERE user_id=$1",
    [userID],
  );
  return { passwordHash: password.rows[0].password_hash, sessions: sessions.rows, vault: vault.rows[0] };
}
