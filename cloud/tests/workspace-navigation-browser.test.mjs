import assert from "node:assert/strict";
import { mkdir, readFile } from "node:fs/promises";
import { basename, extname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import test from "node:test";
import { encryptVaultPayload, generateVaultKey, wrapVaultKey } from "../public/vault-crypto.js";
import { createEmptyVaultDocument, upsertVaultRecord } from "../public/vault-model.js";

const origin = "https://cloud-workspace-fixture.invalid";
const publicRoot = fileURLToPath(new URL("../public/", import.meta.url));
const types = { ".html": "text/html", ".css": "text/css", ".js": "text/javascript" };

async function fulfillWorkspaceAsset(route, url, { startPortal = false } = {}) {
  const file = ["/", "/app", "/login"].includes(url.pathname) || url.pathname.startsWith("/app/")
    ? "index.html" : basename(url.pathname);
  const type = types[extname(file)];
  if (!type) return route.fulfill({ status: 404 });
  let body = await readFile(join(publicRoot, file), "utf8");
  if (!startPortal && file === "index.html") body = body.replace(/\s*<script type="module" src="\/app\.js[^"]*"><\/script>/u, "");
  if (!startPortal && file === "app.js") body = body.slice(0, body.lastIndexOf('\nif (typeof document !== "undefined") {'));
  return route.fulfill({ contentType: type, body });
}

// Resolve translucent foregrounds, backgrounds and group opacity in the browser's sRGB canvas.
async function checkButtonContrast(buttons, failures, width) {
  assert.ok(await buttons.count() > 0, "expected visible controls to measure");
  const results = await buttons.evaluateAll(controls => Promise.all(controls.map(async button => {
    const transitions = button.getAnimations().filter(animation => animation instanceof CSSTransition);
    await Promise.all(transitions.map(animation => animation.finished));
    const context = new OffscreenCanvas(2, 1).getContext("2d", { willReadFrequently: true });
    context.fillStyle = getComputedStyle(button).color;
    context.fillRect(0, 0, 1, 1); // Text sample; the adjacent pixel has only the background.
    for (let node = button; node; node = node.parentElement) {
      const style = getComputedStyle(node);
      if (style.backgroundImage !== "none" && context.getImageData(1, 0, 1, 1).data[3] !== 255) {
        throw new Error("Expected a flat background behind " + button.textContent);
      }
      context.globalCompositeOperation = "destination-over";
      context.fillStyle = style.backgroundColor;
      context.fillRect(0, 0, 2, 1);
      context.globalCompositeOperation = "destination-in";
      context.fillStyle = "rgba(0,0,0," + style.opacity + ")";
      context.fillRect(0, 0, 2, 1);
    }
    const pixels = context.getImageData(0, 0, 2, 1).data;
    if (pixels[7] !== 255) throw new Error("Unresolved background behind " + button.textContent);
    const luminance = offset => {
      const [r, g, b] = Array.from(pixels.slice(offset, offset + 3), value => {
        const s = value / 255;
        return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
      });
      return 0.2126 * r + 0.7152 * g + 0.0722 * b;
    };
    const text = luminance(0), background = luminance(4);
    return { label: button.innerText, active: button.classList.contains("active"),
      ratio: (Math.max(text, background) + 0.05) / (Math.min(text, background) + 0.05) };
  })));
  for (const { label, active, ratio } of results) {
    if (ratio < 4.5) failures.push(`${width}px ${label} (active=${active}): ${ratio.toFixed(2)}:1`);
  }
}

async function checkVaultMenu(page, scope, screenshot) {
  const menu = scope.locator(".vault-utility-menu");
  const summary = menu.locator("summary");
  const status = page.locator("#workspace-sync-state");
  const notifications = page.locator("#workspace-notification-summary");
  const openMenus = page.locator("#cloud-workspace details[open]");
  await summary.press("Enter");
  assert.equal(await menu.evaluate(node => node.open), true);
  assert.equal(await summary.evaluate(node => getComputedStyle(node, "::after").display), "none",
    "an open Vault menu should hide its tooltip");
  const buttons = menu.locator("button:visible");
  assert.ok(await buttons.count() > 0);
  assert.ok(await buttons.evaluateAll(items => items.every(button => {
    const rect = button.getBoundingClientRect();
    return rect.height >= 42 && rect.left >= 0 && rect.right <= innerWidth;
  })), "Vault actions fit the viewport and are at least as tall as the menu trigger");
  if (screenshot) await page.screenshot({ path: screenshot });
  const hasAction = await menu.locator("button:enabled:visible").count() > 0;
  if (hasAction) {
    await page.keyboard.press("Tab");
    assert.equal(await menu.locator("button:focus").count(), 1);
  }
  await page.keyboard.press("Escape");
  assert.equal(await openMenus.count(), 0, "Escape dismisses Vault actions");
  assert.equal(await summary.evaluate(node => node === document.activeElement), true);

  if (hasAction) {
    await summary.press("Enter");
    await page.keyboard.press("Tab");
    await page.keyboard.press("Control+k");
    assert.equal(await page.locator("#workspace-command-dialog").isVisible(), true);
    await page.keyboard.press("Escape");
    assert.equal(await openMenus.count(), 0);
    assert.equal(await summary.evaluate(node => node === document.activeElement), true,
      "closing search returns to the visible trigger of the dismissed menu");
  }

  await summary.press("Space");
  assert.equal(await menu.evaluate(node => node.open), true);
  await page.keyboard.press("Shift+Tab");
  assert.equal(await openMenus.count(), 0, "leaving the menu by keyboard dismisses it");
  await summary.press("Enter");
  await status.click();
  assert.equal(await openMenus.count(), 1, "Vault actions must not cover sync status");
  assert.equal(await page.locator(".workspace-sync-panel").isVisible(), true);
  await notifications.evaluate(node => node.click()); // Activation without a preceding focus change.
  assert.equal(await openMenus.count(), 1, "notifications replace sync status");
  assert.equal(await page.locator(".workspace-notification-panel").isVisible(), true);
  await summary.press("Enter");
  assert.equal(await openMenus.count(), 1);
  assert.equal(await menu.evaluate(node => node.open), true);
  await page.locator("#workspace-title").click();
  assert.equal(await openMenus.count(), 0, "an outside click closes Vault actions");
}

test("Personal conflicts keep the warning, draft actions and Cancel visible on short screens", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 30000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, chromiumSandbox: true });
  const screenshots = process.env.SR_UX_SCREENSHOTS_DIR;
  const failures = [];
  try {
    if (screenshots) await mkdir(screenshots, { recursive: true });
    for (const [width, height, locale, theme, replaceHost] of [
      [1200, 700, "en", "graphite"], [844, 390, "ru", "light"],
      [390, 700, "en", "light"], [320, 568, "ru", "graphite"], [740, 360, "ru", "graphite"],
      [390, 650, "ru", "graphite", true], [390, 650, "en", "light", true],
    ]) {
      const page = await browser.newPage({ viewport: { width, height }, offline: true });
      await page.route("**/*", route => {
        const url = new URL(route.request().url());
        return url.origin === origin ? fulfillWorkspaceAsset(route, url) : route.abort();
      });
      await page.goto(origin);
      await page.evaluate(async ({ locale, theme }) => {
        document.documentElement.classList.remove("app-booting");
        document.documentElement.dataset.theme = theme;
        window.SelectiveRemoteI18n.setLocale(locale);
        const { initializeLocalVault, initializePortalNavigation } = await import("/app.js");
        const { initializeModernSelects } = await import("/modern-select.js");
        const vaultUI = await initializeLocalVault();
        const host = { id: "one", type: "host", data: { title: "Office", address: "office.invalid:3392", connectionType: "rdp", port: 3392 } };
        window.clearSyncConflict = (conflicted) => {
          if (conflicted) vaultUI.setConflictMode(true);
          vaultUI.clearConflictUI();
        };
        const records = [host];
        window.changeRemoteTitle = () => { records[0] = { ...host, data: { ...host.data, title: "Remote" } }; };
        window.replaceRemoteHost = () => {
          records[0] = { ...host, id: "two" };
          vaultUI.render();
        };
        window.writes = 0;
        vaultUI.useController({
          status: async () => "unlocked", document: () => ({ records }), upsert: async () => { window.writes += 1; },
        });
        initializePortalNavigation({ vaultUI }).sessionChanged({ id: "11111111-1111-4111-8111-111111111111", username: "synthetic" });
        await vaultUI.restoreModeFromLocalStatus();
        vaultUI.render();
        initializeModernSelects();
      }, { locale, theme });
      const menu = width > 880 ? ".workspace-sidebar" : ".workspace-mobile-nav";
      await page.locator(`${menu} [data-workspace-target="local-vault"]`).click();
      await page.locator("#local-vault-records h4").click();
      await page.locator("#host-detail-edit").click();
      const editor = page.locator("#local-record-editor-dialog");
      await editor.locator("#local-record-title").fill("Draft");
      await page.evaluate(() => window.changeRemoteTitle());
      for (const conflicted of [false, true]) {
        await page.evaluate(value => window.clearSyncConflict(value), conflicted);
        assert.equal(await editor.locator("#local-record-type").isDisabled(), true, "sync must not enable record type during an edit");
        assert.equal(await editor.locator("#local-host-port").isDisabled(), true, "the address controls the RDP port");
        assert.equal(await editor.locator("#local-host-port").inputValue(), "3392");
        assert.equal(await editor.locator("#local-record-title").inputValue(), "Draft");
      }
      const save = editor.locator("#local-record-save");
      await save.evaluate(node => node.scrollIntoView({ block: "nearest" }));
      const initial = await save.boundingBox();
      const clickSave = () => page.mouse.click(initial.x + initial.width / 3, initial.y + initial.height / 2);
      await clickSave();
      await editor.getByRole("alert").waitFor({ state: "visible" });
      assert.match(await editor.getByRole("alert").innerText(), locale === "ru" ? /Черновик/u : /draft/u);
      assert.equal(await editor.locator("#local-record-title").inputValue(), "Draft");
      if (screenshots && !replaceHost) await page.screenshot({ path: join(screenshots, `editor-conflict-${width}-${locale}-${theme}.png`) });
      // Playwright actions scroll into view automatically. Measure before touching the dialog again.
      const clipped = await editor.evaluate(dialog => {
        const box = dialog.getBoundingClientRect();
        return [...dialog.querySelectorAll(".record-form-actions > *")].filter(node => {
          const r = node.getBoundingClientRect();
          return !r.width || !r.height || r.top < box.top || r.bottom > box.bottom || r.left < box.left || r.right > box.right
            || !node.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
        }).map(node => node.id);
      });
      if (clipped.length) failures.push({ width, height, locale, theme, clipped });
      assert.equal(await page.evaluate(() => document.activeElement.id), "local-record-save");
      // A second click at Save's original position must never confirm or discard a draft.
      await clickSave();
      assert.equal(await page.evaluate(() => window.writes), 0);
      assert.equal(await editor.isVisible(), true);
      await save.focus();
      await page.keyboard.press("Enter");
      assert.equal(await page.evaluate(() => window.writes), 0, "a repeated Enter must not overwrite the remote edit");
      await page.keyboard.press("Tab");
      assert.equal(await page.evaluate(() => document.activeElement.id), "local-record-keep-draft");
      if (replaceHost) {
        // The old ID disappears while Apply has focus. A same-name host must not receive the draft.
        await page.evaluate(() => window.replaceRemoteHost());
        await page.keyboard.press("Enter");
        assert.match(await editor.getByRole("alert").innerText(), locale === "ru" ? /удалена/u : /deleted/u);
        assert.equal(await page.evaluate(() => document.activeElement.id), "local-record-feedback");
        if (screenshots) await page.screenshot({ path: join(screenshots, `editor-replaced-${width}-${locale}-${theme}.png`) });
        await page.keyboard.press("Enter");
        assert.equal(await editor.locator("#local-record-title").inputValue(), "Draft");
        assert.equal(await editor.isVisible(), true);
        assert.equal(await page.evaluate(() => window.writes), 0);
        await page.keyboard.press("Tab");
        assert.equal(await page.evaluate(() => document.activeElement.id), "local-record-save");
      }
      await page.keyboard.press("Tab");
      assert.equal(await page.evaluate(() => document.activeElement.id), "local-record-cancel");
      await page.keyboard.press("Enter");
      await editor.waitFor({ state: "hidden" });
      assert.equal(await page.evaluate(() => window.writes), 0);
      await page.close();
    }
    assert.deepEqual(failures, []);
  } finally { await browser.close(); }
});

