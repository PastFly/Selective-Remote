import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdir, readFile} from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
import {basename, extname, join} from 'node:path';

test('mobile public menu switches RU/EN in both themes without losing the page',
 {skip:!process.env.PLAYWRIGHT_MODULE||!process.env.CHROMIUM_PATH,timeout:30000},async()=>{
  const {chromium}=await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const html=(await readFile(new URL('../public/index.html',import.meta.url),'utf8'))
   .replace(/<script\b[^>]*>.*?<\/script>/gsu,'').replace(/<link[^>]+(?:stylesheet|preconnect|icon)[^>]*>/gu,'');
  const css=await readFile(new URL('../public/styles.css',import.meta.url),'utf8'),i18n=await readFile(new URL('../public/i18n.js',import.meta.url),'utf8');
  const browser=await chromium.launch({headless:true,executablePath:process.env.CHROMIUM_PATH,args:['--no-sandbox']});
  try{
   for(const theme of ['graphite','light'])for(const width of [320,390,560]){
    const page=await browser.newPage({viewport:{width,height:844},locale:'ru-RU'});
    try{
     await page.route('**/*',route=>route.fulfill({status:200,contentType:'text/html',body:'<!doctype html><html><body></body></html>'}));
     await page.goto('https://mobile-fixture.invalid/');await page.setContent(html);await page.addStyleTag({content:css});await page.addScriptTag({content:i18n});
     await page.evaluate(theme=>{document.documentElement.classList.remove('app-booting');document.documentElement.dataset.theme=theme;document.dispatchEvent(new Event('DOMContentLoaded'));},theme);
     await page.locator('.site-more summary').click();
     const mobile=page.locator('[data-locale-switch="public-mobile"]');
     assert.equal(await mobile.isVisible(),true,'mobile language selector must be visible in settings');
     await mobile.locator('[data-locale="en"]').click();assert.equal(await page.locator('html').getAttribute('lang'),'en');
     assert.equal(await mobile.locator('[data-locale="en"]').getAttribute('aria-pressed'),'true');
     await mobile.locator('[data-locale="ru"]').click();assert.equal(await page.locator('html').getAttribute('lang'),'ru');
     assert.equal(await mobile.locator('[data-locale="ru"]').getAttribute('aria-pressed'),'true');
     assert.equal(await page.locator('#public-actions').isVisible(),true);
    }finally{await page.close();}
   }
   const desktop=await browser.newPage({viewport:{width:1440,height:900},locale:'ru-RU'});
   try{await desktop.route('**/*',route=>route.fulfill({status:200,contentType:'text/html',body:'<!doctype html><html><body></body></html>'}));await desktop.goto('https://desktop-fixture.invalid/');await desktop.setContent(html);await desktop.addStyleTag({content:css});await desktop.addScriptTag({content:i18n});await desktop.evaluate(()=>{document.documentElement.classList.remove('app-booting');document.dispatchEvent(new Event('DOMContentLoaded'));});
    const desktopLocales = desktop.locator('[data-locale-switch="public"]');
    assert.equal(await desktopLocales.isVisible(),true);
    const gallery = desktop.locator('.product-gallery');
    assert.equal(await gallery.getByRole('img', {name: 'Синтетический макет Selective Remote для macOS'}).count(), 1);
    assert.equal(await gallery.getByRole('img', {name: 'Синтетический макет Selective Remote Cloud'}).count(), 1);
    assert.equal(await gallery.locator('[role="img"] :is(button, a[href], input, select, textarea, [tabindex], aside, nav)').count(), 0);
    await desktopLocales.getByRole('button', {name: 'EN', exact: true}).click();
    assert.equal(await gallery.getByRole('img', {name: 'Synthetic Selective Remote mockup for macOS'}).count(), 1);
    assert.equal(await gallery.getByRole('img', {name: 'Synthetic Selective Remote Cloud mockup'}).count(), 1);
    assert.equal(await desktop.locator('#hero-preview-overview').getByRole('tab').count(), 4);
    await desktop.locator('.site-more summary').click();assert.equal(await desktop.locator('[data-locale-switch="public-mobile"]').isVisible(),false);
   }finally{await desktop.close();}
  }finally{await browser.close();}
 });

