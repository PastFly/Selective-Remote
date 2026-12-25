import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { createServer } from "node:net";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { hashPassword, hashSessionToken } from "../src/security.mjs";
import { createAuthenticatedVaultClient } from "../public/vault-sync.js";
import { readV1VaultState } from "../src/v1-data-fence.mjs";
import { installV1CommitFence } from "../src/v1-commit-fence.mjs";
import { syntheticHttpAnchor, syntheticHttpAnchorAvailable } from "./synthetic-http-anchor-fixture.mjs";
import { isolatedPublicationDatabase, loopbackHTTPSProxy, publicationRuntimeFixture, stopPublicationRuntime } from "./publication-runtime-fixture.mjs";

test("real Cloud HTTP rejects an old tab binding before another cookie session can read, write or sign out", {
  skip: !process.env.TEST_DATABASE_URL || !syntheticHttpAnchorAvailable, timeout: 60000,
}, async t => {
  const isolated = await isolatedPublicationDatabase(process.env.TEST_DATABASE_URL);
  let runtime, fixture, anchor, proxy;
  try {
    const pepper = "s".repeat(32), accounts = [];
    for (const label of ["a", "b"]) {
      const user = randomUUID(), device = randomUUID(), session = randomUUID(), token = label.repeat(43);
      await isolated.pool.query("INSERT INTO users(id,email,username,email_verified_at) VALUES($1,$2,$3,now())",
        [user, `${label}@example.test`, `test_${label}`]);
      await isolated.pool.query("INSERT INTO devices(id,user_id,name,platform) VALUES($1,$2,'test','web')", [device, user]);
      await isolated.pool.query("INSERT INTO personal_vaults(user_id) VALUES($1)", [user]);
      await isolated.pool.query("INSERT INTO sessions(id,user_id,device_id,token_hash,expires_at) VALUES($1,$2,$3,$4,now()+interval '1 day')",
        [session, user, device, hashSessionToken(token, pepper)]);
      accounts.push({ user, device, session, token, email: `${label}@example.test` });
    }
    fixture = await publicationRuntimeFixture(isolated.databaseURL);
    anchor = await syntheticHttpAnchor(fixture.path);
    await installV1CommitFence(isolated.pool);
    await anchor.fence.append({ version: 2, type: "V1_BASELINE", baselineID: randomUUID(),
      vaults: await readV1VaultState(isolated.pool.query.bind(isolated.pool)) });
    await anchor.fence.append({ version: 2, type: "V1_WRITER_FLOOR", writerProtocol: 1 });
    proxy = await loopbackHTTPSProxy(dirname(fixture.path));
    const { origin, cloudPort, fetchValue } = proxy;
    let logs = "";
    async function startRuntime(publicOrigin, port, request, entry = "src/server.mjs") {
      const child = spawn(process.execPath, [entry], {
        cwd: fileURLToPath(new URL("../", import.meta.url)),
        env: { PATH: process.env.PATH, DATABASE_URL: isolated.databaseURL, CLOUD_HOST: "127.0.0.1",
          CLOUD_PORT: String(port), CLOUD_PUBLIC_ORIGIN: publicOrigin,
          ...(publicOrigin.startsWith("https:") ? { NODE_ENV: "production" } : {}),
          SESSION_TOKEN_PEPPER: pepper, EMAIL_VERIFICATION_TOKEN_PEPPER: "e".repeat(32),
          PASSWORD_RESET_TOKEN_PEPPER: "p".repeat(32), TEAM_INVITATION_TOKEN_PEPPER: "t".repeat(32),
          TEAM_OUTBOX_ENCRYPTION_KEY: "o".repeat(32), ABUSE_TOKEN_PEPPER: "a".repeat(32),
          PROXY_SHARED_SECRET: "b".repeat(64), PUBLICATION_FENCE_PATH: fixture.path, ...anchor.env },
        stdio: ["ignore", "pipe", "pipe"],
      });
      child.stdout.on("data", chunk => { logs += chunk; });
      child.stderr.on("data", chunk => { logs += chunk; });
      runtime = { child };
      for (let i = 0; i < 100; i += 1) {
        if (child.exitCode !== null) throw Error("test_cloud_start_failed");
        try { if ((await request("/readyz")).ok) return; } catch {}
        await new Promise(resolve => setTimeout(resolve, 25));
      }
      throw Error("test_cloud_start_timeout");
    }
    await startRuntime(origin, cloudPort, fetchValue);
    const [a, b] = accounts;
    const request = (path, account, options = {}) => fetchValue(path, {
      ...options, headers: { Cookie: `sr_session=${account.token}`, Origin: origin, ...options.headers },
    });
    const me = await request("/v1/me", a);
    assert.equal(me.status, 200);
    assert.equal(me.headers.get("x-selective-session-binding"), a.session);
    assert.equal((await request("/v1/vault", a, { headers: { "X-Selective-Session-Binding": a.session } })).status, 200);
    assert.equal((await request("/v1/vault", a)).status, 409);
    for (const [path, method] of [["/v1/vault", "GET"], ["/v1/vault", "PUT"], ["/v1/auth/logout", "POST"]]) {
      const rejected = await request(path, b, { method, headers: { "X-Selective-Session-Binding": a.session } });
      assert.equal(rejected.status, 409);
      assert.equal((await rejected.json()).error, "browser_session_changed");
      assert.equal(rejected.headers.get("set-cookie"), null);
    }
    assert.equal((await request("/v1/me", b)).status, 200);
    const invalid = await request("/v1/me", { token: "invalid".repeat(7) });
    assert.equal(invalid.status, 401);
    assert.equal(invalid.headers.get("set-cookie"), null);
    const oldBrowserLogout = await fetchValue("/v1/auth/logout", { method: "POST", headers: {
      Authorization: `Bearer ${a.token}`, Cookie: `sr_session=${b.token}`, Origin: origin,
    } });
    assert.equal(oldBrowserLogout.status, 426);
    assert.equal(oldBrowserLogout.headers.get("set-cookie"), null);
    assert.equal((await request("/v1/me", a)).status, 200);
    const logoutA = await fetchValue("/v1/auth/logout", { method: "POST", headers: {
      Authorization: `Bearer ${a.token}`, Cookie: `sr_session=${b.token}`,
    } });
    assert.equal(logoutA.status, 204);
    assert.equal(logoutA.headers.get("set-cookie"), null, "an old response must not erase another tab's cookie");
    assert.equal((await request("/v1/me", b)).status, 200);
    const rows = await isolated.pool.query("SELECT user_id,revision FROM personal_vaults ORDER BY user_id");
    assert.deepEqual(rows.rows.map(row => Number(row.revision)), [0, 0]);
    assert.equal((await isolated.pool.query("SELECT revoked_at FROM sessions WHERE id=$1", [b.session])).rows[0].revoked_at, null);
    const bearer = await fetchValue("/v1/vault", { headers: { Authorization: `Bearer ${b.token}` } });
    assert.equal(bearer.status, 200);
    const password = "synthetic password for this isolated runtime";
    const passwordHash = await hashPassword(password);
    for (const account of accounts) {
      await isolated.pool.query("INSERT INTO account_identities(user_id,provider,subject,password_hash) VALUES($1,'password',$2,$3)",
        [account.user, account.email, passwordHash]);
    }
    const loginInput = { email: b.email, password, device: { id: b.device, name: "Test Browser", platform: "web" } };
    const loginHTTP = (path, headers, body = loginInput) => fetchValue(path, {
      method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body),
    });
    const beforeDenied = await isolated.pool.query("SELECT count(*)::int AS count FROM sessions");
    for (const [path, headers, status] of [
      ["/v1/auth/login", { Origin: origin, "Sec-Fetch-Site": "same-origin" }, 426],
      ["/v1/auth/login", { Origin: "null" }, 426],
      ["/v1/auth/login", { "Sec-Fetch-Site": "same-origin" }, 426],
      ["/v1/auth/browser/login", {}, 403],
      ["/v1/auth/browser/login", { Origin: "https://unrelated.example.test" }, 403],
      ["/v1/auth/browser/login", { Origin: origin, "Sec-Fetch-Site": "same-site" }, 403],
      ["/v1/auth/browser/login", { Origin: origin, Authorization: "Bearer synthetic" }, 400],
    ]) {
      const denied = await loginHTTP(path, headers);
      assert.equal(denied.status, status);
      assert.equal(denied.headers.get("set-cookie"), null);
      assert.equal(Object.hasOwn(await denied.json(), "token"), false);
    }
    const afterDenied = await isolated.pool.query("SELECT count(*)::int AS count FROM sessions");
    assert.equal(afterDenied.rows[0].count, beforeDenied.rows[0].count);

    // A cached 213 tab sends the original session in both places until its first reload.
    const legacy = { Authorization: `Bearer ${b.token}`, Origin: origin, "Sec-Fetch-Site": "same-origin" };
    const oldTab = headers => request("/v1/auth/logout", b, { method: "POST", headers });
    for (const denied of [
      await oldTab({ ...legacy, Origin: "https://unrelated.example.test" }),
      await oldTab({ ...legacy, "Sec-Fetch-Site": "same-site" }),
      await oldTab({ ...legacy, "X-Selective-Session-Binding": a.session }),
      await fetchValue("/v1/auth/logout", { method: "POST", headers: legacy }),
      await request("/v1/vault", b, { headers: legacy }),
      await request("/v1/vault", b, { method: "PUT", headers: legacy }),
    ]) {
      assert.equal(denied.status, 426);
      assert.equal(denied.headers.has("set-cookie"), false);
    }
    assert.equal((await request("/v1/me", b)).status, 200);
    const closed = await oldTab(legacy);
    assert.equal(closed.status, 204);
    assert.equal(closed.headers.has("set-cookie"), false);
    assert.equal((await request("/v1/me", b)).status, 401);

    const native = await loginHTTP("/v1/auth/login", { "Sec-Fetch-Mode": "cors" }, {
      ...loginInput, device: { id: randomUUID(), name: "Test Mac", platform: "macos" },
    });
    assert.equal(native.status, 200);
    const nativeLogin = await native.json();
    assert.deepEqual(Object.keys(nativeLogin).sort(), ["deviceID", "token", "user"]);
    const nativeMe = await fetchValue("/v1/me", { headers: {
      Authorization: `Bearer ${nativeLogin.token}`, "Sec-Fetch-Mode": "cors",
    } });
    assert.equal(nativeMe.status, 200);
    assert.equal((await nativeMe.json()).id, b.user);

    const values = new Map(), storage = { getItem: key => values.get(key) ?? null,
      setItem: (key, value) => values.set(key, String(value)), removeItem: key => values.delete(key) };
    let browserCookie = "", binding;
    const browserFetch = async (path, options = {}) => {
      assert.equal(Object.hasOwn(options.headers ?? {}, "Authorization"), false);
      const response = await fetchValue(path, { ...options,
        headers: { ...options.headers, ...(browserCookie ? { Cookie: browserCookie } : {}), Origin: origin } });
      if (path === "/v1/auth/browser/login") {
        const cookie = response.headers.get("set-cookie") ?? "";
        assert.equal(/^sr_session=[^;]+; Path=\/; HttpOnly; SameSite=Strict; Max-Age=\d+; Secure$/u.test(cookie), true);
        const payload = await response.clone().json();
        assert.deepEqual(Object.keys(payload).sort(), ["deviceID", "user"]);
        browserCookie = cookie.split(";")[0];
        binding = response.headers.get("x-selective-session-binding");
      }
      return response;
    };
    const browser = createAuthenticatedVaultClient({ fetchValue: browserFetch, sessionStorageValue: storage });
    assert.equal((await browser.login({ email: b.email, password, deviceID: b.device })).id, b.user);
    assert.deepEqual([...values.values()], [binding]);
    const reloaded = createAuthenticatedVaultClient({ fetchValue: browserFetch, sessionStorageValue: storage });
    assert.equal((await reloaded.restoreSession()).id, b.user);
    assert.equal((await reloaded.getVault()).revision, 0);
    await isolated.pool.query("UPDATE sessions SET expires_at = now() - interval '1 second' WHERE id = $1", [binding]);
    await assert.rejects(reloaded.getVault(), /authentication_required/);
    assert.equal(reloaded.session(), null);
    await browser.login({ email: b.email, password, deviceID: b.device });
    await browser.logout();
    assert.equal((await fetchValue("/v1/me", { headers: { Cookie: browserCookie } })).status, 401);
    await browser.login({ email: b.email, password, deviceID: b.device });
    const unrevoked = { cookie: browserCookie, binding };
    let nodeBearer = null;
    const webExecutable = process.env.SR_COOKIE_BROWSER;
    if (webExecutable) {
      const socket = createServer();
      await new Promise(resolve => socket.listen(0, "127.0.0.1", resolve));
      const port = socket.address().port;
      await new Promise(resolve => socket.close(resolve));
      const loopback = `http://127.0.0.1:${port}`;
      await stopPublicationRuntime(runtime);
      await startRuntime(loopback, port, (path) => fetch(loopback + path));
      const api = await fetch(loopback + "/v1/auth/login", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ...loginInput, device: { id: randomUUID(), name: "Test Node API", platform: "macos" } }),
      });
      assert.equal(api.status, 200);
      nodeBearer = (await api.json()).token;
      assert.equal(typeof nodeBearer, "string");
      const apiMe = await fetch(loopback + "/v1/me", { headers: { Authorization: `Bearer ${nodeBearer}` } });
      assert.equal(apiMe.status, 200);
      assert.equal((await apiMe.json()).id, b.user);
      await checkRealBrowser({ executablePath: webExecutable, origin: loopback, accounts, password });
      t.diagnostic("Fresh Edge profile: login, cookie-only storage, reload, old-tab logout denial and current logout passed.");
    }

    const rollbackServer = process.env.SR_COOKIE_TEST_ROLLBACK_SERVER;
    if (rollbackServer) {
      await stopPublicationRuntime(runtime);
      // The rollback has its original login endpoint and can still consume the existing cookie.
      await startRuntime(origin, cloudPort, fetchValue, rollbackServer);
      const previous = await fetchValue("/v1/me", { headers: {
        Cookie: unrevoked.cookie, "X-Selective-Session-Binding": unrevoked.binding,
      } });
      assert.equal(previous.status, 200);
      assert.equal((await previous.json()).id, b.user);
      const legacyClient = createAuthenticatedVaultClient({ fetchValue: (path, options) =>
        fetchValue(path, { ...options, headers: { ...options.headers, Origin: origin } }) });
      await assert.rejects(legacyClient.login({ email: b.email, password, deviceID: b.device }), /login_failed|cloud_upgrade_required/);
      assert.equal(legacyClient.session(), null);
      t.diagnostic("Rollback server recognizes the existing bound cookie. The new client failed closed against the missing browser endpoint.");
    }

    for (const secret of [password, nativeLogin.token, nodeBearer, browserCookie.split("=")[1]].filter(Boolean)) {
      assert.equal(logs.includes(secret), false, "temporary server logs contained synthetic credentials");
    }
  } finally {
    await stopPublicationRuntime(runtime);
    await proxy?.close();
    await anchor?.cleanup();
    await fixture?.cleanup();
    await isolated.cleanup();
  }
});