test("Overview distinguishes pending Personal Vault creation from a lock and a lookup failure", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 30000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, chromiumSandbox: true });
  const screenshots = process.env.SR_UX_SCREENSHOTS_DIR;
  try {
    if (screenshots) await mkdir(screenshots, { recursive: true });
    const page = await browser.newPage({ offline: true });
    await page.route("**/*", route => {
      const url = new URL(route.request().url());
      return url.origin === origin ? fulfillWorkspaceAsset(route, url) : route.abort();
    });
    await page.goto(origin);
    await page.evaluate(async () => {
      document.documentElement.classList.remove("app-booting");
      const { initializeLocalVault, initializePortalNavigation } = await import("/app.js");
      const vaultUI = await initializeLocalVault();
      window.syntheticVault = vaultUI;
      initializePortalNavigation({ vaultUI }).sessionChanged({ id: "11111111-1111-4111-8111-111111111111", username: "synthetic" });
    });
    const notice = page.locator("#workspace-vault-notice");
    const changeState = state => page.evaluate(value => window.syntheticVault.mode(value), state);
    assert.equal(await notice.isHidden(), true, "initial lookup must not claim a lock");
    for (const [width, locale, theme] of [[1200, "en", "graphite"], [320, "ru", "light"]]) {
      await page.setViewportSize({ width, height: 900 });
      await page.evaluate(({ locale, theme }) => {
        document.documentElement.dataset.theme = theme;
        window.SelectiveRemoteI18n.setLocale(locale);
      }, { locale, theme });
      await changeState("enrollment_pending");
      assert.equal(await notice.isVisible(), true);
      assert.match(await notice.innerText(), locale === "ru" ? /Создание Personal Vault отложено/u : /creation is on hold/u);
      assert.equal(await notice.locator("p").innerText(), await page.locator("#local-vault-state-description").textContent());
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true);
      await notice.evaluate(element => element.scrollIntoView({ block: "center", behavior: "instant" }));
      if (screenshots) await page.screenshot({ path: join(screenshots, `overview-pending-${width}-${locale}-${theme}.png`) });
      for (const state of ["uninitialized", "restoring", "error", "reauthentication_required", "ownership_unverified"]) {
        await changeState(state);
        assert.equal(await notice.locator("strong").innerText(), await page.locator("#local-vault-state-title").textContent(), state);
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true, state);
      }
      await page.evaluate(() => {
        window.syntheticVault.useController({ status: async () => "unlocked", lock() {} });
        window.syntheticVault.mode("unlocked");
        document.querySelector("#local-vault-lock").click();
      });
      await page.waitForFunction(() => !document.querySelector("#local-vault-lock").disabled);
      assert.match(await notice.innerText(), locale === "ru" ? /Personal Vault заблокирован/u : /Personal Vault is locked/u);
      for (const state of ["waiting", "unlocked"]) {
        await changeState(state);
        assert.equal(await notice.isHidden(), true, state);
      }
    }
  } finally { await browser.close(); }
});