test("the public Cloud gallery keeps its final host row above the footer as it reflows", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 30000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const origin = "http://127.0.0.1:41757";
  const types = { ".html": "text/html", ".css": "text/css", ".js": "text/javascript" };
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, serviceWorkers: "block" });
    page.setDefaultTimeout(8000);
    await page.route("**/*", async route => {
      const request = route.request();
      const url = new URL(request.url());
      if (url.origin !== origin || request.method() !== "GET") return route.abort();
      if (url.pathname === "/v1/me") return route.fulfill({ status: 401, json: {} });
      if (url.pathname === "/v1/meta") return route.fulfill({ json: { apiVersion: 1, registrationEnabled: false } });
      const file = url.pathname === "/" ? "index.html" : basename(url.pathname);
      const contentType = types[extname(file)];
      return contentType ? route.fulfill({ contentType, body: await readFile(new URL(`../public/${file}`, import.meta.url)) })
        : route.fulfill({ status: 404 });
    });

    await page.goto(`${origin}/?lang=en`);
    await page.locator('#app-confirmation-dialog[open] button[value="cancel"]').click();
    const frame = page.locator(".product-shot-browser .product-shot-frame");
    await frame.getByRole("img", { name: "Synthetic Selective Remote Cloud mockup" }).waitFor();

    for (const [width, columns] of [[1440, 2], [881, 2], [880, 1], [390, 1], [320, 1], [1440, 2]]) {
      await page.setViewportSize({ width, height: 900 });
      const layout = await frame.evaluate(frame => {
        const row = frame.querySelector(".product-mock-cloud article:last-of-type").getBoundingClientRect();
        const footer = frame.querySelector(".product-mock-cloud footer").getBoundingClientRect();
        const gallery = frame.closest(".product-gallery-grid");
        return {
          columns: getComputedStyle(gallery).gridTemplateColumns.split(" ").length,
          rowHeight: row.height, rowBottom: row.bottom,
          footerHeight: footer.height, footerTop: footer.top, footerBottom: footer.bottom,
          frameBottom: frame.getBoundingClientRect().bottom,
        };
      });
      assert.equal(layout.columns, columns, `gallery column count at ${width}px`);
      assert.ok(layout.rowHeight > 0 && layout.footerHeight > 0, `gallery row and footer remain visible at ${width}px`);
      assert.ok(layout.rowBottom < layout.footerTop, `host row overlaps the Cloud footer at ${width}px`);
      assert.ok(layout.footerBottom <= layout.frameBottom, `Cloud footer is clipped at ${width}px`);
    }
  } finally { await browser.close(); }
});


async function checkAccountFormLocaleSwitch(page, panel, state, representativeText) {
  const originalLocale = await page.locator("html").getAttribute("lang");
  const alternateLocale = originalLocale === "ru" ? "en" : "ru";
  const switcher = panel.locator('[data-locale-switch="account-form"]');
  assert.equal(await switcher.isVisible(), true, "the active account screen has a language switch");
  const initialText = await representativeText.innerText();
  const values = () => state.locator("input").evaluateAll(inputs => inputs.map(input => input.value));
  const draft = await values();
  const url = new URL(page.url());
  const entries = await page.evaluate(() => history.length);
  for (const locale of [alternateLocale, originalLocale]) {
    const button = switcher.getByRole("button", { name: locale.toUpperCase(), exact: true });
    const box = await button.boundingBox();
    assert.ok(box && box.x >= 0 && box.x + box.width <= page.viewportSize().width);
    await button.press("Enter");
    assert.equal(await button.evaluate(node => node === document.activeElement), true);
    assert.equal(await button.getAttribute("aria-pressed"), "true");
    assert.equal(await switcher.getAttribute("aria-label"), locale === "ru" ? "Язык" : "Language");
    assert.equal(await page.locator("html").getAttribute("lang"), locale);
    assert.equal(await state.isVisible(), true);
    assert.deepEqual(await values(), draft);
    url.searchParams.set("lang", locale);
    assert.equal(page.url(), url.href);
    assert.equal(await page.evaluate(() => history.length), entries);
    assert.equal((await representativeText.innerText()) === initialText, locale === originalLocale);
  }
}