async function checkRealBrowser({ executablePath, origin, accounts, password }) {
  const { chromium } = await import("playwright-core");
  const browser = await chromium.launch({ executablePath, headless: true, chromiumSandbox: true,
    args: ["--disable-background-networking"] });
  try {
    const context = await browser.newContext();
    await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
    let authHeaders = 0;
    context.on("request", request => {
      if (request.headers().authorization) authHeaders++;
    });
    async function openTab() {
      const page = await context.newPage();
      page.setDefaultTimeout(8_000);
      assert.equal((await page.goto(origin + "/")).status(), 200);
      const boot = page.locator("#app-boot-screen");
      const welcome = page.getByRole("button", { name: /^(Continue|Продолжить)$/u });
      await Promise.race([boot.waitFor({ state: "hidden" }), welcome.waitFor({ state: "visible" })]);
      if (await welcome.isVisible()) await welcome.click();
      await boot.waitFor({ state: "hidden" });
      return page;
    }
    async function login(page, account) {
      const form = page.locator("#cloud-login-form");
      if (!await form.isVisible()) await page.locator('[data-open-auth="login"]:visible').first().click();
      await form.locator("#cloud-email").fill(account.email);
      await form.locator("#cloud-password").fill(password);
      const exchanges = [];
      const observeLogin = response => {
        if (response.url() === origin + "/v1/auth/browser/login") exchanges.push(response);
      };
      page.on("response", observeLogin);
      const pending = page.waitForResponse(r => r.url() === origin + "/v1/auth/browser/login" && r.ok());
      await form.locator('button[type="submit"]').click();
      const response = await pending;
      page.off("response", observeLogin);
      assert.ok(exchanges.length <= 2, "a device conflict must have at most one retry");
      for (const attempt of exchanges.filter(item => !item.ok())) {
        assert.equal(attempt.status(), 409);
        assert.equal((await attempt.json()).error, "device_conflict");
      }
      assert.deepEqual(Object.keys(await response.json()).sort(), ["deviceID", "user"]);
      await page.locator("#cloud-signed-in").waitFor({ state: "visible" });
      const [cookie] = (await context.cookies(origin)).filter(item => item.name === "sr_session");
      assert.ok(cookie, "browser did not retain the Secure session cookie on loopback");
      assert.equal(cookie.httpOnly && cookie.secure && cookie.sameSite === "Strict", true);
      const visible = await page.evaluate(() => JSON.stringify([document.cookie, { ...sessionStorage }, { ...localStorage }]));
      assert.equal(visible.includes(cookie.value), false, "browser storage exposed a synthetic session token");
      assert.equal(visible.includes("sr_session="), false, "the HttpOnly cookie appeared in document.cookie");
    }
    const first = await openTab();
    await login(first, accounts[0]);
    await first.reload();
    await first.locator("#cloud-signed-in").waitFor({ state: "visible" });
    await first.evaluate(async () => {
      const { createAuthenticatedVaultClient } = await import("/vault-sync.js");
      globalThis.oldBrowserTab = createAuthenticatedVaultClient();
      await globalThis.oldBrowserTab.restoreSession();
    });
    const second = await openTab();
    assert.equal(await second.locator("#cloud-signed-in").isVisible(), false);
    await login(second, accounts[1]);
    const pending = first.waitForResponse(r => r.url() === origin + "/v1/auth/logout");
    await first.evaluate(() => globalThis.oldBrowserTab.logout().catch(() => {}));
    assert.equal((await pending).status(), 409);
    assert.equal(await second.evaluate(async () => (await (await fetch("/v1/me")).json()).id), accounts[1].user);
    const blocked = await second.evaluate(async () => {
      const response = await fetch("/v1/auth/login", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
      return { status: response.status, token: Object.hasOwn(await response.json(), "token") };
    });
    assert.deepEqual(blocked, { status: 426, token: false });
    const currentLogout = second.waitForResponse(r => r.url() === origin + "/v1/auth/logout");
    await second.locator("#cloud-logout").click();
    assert.equal((await currentLogout).status(), 204);
    assert.equal(await second.evaluate(async () => (await fetch("/v1/me")).status), 401);
    await second.reload();
    await second.locator("#app-boot-screen").waitFor({ state: "hidden" });
    assert.equal(await second.locator("#cloud-signed-in").isVisible(), false);
    assert.equal(authHeaders, 0);
  } finally {
    await browser.close();
  }
}
