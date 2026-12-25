import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { runInNewContext } from "node:vm";
import * as app from "../public/app.js";

// Exercise the Personal dialog handlers while a background pull replaces the document.
const source = await readFile(new URL("../public/app.js", import.meta.url), "utf8");
function section(from, to, offset = source.indexOf("export async function initializeLocalVault(")) {
  const start = source.indexOf(from, offset);
  const end = source.indexOf(to, start);
  assert.ok(start > 0 && end > start);
  return source.slice(start, end);
}
const handlers = section("function personalRDPEndpoint(", "export function personalHostEditorValues(", 0)
  + section("function resetEditor(", "function clearConflictUI()")
  + section("function updateLabels()", "function render()")
  + section("function updateRDPPort()", 'target.addEventListener("input", updateRDPPort)')
  + section('recordForm.addEventListener("submit", async (event)', 'documentValue.querySelector("#personal-snippet-create")')
  + section('cancelButton.addEventListener("click"', 'search?.addEventListener("input"');

function host(title, port = 3391, extra = {}) {
  const address = "host.invalid:" + port;
  const profile = Buffer.from(JSON.stringify({ connectionType: "rdp", friendlyName: title, host: address, ...extra })).toString("base64url");
  return { id: "one", type: "host", data: { connectionType: "rdp", title, address, port, profile } };
}

function textarea() {
  // The browser exposes LF even when a native record contains CRLF.
  let value = "";
  return {
    get value() { return value; },
    set value(text) { value = text.replace(/\r\n?/gu, "\n"); },
  };
}

function editor(record) {
  let save, cancel;
  const writes = [];
  const fields = "workspace type title target hostProtocol hostPort hostUsername hostFolder hostTags snippetFolder saveButton editorTitle editorHint editorFeedback message"
    + " targetLabel secretLabel titleRow snippetFolderRow targetRow secretRow hostFields";
  const context = {
    ...app, ...Object.fromEntries(fields.split(" ").map(key => [key, { removeAttribute() {}, hasAttribute() { return false; }, focus() {} }])),
    secret: textarea(), hostDescription: textarea(), documentValue: { querySelector: () => ({}) },
    recordForm: { reset() {}, addEventListener(_, fn) { save = fn; } },
    cancelButton: { addEventListener(_, fn) { cancel = fn; } },
    keepDraftButton: { hidden: true },
    controller: { document: () => ({ records: record ? [record] : [] }), async upsert(value) { writes.push(value); } },
    conflictMode: false, savePending: false, editingRecordID: null, scopeGeneration: 0, editorDialog: null,
    editingBase: null, editorConflict: null, activeRecordFilter: "host",
    clearConflictUI() {}, render() {}, setText(el, msg) { el.textContent = msg; },
  };
  runInNewContext(handlers, context);
  if (record) context.beginEdit(record);
  else context.beginCreate();
  return {
    form: context, writes, pull(latest) { record = latest; }, cancel,
    submit: (submitter = context.saveButton) => save({ preventDefault() {}, submitter }),
  };
}

function endpoint(form, port) {
  form.target.value = "host.invalid:" + port;
  form.updateRDPPort();
}

function checkHost(record, title, port) {
  const profile = JSON.parse(Buffer.from(record.data.profile, "base64url").toString());
  assert.deepEqual([record.id, record.data.title, profile.friendlyName], ["one", title, title]);
  assert.deepEqual([record.data.port, record.data.address, profile.host], [port, "host.invalid:" + port, "host.invalid:" + port]);
  return profile;
}

test("Personal Host saves a port edit with the latest native name and profile options", async () => {
  for (const name of ["before", "after"]) {
    const e = editor(host(name));
    endpoint(e.form, 3392);
    e.pull(host("after", 3391, { extraOption: true }));
    await e.submit();
    assert.equal(checkHost(e.writes[0], "after", 3392).extraOption, true);
  }
});

test("Personal Host rename preserves a new native endpoint, including its embedded port", async () => {
  const e = editor(host("a"));
  e.form.title.value = "b";
  e.pull(host("a", 3392));
  await e.submit();
  checkHost(e.writes[0], "b", 3392);
});

function serial(title, path) {
  const profile = Buffer.from(JSON.stringify({ connectionType: "serial", friendlyName: title, serialDevicePath: path })).toString("base64url");
  return { id: "one", type: "host", data: { title, address: path, connectionType: "serial", profile } };
}

for (const conflict of [false, true]) {
  test(`Serial rename keeps a concurrent device path ${conflict ? "with" : "without"} a title conflict`, async () => {
    const e = editor(serial("old", "/dev/tty.a"));
    assert.equal(e.form.hostPort.disabled, true);
    e.form.title.value = "draft";
    e.pull(serial(conflict ? "remote" : "old", "/dev/tty.b"));
    await e.submit();
    if (conflict) {
      assert.equal(e.form.keepDraftButton.hidden, false);
      await e.submit(e.form.keepDraftButton);
    }
    assert.equal(e.writes.length, 1);
    const { data } = e.writes[0];
    assert.equal(data.title, "draft");
    assert.equal(data.address, "/dev/tty.b");
    assert.equal(JSON.parse(Buffer.from(data.profile, "base64url")).serialDevicePath, data.address);
  });
}