test("public account actions fit the header and support keyboard navigation and recovery", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 45000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const origin = "https://cloud-account-fixture.invalid";
  const types = { ".html": "text/html", ".css": "text/css", ".js": "text/javascript" };
  const screenshotDir = process.env.SR_UX_SCREENSHOTS_DIR;
  if (screenshotDir) await mkdir(screenshotDir, { recursive: true });
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    for (const [width, theme, locale] of [
      [320, "light", "ru"], [560, "graphite", "en"], [561, "light", "ru"], [768, "graphite", "ru"],
      [880, "light", "en"], [881, "graphite", "en"], [1440, "light", "en"],
    ]) {
      const page = await browser.newPage({ viewport: { width, height: 900 } });
      const errors = [];
      const recoveryRequests = [];
      page.on("pageerror", error => errors.push(error.message));
      try {
        await page.route("**/*", async route => {
          const url = new URL(route.request().url());
          if (url.origin !== origin) return route.abort();
          if (url.pathname === "/v1/auth/request-password-reset") {
            recoveryRequests.push({ method: route.request().method(), body: route.request().postDataJSON() });
            return route.fulfill({ status: 202, json: { accepted: true } });
          }
          if (url.pathname === "/v1/me") return route.fulfill({ status: 401, json: {} });
          const file = ["/", "/login"].includes(url.pathname) ? "index.html" : basename(url.pathname);
          const type = types[extname(file)];
          if (!type) return route.fulfill({ status: 404 });
          let body = await readFile(new URL(`../public/${file}`, import.meta.url), "utf8");
          if (file === "index.html") body = body.replace(/\s*<script type="module" src="\/app\.js[^"]*"><\/script>/u, "");
          if (file === "app.js") body = body.slice(0, body.lastIndexOf('\nif (typeof document !== "undefined") {'));
          await route.fulfill({ contentType: type, body });
        });
        const initializeFixture = () => page.evaluate(async theme => {
          document.documentElement.classList.remove("app-booting");
          document.documentElement.dataset.theme = theme;
          const { initializeCloudAccount, initializeLocalVault, initializePortalNavigation } = await import("/app.js");
          const vaultUI = await initializeLocalVault();
          const account = await initializeCloudAccount({ vaultUI, metadata: { registrationEnabled: true } });
          const nav = initializePortalNavigation({ vaultUI, showAuthMode: account.showAuth });
          nav.sessionChanged(account.client.session());
        }, theme);
        await page.goto(`${origin}/?lang=${locale}`);
        await initializeFixture();

        const signIn = page.locator('#public-actions [data-open-auth="login"]');
        const signUp = page.locator('#public-actions [data-open-auth="registration"]');
        for (const action of [signIn, signUp]) {
          assert.equal(await action.isVisible(), true, `both account actions must be visible at ${width}px`);
          const box = await action.boundingBox();
          assert.ok(box.x >= 0 && box.x + box.width <= width, `account action must fit at ${width}px`);
          const height = await action.evaluate(element => element.offsetHeight);
          assert.ok(height >= 44, `account action touch target is ${height}px at ${width}px`);
        }
        if (width > 560 && width <= 880) {
          const navBox = await page.locator(".site-nav").boundingBox();
          assert.ok((await signIn.boundingBox()).y < navBox.y, `account actions must sit above section links at ${width}px`);
        }
        assert.match(await signIn.innerText(), locale === "en" ? /Sign in/iu : /Войти/u);
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true);

        if (screenshotDir && width === 768) {
          await page.locator("#site-brand").screenshot({ path: join(screenshotDir, "public-header-768-ru-graphite.png") });
        }
        await signIn.click();
        assert.equal(new URL(page.url()).pathname, "/login");
        const login = page.locator("#cloud-login-tab");
        const register = page.locator("#cloud-register-tab");
        const active = element => element.evaluate(node => node === document.activeElement);
        const loginForm = page.locator("#cloud-login-form");
        const registrationForm = page.locator("#cloud-registration-form");
        const recoveryForm = page.locator("#cloud-recovery-form");
        assert.equal(await login.getAttribute("aria-selected"), "true");
        assert.equal(await active(loginForm.locator("#cloud-email")), true);
        await page.keyboard.press("Shift+Tab");
        assert.equal(await active(login), true, "only the selected tab must be in the tab order");
        await page.keyboard.press("ArrowRight");
        assert.equal(await active(register), true);
        assert.equal(await register.getAttribute("aria-selected"), "true");
        assert.equal(new URL(page.url()).searchParams.get("auth"), "registration");
        assert.equal(await register.evaluate(node => getComputedStyle(node).outlineStyle), "solid");
        if (screenshotDir && width === 320) {
          await page.locator("#cloud-account").screenshot({ path: join(screenshotDir, "public-account-320-ru-light.png") });
        }
        assert.equal(await login.getAttribute("tabindex"), "-1");
        assert.equal(await loginForm.isHidden(), true);
        assert.equal(await registrationForm.isVisible(), true);
        assert.equal(await registrationForm.locator('button[type="submit"]').isEnabled(), true);
        await page.keyboard.press("Tab");
        assert.equal(await active(registrationForm.locator("#cloud-registration-name")), true);
        await page.keyboard.press("Shift+Tab");
        await page.keyboard.press("ArrowRight");
        assert.equal(await active(login), true, "ArrowRight wraps to the first tab");
        await page.keyboard.press("ArrowLeft");
        assert.equal(await active(register), true, "ArrowLeft wraps to the last tab");
        await page.keyboard.press("Home");
        assert.equal(await active(login), true);
        await page.keyboard.press("End");
        assert.equal(await active(register), true);
        for (const tab of [login, register]) {
          const panel = page.locator(`#${await tab.getAttribute("aria-controls")}`);
          assert.equal(await panel.getAttribute("role"), "tabpanel");
          assert.equal(await panel.getAttribute("aria-labelledby"), await tab.getAttribute("id"));
        }
        await page.keyboard.press("ArrowLeft");
        await page.locator("#cloud-show-recovery").click();
        assert.equal(await login.getAttribute("aria-selected"), "true");
        assert.equal(await recoveryForm.isVisible(), true);
        const recoveryEmail = recoveryForm.locator("#cloud-recovery-email");
        assert.equal(await active(recoveryEmail), true);
        await recoveryEmail.fill("test-only-codex@example.test");
        await recoveryForm.locator('button[type="submit"]').click();
        await page.locator("#cloud-account-message.success").waitFor();
        assert.deepEqual(recoveryRequests, [{ method: "POST", body: { email: "test-only-codex@example.test" } }]);
        await page.locator("#cloud-hide-recovery").click();
        assert.equal(await active(loginForm.locator("#cloud-email")), true);
        assert.equal(await recoveryForm.isHidden(), true);
        await page.locator("#cloud-auth-back").click();
        await signUp.click();
        assert.equal(await register.getAttribute("aria-selected"), "true");
        assert.equal(await active(registrationForm.locator("#cloud-registration-name")), true);
        if (width === 320 || width === 1440) {
          assert.equal(new URL(page.url()).searchParams.get("auth"), "registration");
          await page.goBack();
          assert.equal(await signUp.isVisible(), true);
          await page.goForward();
          assert.equal(await register.getAttribute("aria-selected"), "true");
          assert.equal(await registrationForm.isVisible(), true);
        }
        if (width === 320 || width === 1440) {
          const account = page.locator("#cloud-account");
          await registrationForm.locator("#cloud-registration-name").fill("Synthetic Tester");
          await registrationForm.locator("#cloud-registration-email").fill("test@example.test");
          await checkAccountFormLocaleSwitch(page, account, registrationForm, registrationForm.locator("label").first());
          assert.equal(await register.getAttribute("aria-selected"), "true");

          await login.click();
          await loginForm.locator("#cloud-email").fill("login@example.test");
          await loginForm.locator("#cloud-password").fill("synthetic-only-password");
          await checkAccountFormLocaleSwitch(page, account, loginForm, loginForm.locator("label").first());
          assert.equal(await login.getAttribute("aria-selected"), "true");

          await page.locator("#cloud-show-recovery").click();
          await recoveryEmail.fill("recover@example.test");
          await checkAccountFormLocaleSwitch(page, account, recoveryForm, recoveryForm.locator("label").first());
          assert.equal(await loginForm.isHidden(), true);
          assert.equal(recoveryRequests.length, 1, "changing language does not submit the form");
        }
        if (width === 320) {
          await page.goto(`${origin}/?lang=ru`);
          await initializeFixture();
          await signIn.click();
          await register.click();
          const locales = page.locator('#cloud-account [data-locale-switch="account-form"]');
          const expectLanguage = async language => {
            assert.equal(new URL(page.url()).searchParams.get("lang"), language);
            assert.equal(await page.locator("html").getAttribute("lang"), language);
          };
          await locales.getByRole("button", { name: "EN", exact: true }).click();
          await page.goBack();
          assert.equal(await login.getAttribute("aria-selected"), "true");
          await expectLanguage("ru");
          await page.goForward();
          assert.equal(await register.getAttribute("aria-selected"), "true");
          await expectLanguage("en");
          await locales.getByRole("button", { name: "RU", exact: true }).click();

          await page.goto(`${origin}/login?auth=registration&lang=EN`);
          await initializeFixture();
          await page.reload();
          await initializeFixture();
          assert.equal(await register.getAttribute("aria-selected"), "true");
          await expectLanguage("en");
        }
        assert.deepEqual(errors, []);
      } finally { await page.close(); }
    }
  } finally { await browser.close(); }
});