test("a Team retry stays above mobile navigation and returns focus to sync status", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 30000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH });
  try {
    const page = await browser.newPage();
    await page.route("**/*", route => {
      const url = new URL(route.request().url());
      return url.origin === origin ? fulfillWorkspaceAsset(route, url) : route.abort();
    });
    await page.goto(origin);
    await page.evaluate(async () => {
      document.documentElement.classList.remove("app-booting");
      const { initializePortalNavigation } = await import("/app.js");
      // Only model the available command. No Team controller or backend is attached.
      const source = document.querySelector("#team-vault-sync");
      source.hidden = false;
      source.disabled = false;
      window.retryCount = 0;
      source.addEventListener("click", () => { window.retryCount += 1; });
      initializePortalNavigation({}).sessionChanged({ id: "11111111-1111-4111-8111-111111111111", username: "synthetic" });
    });
    const status = page.locator("#workspace-sync-state");
    const retry = page.locator('[data-sync-retry="team"]');
    for (const [width, height, locale] of [[844, 390, "en"], [320, 568, "ru"], [768, 1024, "ru"], [881, 832, "ru"], [1440, 900, "ru"]]) {
      await page.setViewportSize({ width, height });
      await page.evaluate(value => window.SelectiveRemoteI18n.setLocale(value), locale);
      await page.locator("#workspace-notification-summary").press("Enter");
      const bell = await page.locator(".workspace-notification-panel").boundingBox();
      const nav = await page.locator(".workspace-mobile-nav").boundingBox();
      assert.ok(bell && bell.x >= 0 && bell.x + bell.width <= width && bell.y + bell.height <= (nav?.y ?? height),
        `notification panel must fit above navigation at ${width}×${height}`);
      await status.focus();
      assert.equal(await page.locator(".workspace-notification-panel").isHidden(), true);
      await page.keyboard.press("Enter");
      await page.locator('[data-sync-route="team"]').focus();
      await page.keyboard.press("Tab");
      assert.equal(await retry.evaluate(node => node === document.activeElement), true);
      await retry.scrollIntoViewIfNeeded();
      assert.ok(await retry.evaluate(button => {
        const rect = button.getBoundingClientRect();
        return [rect.left + 6, rect.left + rect.width / 2, rect.right - 6].every(x =>
          button.contains(document.elementFromPoint(x, rect.top + rect.height / 2)));
      }), `Team retry must be reachable at ${width}×${height}`);
      const previous = await page.evaluate(() => window.retryCount);
      if (width === 320) await retry.click();
      else await page.keyboard.press("Enter");
      assert.equal(await page.evaluate(() => window.retryCount), previous + 1);
      assert.equal(await retry.isHidden(), true);
      assert.equal(await status.evaluate(node => node === document.activeElement), true,
        "a dismissed retry returns focus to the visible status trigger");
    }
  } finally { await browser.close(); }
});

