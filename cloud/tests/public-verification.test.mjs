import assert from "node:assert/strict";
import test from "node:test";
import {
  consumePasswordResetFragment,
  consumeTeamInvitationFragment,
  consumeVerificationFragment,
  submitEmailVerification,
  submitPasswordReset,
} from "../public/app.js";

test("verification token is consumed from the fragment and immediately removed from browser history", () => {
  const replacements = [];
  const result = consumeVerificationFragment(
    { hash: "#verify-email?token=opaque-token", pathname: "/", search: "?source=email" },
    { replaceState(...values) { replacements.push(values); } },
  );

  assert.deepEqual(result, { present: true, token: "opaque-token" });
  assert.deepEqual(replacements, [[null, "", "/?source=email"]]);
  assert.equal(JSON.stringify(replacements).includes("opaque-token"), false);
});

test("unrelated and malformed fragments are never submitted as verification tokens", () => {
  const history = { replaceState() {} };
  assert.deepEqual(
    consumeVerificationFragment({ hash: "#features", pathname: "/", search: "" }, history),
    { present: false, token: null },
  );
  assert.deepEqual(
    consumeVerificationFragment({ hash: "#verify-email?token=", pathname: "/", search: "" }, history),
    { present: true, token: null },
  );
  assert.deepEqual(
    consumeVerificationFragment({ hash: `#verify-email?token=${"x".repeat(257)}`, pathname: "/", search: "" }, history),
    { present: true, token: null },
  );
});

test("browser submits the token only in a no-store JSON request", async () => {
  let request;
  await submitEmailVerification("opaque-token", async (...values) => {
    request = values;
    return { ok: true, async json() { return { verified: true }; } };
  });

  assert.equal(request[0], "/v1/auth/verify-email");
  assert.deepEqual(request[1], {
    method: "POST",
    headers: { Accept: "application/json", "Content-Type": "application/json" },
    body: JSON.stringify({ token: "opaque-token" }),
    cache: "no-store",
    credentials: "omit",
    referrerPolicy: "no-referrer",
  });
});

test("password reset token is removed from browser history before use", () => {
  const replacements = [];
  const result = consumePasswordResetFragment(
    { hash: "#reset-password?token=opaque-reset-token", pathname: "/", search: "?source=email" },
    { replaceState(...values) { replacements.push(values); } },
  );

  assert.deepEqual(result, { present: true, token: "opaque-reset-token" });
  assert.deepEqual(replacements, [[null, "", "/?source=email"]]);
  assert.equal(JSON.stringify(replacements).includes("opaque-reset-token"), false);
});

test("Team invitation token is removed from the fragment before authentication", () => {
  const replacements = [];
  const result = consumeTeamInvitationFragment(
    { hash: "#accept-team-invitation?token=opaque-team-token", pathname: "/", search: "" },
    { replaceState(...values) { replacements.push(values); } },
  );

  assert.deepEqual(result, { present: true, token: "opaque-team-token" });
  assert.deepEqual(replacements, [[null, "", "/"]]);
  assert.equal(JSON.stringify(replacements).includes("opaque-team-token"), false);
});

test("browser submits password reset secrets only in a no-store JSON request", async () => {
  let request;
  await submitPasswordReset("opaque-reset-token", "a new secure password", async (...values) => {
    request = values;
    return { ok: true, async json() { return { reset: true }; } };
  });

  assert.equal(request[0], "/v1/auth/reset-password");
  assert.deepEqual(request[1], {
    method: "POST",
    headers: { Accept: "application/json", "Content-Type": "application/json" },
    body: JSON.stringify({ token: "opaque-reset-token", password: "a new secure password" }),
    cache: "no-store",
    credentials: "omit",
    referrerPolicy: "no-referrer",
  });
});

for (const [name, submit, invalid] of [
  ["verification", fetchValue => submitEmailVerification("opaque-token", fetchValue), "invalid_verification_token"],
  ["reset", fetchValue => submitPasswordReset("opaque-reset-token", "a new secure password", fetchValue), "invalid_password_reset_token"],
]) {
  test(`${name} distinguishes an invalid link from an unavailable request`, async () => {
    await assert.rejects(
      submit(async () => ({ status: 400, ok: false, async json() { return { error: invalid }; } })),
      { message: invalid },
    );
    for (const transport of [
      async () => { throw new TypeError("network unavailable"); },
      async () => ({ status: 429, ok: false, async json() { return { error: "rate_limited" }; } }),
      async () => ({ status: 503, ok: false, async json() { return { error: "internal_error" }; } }),
      async () => ({ status: 502, ok: false, async json() { throw new SyntaxError("proxy error page"); } }),
      async () => ({ status: 200, ok: true, async json() { return {}; } }),
    ]) await assert.rejects(submit(transport), { message: "account_link_unavailable" });
  });
}