test("email links recover from a temporary request failure in the same tab", {
  skip: !process.env.PLAYWRIGHT_MODULE || !process.env.CHROMIUM_PATH,
  timeout: 30000,
}, async () => {
  const { chromium } = await import(pathToFileURL(process.env.PLAYWRIGHT_MODULE));
  const origin = "https://cloud-email-fixture.invalid";
  const types = { ".html": "text/html", ".css": "text/css", ".js": "text/javascript" };
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH, args: ["--no-sandbox"] });
  try {
    const page = await browser.newPage({ viewport: { width: 320, height: 844 } });
    page.setDefaultTimeout(8000);
    await page.context().addCookies([{ name: "sr_theme", value: "light", url: origin }]);
    const verification = { token: "synthetic-verification-token" };
    const reset = { token: "synthetic-reset-token", password: "synthetic-only-new-password" };
    const attempts = { verification: 0, reset: 0 };
    await page.route("**/*", async route => {
      const url = new URL(route.request().url());
      if (url.origin !== origin) return route.abort();
      if (url.pathname === "/v1/auth/verify-email") {
        const payload = route.request().postDataJSON();
        if (payload.token === "expired-verification-token") {
          return route.fulfill({ status: 400, json: { error: "invalid_verification_token" } });
        }
        assert.deepEqual(payload, verification);
        return ++attempts.verification === 1
          ? route.abort("failed") : route.fulfill({ status: 200, json: { verified: true } });
      }
      if (url.pathname === "/v1/auth/reset-password") {
        assert.deepEqual(route.request().postDataJSON(), reset);
        return ++attempts.reset === 1
          ? route.abort("failed") : route.fulfill({ status: 200, json: { reset: true } });
      }
      const file = url.pathname === "/" ? "index.html" : basename(url.pathname);
      const type = types[extname(file)];
      return type ? route.fulfill({ contentType: type, body: await readFile(new URL(`../public/${file}`, import.meta.url)) })
        : route.fulfill({ status: 404 });
    });

    await page.goto(`${origin}/?lang=ru#verify-email?token=${verification.token}`);
    const verify = page.locator("#email-verification");
    await page.locator("#email-verification.error").waitFor();
    assert.equal(await verify.getByRole("heading", { level: 1 }).count(), 1);
    assert.equal(await page.title(), `${await verify.locator("#verification-title").innerText()} · Selective Remote Cloud`);
    assert.equal(new URL(page.url()).hash, "");
    assert.match(await verify.locator("#verification-message").innerText(), /Повторите попытку в этой вкладке/u);
    await checkAccountFormLocaleSwitch(page, verify, verify, verify.locator("#verification-title"));
    assert.equal(attempts.verification, 1);
    await verify.getByRole("button", { name: "Повторить", exact: true }).click();
    await page.locator("#email-verification.success").waitFor();
    assert.equal(await verify.locator("#verification-retry").isHidden(), true);
    assert.equal(new URL(page.url()).hash, "");
    assert.equal(attempts.verification, 2);

    await page.goto(`${origin}/?lang=en#verify-email?token=expired-verification-token`);
    await verify.getByRole("heading", { name: "Invalid link" }).waitFor();
    assert.equal(await verify.locator("#verification-retry").isHidden(), true);

    await page.goto(`${origin}/?lang=en&source=reset#reset-password?token=${reset.token}`);
    const password = page.locator("#new-password");
    const confirmation = page.locator("#confirm-password");
    const save = page.locator("#password-reset-form button");
    await password.fill(reset.password);
    await confirmation.fill(reset.password);
    const resetPanel = page.locator("#password-reset");
    assert.equal(await resetPanel.getByRole("heading", { level: 1 }).count(), 1);
    assert.equal(await page.title(), "Set a new password · Selective Remote Cloud");
    await checkAccountFormLocaleSwitch(page, resetPanel, resetPanel.locator("form"), resetPanel.locator("#password-reset-title"));
    assert.equal(attempts.reset, 0);
    await save.click();
    await page.locator("#password-reset.error").waitFor();
    assert.match(await page.locator("#password-reset-message").innerText(), /Try again in this tab/u);
    assert.equal(new URL(page.url()).hash, "");
    assert.equal(await password.inputValue(), reset.password);
    assert.equal(await confirmation.inputValue(), reset.password);
    await save.click();
    await page.getByRole("heading", { name: "Password changed" }).waitFor();
    assert.equal(await page.locator("#password-reset.error").count(), 0);
    assert.equal(await page.evaluate(() => document.activeElement.id), "password-reset-title");
    assert.equal(await password.inputValue(), "");
    assert.equal(await confirmation.inputValue(), "");
    assert.equal(attempts.reset, 2);
  } finally { await browser.close(); }
});