test("workspace navigation keeps the selected scope and record creation visible", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 60000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  const contrastFailures = [];
  const contextFailures = [];
  const screenshotDir = process.env.SR_UX_SCREENSHOTS_DIR;
  if (screenshotDir) await mkdir(screenshotDir, { recursive: true });

  try {
    for (const [width, theme, locale] of [
      [1440, "graphite", "ru"], [1440, "light", "en"],
      [390, "graphite", "en"], [320, "light", "ru"],
    ]) {
      const page = await browser.newPage({ viewport: { width, height: 900 } });
      const errors = [];
      page.on("pageerror", error => errors.push(error.message));
      const mac = locale === "ru";
      await page.addInitScript(platform => {
        Object.defineProperty(navigator, "userAgentData", { value: { platform } });
      }, mac ? "macOS" : "Windows");
      try {
        await page.route("**/*", async route => {
          const url = new URL(route.request().url());
          if (url.origin !== origin) return route.abort();
          await fulfillWorkspaceAsset(route, url);
        });
        await page.context().addCookies([{ name: "sr_theme", value: theme, url: origin }]);
        await page.goto(origin);
        await page.evaluate(locale => {
          document.documentElement.classList.remove("app-booting");
          window.SelectiveRemoteI18n.setLocale(locale);
        }, locale);
        assert.equal(await page.locator("html").getAttribute("data-theme"), theme);
        if (theme === "light") {
          await checkButtonContrast(page.locator('.access-actions [data-open-auth="registration"]:visible'), contrastFailures, width);
        }
        await page.evaluate(async () => {
          const { initializeLocalVault, initializePortalNavigation, initializeTeamWorkspace } = await import("/app.js");
          const { initializeModernSelects } = await import("/modern-select.js");
          const vault = await initializeLocalVault();
          const records = [];
          let failSave = true;
          vault.useController({
            status: async () => "unlocked",
            document: () => ({ records }),
            upsert: async ({ id, type, data }) => {
              if (failSave) { failSave = false; throw new Error("synthetic_storage_failure"); }
              const index = records.findIndex(record => record.id === id);
              const record = { id: id ?? crypto.randomUUID(), type, data, modifiedAt: Date.now() };
              if (index < 0) records.push(record);
              else records[index] = record;
            },
          });
          const teamWorkspace = initializeTeamWorkspace({ client: { session: () => null } });
          const nav = initializePortalNavigation({
            vaultUI: vault,
            teamUI: { setView: (view, filter) => {
              const team = document.querySelector("#team-vault");
              teamWorkspace.setView(view, filter);
              document.querySelector("#team-selected").hidden = false;
              document.querySelector("#team-vault-workspace").hidden = view !== "hosts";
              document.querySelector("#team-record-create").hidden = view !== "hosts";
              team.dataset.testFilter = filter;
            }},
          });
          document.dispatchEvent(new KeyboardEvent("keydown", { key: "k", ctrlKey: true, bubbles: true }));
          if (document.querySelector("#workspace-command-dialog").open) throw new Error("signed_out_workspace_shortcut");
          nav.sessionChanged({ id: "11111111-1111-4111-8111-111111111111", username: "synthetic" });
          window.syntheticVault = vault;
          await vault.restoreModeFromLocalStatus();
          vault.render();
          initializeModernSelects();
        });

        const overviewCreate = page.locator("#workspace-create");
        const personal = page.locator("#local-vault");
        const create = page.locator("#local-record-create");
        const editor = page.locator("#local-record-editor-dialog");
        const team = page.locator("#team-vault");
        const type = editor.locator("#local-record-type");
        const title = editor.locator("#local-record-title");
        const personalScope = personal.locator('.host-scope-switcher [data-workspace-target="local-vault"]');
        const teamScope = team.locator('.host-scope-switcher [data-workspace-target="team-vault"]');
        const menu = width > 880 ? ".workspace-sidebar" : ".workspace-mobile-nav";
        const personalNav = page.locator(`${menu} [data-workspace-target="local-vault"]`);
        const teamNav = page.locator(`${menu} [data-workspace-target="team-vault"]`);
        if (width > 880) {
          const sidebar = page.locator(".workspace-sidebar");
          assert.equal(await sidebar.evaluate(node => node.tagName), "DIV");
          assert.equal(await sidebar.getByRole("navigation", { name: locale === "ru" ? "Разделы Cloud" : "Cloud sections" }).count(), 1);
          assert.equal(await sidebar.locator(".workspace-security-status small").textContent(),
            locale === "ru" ? "Содержимое Vault шифруется на устройстве" : "Vault contents are encrypted client-side");
        }
        assert.match(await overviewCreate.innerText(), locale === "ru" ? /личную/u : /personal/iu);
        const heading = page.locator("#workspace-title");
        const context = locale === "ru" ? "Обзор" : "Overview";
        if (await heading.evaluate(node => node.tagName) !== "H1" || !await heading.isVisible()
            || await page.title() !== `${context} · Selective Remote Cloud`) {
          contextFailures.push(`C9 ${width}px ${locale}: visible H1 and section-specific title`);
        }
        const command = page.locator("#workspace-command-open");
        assert.equal(await page.getByRole("button", { name: locale === "ru" ? "Поиск" : "Search", exact: true }).count(), 1);
        const hint = command.locator(".workspace-command-shortcut");
        const icon = command.locator(".workspace-command-icon");
        if (width <= 560 ? !await icon.isVisible() || await hint.isVisible()
            : !await hint.isVisible() || await hint.textContent() !== (mac ? "⌘K" : "Ctrl+K")) {
          contextFailures.push(`C7 ${width}px ${locale}: search affordance and platform hint`);
        }

        await page.evaluate(() => document.dispatchEvent(new CustomEvent("selective-remote:notification-source", {
          detail: { recipient: "11111111-1111-4111-8111-111111111111", group: "invitations", complete: true,
            at: new Date().toISOString(),
            observations: [{ kind: "invitation", scopeID: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
              sourceID: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb" }] },
        })));
        const notifications = page.locator("#workspace-notification-summary");
        await notifications.click();
        await page.locator('[data-notification-filter="sync"]').click();
        assert.equal(await page.locator("#workspace-notification-badge").innerText(), "1");
        const empty = await page.locator(".notification-empty").innerText();
        if (empty !== (locale === "ru" ? "В этом фильтре нет уведомлений." : "No notifications match this filter.")) {
          contextFailures.push(`C15 ${width}px ${locale}: ${empty}`);
        }
        await page.locator('[data-notification-filter="all"]').click();
        assert.match(await page.locator(".notification-card").innerText(), /Приглашение|Team invitation/u);
        await notifications.click();
        if (width <= 560) {
          const layout = await overviewCreate.evaluate(button => {
            const { left, right } = button.getBoundingClientRect();
            const toolbar = button.parentElement.getBoundingClientRect();
            const search = document.querySelector("#workspace-command-open").getBoundingClientRect();
            return { left, right, toolbarLeft: toolbar.left, toolbarRight: toolbar.right,
              searchRight: search.right, labelFits: button.scrollWidth <= button.clientWidth + 1 };
          });
          assert.ok(layout.left >= layout.toolbarLeft - 1 && layout.right <= layout.toolbarRight + 1,
            `the create button must fit the toolbar at ${width}px (${locale}): ${JSON.stringify(layout)}`);
          assert.ok(layout.searchRight <= layout.left + 1 && layout.labelFits,
            `the search button and full create label must fit side by side at ${width}px (${locale})`);
        }
        if (theme === "light") await checkButtonContrast(overviewCreate, contrastFailures, width);
        await overviewCreate.click();
        assert.equal(new URL(page.url()).pathname, "/app/personal-vault");
        assert.equal(await editor.isVisible(), true);
        assert.equal(await type.inputValue(), "");
        assert.equal(await type.evaluate(node => node === document.activeElement), true);
        assert.equal(await type.evaluate(node => getComputedStyle(node).appearance), "auto");
        assert.ok((await type.boundingBox()).height >= 44, "the native selector must fit a touch target");
        assert.match(await type.locator("option:checked").textContent(), locale === "ru" ? /Выберите тип/u : /Choose a type/iu);
        assert.equal(await title.isHidden(), true);
        assert.equal(await editor.locator("#local-record-save").isHidden(), true);
        const chooserBox = await editor.boundingBox();
        assert.ok(chooserBox.x >= 0 && chooserBox.x + chooserBox.width <= width + 1, "the chooser must fit the viewport");
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `choose-${width}-${locale}-${theme}.png`) });
        await type.press("h");
        assert.equal(await type.inputValue(), "host");
        await type.press("Tab");
        assert.equal(await title.evaluate(node => node === document.activeElement), true);
        await type.selectOption("snippet");
        assert.equal(await editor.locator("#local-snippet-folder-row").isVisible(), true);
        assert.equal(await editor.locator("#personal-host-fields").isHidden(), true);
        await page.keyboard.press("Escape");
        assert.equal(await editor.isHidden(), true);
        assert.equal(await create.evaluate(node => node === document.activeElement), true);
        assert.equal(await create.isVisible(), true, "the add action must be visible with the utility menu closed");
        await checkVaultMenu(page, personal, screenshotDir && join(screenshotDir, `personal-menu-${width}-${locale}-${theme}.png`));
        assert.equal(await overviewCreate.isHidden(), true, "one primary create action per workspace");
        assert.equal(await personalNav.getAttribute("aria-current"), "page");
        assert.equal(await personalScope.getAttribute("aria-current"), "page");
        await personalScope.click();
        assert.equal(new URL(page.url()).pathname, "/app/personal-vault");

        await personal.locator('#personal-vault-filters [data-record-filter="host"]').click();
        assert.equal(await personalNav.getAttribute("aria-current"), "page");
        assert.equal(await create.isVisible(), true);
        await create.click();
        assert.equal(await type.inputValue(), "host");
        await page.evaluate(() => window.syntheticVault.clearConflictUI());
        assert.equal(await type.isDisabled(), true);
        assert.equal(await title.evaluate(node => node === document.activeElement), true);
        await editor.locator("#local-record-title").fill("TEST-ONLY-CODEX-UX");
        await editor.locator("#local-record-target").fill("synthetic.example.test");
        await editor.locator("#local-record-save").click();
        const feedback = editor.getByRole("alert");
        await feedback.waitFor({ state: "visible" });
        assert.match(await feedback.innerText(), locale === "ru" ? /Не удалось сохранить/u : /could not save|couldn.t save/iu);
        assert.equal(await editor.locator("#local-record-title").inputValue(), "TEST-ONLY-CODEX-UX");
        const formBottom = await editor.locator(".record-form-actions").boundingBox();
        const finalField = await editor.locator("#local-host-description").boundingBox();
        assert.ok(formBottom.y >= finalField.y + finalField.height - 1, "feedback and actions must not obscure form fields");
        await editor.locator("#local-record-cancel").scrollIntoViewIfNeeded();
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `editor-${width}-${locale}-${theme}.png`) });
        await editor.locator("#local-record-save").click();
        await editor.waitFor({ state: "hidden" });
        await personal.getByText("TEST-ONLY-CODEX-UX", { exact: true }).first().click();
        const hostDialog = page.locator("#host-detail-dialog");
        assert.equal(await hostDialog.locator(".eyebrow").innerText(), "HOST · PERSONAL VAULT");
        await hostDialog.locator('button[type="submit"]').click();

        await personal.locator('#personal-vault-filters [data-record-filter="all"]').click();
        await create.click();
        await type.selectOption("host");
        const port = editor.locator("#local-host-port");
        const protocol = editor.locator("#local-host-protocol");
        const address = editor.locator("#local-record-target");
        await protocol.selectOption("rdp");
        await title.fill("TEST-ONLY-CODEX-RDP");
        await address.fill("desktop.example.invalid:65536");
        await editor.locator("#local-record-save").click();
        await feedback.waitFor({ state: "visible" });
        assert.match(await feedback.innerText(), locale === "ru" ? /порт от 1 до 65535/u : /port from 1 to 65535/u);
        assert.equal(await address.getAttribute("aria-invalid"), "true");
        assert.equal(await address.evaluate(node => node === document.activeElement), true);
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `rdp-${width}-${locale}-${theme}.png`) });
        await address.fill("[2001:db8::1]:3392");
        await page.evaluate(() => window.syntheticVault.clearConflictUI());
        assert.equal(await port.isDisabled(), true);
        assert.equal(await type.isEnabled(), true);
        assert.equal(await port.inputValue(), "3392");
        assert.equal(await feedback.isHidden(), true);
        assert.equal(await address.getAttribute("aria-invalid"), null);
        await address.fill("desktop.example.invalid:0");
        await editor.locator("#local-record-save").click();
        assert.equal(await address.getAttribute("aria-invalid"), "true");
        await protocol.selectOption("ssh");
        await page.evaluate(() => window.syntheticVault.clearConflictUI());
        assert.equal(await port.isEnabled(), true);
        await port.fill("65536");
        assert.equal(await port.evaluate(node => node.validity.rangeOverflow), true);
        await type.selectOption("snippet");
        assert.equal(await feedback.isHidden(), true);
        await title.fill("TEST-ONLY-CODEX-SWITCHED-SNIPPET");
        await editor.locator("#local-record-secret").fill("printf '%s' test-only");
        assert.equal(await editor.locator("form").evaluate(form => form.checkValidity()), true,
          "a hidden invalid Host port must not block a valid Snippet");
        await editor.locator("#local-record-save").click();
        await editor.waitFor({ state: "hidden" });
        await personal.getByText("TEST-ONLY-CODEX-SWITCHED-SNIPPET", { exact: true }).first().waitFor();
        await page.evaluate(() => {
          window.syntheticVault.setConflictMode(true);
          document.querySelector("#local-vault-conflicts").hidden = false;
        });
        assert.equal(await create.isDisabled(), true);
        await page.locator(`${menu} [data-workspace-target="workspace-overview"]`).click();
        await overviewCreate.click();
        assert.equal(await page.locator("#local-vault-conflicts-title").evaluate(node => node === document.activeElement), true);
        assert.equal(await editor.isHidden(), true);
        await page.evaluate(() => window.syntheticVault.clearConflictUI());
        assert.equal(await create.isEnabled(), true);

        await personal.getByRole("button", { name: /^(Изменить|Edit)$/u }).first().click();
        await editor.locator("#local-record-title").fill("TEST-ONLY-CODEX-UX-EDITED");
        await editor.locator("#local-record-save").click();
        await editor.waitFor({ state: "hidden" });
        const personalSearch = personal.locator("#personal-vault-search");
        await personalSearch.fill("absent.example.test");
        assert.equal(await personal.getByText("TEST-ONLY-CODEX-UX-EDITED", { exact: true }).count(), 0);
        await personalSearch.clear();
        await personal.getByText("TEST-ONLY-CODEX-UX-EDITED", { exact: true }).first().waitFor();
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `workspace-${width}-${locale}-${theme}.png`) });

        await personal.locator('#personal-vault-filters [data-record-filter="credential"]').click();
        await personalScope.click();
        assert.equal(new URL(page.url()).pathname, "/app/credentials");
        await personal.locator('.host-scope-switcher [data-workspace-target="team-vault"]').click();
        assert.equal(new URL(page.url()).pathname, "/app/team-credentials");
        assert.equal(await teamNav.getAttribute("aria-current"), "page");
        assert.equal(await teamScope.getAttribute("aria-current"), "page");
        await teamScope.click();
        assert.equal(new URL(page.url()).pathname, "/app/team-credentials");
        assert.equal(await personalNav.getAttribute("aria-current"), null);
        assert.equal(await page.locator("#team-record-create").isVisible(), true);
        await checkVaultMenu(page, team, screenshotDir && join(screenshotDir, `team-menu-${width}-${locale}-${theme}.png`));
        assert.equal(await team.locator('label[for="team-select"]').innerText(), locale === "ru" ? "Команда" : "Team");

        if (theme === "light") {
          const filters = team.locator("#team-resource-navigation nav button:visible");
          assert.equal(await filters.count(), 9, "both scopes, five resource types and two smart filters");
          await checkButtonContrast(filters, contrastFailures, width);
          for (const name of ["favorites", "recent"]) {
            const filter = team.locator(`[data-team-smart-filter="${name}"]`);
            await filter.click();
            assert.equal(await filter.evaluate(element => element.classList.contains("active")), true);
            await checkButtonContrast(filter, contrastFailures, width);
          }
        }
        await page.locator('#team-resource-navigation [data-workspace-target="local-vault"]').click();
        assert.equal(new URL(page.url()).pathname, "/app/credentials");

        await teamNav.click();
        await team.locator('#team-view-tabs [data-team-view="access"]').click();
        assert.equal(new URL(page.url()).pathname, "/app/team-access");
        assert.match(await page.locator("#workspace-title").textContent(), /Доступ|Access/u);
        if (await page.title() !== `${await heading.innerText()} · Selective Remote Cloud`) {
          contextFailures.push(`C9 ${width}px ${locale}: tab title follows Team Access`);
        }
        await team.locator('#team-view-tabs [data-team-view="teams"]').click();
        await page.goBack();
        assert.equal(await team.getAttribute("data-team-view"), "access");

        await page.keyboard.press("Control+k");
        const search = page.locator("#workspace-command-search");
        const commandDialog = page.locator("#workspace-command-dialog");
        const commandResults = commandDialog.getByRole("listbox", {
          name: locale === "ru" ? "Результаты поиска" : "Search results",
          exact: true,
        });
        assert.equal(await commandResults.count(), 1, `the results list has its own accessible name in ${locale}`);
        await search.fill(locale === "ru" ? "Настройки" : "Settings");
        await search.press("ArrowDown");
        assert.match(await page.locator(":focus").textContent(), /Настройки|Settings/u);
        await page.keyboard.press("ArrowUp");
        assert.equal(await search.evaluate(node => node === document.activeElement), true);
        await search.press("ArrowDown");
        await page.keyboard.press("Enter");
        assert.equal(new URL(page.url()).pathname, "/app/settings");
        assert.equal(await page.locator("#workspace-settings").isVisible(), true);

        await page.keyboard.press("Control+k");
        const commandOptions = commandResults.getByRole("option");
        await search.fill(locale === "ru" ? "команд" : "team");
        assert.ok(await commandOptions.count() > 1);
        assert.equal(await commandOptions.first().locator("strong").textContent(), locale === "ru" ? "Команды" : "Teams");
        await search.press("Enter");
        assert.equal(new URL(page.url()).pathname, "/app/teams", "search Enter runs the first result");
        assert.equal(await team.isVisible(), true);
        assert.equal(await commandDialog.isHidden(), true);

        await page.keyboard.press("Control+k");
        const unmatchedQuery = "TEST-ONLY-CODEX-NO-MATCH";
        await search.fill(unmatchedQuery);
        assert.equal(await commandOptions.count(), 0);
        assert.match(await commandDialog.innerText(), locale === "ru" ? /Ничего не найдено/u : /Nothing found/u);
        const historyLength = await page.evaluate(() => history.length);
        await search.press("Enter");
        assert.equal(await commandDialog.isVisible(), true, "search Enter with no results keeps the dialog open");
        assert.equal(await search.inputValue(), unmatchedQuery);
        assert.equal(await search.evaluate(node => node === document.activeElement), true);
        assert.equal(new URL(page.url()).pathname, "/app/teams");
        assert.equal(await page.evaluate(() => history.length), historyLength);

        await search.fill(locale === "ru" ? "Настройки" : "Settings");
        await search.press("Shift+Enter");
        assert.equal(await commandDialog.isVisible(), true);
        assert.equal(new URL(page.url()).pathname, "/app/teams");
        const composingEnterAccepted = await search.evaluate(node => node.dispatchEvent(new KeyboardEvent("keydown", {
          key: "Enter", bubbles: true, cancelable: true, isComposing: true,
        })));
        assert.equal(composingEnterAccepted, true, "Enter is reserved for composing text");
        assert.equal(await commandDialog.isVisible(), true);
        await search.press("Escape");
        if (await commandDialog.isVisible()) {
          // Search inputs can consume the first Escape to clear their text.
          assert.equal(await search.inputValue(), "");
          assert.equal(new URL(page.url()).pathname, "/app/teams");
          assert.equal(await page.evaluate(() => history.length), historyLength);
          await search.press("Escape");
        }
        assert.equal(await commandDialog.isHidden(), true);
        assert.equal(new URL(page.url()).pathname, "/app/teams");
        await personalNav.click();
        await page.evaluate(() => {
          const vault = window.syntheticVault;
          vault.useController({ status: async () => "unlocked", lock() {} });
          vault.setLockListener(async () => false);
        });
        await personal.locator("#local-vault-actions summary").click();
        await personal.locator("#local-vault-lock").click();
        await page.waitForFunction(() => document.querySelector("#local-vault").dataset.vaultState === "locked"
          && !document.querySelector("#local-vault-lock").disabled);
        assert.equal(await personal.locator("#local-vault-reauthenticate-form").isHidden(), true);
        assert.match(await personal.locator("#local-vault-message").innerText(),
          locale === "ru" ? /Не удалось подтвердить удаление/u : /could not be confirmed/u);
        assert.doesNotMatch(await personal.locator("#local-vault-state-description").innerText(),
          /Подтвердите пароль|Confirm your account password/u);
        await page.evaluate(async () => {
          const { publishSyncObservation } = await import("/app.js");
          window.syntheticVault.mode("enrollment_pending");
          publishSyncObservation(document, {
            scope: "personal", type: "selection", recipient: "11111111-1111-4111-8111-111111111111",
          });
          publishSyncObservation(document, {
            scope: "team", type: "result", recipient: "11111111-1111-4111-8111-111111111111",
            result: { status: "downloaded", revision: 3 },
          });
        });
        assert.match(await personal.locator("#local-vault-state-title").innerText(),
          locale === "ru" ? /Создание Personal Vault/u : /creation is on hold/u);
        assert.equal(await personal.locator("#local-vault-message").textContent(), "");
        assert.match(await personal.locator("#local-vault-state-description").innerText(),
          locale === "ru" ? /вкладку/u : /tab open/u);
        assert.equal(await personal.locator("#local-vault-reauthenticate-form").isHidden(), true);
        assert.equal(await page.locator("#workspace-sync-state span").innerText(),
          locale === "ru" ? "Командный Vault синхронизирован" : "Team Vault synced");
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `pending-${width}-${locale}-${theme}.png`) });
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true);
        assert.deepEqual(errors, []);
      } finally { await page.close(); }
    }
    assert.deepEqual(contrastFailures, [], "light controls require at least 4.5:1 text contrast");
    assert.deepEqual(contextFailures, [], "workspace headings, search and filters expose their context");
  } finally { await browser.close(); }
});