test("An inactive Serial port is not a concurrent device path edit", async () => {
  const e = editor(serial("old", "/dev/tty.a"));
  e.form.target.value = "/dev/tty.b";
  const latest = serial("remote", "/dev/tty.a");
  latest.data.port = 1;
  e.pull(latest);
  await e.submit();
  assert.equal(e.writes.length, 1);
  assert.equal(e.writes[0].data.title, "remote");
  assert.equal(e.writes[0].data.address, "/dev/tty.b");
});

test("Repairing an invalid native RDP port needs no concurrent edit confirmation", async () => {
  const e = editor(host("old", 70000));
  assert.equal(e.form.hostPort.value, "");
  endpoint(e.form, 3392);
  await e.submit();
  assert.equal(e.writes.length, 1);
  checkHost(e.writes[0], "old", 3392);
});

for (const [type, key] of [["snippet", "body"], ["forwarding", "configuration"], ["credential", "secret"], ["host", "description"]]) {
  test(`Personal ${type} edits native CRLF text once and detects real concurrent changes`, async () => {
    const record = text => ({ id: "one", type, data: { title: "old", address: "host.invalid", username: "user", destination: "destination", [key]: text } });
    const e = editor(record("first\r\nsecond"));
    const field = type === "host" ? e.form.hostDescription : e.form.secret;
    assert.equal(field.value, "first\nsecond");
    field.value += " edited";
    await e.submit();
    assert.equal(e.writes.length, 1);
    assert.equal(e.writes[0].data[key], "first\nsecond edited");

    const concurrent = editor(record("first\r\nsecond"));
    const draft = type === "host" ? concurrent.form.hostDescription : concurrent.form.secret;
    draft.value += " edited";
    concurrent.pull(record("first\r\nremote"));
    await concurrent.submit();
    assert.equal(concurrent.writes.length, 0);
    assert.equal(concurrent.form.keepDraftButton.hidden, false);
  });
}

test("Only explicit consent for the same conflict may replace another client's edit", async () => {
  const e = editor(host("a"));
  e.form.title.value = "draft";
  e.pull(host("b", 3392));
  await e.submit();
  await e.submit();
  assert.equal(e.writes.length, 0);
  assert.equal(e.form.title.value, "draft");
  assert.equal(e.form.keepDraftButton.hidden, false);
  assert.match(e.form.editorFeedback.textContent, /Черновик/u);
  e.pull(host("c", 3393));
  await e.submit(e.form.keepDraftButton);
  assert.equal(e.writes.length, 0);
  await e.submit(e.form.keepDraftButton);
  checkHost(e.writes[0], "draft", 3393);
  assert.equal(e.form.keepDraftButton.hidden, true);
});

test("Conflicting endpoint can be cancelled, reopened and retried without a stale override", async () => {
  const e = editor(host("a"));
  endpoint(e.form, 3392);
  e.pull(host("b", 3393));
  await e.submit();
  assert.equal(e.writes.length, 0);
  assert.equal(e.form.hostPort.value, "3392");
  e.cancel();
  assert.equal(e.form.keepDraftButton.hidden, true);
  e.form.beginEdit(host("b", 3393));
  assert.equal(e.form.hostPort.value, "3393");
  endpoint(e.form, 3394);
  await e.submit();
  checkHost(e.writes[0], "b", 3394);
});

test("Identical concurrent edits converge, deleted and replaced records stay untouched", async () => {
  const e = editor(host("a"));
  e.form.title.value = "same";
  e.pull(host("same"));
  await e.submit();
  checkHost(e.writes[0], "same", 3391);
  for (const latest of [null, { id: "one", type: "snippet", data: {} }]) {
    const stale = editor(host("a"));
    stale.pull(latest);
    await stale.submit();
    assert.equal(stale.writes.length, 0);
    assert.equal(stale.form.keepDraftButton.hidden, true);
    assert.match(stale.form.editorFeedback.textContent, /удалена/u);
  }
});

test("Personal snippet move preserves a concurrent body edit", async () => {
  const snippet = body => ({ id: "one", type: "snippet", data: { title: "example", body, category: "old" } });
  const e = editor(snippet("before"));
  e.form.snippetFolder.value = "new";
  e.pull(snippet("after"));
  await e.submit();
  assert.equal(e.writes[0].data.body, "after");
  assert.equal(e.writes[0].data.category, "new");
});

test("An edited draft must be reviewed again, and a new conflict cannot inherit approval", async () => {
  const e = editor(host("a"));
  e.form.title.value = "b";
  e.pull(host("c"));
  await e.submit();
  e.form.title.value = "d";
  await e.submit(e.form.keepDraftButton);
  assert.equal(e.writes.length, 0);
  e.form.title.value = "a";
  endpoint(e.form, 3392);
  await e.submit();
  checkHost(e.writes[0], "c", 3392);
});

test("Personal record creation has no editing base or client-supplied id", async () => {
  const e = editor(host("a"));
  e.cancel();
  e.form.beginCreate();
  e.form.title.value = "fresh";
  e.form.hostProtocol.value = "rdp";
  endpoint(e.form, 3392);
  await e.submit();
  assert.equal(e.writes[0].id, undefined);
  assert.equal(e.writes[0].data.port, 3392);
});