test("the mobile account dialog focuses the selected heading and restores its opener on dismissal", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 45000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    for (const [width, theme, locale] of [[320, "light", "ru"], [390, "graphite", "en"]]) {
      const page = await browser.newPage({ viewport: { width, height: 900 }, hasTouch: true, isMobile: true });
      try {
        await page.route("**/*", async route => {
          const url = new URL(route.request().url());
          if (url.origin !== origin) return route.abort();
          await fulfillWorkspaceAsset(route, url);
        });
        await page.context().addCookies([{ name: "sr_theme", value: theme, url: origin }]);
        await page.goto(origin);
        await page.evaluate(async locale => {
          document.documentElement.classList.remove("app-booting");
          window.SelectiveRemoteI18n.setLocale(locale);
          const { initializePortalNavigation } = await import("/app.js");
          initializePortalNavigation().sessionChanged({ id: "synthetic-fixture", username: "synthetic" });
        }, locale);

        const more = page.locator("#workspace-mobile-account-open");
        const dialog = page.locator("#workspace-mobile-account");
        const sections = [
          ["settings", locale === "ru" ? "Настройки аккаунта" : "Account settings"],
          ["devices", locale === "ru" ? "Устройства доступа" : "Access devices"],
          ["about", locale === "ru" ? "О проекте" : "About"],
        ];
        for (const [section, name] of sections) {
          await more.press("Enter");
          await dialog.locator(`[data-workspace-target="workspace-${section}"]`).press("Enter");
          const heading = page.locator(`#workspace-${section}`).getByRole("heading", { name, level: 2, exact: true });
          assert.equal(await dialog.isHidden(), true);
          assert.equal(new URL(page.url()).pathname, `/app/${section}`);
          assert.equal(await heading.isVisible(), true);
          assert.equal(await heading.evaluate(node => node === document.activeElement), true, `${locale} ${section} receives focus`);
        }

        await more.dispatchEvent("click"); // Some browsers activate a button without first focusing it.
        await page.keyboard.press("Escape");
        assert.equal(await dialog.isHidden(), true);
        assert.equal(await more.evaluate(node => node === document.activeElement), true, "Escape restores focus to More");

        await more.tap();
        await dialog.getByRole("button", { name: locale === "ru" ? "Закрыть" : "Close", exact: true }).tap();
        assert.equal(await dialog.isHidden(), true);
        assert.equal(await more.evaluate(node => node === document.activeElement), true, "Close restores focus to More");
      } finally { await page.close(); }
    }
  } finally { await browser.close(); }
});

test("Back and Forward restore Cloud workspace panels after an auth-link entry", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 45000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    for (const [mode, width, theme, locale] of [
      ["login", 1440, "graphite", "en"],
      ["registration", 390, "light", "ru"],
    ]) {
      const page = await browser.newPage({ viewport: { width, height: 900 } });
      try {
        await page.route("**/*", async route => {
          const url = new URL(route.request().url());
          if (url.origin !== origin) return route.abort();
          await fulfillWorkspaceAsset(route, url);
        });
        await page.goto(`${origin}/?auth=${mode}`);
        await page.evaluate(async ({ mode, theme, locale }) => {
          document.documentElement.classList.remove("app-booting");
          document.documentElement.dataset.theme = theme;
          window.SelectiveRemoteI18n.setLocale(locale);
          const { initializePortalNavigation } = await import("/app.js");
          const nav = initializePortalNavigation({
            showAuthMode(value) {
              if (value !== mode) throw new Error("unexpected_auth_mode");
            },
          });
          nav.sessionChanged({ id: "synthetic-fixture", username: "synthetic" });
        }, { mode, theme, locale });

        const menu = width > 880 ? ".workspace-sidebar" : ".workspace-mobile-nav";
        const personalLink = page.locator(`${menu} [data-workspace-target="local-vault"]`);
        const teamLink = page.locator(`${menu} [data-workspace-target="team-vault"]`);
        const personalPanel = page.locator("#local-vault");
        const teamPanel = page.locator("#team-vault");

        await personalLink.click();
        await teamLink.click();
        assert.equal(new URL(page.url()).pathname, "/app/teams", mode);
        assert.equal(await teamPanel.isVisible(), true, mode);

        await page.goBack();
        assert.equal(new URL(page.url()).pathname, "/app/personal-vault", mode);
        assert.equal(await personalPanel.isVisible(), true, `Back restores Personal Vault after ${mode}`);
        assert.equal(await teamPanel.isHidden(), true, mode);
        assert.equal(await personalLink.getAttribute("aria-current"), "page", mode);

        await page.goForward();
        assert.equal(new URL(page.url()).pathname, "/app/teams", mode);
        assert.equal(await teamPanel.isVisible(), true, `Forward restores Teams after ${mode}`);
        assert.equal(await personalPanel.isHidden(), true, mode);
        assert.equal(await teamLink.getAttribute("aria-current"), "page", mode);
      } finally { await page.close(); }
    }
  } finally { await browser.close(); }
});

test("a stale Cloud tab offers one manual reload, warns about edits and never confirms a failed logout", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 60000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, chromiumSandbox: true });
  const screenshots = process.env.SR_UX_SCREENSHOTS_DIR;
  try {
    if (screenshots) await mkdir(screenshots, { recursive: true });
    for (const [locale, theme, width] of [["ru", "graphite", 390], ["en", "light", 390],
      ["ru", "light", 1280], ["en", "graphite", 1280]]) {
      const page = await browser.newPage({ offline: true, locale, viewport: { width, height: 844 } });
      page.setDefaultTimeout(6000);
      const ru = locale === "ru";
      let documents = 0, attempts = 0, exits = 0;
      let loginStatus = 426, logoutStatus = 426;
      const errors = [];
      page.on("pageerror", error => errors.push(error.name));
      await page.route("**/*", async route => {
        const request = route.request(), url = new URL(request.url());
        if (url.origin !== origin) return route.abort();
        if (request.resourceType() === "document") documents++;
        if (!url.pathname.startsWith("/v1/")) return fulfillWorkspaceAsset(route, url, { startPortal: true });
        if (url.pathname === "/v1/meta") return route.fulfill({ json: { apiVersion: 1, registrationEnabled: false } });
        if (url.pathname === "/v1/me") return route.fulfill({ status: 401, json: { error: "unauthorized" } });
        if (url.pathname === "/v1/auth/browser/login") {
          attempts++;
          if (loginStatus !== 200) return route.fulfill({ status: loginStatus,
            json: { error: loginStatus === 426 ? "cloud_upgrade_required" : "invalid_credentials" } });
          return route.fulfill({ headers: { "X-Selective-Session-Binding": crypto.randomUUID() },
            json: { user: { id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", username: "example", email: "qa@example.invalid" },
              deviceID: request.postDataJSON().device.id } });
        }
        if (url.pathname === "/v1/auth/logout") {
          exits++;
          return logoutStatus === 204 ? route.fulfill({ status: 204 }) :
            route.fulfill({ status: logoutStatus, json: { error: "cloud_upgrade_required" } });
        }
        return route.fulfill({ status: 503, json: {} });
      });
      const reload = page.locator("#cloud-login-reload");
      const message = page.locator("#cloud-account-message");
      const email = page.locator("#cloud-email");
      const screenshot = async state => {
        if (screenshots) await page.locator("#cloud-account").screenshot({
          path: join(screenshots, 'reload-' + [state, locale, theme, width].join('-') + '.png'), animations: "disabled" });
      };
      const submit = async () => {
        await email.fill("qa@example.invalid");
        await page.locator("#cloud-password").fill(crypto.randomUUID());
        await page.locator("#cloud-password").press("Enter");
      };
      const logout = async () => {
        if (width === 390) await page.locator("#workspace-mobile-account-open").click();
        await page.locator(width === 390 ? "#workspace-mobile-logout" : "#cloud-logout").click();
      };
      const checkAction = async () => {
        assert.equal(await reload.isVisible(), true, "missing manual reload");
        const warning = page.locator("#cloud-reload-warning");
        assert.equal(await warning.isVisible(), true, "warn before discarding edits");
        assert.match(await warning.innerText(), ru ? /несохранённые/iu : /unsaved/i);
        assert.equal(await reload.getAttribute("aria-describedby"), "cloud-reload-warning");
        await page.locator("#cloud-login-tab").focus();
        await page.keyboard.press("Tab");
        assert.equal(await reload.evaluate(node => node === document.activeElement), true);
        assert.equal(await reload.innerText(), ru ? "Обновить страницу" : "Reload page");
        assert.equal(await page.locator(".auth-icon").evaluate(icon => icon.offsetWidth === icon.offsetHeight), true);
        assert.equal(await reload.evaluate(node => getComputedStyle(node).outlineStyle !== "none"), true);
        assert.equal(await warning.evaluate(node => node.getBoundingClientRect().bottom <=
          document.querySelector("#cloud-login-reload").getBoundingClientRect().top), true);
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
        assert.equal(await reload.evaluate(node => node.getBoundingClientRect().right <= innerWidth), true);
      };
      await page.goto(origin + "/login?lang=" + locale);
      await page.waitForFunction(() => !document.documentElement.classList.contains("app-booting")
        || document.querySelector("#app-confirmation-dialog").open);
      const startup = page.locator("#app-confirmation-dialog[open]");
      if (await startup.isVisible()) await startup.locator("#app-confirmation-submit").click();
      await email.waitFor();
      await page.evaluate(theme => { document.documentElement.dataset.theme = theme; }, theme);
      assert.equal(await reload.isVisible(), false);
      await submit();
      await message.filter({ hasText: ru ? /несовместимы/ : /incompatible/i }).waitFor();
      await email.fill("draft@example.invalid");
      await checkAction();
      await screenshot("login");
      assert.equal(await email.inputValue(), "draft@example.invalid");
      assert.deepEqual([documents, attempts, exits], [1, 1, 0]);
      await Promise.all([page.waitForEvent("domcontentloaded"), page.keyboard.press("Enter")]);
      await email.waitFor();
      await page.evaluate(theme => { document.documentElement.dataset.theme = theme; }, theme);
      assert.equal(await reload.isVisible(), false);
      assert.deepEqual([documents, attempts, exits], [2, 1, 0]);
      loginStatus = 401;
      await submit();
      await message.filter({ hasText: ru ? /Неверная/ : /Incorrect/ }).waitFor();
      assert.equal(await reload.isVisible(), false);
      assert.equal(await page.locator("#cloud-reload-warning").isVisible(), false);
      loginStatus = 200;
      await submit();
      await logout();
      await message.filter({ hasText: ru ? /не удалось подтвердить|не подтверждён/iu : /could not confirm|not confirmed/i }).waitFor();
      await checkAction();
      assert.match(await message.innerText(), ru ? /аккаунт/iu : /account/i);
      assert.doesNotMatch(await message.innerText(), /несовместимы|incompatible/iu);
      await screenshot("logout");
      assert.deepEqual([documents, attempts, exits], [2, 3, 1]);
      logoutStatus = 204;
      await submit();
      await logout();
      await message.filter({ hasText: ru ? /завершён на сервере/ : /session ended on the server/ }).waitFor();
      assert.equal(await reload.isVisible(), false);
      assert.equal(await page.locator("#cloud-reload-warning").isVisible(), false);
      assert.deepEqual([documents, attempts, exits], [2, 4, 2]);
      assert.deepEqual(errors, []);
      await page.close();
    }
  } finally { await browser.close(); }
});

test("reloading a signed-in workspace page preserves Back and Forward history", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 30000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    const page = await browser.newPage({ viewport: { width: 1360, height: 900 }, locale: "ru-RU" });
    const binding = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
    const account = { id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", deviceID: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb" };
    const vault = { id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", revision: 0, envelopeVersion: null,
      wrappedKey: null, ciphertext: null, nonce: null, authTag: null, contentHash: null, updatedAt: null };

    await page.addInitScript(value => sessionStorage.setItem("selective-remote:browser-session-binding:v1", value), binding);
    await page.route("**/*", async route => {
      const request = route.request();
      const url = new URL(request.url());
      if (url.origin !== origin || request.method() !== "GET") return route.abort();
      if (url.pathname === "/v1/meta") return route.fulfill({ json: { apiVersion: 1, registrationEnabled: false } });
      if (url.pathname === "/v1/me") return route.fulfill({ headers: { "X-Selective-Session-Binding": binding }, json: account });
      if (url.pathname === "/v1/vault") return route.fulfill({ json: vault });
      if (url.pathname.startsWith("/v1/")) return route.fulfill({ status: 503, json: {} });
      return fulfillWorkspaceAsset(route, url, { startPortal: true });
    });

    const expectWorkspace = async (pathname, heading) => {
      assert.equal(new URL(page.url()).pathname, pathname);
      await page.getByRole("heading", { level: 1, name: heading, exact: true }).waitFor();
    };
    await page.goto(origin + "/app?lang=ru");
    await page.waitForFunction(() => !document.documentElement.classList.contains("app-booting")
      || document.querySelector("#app-confirmation-dialog").open);
    const startup = page.locator("#app-confirmation-dialog[open]");
    if (await startup.isVisible()) await startup.locator("#app-confirmation-submit").click();
    await expectWorkspace("/app", "Обзор");
    await page.locator('.workspace-sidebar [data-workspace-target="workspace-devices"]').click();
    await expectWorkspace("/app/devices", "Устройства");
    const historyLength = await page.evaluate(() => history.length);

    await page.reload();
    await expectWorkspace("/app/devices", "Устройства");
    assert.equal(await page.evaluate(() => history.length), historyLength, "reload adds no history entries");
    await page.goBack();
    await expectWorkspace("/app", "Обзор");
    await page.goForward();
    await expectWorkspace("/app/devices", "Устройства");
  } finally {
    await browser.close();
  }
});

test("Personal Vault opens a Cloud copy only after explicit recovery in the signed-in workspace", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 45000,
}, async () => {
  const account = { id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", email: "recovery@example.invalid",
    username: "recovery", displayName: "Synthetic recovery" };
  const deviceID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
  const binding = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
  const password = "synthetic-cloud-recovery-password";
  const recordTitle = "TEST-ONLY-CODEX-CLOUD-RECOVERY";
  const vaultKey = await generateVaultKey();
  const wrappedKey = await wrapVaultKey(vaultKey, `selective-remote:account-password:v1:${password}`);
  const payload = upsertVaultRecord(createEmptyVaultDocument(), {
    type: "host", data: { title: recordTitle, address: "recovery.example.invalid", protocol: "ssh", port: 22 }, deviceID,
  });
  const { baseRevision, ...wireEnvelope } = await encryptVaultPayload({ vaultKey, wrappedKey, payload, baseRevision: 3 });
  const remote = { id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", revision: baseRevision + 1,
    updatedAt: "2026-12-02T00:00:00.000Z", ...wireEnvelope };
  const screenshotDir = process.env.SR_UX_SCREENSHOTS_DIR;
  if (screenshotDir) await mkdir(screenshotDir, { recursive: true });
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    for (const [width, theme, locale, action] of [
      [390, "graphite", "ru", "Открыть копию из Cloud"],
      [390, "light", "en", "Open Cloud copy"],
      [1440, "light", "ru", "Открыть копию из Cloud"],
      [1440, "graphite", "en", "Open Cloud copy"],
    ]) {
      const page = await browser.newPage({ viewport: { width, height: 900 } });
      let startPortal = false, vaultUnavailable = false;
      const requests = [];
      const errors = [];
      page.on("pageerror", error => errors.push(error.message));
      try {
        await page.route("**/*", async route => {
          const request = route.request();
          const url = new URL(request.url());
          if (url.origin !== origin) return route.abort();
          if (!url.pathname.startsWith("/v1/")) return fulfillWorkspaceAsset(route, url, { startPortal });
          requests.push(`${request.method()} ${url.pathname}`);
          const headers = { "X-Selective-Session-Binding": binding };
          if (url.pathname === "/v1/meta") return route.fulfill({ headers: { "X-Selective-V1-Write-Fence": "1" }, json: {} });
          if (url.pathname === "/v1/me") return route.fulfill({ headers, json: { ...account, deviceID } });
          if (url.pathname === "/v1/auth/browser/login") {
            const body = request.postDataJSON();
            if (body.email !== account.email || body.password !== password || body.device?.id !== deviceID) {
              return route.fulfill({ status: 401, json: { error: "invalid_credentials" } });
            }
            return route.fulfill({ headers, json: { user: account, deviceID } });
          }
          if (url.pathname === "/v1/vault" && request.method() === "GET") {
            if (request.headers()["x-selective-session-binding"] !== binding) {
              return route.fulfill({ status: 401, json: { error: "unauthorized" } });
            }
            if (vaultUnavailable) return route.fulfill({ status: 503, json: {} });
            return route.fulfill({ json: remote });
          }
          return route.fulfill({ status: 404, json: {} });
        });
        await page.goto(`${origin}/app/personal-vault`);
        const legacy = await page.evaluate(async ({ binding, locale, theme }) => {
          document.documentElement.classList.remove("app-booting");
          document.documentElement.dataset.theme = theme;
          window.SelectiveRemoteI18n.setLocale(locale);
          sessionStorage.setItem("selective-remote:browser-session-binding:v1", binding);
          const { authorizeVaultStorageUpgrade } = await import("/vault-storage.js");
          const { createIndexedDBVaultRepository, createLocalVaultController } = await import("/vault-local.js");
          const { initializeCloudAccount, initializeLocalVault, initializePortalNavigation } = await import("/app.js");
          authorizeVaultStorageUpgrade();
          const repository = createIndexedDBVaultRepository();
          const oldVault = createLocalVaultController({ repository });
          await oldVault.create("synthetic-legacy-recovery-password");
          await oldVault.upsert({ type: "host", data: { title: "Unverified old Host", address: "legacy.example.invalid" } });
          oldVault.lock();
          const vaultUI = await initializeLocalVault({ repository });
          let navigation;
          const cloud = await initializeCloudAccount({ vaultUI, onSessionChange: user => navigation?.sessionChanged(user) });
          navigation = initializePortalNavigation({ vaultUI, showAuthMode: cloud.showAuth });
          navigation.sessionChanged(cloud.client.session());
          return repository.loadLegacyState();
        }, { binding, locale, theme });

        const personal = page.locator("#local-vault");
        const recovery = personal.locator("#local-vault-reauthenticate-form");
        const passwordInput = recovery.locator('input[type="password"]');
        const submit = recovery.getByRole("button", { name: action, exact: true });
        assert.equal(await personal.getAttribute("data-vault-state"), "ownership_unverified");
        assert.equal(await personal.locator("#local-vault-workspace").isHidden(), true);
        assert.equal(await submit.isVisible(), true);
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true);
        assert.equal(requests.some(request => request.endsWith(" /v1/vault")), false);
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `recovery-${width}-${locale}-${theme}.png`) });
        await passwordInput.fill(password);
        await passwordInput.press("Tab");
        assert.equal(await submit.evaluate(button => button === document.activeElement), true);
        await page.keyboard.press("Enter");
        try {
          await personal.getByText(recordTitle, { exact: true }).first().waitFor({ timeout: 8000 });
        } catch (error) {
          const state = await personal.getAttribute("data-vault-state");
          const message = await personal.locator("#local-vault-message").textContent();
          assert.fail(`Recovery stayed in ${state}: ${message}. Requests: ${requests.join(", ")}. ${error.message}`);
        }
        assert.equal(await personal.getAttribute("data-vault-state"), "unlocked");
        assert.equal(await personal.getByText("Unverified old Host", { exact: true }).count(), 0);
        assert.deepEqual(await page.evaluate(async () => {
          const { createIndexedDBVaultRepository } = await import("/vault-local.js");
          return createIndexedDBVaultRepository().loadLegacyState();
        }), legacy);
        assert.ok(requests.includes("POST /v1/auth/browser/login"));
        assert.ok(requests.includes("GET /v1/vault"));
        assert.equal(requests.includes("PUT /v1/vault"), false);
        // Reload through the real portal bootstrap, using the remembered local Vault.
        startPortal = true;
        requests.length = 0;
        await page.reload();
        await page.waitForFunction(() => !document.documentElement.classList.contains("app-booting"));
        await personal.getByText(recordTitle, { exact: true }).first().waitFor({ timeout: 5000 });
        assert.ok(requests.includes("GET /v1/vault"));
        assert.equal(requests.some(request => request.startsWith("PUT ")), false);
        assert.equal(await page.locator("#workspace-sync-state").getAttribute("data-state"), "current");
        assert.match(await page.locator("#workspace-sync-personal").textContent(), /· r4\b/u);
        assert.doesNotMatch(await page.locator("#workspace-sync-team").textContent(), /· r/u);
        if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `sync-restored-${width}-${locale}-${theme}.png`) });

        // A manual lock must offer the normal password form without requiring a reload.
        for (const reload of [false, true]) {
          requests.length = 0;
          await personal.locator("#local-vault-actions .vault-utility-menu summary").click();
          await personal.locator("#local-vault-lock").click();
          await page.waitForFunction(() => document.querySelector("#local-vault").dataset.vaultState === "locked"
            && !document.querySelector("#local-vault-lock").disabled);
          if (reload) await page.reload();
          else {
            assert.equal(await passwordInput.isVisible(), true, "Locked Vault must offer password confirmation");
            assert.equal(await recovery.getByRole("button").innerText(), locale === "ru"
              ? "Подтвердить пароль и открыть Vault" : "Confirm password and open Vault");
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true);
            if (screenshotDir) await page.screenshot({ path: join(screenshotDir, `locked-${width}-${locale}-${theme}.png`) });
          }
          await passwordInput.waitFor({ state: "visible", timeout: 5000 });
          assert.match(await page.locator("#workspace-sync-state").innerText(), /Личный Vault заблокирован|Personal Vault locked/u);
          await page.locator("#workspace-sync-state").click();
          assert.equal(await page.locator('[data-sync-retry="personal"]').isDisabled(), true);
          assert.equal(await page.locator('[data-sync-route="personal"]').isEnabled(), true);
          await page.locator('[data-sync-route="personal"]').click();
          assert.equal(await personal.locator("#local-vault-workspace").isHidden(), true);
          assert.equal(await personal.getByText(recordTitle, { exact: true }).count(), 0);
          assert.equal((await passwordInput.inputValue()).length, 0);
          assert.equal(requests.includes("POST /v1/auth/browser/login"), false);
          await passwordInput.fill(password);
          await passwordInput.press("Enter");
          await personal.getByText(recordTitle, { exact: true }).first().waitFor({ timeout: 5000 });
          await page.locator('#workspace-sync-state[data-state="current"]').waitFor({ state: "attached", timeout: 2500 });
          assert.match(await page.locator("#workspace-sync-personal").textContent(), /· r4\b/u);
          assert.equal(requests.filter(request => request === "POST /v1/auth/browser/login").length, 1);
          assert.equal(requests.some(request => request.startsWith("PUT ")), false);
        }

        // A cached record alone must not be presented as a confirmed revision.
        vaultUnavailable = true;
        requests.length = 0;
        await page.reload();
        await page.waitForFunction(() => !document.documentElement.classList.contains("app-booting"));
        await personal.getByText(recordTitle, { exact: true }).first().waitFor({ timeout: 5000 });
        assert.ok(requests.includes("GET /v1/vault"));
        assert.equal(await page.locator("#workspace-sync-state").getAttribute("data-state"), "error");
        assert.doesNotMatch(await page.locator("#workspace-sync-personal").textContent(), /· r/u);
        assert.deepEqual(errors, []);
      } finally { await page.close(); }
    }
  } finally { await browser.close(); }
});
