import { createVaultPublicationClient, createIndexedDBPublicationRepository, renderPublishedVault, requestPublisherVerification, resolvePublicationDeviceKeyVersion, publicationCopy, closePublicationDialogs, isPublicationOfflineError, isPublicationAccessLoss } from "./vault-publication-client.js";
import { createAccessManager } from "./access-manager.js";
import { accessErrorCopy } from './access-copy.js';
import { createWholePublicationAccessDriver } from './whole-publication-flow.js';
import { createIndexedDBWholePublicationRepository } from './whole-publication-client.js';
import { accessAuditActionLabel } from "./access-audit.js";
import {
  createAccountDeviceCoordinator,
  createIndexedDBVaultRepository,
  createLocalVaultController,
  prepareAccountScopedVault,
} from "./vault-local.js";
import { authorizeVaultStorageUpgrade, openVaultStorage } from "./vault-storage.js";
import {
  capturePersonalVaultSession,
  createAuthenticatedVaultClient,
  loginWithDeviceConflictRetry,
  prepareInitialPersonalVaultEnrollment,
  registerWithDeviceConflictRetry,
  synchronizeVault,
} from "./vault-sync.js";
import {
  filterTeamSnippets, normalizeTeamSnippetFolder, renderTeamSnippetTree,
  teamSnippetFolder, teamSnippetFolderPaths, teamSnippetRecordData,
} from "./team-snippet-browser.js?v=188";
import { initializeModernSelects } from "./modern-select.js?v=194";
import {
  createIndexedDBTeamDeviceRepository,
  ensureTeamDeviceIdentity,
  teamDevicePublicKeyFingerprint,
} from "./team-vault-crypto.js";
import {
  createIndexedDBTeamVaultRepository,
  createTeamVaultController,
  provisionTeamVaultWrappers,
  rotateTeamVault,
  synchronizeTeamVault,
} from "./team-vault-sync.js";
import {
  deviceNotificationObservations, invitationNotificationObservations,
  syncNotificationDecision,
  committedAccessObservations,
} from "./notification-projection.js";
import { createNotificationCenter } from "./notification-center.js";
import { createIndexedDBDeviceTrustRepository } from "./device-trust-v1.js";
import { createBrowserDeviceTrustPanel } from "./device-trust-ui.js";
import { deviceTrustFailureCopy } from "./device-trust-copy.js";

const syncObservationEvent = "selective-remote:sync-observation";
const notificationSourceEvent = "selective-remote:notification-source";
const syncIssueCodes = new Set([
  "vault_write_temporarily_unavailable",
  "authentication_required", "local_vault_locked", "team_vault_locked", "recovery_passphrase_required",
  "team_vault_key_unavailable", "team_vault_rotation_required", "device_approval_required",
  "network_unavailable", "remote_revision_regressed", "team_vault_generation_changed",
  "invalid_remote_revision", "invalid_local_team_vault", "team_vault_storage_failed",
  "wrapper_provisioning_failed", "team_vault_legacy_conflict", "team_vault_stale_snapshot", "team_vault_operation_in_progress", "local_vault_owner_unverified",
  "legacy_vault_owner_unverified", "remote_wrapped_key_changed", "local_sync_recovery_required",
  "remote_history_unverified", "remote_same_revision_changed", "remote_vault_recovery_required",
  "team_vault_history_unverified", "team_vault_same_revision_changed", "team_vault_content_hash_mismatch",
  "team_vault_decryption_failed", "team_vault_membership_changed",
]);

export function publishSyncObservation(documentValue, observation) {
  const EventType = documentValue.defaultView?.CustomEvent;
  if (!EventType) return;
  const scope = observation.scope;
  const type = observation.type;
  if (scope !== "personal" && scope !== "team") return;
  if (!["start", "locked", "selection", "result", "error"].includes(type)) return;
  const detail = { scope, type };
  if (typeof observation.recipient === "string" &&
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu.test(observation.recipient)) {
    detail.recipient = observation.recipient;
  }
  if (typeof observation.vaultID === "string" &&
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu.test(observation.vaultID)) {
    detail.vaultID = observation.vaultID;
  }
  if (type === "result") {
    const result = observation.result ?? {};
    const status = String(result.status ?? "");
    detail.result = {
      status: ["empty", "uploaded", "uploaded_with_new_local_changes", "downloaded", "downloaded_with_new_local_changes", "up_to_date",
        "initialized", "remote_changed", "conflict"].includes(status) ? status : "unknown",
      ...(Number.isSafeInteger(result.revision) && result.revision >= 0 ? { revision: result.revision } : {}),
      ...(Number.isSafeInteger(result.remoteRevision) && result.remoteRevision >= 0
        ? { remoteRevision: result.remoteRevision } : {}),
    };
  }
  if (type === "error") {
    const code = String(observation.code ?? "");
    detail.code = syncIssueCodes.has(code) ? code : "unknown_failure";
  }
  documentValue.dispatchEvent(new EventType(syncObservationEvent, { detail }));
}

function matchesSyncRecipient(detail, recipient) {
  return detail?.recipient ? detail.recipient === recipient : detail?.type === "locked";
}

export function teamSyncTargetMatches(captured, current) {
  return !!captured?.controller && captured.controller === current?.controller
    && captured.teamID === current.teamID && captured.vaultID === current.vaultID;
}

export function teamVaultEditTargetMatches(captured, current) {
  return Boolean(captured?.sessionID) && captured.sessionID === current?.sessionID
    && typeof captured.sessionGeneration === "string" && captured.sessionGeneration === current?.sessionGeneration
    && captured.lockEpoch === current?.lockEpoch
    && teamSyncTargetMatches(captured, current);
}

export function captureTeamWorkspaceContext({ client, identity, activationEpoch }) {
  const accountID = client.session()?.id, deviceID = client.deviceID(), generation = client.sessionGeneration();
  if (!accountID || !deviceID || !identity || identity.deviceID !== deviceID || typeof generation !== "string") return null;
  return { accountID, deviceID, generation, identity, activationEpoch };
}

export function teamWorkspaceContextMatches(captured, { client, identity, activationEpoch }) {
  return Boolean(captured) && captured.identity === identity && captured.activationEpoch === activationEpoch
    && captured.accountID === client.session()?.id && captured.deviceID === client.deviceID()
    && captured.generation === client.sessionGeneration();
}

export async function lockPersonalVault({ controller, cleanup, onLocked = () => {} }) {
  let pendingCleanup;
  try { pendingCleanup = Promise.resolve(cleanup()); }
  catch (error) { pendingCleanup = Promise.reject(error); }
  controller.lock();
  onLocked();
  try { return (await pendingCleanup) !== false; }
  catch { return false; }
}

export function createSyncPresentationState() {
  return { personal: { status: "unknown" }, team: { status: "unknown" } };
}

export function reduceSyncPresentationState(state, observation) {
  if (observation.type === "signedOut") {
    return { personal: { status: "signedOut" }, team: { status: "signedOut" } };
  }
  const scope = observation.scope;
  if (scope !== "personal" && scope !== "team") return state;
  let next;
  if (observation.type === "start") next = { status: "syncing" };
  else if (observation.type === "locked") next = { status: "locked" };
  else if (observation.type === "selection") next = { status: "unknown" };
  else if (observation.type === "error") {
    const rawCode = String(observation.code ?? "");
    const code = syncIssueCodes.has(rawCode) ? rawCode : "unknown_failure";
    const status = code === "authentication_required" ? "signedOut"
      : ["local_vault_locked", "team_vault_locked", "recovery_passphrase_required"].includes(code) ? "locked"
        : ["team_vault_key_unavailable", "team_vault_rotation_required", "device_approval_required"].includes(code)
          ? "attention" : "error";
    next = { status, issue: code };
  } else if (observation.type === "result") {
    const result = observation.result ?? {};
    const status = result.status === "conflict" ? "conflict"
      : ["remote_changed", "uploaded_with_new_local_changes", "downloaded_with_new_local_changes"].includes(result.status) ? "attention"
        : ["uploaded", "downloaded", "up_to_date", "initialized"].includes(result.status) ? "current"
          : "unknown";
    next = { status, ...(Number.isSafeInteger(result.revision) ? { revision: result.revision } : {}),
      ...(Number.isSafeInteger(result.remoteRevision) ? { remoteRevision: result.remoteRevision } : {}),
      ...(status === "current" ? { confirmedAt: observation.at ?? new Date().toISOString() } : {}) };
  } else return state;
  return { ...state, [scope]: next };
}

export function summarizeSyncPresentationState(state, { online = true } = {}) {
  const statuses = [state.personal.status, state.team.status];
  const personalConfirmed = state.personal.status === "current"
    && (state.team.status === "current" || state.team.status === "unknown");
  const securityIssues = new Set(["team_vault_key_unavailable", "team_vault_rotation_required", "device_approval_required"]);
  const needsSecurityAttention = [state.personal, state.team].some((scope) => securityIssues.has(scope.issue));
  const status = needsSecurityAttention ? "attention"
    : statuses.includes("error") ? "error"
      : statuses.includes("conflict") ? "conflict"
        : !online ? "offline"
          : statuses.includes("syncing") ? "syncing"
            : statuses.includes("attention") ? "attention"
              : personalConfirmed ? "current"
              : statuses.every((value) => value === "signedOut") ? "signedOut"
                : statuses.every((value) => value === "locked") ? "locked" : "unknown";
  return { status, personal: state.personal, team: state.team };
}

export function syncPresentationLabels(summary, locale = "ru") {
  const english = locale === "en";
  const labels = english ? {
    unknown: "Status unknown", current: "Confirmed here", syncing: "Checking…",
    conflict: "Conflict", attention: "Needs attention", error: "Sync failed",
    offline: "Offline", signedOut: "Sign in to Cloud", locked: "Vault locked",
  } : {
    unknown: "Статус неизвестен", current: "Синхронизировано здесь", syncing: "Проверяем…",
    conflict: "Конфликт", attention: "Требуется внимание", error: "Ошибка синхронизации",
    offline: "Офлайн", signedOut: "Войдите в Cloud", locked: "Vault заблокирован",
  };
  const aggregateCurrent = english ? "Observed Vaults confirmed" : "Наблюдаемые Vaults подтверждены";
  const personalOnlyCurrent = summary.status === "current" && summary.team.status === "unknown";
  const personalCurrent = english ? "Personal Vault synced" : "Личный Vault синхронизирован";
  const personalLocked = summary.status === "unknown" && summary.personal.status === "locked";
  const teamOnlyCurrent = summary.status === "unknown" && summary.personal.status === "unknown"
    && summary.team.status === "current";
  const teamCurrent = english ? "Team Vault synced" : "Командный Vault синхронизирован";
  let note = english ? "Other Team Vaults: not checked in this tab."
    : "Другие Team Vaults: не проверены в этой вкладке.";
  if (summary.status === "offline") {
    note = english ? "Connection appears offline. Changes may be waiting to sync."
      : "Похоже, нет сети. Изменения могут ожидать синхронизации.";
  } else if (teamOnlyCurrent) {
    note = english ? "Personal Vault and other Team Vaults are unconfirmed in this tab."
      : "Статус личного и других командных Vault в этой вкладке не подтверждён.";
  } else if (personalLocked) {
    note = english ? "Personal records are hidden in this tab. Team Vault status is shown separately."
      : "Личные записи скрыты в этой вкладке. Статус командного Vault показан отдельно.";
  } else if (summary.status === "unknown") {
    note = english ? "The current sync state is not confirmed in this tab. Open the Vault to check sign-in and access, or retry. Other Team Vaults are not checked here."
      : "Текущее состояние синхронизации не подтверждено в этой вкладке. Откройте Vault, чтобы проверить вход и доступ, или повторите синхронизацию. Другие Team Vaults здесь не проверены.";
  } else if (personalOnlyCurrent) {
    note = english ? "Team Vault status is unconfirmed in this tab."
      : "Статус Team Vault в этой вкладке не подтверждён.";
  }
  const detail = (scope) => {
    const item = summary[scope];
    if (item.issue === "vault_write_temporarily_unavailable") return english
      ? "Writing to Cloud is temporarily unavailable to protect your data. Keep your local copies and do not clear browser data."
      : "Запись в Cloud временно недоступна для защиты данных. Сохраните локальные копии и не очищайте данные браузера.";
    if (item.status !== "current" || !Number.isSafeInteger(item.revision)) return labels[item.status];
    const at = item.confirmedAt ? ` · ${formatVaultTimestamp(item.confirmedAt, { locale })}` : "";
    return `${labels.current} · r${item.revision}${at}`;
  };
  const summaryLabel = personalOnlyCurrent ? personalCurrent
    : personalLocked ? (english ? "Personal Vault locked" : "Личный Vault заблокирован")
    : teamOnlyCurrent ? teamCurrent
    : summary.status === "current" ? aggregateCurrent : labels[summary.status];
  return { summary: summaryLabel, personal: detail("personal"), team: detail("team"), note };
}

const verificationPrefix = "#verify-email?";
const passwordResetPrefix = "#reset-password?";
const teamInvitationPrefix = "#accept-team-invitation?";

function consumeTokenFragment(prefix, locationValue, historyValue) {
  const hash = String(locationValue.hash ?? "");
  if (!hash.startsWith(prefix)) return { present: false, token: null };
  historyValue.replaceState(null, "", `${locationValue.pathname}${locationValue.search}`);
  const token = new URLSearchParams(hash.slice(prefix.length)).get("token");
  return {
    present: true,
    token: token && token.length <= 256 ? token : null,
  };
}

export function consumeVerificationFragment(locationValue, historyValue) {
  return consumeTokenFragment(verificationPrefix, locationValue, historyValue);
}

export function consumePasswordResetFragment(locationValue, historyValue) {
  return consumeTokenFragment(passwordResetPrefix, locationValue, historyValue);
}

export function consumeTeamInvitationFragment(locationValue, historyValue) {
  return consumeTokenFragment(teamInvitationPrefix, locationValue, historyValue);
}

async function submitAccountLinkAction(path, body, { success, invalidToken }, fetchValue) {
  let response, result;
  try {
    response = await fetchValue(path, {
      method: "POST",
      headers: { Accept: "application/json", "Content-Type": "application/json" },
      body: JSON.stringify(body),
      cache: "no-store",
      credentials: "omit",
      referrerPolicy: "no-referrer",
    });
    result = await response.json();
  } catch {
    throw new Error("account_link_unavailable");
  }
  if (response.ok && result?.[success] === true) return;
  if (response.status === 400 && (result?.error === invalidToken || result?.error === "invalid_password")) {
    throw new Error(result.error);
  }
  throw new Error("account_link_unavailable");
}

export async function submitEmailVerification(token, fetchValue = fetch) {
  await submitAccountLinkAction("/v1/auth/verify-email", { token }, {
    success: "verified",
    invalidToken: "invalid_verification_token",
  }, fetchValue);
}

export async function submitPasswordReset(token, password, fetchValue = fetch) {
  await submitAccountLinkAction("/v1/auth/reset-password", { token, password }, {
    success: "reset",
    invalidToken: "invalid_password_reset_token",
  }, fetchValue);
}

export function localVaultRecordData(type, { title, target, secret }, baseData = null) {
  const normalizedTitle = String(title ?? "").trim();
  const normalizedTarget = String(target ?? "").trim();
  const normalizedSecret = String(secret ?? "");
  if (!normalizedTitle || normalizedTitle.length > 120 || normalizedTarget.length > 2048 || normalizedSecret.length > 32_768) {
    throw new Error("invalid_local_record");
  }
  const preserved = baseData && typeof baseData === "object" ? { ...baseData } : {};
  if (type === "host" && normalizedTarget) return { ...preserved, title: normalizedTitle, address: normalizedTarget };
  if (type === "credential" && normalizedTarget && normalizedSecret) {
    return { ...preserved, title: normalizedTitle, username: normalizedTarget, secret: normalizedSecret };
  }
  if (type === "snippet" && normalizedSecret) return { ...preserved, title: normalizedTitle, body: normalizedSecret };
  if (type === "forwarding" && normalizedTarget) {
    return { ...preserved, title: normalizedTitle, destination: normalizedTarget, configuration: normalizedSecret };
  }
  throw new Error("invalid_local_record");
}

export function localVaultRecordFormValues(record) {
  const data = record?.data ?? {};
  if (record?.type === "host") return { title: data.title ?? "", target: data.address ?? "", secret: "" };
  if (record?.type === "credential") return { title: data.title ?? "", target: data.username ?? "", secret: data.secret ?? "" };
  if (record?.type === "snippet") return { title: data.title ?? "", target: "", secret: data.body ?? "" };
  if (record?.type === "forwarding") return { title: data.title ?? "", target: data.destination ?? "", secret: data.configuration ?? "" };
  throw new Error("invalid_local_record");
}

function activeInterfaceLocale(locale) {
  const candidate = String(locale ?? globalThis.document?.documentElement?.lang ?? "ru").toLocaleLowerCase();
  return candidate.startsWith("en") ? "en" : "ru";
}

export function formatVaultTimestamp(value, { locale, locales, timeZone } = {}) {
  const date = new Date(String(value ?? ""));
  if (Number.isNaN(date.getTime())) return "—";
  const interfaceLocale = activeInterfaceLocale(locale ?? locales);
  return new Intl.DateTimeFormat(locales ?? (interfaceLocale === "en" ? "en-US" : "ru-RU"), {
    dateStyle: "medium", timeStyle: "medium", ...(timeZone ? { timeZone } : {}),
  }).format(date);
}

export function formatVaultSynchronizationSummary(revision, at = new Date().toISOString(), options = {}) {
  const locale = activeInterfaceLocale(options.locale ?? options.locales);
  const prefix = locale === "en" ? "Last synchronized" : "Последняя синхронизация";
  const normalizedRevision = Number(revision);
  if (!Number.isSafeInteger(normalizedRevision) || normalizedRevision < 0) {
    return `${prefix}: —`;
  }
  return `${prefix}: ${formatVaultTimestamp(at, { ...options, locale })} · r${normalizedRevision}.`;
}

export function setVaultSynchronizationMessage(element, {
  documentValue = element?.ownerDocument ?? globalThis.document,
  message = "",
  revision,
  at = new Date().toISOString(),
  locale,
  timeZone,
} = {}) {
  setText(element, message);
  if (!element || !Number.isSafeInteger(Number(revision)) || Number(revision) < 0) return false;
  const summary = documentValue.createElement("span");
  summary.dataset.vaultSyncSummary = "true";
  summary.dataset.revision = String(revision);
  summary.dataset.synchronizedAt = String(at);
  if (timeZone) summary.dataset.timeZone = timeZone;
  setText(summary, formatVaultSynchronizationSummary(revision, at, { locale, timeZone }));
  element.append(message ? " " : "", summary);
  return true;
}

export function refreshVaultSynchronizationMessage(element, { locale, timeZone } = {}) {
  const summary = element?.querySelector?.("[data-vault-sync-summary]");
  if (!summary) return false;
  setText(summary, formatVaultSynchronizationSummary(
    Number(summary.dataset.revision),
    summary.dataset.synchronizedAt,
    { locale, timeZone: timeZone ?? (summary.dataset.timeZone || undefined) },
  ));
  return true;
}

export function recordFormFieldVisibility(type) {
  const selected = Boolean(type);
  return {
    target: selected && type !== "snippet",
    secret: selected && type !== "host",
    hostFields: type === "host",
    snippetFolder: type === "snippet",
  };
}

const WORKSPACE_COMMANDS = Object.freeze([
  { id: "overview", route: "/app", target: "workspace-overview", labels: { ru: "Обзор", en: "Overview" }, aliases: ["обзор", "overview", "home", "главная"] },
  { id: "personal-vault", route: "/app/personal-vault", target: "local-vault", recordFilter: "all", labels: { ru: "Personal Vault", en: "Personal Vault" }, aliases: ["personal vault", "личный vault"] },
  { id: "hosts", route: "/app/hosts", target: "local-vault", recordFilter: "host", labels: { ru: "Хосты", en: "Hosts" }, aliases: ["хосты", "hosts", "host"] },
  { id: "snippets", route: "/app/snippets", target: "local-vault", recordFilter: "snippet", labels: { ru: "Сниппеты", en: "Snippets" }, aliases: ["сниппеты", "snippets", "commands"] },
  { id: "credentials", route: "/app/credentials", target: "local-vault", recordFilter: "credential", labels: { ru: "Учётные данные", en: "Credentials" }, aliases: ["учётные данные", "credentials", "логины"] },
  { id: "forwarding", route: "/app/forwarding", target: "local-vault", recordFilter: "forwarding", labels: { ru: "Forwarding", en: "Forwarding" }, aliases: ["forwarding", "проброс"] },
  { id: "teams", route: "/app/teams", target: "team-vault", teamView: "teams", labels: { ru: "Команды", en: "Teams" }, aliases: ["команды", "teams", "team"] },
  { id: "team-members", route: "/app/team-members", target: "team-vault", teamView: "members", labels: { ru: "Участники команд", en: "Team members" }, aliases: ["участники", "team members", "members"] },
  { id: "team-access", route: "/app/team-access", target: "team-vault", teamView: "access", labels: { ru: "Доступ и общий доступ", en: "Access & sharing" }, aliases: ["доступ", "sharing", "access"] },
  { id: "team-activity", route: "/app/team-activity", target: "team-vault", teamView: "activity", labels: { ru: "Журнал активности", en: "Activity log" }, aliases: ["журнал активности", "activity log", "audit"] },
  { id: "devices", route: "/app/devices", target: "workspace-devices", labels: { ru: "Устройства", en: "Devices" }, aliases: ["устройства", "devices", "device"] },
  { id: "settings", route: "/app/settings", target: "workspace-settings", labels: { ru: "Настройки", en: "Settings" }, aliases: ["настройки", "settings", "preferences"] },
  { id: "about", route: "/app/about", target: "workspace-about", labels: { ru: "О проекте", en: "About" }, aliases: ["о проекте", "about", "information"] },
]);

export function workspaceCommands(locale = "ru") {
  const normalizedLocale = activeInterfaceLocale(locale);
  return WORKSPACE_COMMANDS.map((command) => ({
    id: command.id,
    route: command.route,
    target: command.target,
    recordFilter: command.recordFilter ?? null,
    teamView: command.teamView ?? null,
    label: command.labels[normalizedLocale],
    aliases: [...command.aliases],
  }));
}

export function filterWorkspaceCommands(query, locale = "ru") {
  const normalizedQuery = String(query ?? "").trim().toLocaleLowerCase();
  return workspaceCommands(locale).filter((command) => !normalizedQuery
    || [command.label, ...command.aliases].join(" ").toLocaleLowerCase().includes(normalizedQuery));
}

export function sortLocalVaultRecords(records, mode = "modified-desc") {
  const values = [...records];
  const title = (record) => String(record?.data?.title ?? "");
  if (mode === "title-asc") return values.sort((a, b) => title(a).localeCompare(title(b)));
  if (mode === "type-asc") return values.sort((a, b) => String(a.type).localeCompare(String(b.type)) || title(a).localeCompare(title(b)));
  return values.sort((a, b) => String(b.modifiedAt ?? "").localeCompare(String(a.modifiedAt ?? "")));
}

function decodePortableRecord(value) {
  const text = String(value ?? "");
  if (!text || text.length > 1_048_576) throw new Error("invalid_portable_record");
  const normalized = text.replace(/-/gu, "+").replace(/_/gu, "/");
  const padded = normalized + "=".repeat((4 - (normalized.length % 4)) % 4);
  const bytes = Uint8Array.from(atob(padded), (character) => character.charCodeAt(0));
  const decoded = JSON.parse(new TextDecoder().decode(bytes));
  if (!decoded || typeof decoded !== "object" || Array.isArray(decoded)) throw new Error("invalid_portable_record");
  return decoded;
}

function encodePortableRecord(value) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/gu, "-").replace(/\//gu, "_").replace(/=+$/u, "");
}

// Personal snippets use category + the native portable template, not Team's folder field.
export function personalSnippetEditorValues(record) {
  const data = record?.data ?? {};
  let template = null;
  try { if (data.template) template = decodePortableRecord(data.template); } catch { /* Keep outer fields readable. */ }
  return {
    title: String(data.title ?? template?.title ?? ""),
    body: String(data.body ?? template?.command ?? ""),
    folder: String(data.category ?? template?.category ?? ""),
  };
}

export function personalSnippetProjection(record) {
  const values = personalSnippetEditorValues(record);
  let folder = "";
  try { folder = normalizeTeamSnippetFolder(values.folder); } catch { /* Do not hide malformed imports. */ }
  return { ...record, data: { ...record.data, title: values.title, body: values.body, folder } };
}

export function personalSnippetRecordData({ title, body, folder = "", recordID = null }, baseData = {}, now = new Date()) {
  const checked = teamSnippetRecordData({ title, body, folder });
  if (checked.folder && checked.folder.split("/").some((part) => !part.trim() || part !== part.trim())) {
    throw new Error("invalid_snippet_folder");
  }
  const data = { ...baseData, title: checked.title, body: checked.body, category: checked.folder };
  if (baseData?.template != null) {
    const template = decodePortableRecord(baseData.template);
    if (typeof template.id !== "string" || typeof template.profileID !== "string"
      || typeof template.category !== "string" || typeof template.command !== "string"
      || (recordID && template.id.toLowerCase() !== recordID.toLowerCase())) {
      throw new Error("invalid_personal_snippet_template");
    }
    // The native importer reads template first: update it together with the outer fields.
    // A move must not retain the old group's opaque ID on an already-running Mac.
    if (template.category !== checked.folder) template.groupID = "00000000-0000-0000-0000-000000000000";
    template.title = checked.title;
    template.command = checked.body;
    template.category = checked.folder;
    template.isExplicitlyUngrouped = !checked.folder;
    template.updatedAt = new Date(now).toISOString().replace(/\.\d{3}Z$/u, "Z");
    data.template = encodePortableRecord(template);
  }
  return data;
}

// Older Macs read the RDP destination from profile.host (or address) only.
// Preserve the original spelling, including a scope ID on IPv6 addresses.
function personalRDPEndpoint(value, fallbackPort = 3389) {
  const address = String(value ?? "").trim();
  const explicit = /^(\[[^\]]+\]|[^:\s\[\]]+):(\d+)$/u.exec(address);
  const port = Number(explicit?.[2] ?? fallbackPort);
  const invalid = { address, port: null };
  if (!Number.isSafeInteger(port) || port < 1 || port > 65535) return invalid;

  let host = explicit?.[1] ?? address;
  if (host.includes(":") || host.includes("[") || host.includes("]")) {
    const literal = host.startsWith("[") && host.endsWith("]") ? host.slice(1, -1) : host;
    const [ip, zone, extra] = literal.split("%");
    if (extra !== undefined || (zone !== undefined && !/^[\p{L}\p{N}._-]+$/u.test(zone))) return invalid;
    if (!/^[\da-f:.]+$/iu.test(ip)) return invalid;
    try { new URL(`http://[${ip}]/`); } catch { return invalid; }
    host = `[${literal}]`;
  }
  return { address: !address || explicit || port === 3389 ? address : `${host}:${port}`, port };
}

export function personalHostEditorValues(record) {
  const data = record?.data ?? {};
  let profile = null;
  try { if (data.profile) profile = decodePortableRecord(data.profile); } catch { /* outer fields remain usable */ }
  const connectionType = String(profile?.connectionType ?? data.connectionType ?? "ssh");
  const profilePort = connectionType === "ssh" || connectionType === "telnet" ? profile?.sshPort : undefined;
  const address = connectionType === "serial"
    ? String(profile?.serialDevicePath ?? data.address ?? "")
    : String(profile?.host ?? data.address ?? "");
  const rdp = connectionType === "rdp" ? personalRDPEndpoint(address, data.port ?? 3389) : null;
  return {
    title: String(profile?.friendlyName ?? data.title ?? ""),
    address: rdp?.address ?? address,
    protocol: ["ssh", "rdp", "telnet", "serial"].includes(connectionType) ? connectionType : "ssh",
    port: rdp ? rdp.port : Number(profilePort ?? data.port ?? (connectionType === "telnet" ? 23 : 22)),
    username: String(profile?.username ?? data.username ?? ""),
    folder: String(profile?.group ?? data.folder ?? ""),
    tags: Array.isArray(profile?.tags ?? data.tags) ? (profile?.tags ?? data.tags).join(", ") : "",
    description: String(profile?.profileDescription ?? data.description ?? ""),
  };
}

export function personalHostFolderName(record) {
  return personalHostEditorValues(record).folder.trim() || "Без папки";
}

export function personalHostRecordData({ title, address, protocol, port, username, folder, tags, description, baseData = null }) {
  const normalizedProtocol = String(protocol ?? "ssh");
  const rdp = normalizedProtocol === "rdp" ? personalRDPEndpoint(address, port ?? 3389) : null;
  if (rdp?.port === null) throw new Error("invalid_personal_host_rdp");
  const normalizedPort = rdp ? rdp.port : Number(port || (normalizedProtocol === "telnet" ? 23 : 22));
  const normalizedUsername = String(username ?? "").trim();
  const normalizedFolder = String(folder ?? "").trim();
  const normalizedDescription = String(description ?? "").trim();
  const normalizedTags = [...new Set(String(tags ?? "").split(",").map((value) => value.trim()).filter(Boolean))];
  if (!["ssh", "rdp", "telnet", "serial"].includes(normalizedProtocol)
    || !Number.isSafeInteger(normalizedPort) || normalizedPort < 1 || normalizedPort > 65_535
    || normalizedUsername.length > 256 || normalizedFolder.length > 120 || normalizedDescription.length > 2_048
    || normalizedTags.length > 24 || normalizedTags.some((value) => value.length > 64)) {
    throw new Error("invalid_personal_host");
  }
  const data = localVaultRecordData("host", { title, target: rdp?.address ?? address, secret: "" }, baseData);
  data.connectionType = normalizedProtocol;
  data.port = normalizedPort;
  data.username = normalizedUsername;
  if (normalizedFolder) data.folder = normalizedFolder; else delete data.folder;
  if (normalizedTags.length) data.tags = normalizedTags; else delete data.tags;
  if (normalizedDescription) data.description = normalizedDescription; else delete data.description;
  if (baseData?.profile) {
    const profile = decodePortableRecord(baseData.profile);
    profile.friendlyName = data.title;
    profile.connectionType = normalizedProtocol;
    profile.username = normalizedUsername;
    profile.group = normalizedFolder;
    profile.tags = normalizedTags;
    profile.profileDescription = normalizedDescription;
    if (normalizedProtocol === "serial") profile.serialDevicePath = data.address;
    else profile.host = data.address;
    if (normalizedProtocol === "ssh" || normalizedProtocol === "telnet") profile.sshPort = normalizedPort;
    data.profile = encodePortableRecord(profile);
  }
  return data;
}

export function teamHostRecordData({ title, target, folder, tags, description, baseData = null }) {
  const data = localVaultRecordData("host", { title, target, secret: "" });
  const normalizedFolder = String(folder ?? "").trim();
  const normalizedDescription = String(description ?? "").trim();
  const normalizedTags = [...new Set(String(tags ?? "").split(",").map((value) => value.trim()).filter(Boolean))];
  if (normalizedFolder.length > 120 || normalizedDescription.length > 2048
    || normalizedTags.some((value) => value.length > 64) || normalizedTags.length > 24) {
    throw new Error("invalid_team_host_organization");
  }
  if (normalizedFolder) data.folder = normalizedFolder;
  if (normalizedTags.length) data.tags = normalizedTags;
  if (normalizedDescription) data.description = normalizedDescription;
  if (baseData?.profile) {
    if (String(baseData.title ?? "") !== data.title || String(baseData.address ?? "") !== data.address) {
      throw new Error("advanced_team_host_requires_native_editor");
    }
    for (const key of ["username", "connectionType", "profile"]) data[key] = baseData[key];
    data.folder = normalizedFolder;
    data.tags = normalizedTags;
    data.description = normalizedDescription;
  }
  return data;
}

export function teamHostOrganizationValues(record) {
  const data = record?.data ?? {};
  let profile = null;
  try { if (data.profile) profile = decodePortableRecord(data.profile); } catch { /* outer fields remain usable */ }
  const folder = Object.hasOwn(data, "folder") ? data.folder : profile?.group;
  const tags = Object.hasOwn(data, "tags") ? data.tags : profile?.tags;
  const description = Object.hasOwn(data, "description") ? data.description : profile?.profileDescription;
  return {
    folder: String(folder ?? ""),
    tags: Array.isArray(tags) ? tags.map(String) : [],
    description: String(description ?? ""),
  };
}

export function teamHostConnectionData({ protocol, host, port, username }) {
  const normalizedProtocol = String(protocol ?? "").toLowerCase();
  const normalizedHost = String(host ?? "").trim();
  const normalizedUsername = String(username ?? "").trim();
  const defaultPort = normalizedProtocol === "ssh" ? 22 : 3389;
  const normalizedPort = Number(port || defaultPort);
  if (!["ssh", "rdp"].includes(normalizedProtocol)
    || !normalizedHost || normalizedHost.length > 2048 || /[\s/@]/u.test(normalizedHost)
    || !Number.isSafeInteger(normalizedPort) || normalizedPort < 1 || normalizedPort > 65_535
    || normalizedUsername.length > 256 || normalizedUsername.includes("\n")) {
    throw new Error("invalid_team_host_connection");
  }
  const encodedUser = normalizedUsername ? `${encodeURIComponent(normalizedUsername)}@` : "";
  const encodedHost = normalizedHost.includes(":") && !normalizedHost.startsWith("[")
    ? `[${normalizedHost}]` : normalizedHost;
  return {
    protocol: normalizedProtocol, host: normalizedHost, port: normalizedPort,
    username: normalizedUsername,
    target: `${normalizedProtocol}://${encodedUser}${encodedHost}:${normalizedPort}`,
  };
}

export function parseTeamHostConnection(data) {
  const address = String(data?.address ?? "").trim();
  const profileProtocol = String(data?.connectionType ?? "").toLowerCase();
  try {
    const parsed = new URL(address);
    if (["ssh:", "rdp:"].includes(parsed.protocol) && parsed.hostname) {
      return {
        protocol: parsed.protocol.slice(0, -1), host: parsed.hostname,
        port: Number(parsed.port || (parsed.protocol === "ssh:" ? 22 : 3389)),
        username: decodeURIComponent(parsed.username || ""),
      };
    }
  } catch { /* legacy address */ }
  return {
    protocol: ["ssh", "rdp"].includes(profileProtocol) ? profileProtocol : "rdp",
    host: address,
    port: profileProtocol === "ssh" ? 22 : 3389,
    username: String(data?.username ?? ""),
  };
}

function teamLinkedCredentials(records, hostID) {
  return records.filter((value) => value.type === "credential"
    && value.data?.sourceID === hostID && ["ssh", "rdp"].includes(value.data?.kind));
}

export function captureTeamRecordEditorSnapshot(records, record) {
  const credentials = record.type === "host" ? teamLinkedCredentials(records, record.id) : [];
  const value = { record, credentials: [...credentials].sort((a, b) => a.id.localeCompare(b.id)) };
  return globalThis.structuredClone ? globalThis.structuredClone(value) : JSON.parse(JSON.stringify(value));
}

export function teamRecordEditorMatches(snapshot, records) {
  if (!snapshot?.record) return false;
  const record = records.find(value => value.id === snapshot.record.id);
  if (!record) return false;
  const current = captureTeamRecordEditorSnapshot(records, record);
  return JSON.stringify(current) === JSON.stringify(snapshot);
}

export function teamVaultRecordOperations({ records, record, credential = null }) {
  const operations = [{ op: "upsert", record }];
  if (record.type !== "host" || !credential) return operations;
  const existing = teamLinkedCredentials(records, record.id);
  if (credential.remove) {
    operations.push(...existing.map((value) => ({ op: "delete", id: value.id })));
  } else if (credential.record) {
    operations.push({ op: "upsert", record: { ...credential.record, id: existing[0]?.id ?? credential.record.id } });
    operations.push(...existing.slice(1).map((value) => ({ op: "delete", id: value.id })));
  }
  return operations;
}

export function teamVaultDeleteOperations(records, ids) {
  const present = new Set(records.map((value) => value.id));
  if (ids.some((id) => !present.has(id))) throw new Error("record_changed");
  const deleted = new Set();
  const operations = [];
  const add = (id) => {
    if (!deleted.has(id)) {
      deleted.add(id);
      operations.push({ op: "delete", id });
    }
  };
  for (const id of ids) {
    for (const credential of teamLinkedCredentials(records, id)) add(credential.id);
    add(id);
  }
  return operations;
}

export function localVaultRecordSummary(record) {
  const data = record?.data ?? {};
  let summary = "";
  if (record?.type === "host") summary = String(data.address ?? "");
  if (record?.type === "credential") summary = `${String(data.username ?? "")} · секрет скрыт`;
  if (record?.type === "snippet") summary = String(data.body ?? "");
  if (record?.type === "forwarding") summary = String(data.destination ?? "");
  if (record?.type === "sshKey") summary = "Приватный ключ защищён · содержимое скрыто";
  return summary.length > 240 ? `${summary.slice(0, 237)}…` : summary;
}

export function localVaultConflictSideSummary(entity) {
  if (entity?.kind === "tombstone") return `Удалено · ${String(entity.value?.deletedAt ?? "")}`;
  if (entity?.kind !== "record") throw new Error("invalid_vault_conflict");
  const title = String(entity.value?.data?.title ?? "Без названия");
  const boundedTitle = title.length > 120 ? `${title.slice(0, 117)}…` : title;
  return `${boundedTitle} · ${String(entity.value?.type ?? "record")} · ${String(entity.value?.modifiedAt ?? "")}`;
}

export function appendVaultConflictDetails({ documentValue, parent, choice, entity }) {
  const button = documentValue.createElement("button");
  const detail = documentValue.createElement("pre");
  button.type = "button";
  button.className = "vault-conflict-details-toggle";
  detail.className = "vault-conflict-details";
  detail.hidden = true;
  button.setAttribute("aria-expanded", "false");
  const show = choice === "local" ? "Показать локальную версию (может содержать секреты)"
    : "Показать другую версию (может содержать секреты)";
  const hide = choice === "local" ? "Скрыть локальную версию" : "Скрыть другую версию";
  setText(button, show);
  button.addEventListener("click", () => {
    const expanded = detail.hidden;
    detail.textContent = expanded ? JSON.stringify(entity, null, 2) : "";
    detail.hidden = !expanded;
    button.setAttribute("aria-expanded", String(expanded));
    setText(button, expanded ? hide : show);
  });
  parent.append(button, detail);
}

export function teamVaultRecoveryMode({
  outcomeStatus = null,
  wrapperProvisioningFailed = false,
  errorCode = null,
} = {}) {
  const code = String(errorCode ?? "");
  if (code === "team_vault_rotation_required" || outcomeStatus === "conflict") return "none";
  if (code === "team_vault_key_unavailable") return "access";
  if (code) return "synchronize";
  if (wrapperProvisioningFailed) return "wrappers";
  return "none";
}

export function vaultStorageCompatibilityMessage(code) {
  if (code === "vault_write_temporarily_unavailable") {
    return "Запись в Cloud временно недоступна для защиты данных. Сохраните локальные копии и не очищайте данные браузера.";
  }
  if (code === "vault_client_upgrade_required") {
    return "Обновите приложение или сервер Cloud перед синхронизацией. Синхронизация остановлена. Не очищайте данные браузера.";
  }
  if (code === "vault_storage_upgrade_confirmation_required" || code === "vault_storage_upgrade_cancelled") {
    return "Локальное хранилище Cloud не открыто. Сохраните изменения в других вкладках, закройте их и повторите открытие. Сохранённые данные не изменены.";
  }
  if (code !== "vault_storage_upgrade_blocked" && code !== "vault_storage_probe_waiting") return null;
  return "Сначала сохраните изменения в других вкладках Selective Remote Cloud, закройте их и обновите эту страницу. Сохранённые данные не изменены.";
}

export function cloudCompatibilityMessage(code) {
  return code === "cloud_upgrade_required"
    ? "Версии страницы и сервера Cloud несовместимы. Обновите страницу и войдите снова. Если ошибка повторится, попросите администратора обновить Cloud. Сохранённые данные не изменены."
    : null;
}

export async function prepareVaultStorageForPortal({
  indexedDBValue = globalThis.indexedDB,
  requestApproval,
  onBlocked = () => {},
} = {}) {
  if (typeof requestApproval !== "function") throw new Error("vault_storage_approval_unavailable");
  for (;;) {
    try {
      const database = await openVaultStorage(indexedDBValue, "local_vault_storage_unavailable");
      database.close();
      return;
    } catch (error) {
      let reason = "confirmation";
      if (error?.message === "vault_storage_upgrade_blocked") {
        if (typeof error.settled?.then !== "function") throw error;
        reason = "blocked";
        const cancellation = onBlocked();
        if (typeof cancellation?.then === "function") {
          const finished = await Promise.race([error.settled.then(() => true), cancellation.then(() => false)]);
          if (!finished) throw new Error("vault_storage_upgrade_cancelled");
        } else await error.settled;
      } else if (error?.message !== "vault_storage_upgrade_confirmation_required") {
        throw error;
      }
      if (await requestApproval({ reason }) !== true) throw new Error("vault_storage_upgrade_cancelled");
      authorizeVaultStorageUpgrade(indexedDBValue);
    }
  }
}

export function deferVaultStorageForPortal({ documentValue = document, locationValue = location,
  historyValue = globalThis.history, invitationFragment = "", unavailable = false } = {}) {
  const notice = documentValue.querySelector("#vault-storage-deferred");
  const retry = documentValue.querySelector("#vault-storage-retry");
  if (!notice || !retry) throw new Error("vault_storage_approval_unavailable");
  const detail = documentValue.querySelector("#vault-storage-deferred-detail");
  if (detail && unavailable) setText(detail, "Защищённое хранилище браузера недоступно. Проверьте настройки браузера и повторите попытку; сохранённые данные не изменены.");
  notice.hidden = false;
  retry.onclick = () => {
    if (invitationFragment && locationValue.hash !== invitationFragment) {
      historyValue?.replaceState(null, "", `${locationValue.pathname}${locationValue.search}${invitationFragment}`);
    }
    locationValue.reload();
  };
}

function unavailableVaultRepository(code) {
  const repository = createIndexedDBVaultRepository(null);
  for (const name of Object.keys(repository)) {
    if (name !== "forAccount") repository[name] = async () => { throw new Error(code); };
  }
  repository.forAccount = () => repository;
  return repository;
}

export function teamVaultSynchronizationErrorMessage(code) {
  const compatibilityMessage = vaultStorageCompatibilityMessage(code);
  if (compatibilityMessage) return compatibilityMessage;
  const messages = {
    authentication_required: "Сессия Cloud истекла. Войдите снова.",
    device_approval_required: "Это устройство ещё не одобрено для Team Vault.",
    team_vault_key_unavailable: "Для этого браузера пока нет wrapper ключа. Оставьте доверенный браузер или приложение участника с доступом к Team Vault подключённым к Cloud.",
    team_vault_rotation_required: "Синхронизация заморожена до безопасной ротации ключа.",
    team_vault_history_unverified: "Не удалось подтвердить прежнюю Cloud-версию Team Vault. Синхронизация остановлена; локальные изменения сохранены. Не очищайте данные браузера.",
    team_vault_membership_changed: "Участие в Team изменилось. Старая локальная копия сохранена и заблокирована; автоматическое объединение остановлено. Не очищайте данные браузера.",
    team_vault_same_revision_changed: "Cloud-версия Team Vault изменилась без смены ревизии. Синхронизация остановлена; локальные изменения сохранены. Не очищайте данные браузера.",
    team_vault_content_hash_mismatch: "Не удалось подтвердить целостность Team Vault в Cloud. Синхронизация остановлена; локальные данные сохранены. Не очищайте данные браузера.",
    team_vault_decryption_failed: "Не удалось подтвердить целостность Team Vault в Cloud. Синхронизация остановлена; локальные данные сохранены. Не очищайте данные браузера.",
    remote_revision_regressed: "Cloud вернул более старую ревизию; запись остановлена для защиты данных.",
    team_vault_generation_changed: "Поколение ключа изменилось. Повторно откройте Team Vault после синхронизации доверенного устройства.",
    invalid_remote_revision: "Cloud не подтвердил ожидаемую следующую ревизию; локальная копия сохранена.",
    invalid_local_team_vault: "Локальная зашифрованная копия несовместима или повреждена; серверная версия не перезаписана.",
    team_vault_storage_failed: "Браузер не смог сохранить локальную зашифрованную копию.",
    team_vault_legacy_conflict: "Найдены две локальные копии Team Vault. Синхронизация остановлена; обе копии сохранены. Не очищайте данные браузера до восстановления.",
    team_vault_stale_snapshot: "Локальная копия Team Vault изменилась в другой вкладке или во время фоновой операции. Нажмите «Заблокировать», затем «Синхронизировать». Если редактор открыт, сначала закройте его: несохранённые поля сбросятся и их придётся ввести повторно.",
    team_vault_operation_in_progress: "Другая операция Team Vault ещё выполняется. Дождитесь её завершения и повторите действие.",
    team_vault_editor_changed: "Открытая запись или связанный Credential изменились во время редактирования. Чтобы избежать перезаписи, закройте редактор и откройте запись снова; несохранённые поля сбросятся и их придётся ввести повторно.",
  };
  return messages[code]
    ?? "Локальная зашифрованная копия сохранена. Синхронизация продолжится автоматически.";
}

export function showTeamVaultRecordSaveError({ documentValue, form, status, error, beforeSave = false }) {
  const code = String(error?.message ?? "");
  const recoverable = ["team_vault_stale_snapshot", "team_vault_legacy_conflict", "team_vault_operation_in_progress", "team_vault_editor_changed", "vault_storage_upgrade_blocked"].includes(code);
  const validationMessages = {
    invalid_team_host_connection: "Проверьте протокол, адрес Host, порт и имя пользователя. Запись не сохранена; исправьте поля и повторите.",
    invalid_team_host_organization: "Проверьте папку, теги и описание Host. Запись не сохранена; исправьте поля и повторите.",
    advanced_team_host_requires_native_editor: "Основные параметры этого Host можно изменить только в приложении Mac. Запись не сохранена.",
    invalid_local_record: "Проверьте обязательные поля и их длину. Запись не сохранена; исправьте поля и повторите.",
    invalid_snippet_title: "Проверьте название, текст и папку Snippet. Запись не сохранена; исправьте поля и повторите.",
    invalid_snippet_body: "Проверьте название, текст и папку Snippet. Запись не сохранена; исправьте поля и повторите.",
    invalid_snippet_folder: "Проверьте название, текст и папку Snippet. Запись не сохранена; исправьте поля и повторите.",
    team_vault_access_lost_draft: "Доступ к Vault больше не подтверждён. Сохранение не подтверждено; форма оставлена только для копирования. Скопируйте введённые данные перед закрытием.",
  };
  const message = recoverable ? teamVaultSynchronizationErrorMessage(code)
    : beforeSave && validationMessages[code] ? validationMessages[code]
    : "Не удалось подтвердить сохранение. Запись могла сохраниться. Чтобы проверить её, сначала закройте редактор; несохранённые поля сбросятся и их придётся ввести повторно.";
  setText(status, message);
  let alert = form.querySelector("[data-team-vault-record-error]");
  if (!alert) {
    alert = documentValue.createElement("p");
    alert.dataset.teamVaultRecordError = "";
    alert.setAttribute("role", "alert");
    form.prepend(alert);
  }
  setText(alert, message);
}

function setText(element, value) {
  if (element) element.textContent = value;
}

const collapsedVaultFoldersState = new Map();

function collapsedVaultFolders(scope) {
  return new Set(collapsedVaultFoldersState.get(scope) ?? []);
}

function persistCollapsedVaultFolders(scope, folders) {
  collapsedVaultFoldersState.set(scope, [...folders]);
}

function appendVaultFolderGroup({ documentValue, container, name, scope }) {
  const collapsed = collapsedVaultFolders(scope);
  const group = documentValue.createElement("section");
  const heading = documentValue.createElement("button");
  const content = documentValue.createElement("div");
  const isCollapsed = collapsed.has(name);
  group.className = "vault-folder-group";
  heading.type = "button";
  heading.className = "vault-folder-heading";
  heading.textContent = name;
  heading.setAttribute("aria-expanded", String(!isCollapsed));
  content.className = "vault-folder-content";
  content.hidden = isCollapsed;
  heading.addEventListener("click", () => {
    const nextCollapsed = !content.hidden;
    content.hidden = nextCollapsed;
    heading.setAttribute("aria-expanded", String(!nextCollapsed));
    const next = collapsedVaultFolders(scope);
    if (nextCollapsed) next.add(name); else next.delete(name);
    persistCollapsedVaultFolders(scope, next);
  });
  group.append(heading, content);
  container.append(group);
  return content;
}

export function vaultResourceDetail(record) {
  const type = String(record?.type ?? "record");
  const data = record?.data ?? {};
  const labels = {
    credential: ["Credential", "Имя пользователя", "Секрет"],
    snippet: ["Snippet", "Команда", "Текст Snippet"],
    forwarding: ["Forwarding", "Назначение", "Параметры"],
  };
  const [typeLabel, targetLabel, contentLabel] = labels[type] ?? [type, "Значение", "Содержимое"];
  const contentValue = String(type === "snippet" ? data.body ?? "" : type === "forwarding" ? data.configuration ?? "" : data.secret ?? "");
  return {
    title: String(data.title ?? "Без названия"), type, typeLabel, targetLabel, contentLabel,
    target: type === "snippet" ? "Shell" : String(data.username ?? data.destination ?? data.address ?? "—"),
    content: type === "credential" ? "••••••••" : contentValue || "—",
    copyValue: contentValue,
    modified: formatVaultTimestamp(record?.modifiedAt),
  };
}

function showVaultResourceDetail({ documentValue, record, scopeLabel, editable = true, onEdit, onStatus }) {
  const dialog = documentValue.querySelector("#resource-detail-dialog");
  if (!dialog) return;
  if (dialog.parentElement !== documentValue.body) documentValue.body.append(dialog);
  const detail = vaultResourceDetail(record);
  setText(documentValue.querySelector("#resource-detail-eyebrow"), `${detail.typeLabel.toUpperCase()} · ${scopeLabel}`);
  setText(documentValue.querySelector("#resource-detail-title"), detail.title);
  setText(documentValue.querySelector("#resource-detail-type"), detail.typeLabel);
  setText(documentValue.querySelector("#resource-detail-target-label"), detail.targetLabel);
  setText(documentValue.querySelector("#resource-detail-target"), detail.target);
  setText(documentValue.querySelector("#resource-detail-modified"), detail.modified);
  setText(documentValue.querySelector("#resource-detail-content-label"), detail.contentLabel);
  setText(documentValue.querySelector("#resource-detail-content"), detail.content);
  const copy = documentValue.querySelector("#resource-detail-copy");
  const edit = documentValue.querySelector("#resource-detail-edit");
  const copyValue = async () => {
    if (!detail.copyValue) return;
    try {
      await documentValue.defaultView.navigator.clipboard.writeText(detail.copyValue);
      onStatus?.("Значение скопировано локально. Cloud plaintext не получал.");
    } catch { onStatus?.("Браузер не разрешил доступ к буферу обмена."); }
  };
  copy.hidden = !detail.copyValue;
  copy.onclick = copyValue;
  edit.hidden = !editable;
  edit.onclick = () => { dialog.close?.(); onEdit?.(record); };
  dialog.onkeydown = (event) => {
    if ((event.metaKey || event.ctrlKey) && event.key.toLocaleLowerCase() === "c" && detail.copyValue) {
      event.preventDefault(); void copyValue();
    }
  };
  dialog.showModal?.();
}

export function createConfirmationRequester({ documentValue = document, confirmValue = null } = {}) {
  return async (options) => {
    const configuration = typeof options === "string" ? { message: options } : (options ?? {});
    const message = String(configuration.message ?? "Подтвердите действие.");
    const detail = String(configuration.detail ?? "");
    if (typeof confirmValue === "function") {
      return Boolean(await confirmValue(detail ? `${message}\n\n${detail}` : message));
    }
    const dialog = documentValue.querySelector("#app-confirmation-dialog");
    if (!dialog?.showModal) return Boolean(globalThis.confirm(detail ? `${message}\n\n${detail}` : message));
    if (dialog.open) dialog.close("cancel");
    setText(dialog.querySelector("#app-confirmation-eyebrow"), configuration.eyebrow ?? "ПРОВЕРКА ДЕЙСТВИЯ");
    setText(dialog.querySelector("#app-confirmation-title"), configuration.title ?? "Подтвердите действие");
    setText(dialog.querySelector("#app-confirmation-message"), message);
    const detailElement = dialog.querySelector("#app-confirmation-detail");
    setText(detailElement, detail);
    detailElement.hidden = !detail;
    const submit = dialog.querySelector("#app-confirmation-submit");
    setText(submit, configuration.confirmLabel ?? "Подтвердить");
    submit.classList.toggle("danger", configuration.danger === true);
    dialog.returnValue = "cancel";
    dialog.showModal();
    return new Promise((resolve) => {
      dialog.addEventListener("close", () => resolve(dialog.returnValue === "confirm"), { once: true });
    });
  };
}

export async function initializeLocalVault({
  documentValue = document,
  repository = createIndexedDBVaultRepository(),
  confirmValue = null,
} = {}) {
  const section = documentValue.querySelector("#local-vault");
  if (!section) return null;
  const requestConfirmation = createConfirmationRequester({ documentValue, confirmValue });
  const waiting = documentValue.querySelector("#local-vault-waiting");
  const stateTitle = documentValue.querySelector("#local-vault-state-title");
  const stateDescription = documentValue.querySelector("#local-vault-state-description");
  const reauthenticateForm = documentValue.querySelector("#local-vault-reauthenticate-form");
  const workspace = documentValue.querySelector("#local-vault-workspace");
  const actions = documentValue.querySelector("#local-vault-actions");
  const overviewNotice = documentValue.querySelector("#workspace-vault-notice");
  const message = documentValue.querySelector("#local-vault-message");
  const records = documentValue.querySelector("#local-vault-records");
  const recordForm = documentValue.querySelector("#local-vault-record-form");
  const editorDialog = documentValue.querySelector("#local-record-editor-dialog");
  const search = documentValue.querySelector("#personal-vault-search");
  const sort = documentValue.querySelector("#personal-vault-sort");
  const folderFilter = documentValue.querySelector("#personal-vault-folder-filter");
  const createButton = documentValue.querySelector("#local-record-create");
  const saveButton = documentValue.querySelector("#local-record-save");
  const keepDraftButton = documentValue.querySelector("#local-record-keep-draft");
  const cancelButton = documentValue.querySelector("#local-record-cancel");
  const editorTitle = documentValue.querySelector("#local-record-editor-title");
  const editorHint = documentValue.querySelector("#local-record-editor-hint");
  const editorFeedback = documentValue.querySelector("#local-record-feedback");
  const lockButton = documentValue.querySelector("#local-vault-lock");
  const type = documentValue.querySelector("#local-record-type");
  const title = documentValue.querySelector("#local-record-title");
  const titleRow = documentValue.querySelector("#local-record-title-row");
  const target = documentValue.querySelector("#local-record-target");
  const secret = documentValue.querySelector("#local-record-secret");
  const targetLabel = documentValue.querySelector("#local-record-target-label");
  const secretLabel = documentValue.querySelector("#local-record-secret-label");
  const targetRow = documentValue.querySelector("#local-record-target-row");
  const secretRow = documentValue.querySelector("#local-record-secret-row");
  const snippetFolderRow = documentValue.querySelector("#local-snippet-folder-row");
  const hostFields = documentValue.querySelector("#personal-host-fields");
  const hostProtocol = documentValue.querySelector("#local-host-protocol");
  const hostPort = documentValue.querySelector("#local-host-port");
  const hostUsername = documentValue.querySelector("#local-host-username");
  const hostFolder = documentValue.querySelector("#local-host-folder");
  const hostTags = documentValue.querySelector("#local-host-tags");
  const hostDescription = documentValue.querySelector("#local-host-description");
  const conflictPanel = documentValue.querySelector("#local-vault-conflicts");
  const conflictForm = documentValue.querySelector("#local-vault-conflicts-form");
  const conflictList = documentValue.querySelector("#local-vault-conflicts-list");
  const hostDetail = documentValue.querySelector("#host-detail-dialog");
  const hostDetailEyebrow = documentValue.querySelector("#host-detail-eyebrow");
  const hostDetailTitle = documentValue.querySelector("#host-detail-title");
  const hostDetailAddress = documentValue.querySelector("#host-detail-address");
  const hostDetailModified = documentValue.querySelector("#host-detail-modified");
  const hostDetailProtocol = documentValue.querySelector("#host-detail-protocol");
  const hostDetailPort = documentValue.querySelector("#host-detail-port");
  const hostDetailUsername = documentValue.querySelector("#host-detail-username");
  const hostDetailPasswordState = documentValue.querySelector("#host-detail-password-state");
  const hostDetailFolder = documentValue.querySelector("#host-detail-folder");
  const hostDetailTags = documentValue.querySelector("#host-detail-tags");
  const hostDetailDescription = documentValue.querySelector("#host-detail-description");
  const hostDetailCopy = documentValue.querySelector("#host-detail-copy");
  const hostDetailEdit = documentValue.querySelector("#host-detail-edit");
  const hostDetailCopyPassword = documentValue.querySelector("#host-detail-copy-password");
  const hostDetailOpenSSH = documentValue.querySelector("#host-detail-open-ssh");
  const hostDetailOpenSFTP = documentValue.querySelector("#host-detail-open-sftp");
  if (hostDetail && hostDetail.parentElement !== documentValue.body) documentValue.body.append(hostDetail);
  const filterButtons = [...documentValue.querySelectorAll("#personal-vault-filters [data-record-filter]")];
  const smartFilterButtons = [...documentValue.querySelectorAll("#personal-vault-filters [data-smart-filter]")];
  const bulkActions = documentValue.querySelector("#personal-bulk-actions");
  let controller = createLocalVaultController({ repository });
  let conflictResetListener = () => {};
  let filterChangeListener = () => {};
  let lockListener = async () => {};
  let activeRecordFilter = "all";
  let activeSmartFilter = null;
  let visibleRecordIDs = [];
  const selectedRecordIDs = new Set();
  const recentRecordIDs = [];
  let editingRecordID = null;
  let editingBase = null;
  let editorConflict = null;
  let savePending = false;
  let conflictMode = false;
  let scopeGeneration = 0;
  const snippetActions = documentValue.querySelector("#personal-snippet-actions");
  const snippetTreeActions = documentValue.querySelector("#personal-snippet-tree-actions");
  const snippetCount = documentValue.querySelector("#personal-snippet-count");
  const snippetFolder = documentValue.querySelector("#local-snippet-folder");
  const snippetFolderOptions = documentValue.querySelector("#local-snippet-folder-options");
  const snippetGroupEditor = documentValue.querySelector("#personal-snippet-group-editor");
  const snippetGroupForm = documentValue.querySelector("#personal-snippet-group-form");
  const snippetGroupParent = documentValue.querySelector("#personal-snippet-group-parent");
  const snippetGroupName = documentValue.querySelector("#personal-snippet-group-name");
  const snippetCollapsedFolders = new Set();
  const snippetFilteredCollapsedFolders = new Set();

  function newOption(value, text = value) {
    const option = documentValue.createElement("option");
    option.value = value;
    option.textContent = text;
    if (value && !["all", "none"].includes(value)) option.setAttribute("translate", "no");
    return option;
  }

  function resetSnippetBrowser({ lock = false } = {}) {
    snippetGroupForm?.reset();
    snippetGroupName?.setCustomValidity("");
    snippetGroupEditor?.close?.();
    if (search) search.value = "";
    if (folderFilter) folderFilter.value = "all";
    snippetFilteredCollapsedFolders.clear();
    selectedRecordIDs.clear();
    if (bulkActions) bulkActions.hidden = true;
    if (lock) {
      snippetCollapsedFolders.clear();
      snippetFolderOptions?.replaceChildren();
      snippetGroupParent?.replaceChildren(newOption("", "Без родительской папки"));
      folderFilter?.replaceChildren(newOption("all", "Все папки"));
      if (snippetFolder) snippetFolder.value = "";
      setText(snippetCount, "");
      recentRecordIDs.length = 0;
      visibleRecordIDs = [];
    }
  }

  function activeSnippetCollapsedFolders() {
    return search?.value.trim() || folderFilter?.value !== "all" || activeSmartFilter
      ? snippetFilteredCollapsedFolders : snippetCollapsedFolders;
  }

  function beginSnippetGroup(parent = null) {
    if (workspace.hidden || conflictMode || savePending) return;
    snippetGroupForm.reset();
    snippetGroupName.setCustomValidity("");
    snippetGroupParent.value = parent ?? (folderFilter.value.startsWith("folder:") ? folderFilter.value.slice(7) : "");
    snippetGroupEditor.showModal();
    snippetGroupName.focus();
  }

  function updateCreateButton() {
    const labels = {
      host: "Добавить Host",
      credential: "Добавить Credential",
      snippet: "Добавить Snippet",
      forwarding: "Добавить Forwarding",
    };
    setText(createButton, labels[activeRecordFilter] ?? "Добавить запись");
    if (createButton) createButton.hidden = activeRecordFilter === "snippet";
  }

  function resetEditor({ hide = true } = {}) {
    editingRecordID = null;
    editingBase = null;
    editorConflict = null;
    if (keepDraftButton) keepDraftButton.hidden = true;
    recordForm.reset();
    if (hide) editorDialog?.close?.();
    type.disabled = false;
    saveButton.textContent = "Зашифровать и сохранить";
    cancelButton.textContent = "Отменить";
    cancelButton.hidden = hide;
    target.removeAttribute("aria-invalid");
    setText(editorFeedback, "");
    setText(editorTitle, "Новая личная запись");
    setText(editorHint, "Запись шифруется в браузере перед сохранением.");
    updateLabels();
  }

  function beginCreate() {
    if (workspace.hidden || conflictMode || savePending) return;
    resetEditor({ hide: false });
    if (["host", "credential", "snippet", "forwarding"].includes(activeRecordFilter)) {
      type.value = activeRecordFilter;
      type.disabled = true;
    }
    if (type.value === "snippet" && folderFilter.value.startsWith("folder:")) snippetFolder.value = folderFilter.value.slice(7);
    cancelButton.textContent = "Отменить создание";
    updateLabels();
    setText(message, "Новая запись. Заполните поля и сохраните зашифрованную версию.");
    editorDialog?.showModal?.();
    (type.value ? title : type).focus();
  }

  function editorValues(record) {
    if (record.type === "host") {
      const values = personalHostEditorValues(record);
      // Serial uses a device path. Ignore any inactive port from other clients.
      if (values.protocol === "serial") values.port = 1;
      return values;
    }
    if (record.type === "snippet") return personalSnippetEditorValues(record);
    return localVaultRecordFormValues(record);
  }

  function draftValues() {
    if (type.value === "host") return {
      title: title.value, address: target.value, protocol: hostProtocol.value,
      port: Number(hostPort.value), username: hostUsername.value, folder: hostFolder.value,
      tags: hostTags.value, description: hostDescription.value,
    };
    if (type.value === "snippet") return { title: title.value, body: secret.value, folder: snippetFolder.value };
    return { title: title.value, target: target.value, secret: secret.value };
  }

  // A background pull can replace the document without replacing the open form.
  // Keep the endpoint together: an RDP address may itself encode the port.
  function mergeDraft(current, draft, confirm) {
    const endpoint = ["address", "protocol", "port"];
    const fields = Object.keys(draft);
    const groups = type.value === "host"
      ? [endpoint, ...fields.filter(key => !endpoint.includes(key)).map(key => [key])]
      : fields.map(key => [key]);
    const matches = (keys, a, b) => keys.every(key => a[key] === b[key]);
    const confirmed = confirm && editorConflict
      && matches(fields, current, editorConflict.current) && matches(fields, draft, editorConflict.draft);
    const result = { ...current };
    for (const keys of groups) {
      if (matches(keys, draft, editingBase.form)) continue;
      if (!confirmed && !matches(keys, current, editingBase.record) && !matches(keys, draft, current)) {
        editorConflict = { current, draft };
        if (keepDraftButton) keepDraftButton.hidden = false;
        setText(editorFeedback, "Одни и те же поля изменены на другом устройстве. Черновик остался в форме. Примените свои правки, чтобы заменить спорные поля, или отмените изменение, чтобы оставить новую версию.");
        return null;
      }
      for (const key of keys) result[key] = draft[key];
    }
    return result;
  }

  function beginEdit(record) {
    if (workspace.hidden || conflictMode || savePending) return;
    const values = editorValues(record);
    editingRecordID = record.id;
    type.value = record.type;
    type.disabled = true;
    title.value = values.title;
    target.value = values.target ?? "";
    secret.value = values.secret ?? "";
    if (record.type === "snippet") {
      secret.value = values.body;
      snippetFolder.value = values.folder;
    }
    if (record.type === "host") {
      target.value = values.address;
      hostProtocol.value = values.protocol;
      hostPort.value = String(values.port ?? "");
      hostUsername.value = values.username;
      hostFolder.value = values.folder;
      hostTags.value = values.tags;
      hostDescription.value = values.description;
    }
    saveButton.textContent = "Сохранить изменения";
    cancelButton.textContent = "Отменить изменение";
    cancelButton.hidden = false;
    setText(editorTitle, `Редактирование ${String(record.data?.title ?? "записи")}`);
    setText(editorHint, record.type === "host"
      ? "Основные поля и организация Host синхронизируются с приложением. Расширенные SSH/RDP-параметры сохраняются без изменений."
      : "Измените нужные поля и сохраните новую зашифрованную версию записи.");
    updateLabels();
    // Controls normalize values (e.g. textarea line endings and an empty port).
    // Compare each side with its own initial representation.
    editingBase = { record: values, form: draftValues() };
    editorDialog?.showModal?.();
    title.focus?.();
    setText(message, `Редактирование: ${String(record.data?.title ?? "Без названия")}.`);
  }

  function clearConflictUI() {
    // Background refresh also calls this while a record draft is open.
    if (conflictMode) setConflictMode(false);
    conflictPanel.hidden = true;
    conflictForm.reset();
    conflictList.replaceChildren();
    conflictResetListener();
  }

  function setConflictMode(active) {
    conflictMode = active;
    if (createButton) createButton.disabled = active;
    for (const control of recordForm.querySelectorAll("input, select, textarea, button")) control.disabled = active;
    for (const button of records.querySelectorAll(".record-actions button, [data-snippet-create-child]")) button.disabled = active;
    for (const button of snippetActions?.querySelectorAll("button") ?? []) button.disabled = active;
    if (!active) {
      type.disabled = Boolean(editingRecordID) || ["host", "credential", "snippet", "forwarding"].includes(activeRecordFilter);
      saveButton.disabled = savePending;
      updateLabels();
    }
  }

  function mode(value, { allowReauthentication = false } = {}) {
    const state = value === "waiting" ? "locked" : value;
    if (!["uninitialized", "locked", "unlocked", "restoring", "enrollment_pending", "reauthentication_required",
      "ownership_unverified", "error"].includes(state)) {
      throw new Error("invalid_personal_vault_state");
    }
    section.dataset.vaultState = state;
    if (state === "enrollment_pending") setText(message, "");
    workspace.hidden = state !== "unlocked";
    waiting.hidden = state === "unlocked";
    if (actions) actions.hidden = state !== "unlocked";
    const presentation = personalVaultStatePresentation(state);
    if (overviewNotice) {
      // "waiting" also covers startup and session changes, before an account's Vault is known.
      const notice = value === "waiting" ? null : presentation;
      overviewNotice.hidden = !notice;
      setText(overviewNotice.querySelector("strong"), notice?.title ?? "");
      setText(overviewNotice.querySelector("p"), value === "locked"
        ? "Откройте Vault, чтобы увидеть личные подключения." : notice?.description ?? "");
    }
    if (presentation) {
      setText(stateTitle, presentation.title);
      setText(stateDescription, presentation.description);
      const submit = reauthenticateForm?.querySelector('button[type="submit"]');
      if (submit && presentation.action) setText(submit, presentation.action);
    }
    if (reauthenticateForm) {
      reauthenticateForm.hidden = !allowReauthentication || !presentation?.action;
    }
    if (state !== "unlocked") {
      scopeGeneration += 1;
      resetEditor();
      resetSnippetBrowser({ lock: true });
      records.replaceChildren();
      for (const recordType of ["host", "credential", "snippet", "forwarding", "sshKey"]) {
        setText(documentValue.querySelector(`#workspace-${recordType}-count`), "—");
      }
    }
  }

  function updateLabels() {
    const labels = {
      host: ["Адрес", "Дополнительные данные не требуются"],
      credential: ["Имя пользователя", "Пароль, токен или ключ"],
      snippet: ["", "Текст Snippet"],
      forwarding: ["Назначение", "Параметры"],
    };
    const [targetText, secretText] = labels[type.value] ?? labels.host;
    setText(targetLabel, targetText);
    setText(secretLabel, secretText);
    const selected = Boolean(type.value);
    const visibility = recordFormFieldVisibility(type.value);
    titleRow.hidden = !selected;
    title.required = selected;
    saveButton.hidden = !selected;
    snippetFolderRow.hidden = !visibility.snippetFolder;
    snippetFolder.disabled = !visibility.snippetFolder || conflictMode;
    secret.rows = visibility.snippetFolder ? 6 : 3;
    setText(documentValue.querySelector("#local-record-secret-help"), visibility.snippetFolder
      ? "Команда и папка шифруются в Personal Vault и синхронизируются с приложением."
      : "Пароль, токен или ключ. Значение шифруется в браузере до синхронизации.");
    targetRow.hidden = !visibility.target;
    target.required = visibility.target;
    secret.required = type.value === "credential" || type.value === "snippet";
    hostFields.hidden = !visibility.hostFields;
    secretRow.hidden = !visibility.secret;
    hostPort.disabled = !visibility.hostFields || !["ssh", "telnet"].includes(hostProtocol.value);
    if (hostProtocol.value === "serial") hostPort.value = "1";
  }

  function render() {
    const english = activeInterfaceLocale(documentValue.documentElement?.lang) === "en";
    const current = controller.document();
    const counts = { host: 0, credential: 0, snippet: 0, forwarding: 0, sshKey: 0 };
    for (const record of current.records) {
      if (Object.hasOwn(counts, record.type)) counts[record.type] += 1;
    }
    for (const [recordType, count] of Object.entries(counts)) {
      setText(documentValue.querySelector(`#workspace-${recordType}-count`), String(count));
    }
    const showingSnippets = activeRecordFilter === "snippet";
    if (snippetActions) snippetActions.hidden = !showingSnippets;
    if (snippetTreeActions) snippetTreeActions.hidden = !showingSnippets;
    setText(documentValue.querySelector("#personal-vault-folder-label"), showingSnippets ? "Папка и вложенные" : "Папка Hosts");
    documentValue.querySelector("#personal-vault-folder-control").hidden = !["all", "host", "snippet"].includes(activeRecordFilter);
    search.placeholder = showingSnippets ? "Название, команда или папка" : "Название, адрес, логин или папка";
    const snippets = current.records.filter((record) => record.type === "snippet");
    const projections = snippets.map(personalSnippetProjection);
    const paths = teamSnippetFolderPaths(projections);
    const oldPaths = [...snippetFolderOptions.options].map((option) => option.value);
    if (JSON.stringify(oldPaths) !== JSON.stringify(paths)) {
      const parent = snippetGroupParent.value;
      snippetFolderOptions.replaceChildren(...paths.map((path) => newOption(path)));
      snippetGroupParent.replaceChildren(newOption("", "Без родительской папки"), ...paths.map((path) => newOption(path)));
      snippetGroupParent.value = paths.includes(parent) ? parent : "";
      for (const path of [...snippetCollapsedFolders]) if (path && !paths.includes(path)) snippetCollapsedFolders.delete(path);
    }
    const hostFolderName = personalHostFolderName;
    const selectedFolder = String(folderFilter?.value ?? "all");
    const folders = showingSnippets ? ["none", ...paths.map((path) => `folder:${path}`)] : [...new Set(current.records.filter((record) => record.type === "host").map(hostFolderName))]
      .sort((a, b) => a.localeCompare(b));
    if (folderFilter) {
      folderFilter.replaceChildren();
      for (const value of ["all", ...folders]) {
        const option = documentValue.createElement("option");
        option.value = value;
        option.textContent = value === "all" ? "Все папки" : showingSnippets && value === "none" ? "Без папки"
          : showingSnippets ? value.slice(7) : value;
        if (value !== "all" && !(showingSnippets && value === "none")) option.setAttribute("translate", "no");
        folderFilter.append(option);
      }
      folderFilter.value = selectedFolder === "all" || folders.includes(selectedFolder) ? selectedFolder : "all";
    }
    const filteredRecords = (activeRecordFilter === "all"
      ? current.records
      : current.records.filter((record) => record.type === activeRecordFilter))
      .filter((record) => activeSmartFilter !== "favorites" || record.data?.favorite === true)
      .filter((record) => activeSmartFilter !== "recent" || recentRecordIDs.includes(record.id))
      .filter((record) => record.type !== "host" || folderFilter?.value === "all" || hostFolderName(record) === folderFilter?.value);
    const query = String(search?.value ?? "").trim().toLocaleLowerCase();
    let visibleRecords = sortLocalVaultRecords(filteredRecords.filter((record) => {
      if (!query || showingSnippets) return true;
      const data = record.data ?? {};
      const host = record.type === "host" ? personalHostEditorValues(record) : null;
      const searchable = [data.title, data.address, data.username, data.destination, data.folder,
        host?.title, host?.address, host?.username, host?.folder, host?.tags,
        ...(Array.isArray(data.tags) ? data.tags : [])];
      return searchable.some((value) => String(value ?? "").toLocaleLowerCase().includes(query));
    }), sort?.value);
    if (showingSnippets) {
      const original = new Map(visibleRecords.map((record) => [record.id, record]));
      visibleRecords = filterTeamSnippets(visibleRecords.map(personalSnippetProjection), {
        query, folder: folderFilter.value, sort: sort.value,
      }).map((record) => original.get(record.id));
      setText(snippetCount, `Сниппеты: ${visibleRecords.length} / ${snippets.length}`);
    }
    if (activeRecordFilter === "host") {
      visibleRecords.sort((a, b) => hostFolderName(a).localeCompare(hostFolderName(b)));
    }
    visibleRecordIDs = visibleRecords.map((record) => record.id);
    for (const id of [...selectedRecordIDs]) {
      if (!current.records.some((record) => record.id === id)) selectedRecordIDs.delete(id);
    }
    if (bulkActions) {
      bulkActions.hidden = selectedRecordIDs.size === 0;
      setText(bulkActions.querySelector("[data-bulk-count]"), String(selectedRecordIDs.size));
    }
    records.replaceChildren();
    if (visibleRecords.length === 0) {
      const empty = documentValue.createElement("p");
      empty.className = "vault-empty";
      empty.textContent = current.records.length === 0
        ? "Personal Vault пока пуст. Данные появятся после первой синхронизации с Mac или ручного добавления."
        : showingSnippets && snippets.length > 0 ? "Ничего не найдено. Измените поиск, папку или быстрый фильтр."
        : "Записей этого типа пока нет.";
      records.append(empty);
      return;
    }
    const snippetTree = showingSnippets ? renderTeamSnippetTree({
      documentValue, container: records, records: visibleRecords.map(personalSnippetProjection),
      collapsed: activeSnippetCollapsedFolders(), editable: !conflictMode,
      idPrefix: "personal-snippet-folder-content",
      onToggle: (ids) => { visibleRecordIDs = ids; }, onCreateGroup: beginSnippetGroup,
    }) : null;
    if (snippetTree) visibleRecordIDs = snippetTree.visibleIDs;
    let renderedFolder = null;
    let folderContent = null;
    for (const record of visibleRecords) {
      if (activeRecordFilter === "host" && hostFolderName(record) !== renderedFolder) {
        renderedFolder = hostFolderName(record);
        folderContent = appendVaultFolderGroup({
          documentValue, container: records, name: renderedFolder, scope: "personal-hosts",
        });
      }
      const card = documentValue.createElement("article");
      const heading = documentValue.createElement("h4");
      const summary = documentValue.createElement("p");
      const metadata = documentValue.createElement("small");
      const actions = documentValue.createElement("div");
      const edit = documentValue.createElement("button");
      const remove = documentValue.createElement("button");
      const favorite = documentValue.createElement("button");
      const selector = documentValue.createElement("input");
      heading.textContent = String(record.data.title ?? "Без названия");
      summary.textContent = localVaultRecordSummary(record);
      metadata.textContent = `${record.type} · ${english ? "Modified" : "Изменено"}: ${formatVaultTimestamp(record.modifiedAt)}`;
      actions.className = "record-actions";
      edit.type = "button";
      edit.className = "secondary record-edit";
      edit.textContent = "Изменить";
      edit.addEventListener("click", (event) => {
        event.stopPropagation();
        beginEdit(record);
      });
      remove.type = "button";
      remove.className = "danger";
      remove.textContent = "Удалить";
      remove.addEventListener("click", async () => {
        if (!await requestConfirmation({
          title: "Удалить запись?",
          message: `«${heading.textContent}» будет удалена из Vault на всех устройствах.`,
          confirmLabel: "Удалить",
          danger: true,
        })) return;
        remove.disabled = true;
        try {
          await controller.delete(record.id);
          if (editingRecordID === record.id) resetEditor();
          clearConflictUI();
          setText(message, "Запись удалена. Tombstone сохранён в зашифрованном Vault.");
          render();
        } catch {
          setText(message, "Не удалось сохранить удаление.");
          remove.disabled = false;
        }
      });
      favorite.type = "button";
      favorite.className = "secondary record-favorite";
      favorite.textContent = record.data?.favorite === true ? "★" : "☆";
      favorite.setAttribute("aria-label", record.data?.favorite === true
        ? (english ? "Remove from favorites" : "Убрать из избранного")
        : (english ? "Add to favorites" : "Добавить в избранное"));
      favorite.addEventListener("click", async (event) => {
        event.stopPropagation();
        favorite.disabled = true;
        try {
          await controller.upsert({ id: record.id, type: record.type, data: { ...record.data, favorite: record.data?.favorite !== true } });
          render();
        } catch { setText(message, "Не удалось изменить избранное."); favorite.disabled = false; }
      });
      selector.type = "checkbox";
      selector.className = "record-select";
      selector.checked = selectedRecordIDs.has(record.id);
      selector.setAttribute("aria-label", `${english ? "Select" : "Выбрать"} ${heading.textContent}`);
      selector.addEventListener("click", (event) => event.stopPropagation());
      selector.addEventListener("change", () => {
        if (selector.checked) selectedRecordIDs.add(record.id); else selectedRecordIDs.delete(record.id);
        render();
      });
      card.classList.add("resource-card", "resource-card-clickable", `resource-card-${record.type}`);
      const openResource = () => {
        const recentIndex = recentRecordIDs.indexOf(record.id);
        if (recentIndex >= 0) recentRecordIDs.splice(recentIndex, 1);
        recentRecordIDs.unshift(record.id);
        recentRecordIDs.splice(24);
        if (record.type === "host") {
          setText(hostDetailEyebrow, "HOST · PERSONAL VAULT");
          setText(hostDetailTitle, String(record.data.title ?? "Host"));
          const connection = personalHostEditorValues(record);
          const displayAddress = connection.protocol === "rdp" ? connection.address : String(record.data.address ?? "");
          setText(hostDetailAddress, displayAddress || "—");
          setText(hostDetailModified, formatVaultTimestamp(record.modifiedAt));
          setText(hostDetailProtocol, connection.protocol.toUpperCase());
          setText(hostDetailPort, connection.protocol === "serial" || connection.port === null ? "—" : String(connection.port));
          setText(hostDetailUsername, connection.username || "—");
          setText(hostDetailPasswordState, "Управляется приложением");
          setText(hostDetailFolder, connection.folder || "Без папки");
          setText(hostDetailTags, connection.tags || "—");
          setText(hostDetailDescription, connection.description || "—");
          hostDetailCopy.hidden = false;
          hostDetailCopy.onclick = async () => {
            try {
              await documentValue.defaultView.navigator.clipboard.writeText(displayAddress);
              setText(message, "Адрес Host скопирован без передачи в Cloud.");
            } catch { setText(message, "Браузер не разрешил доступ к буферу обмена."); }
          };
          hostDetailEdit.hidden = false;
          hostDetailEdit.onclick = () => { hostDetail.close?.(); beginEdit(record); };
          hostDetailCopyPassword.hidden = true;
          hostDetailOpenSSH.hidden = true;
          hostDetailOpenSFTP.hidden = true;
          hostDetail?.showModal();
          return;
        }
        showVaultResourceDetail({
          documentValue, record, scopeLabel: "PERSONAL VAULT", onEdit: beginEdit,
          onStatus: (value) => setText(message, value),
        });
      };
      card.tabIndex = 0;
      card.setAttribute("aria-label", `${english ? "Open" : "Открыть"} ${record.type} ${heading.textContent}`);
      card.addEventListener("click", (event) => {
        if (event.target.closest?.("button, input, select, textarea, a, summary, label")) return;
        openResource();
      });
      card.addEventListener("keydown", (event) => {
        if (!["Enter", " "].includes(event.key) || event.target !== card) return;
        event.preventDefault();
        openResource();
      });
      actions.append(favorite, edit, remove);
      card.append(selector, heading, summary, metadata, actions);
      const snippetContainer = snippetTree?.containers.get(record.id);
      if (snippetContainer) snippetContainer.insertBefore(card, snippetContainer.querySelector(":scope > .snippet-folder-group"));
      else (folderContent ?? records).append(card);
    }
    for (const button of records.querySelectorAll(".record-actions button")) button.disabled = conflictMode;
  }

  recordForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (workspace.hidden || conflictMode || savePending || !type.value) return;
    const generation = scopeGeneration;
    savePending = true;
    saveButton.disabled = true;
    setText(editorFeedback, "");
    try {
      const existing = editingRecordID
        ? controller.document().records.find((record) => record.id === editingRecordID)
        : null;
      if (keepDraftButton) keepDraftButton.hidden = true;
      if (editingRecordID && (!existing || existing.type !== type.value)) {
        editorConflict = null;
        setText(editorFeedback, "Запись удалена или её тип изменился. Черновик остался в форме. Скопируйте нужные данные перед закрытием.");
        // Apply may have disappeared. Keep focus in the dialog without targeting Cancel.
        if (editorFeedback) {
          editorFeedback.tabIndex = -1;
          editorFeedback.focus();
        }
        return;
      }
      const draft = draftValues();
      const values = existing ? mergeDraft(editorValues(existing), draft, keepDraftButton && event.submitter === keepDraftButton) : draft;
      if (!values) return;
      editorConflict = null;
      const data = type.value === "host"
        ? personalHostRecordData({ ...values, baseData: existing?.data })
        : type.value === "snippet"
          ? personalSnippetRecordData({ ...values, recordID: existing?.id }, existing?.data)
          : localVaultRecordData(type.value, values, existing?.data);
      await controller.upsert({
        ...(editingRecordID ? { id: editingRecordID } : {}),
        type: type.value,
        data,
      });
      if (generation !== scopeGeneration) return;
      const wasEditing = Boolean(editingRecordID);
      resetEditor();
      clearConflictUI();
      setText(message, wasEditing ? "Изменения зашифрованы и сохранены." : "Запись локально зашифрована и сохранена.");
      render();
    } catch (error) {
      if (generation !== scopeGeneration) return;
      if (error?.message === "invalid_personal_host_rdp") {
        target.setAttribute("aria-invalid", "true");
        setText(editorFeedback, "Проверьте адрес RDP. Укажите порт от 1 до 65535, например desktop:3391 или [::1]:3391.");
        target.focus();
      } else {
        setText(editorFeedback, "Не удалось сохранить запись. Введённые данные остались в форме.");
      }
    } finally {
      savePending = false;
      saveButton.disabled = conflictMode;
      if (editorConflict && keepDraftButton && !keepDraftButton.hidden) {
        // The warning and extra action can push Cancel below the dialog edge.
        saveButton.focus({ preventScroll: true });
        saveButton.parentElement?.scrollIntoView({ block: "nearest" });
      }
    }
  });

  documentValue.querySelector("#personal-snippet-create")?.addEventListener("click", beginCreate);
  documentValue.querySelector("#personal-snippet-group-create")?.addEventListener("click", () => beginSnippetGroup());
  snippetGroupName?.addEventListener("input", () => snippetGroupName.setCustomValidity(""));
  snippetGroupParent?.addEventListener("change", () => snippetGroupName.setCustomValidity(""));
  documentValue.querySelector("#personal-snippet-group-cancel")?.addEventListener("click", () => { snippetGroupForm.reset(); snippetGroupEditor.close(); });
  snippetGroupForm?.addEventListener("submit", (event) => {
    event.preventDefault();
    if (workspace.hidden || conflictMode || savePending) return;
    try {
      const name = normalizeTeamSnippetFolder(snippetGroupName.value);
      if (!name || name.includes("/")) throw new Error("invalid_snippet_folder");
      const path = normalizeTeamSnippetFolder([snippetGroupParent.value, name].filter(Boolean).join("/"));
      if (teamSnippetFolderPaths(controller.document().records.filter((record) => record.type === "snippet").map(personalSnippetProjection)).includes(path)) throw new Error("snippet_folder_exists");
      snippetGroupEditor.close();
      beginCreate();
      type.value = "snippet";
      snippetFolder.value = path;
      updateLabels();
      title.focus();
    } catch {
      const error = "Укажите новое имя без /; полный путь — не более 120 символов.";
      snippetGroupName.setCustomValidity(documentValue.defaultView?.SelectiveRemoteI18n?.t(error) ?? error);
      snippetGroupName.reportValidity();
    }
  });
  for (const button of documentValue.querySelectorAll("[data-personal-snippet-expand]")) {
    button.addEventListener("click", () => {
      if (workspace.hidden) return;
      const collapsed = activeSnippetCollapsedFolders();
      collapsed.clear();
      if (button.dataset.personalSnippetExpand === "false") {
        const snippets = controller.document().records.filter((record) => record.type === "snippet");
        for (const path of ["", ...teamSnippetFolderPaths(snippets.map(personalSnippetProjection))]) collapsed.add(path);
      }
      render();
    });
  }
  editorDialog?.addEventListener("cancel", () => resetEditor());
  type.addEventListener("change", () => {
    updateRDPPort();
    updateLabels();
  });
  createButton?.addEventListener("click", beginCreate);
  function updateRDPPort() {
    const rdp = type.value === "host" && hostProtocol.value === "rdp";
    if (rdp) {
      const { port } = personalRDPEndpoint(target.value);
      hostPort.value = String(port ?? "");
      if (port === null) return;
    }
    if (target.hasAttribute("aria-invalid")) {
      target.removeAttribute("aria-invalid");
      setText(editorFeedback, "");
    }
  }
  target.addEventListener("input", updateRDPPort);
  hostProtocol.addEventListener("change", () => {
    if (hostProtocol.value === "ssh") hostPort.value = "22";
    if (hostProtocol.value === "telnet") hostPort.value = "23";
    updateRDPPort();
    updateLabels();
  });
  cancelButton.addEventListener("click", () => {
    resetEditor();
    setText(message, "Изменение отменено.");
  });
  search?.addEventListener("input", () => { snippetFilteredCollapsedFolders.clear(); render(); });
  sort?.addEventListener("change", render);
  folderFilter?.addEventListener("change", () => { snippetFilteredCollapsedFolders.clear(); render(); });
  for (const button of filterButtons) {
    button.addEventListener("click", () => {
      resetEditor();
      resetSnippetBrowser();
      activeRecordFilter = button.dataset.recordFilter || "all";
      activeSmartFilter = null;
      updateCreateButton();
      for (const candidate of filterButtons) {
        candidate.classList.toggle("active", candidate === button);
      }
      for (const candidate of smartFilterButtons) candidate.classList.remove("active");
      if (!workspace.hidden) render();
      filterChangeListener(activeRecordFilter);
    });
  }
  for (const button of smartFilterButtons) {
    button.addEventListener("click", () => {
      activeSmartFilter = activeSmartFilter === button.dataset.smartFilter ? null : button.dataset.smartFilter;
      snippetFilteredCollapsedFolders.clear();
      for (const candidate of smartFilterButtons) candidate.classList.toggle("active", candidate.dataset.smartFilter === activeSmartFilter);
      if (!workspace.hidden) render();
    });
  }
  bulkActions?.querySelector("[data-bulk-select-visible]")?.addEventListener("click", () => {
    for (const id of visibleRecordIDs) selectedRecordIDs.add(id);
    render();
  });
  bulkActions?.querySelector("[data-bulk-clear]")?.addEventListener("click", () => {
    selectedRecordIDs.clear(); render();
  });
  bulkActions?.querySelector("[data-bulk-favorite]")?.addEventListener("click", async () => {
    const chosen = controller.document().records.filter((record) => selectedRecordIDs.has(record.id));
    for (const record of chosen) await controller.upsert({ id: record.id, type: record.type, data: { ...record.data, favorite: true } });
    setText(message, `Добавлено в избранное: ${chosen.length}.`);
    selectedRecordIDs.clear(); render();
  });
  bulkActions?.querySelector("[data-bulk-delete]")?.addEventListener("click", async () => {
    if (!selectedRecordIDs.size || !await requestConfirmation({
      title: "Удалить выбранные записи?", message: `Будет удалено записей: ${selectedRecordIDs.size}.`, confirmLabel: "Удалить", danger: true,
    })) return;
    for (const id of [...selectedRecordIDs]) await controller.delete(id);
    setText(message, "Выбранные записи удалены. Tombstones сохранены в зашифрованном Vault.");
    selectedRecordIDs.clear(); render();
  });
  lockButton.addEventListener("click", async () => {
    lockButton.disabled = true;
    const lockedController = controller;
    let lockedGeneration;
    const cleanupConfirmed = await lockPersonalVault({ controller: lockedController, cleanup: lockListener, onLocked() {
      resetEditor();
      clearConflictUI();
      mode("locked");
      lockedGeneration = scopeGeneration;
      records.replaceChildren();
      setText(stateDescription, "");
      setText(message, "Проверяем локальное хранилище…");
      publishSyncObservation(documentValue, { scope: "personal", type: "locked" });
    } });
    if (controller === lockedController && lockedGeneration === scopeGeneration && workspace.hidden) {
      if (!cleanupConfirmed) {
        setText(message, "Vault заблокирован. Не удалось подтвердить удаление сохранённого ключа доверенного браузера.");
      } else if (reauthenticateForm) {
        // Only offer the existing sign-in flow once the previous remembered session is gone.
        reauthenticateForm.reset();
        reauthenticateForm.hidden = false;
        setText(stateDescription, personalVaultStatePresentation("locked").description);
        setText(message, "");
        if (!section.hidden && documentValue.activeElement === documentValue.body) stateTitle?.focus?.();
      } else {
        setText(message, "Vault заблокирован. Войдите в аккаунт снова, чтобы открыть его.");
      }
    }
    lockButton.disabled = false;
  });

  updateLabels();
  updateCreateButton();
  try {
    const status = await controller.status();
    mode(status === "unlocked" ? "unlocked" : "waiting");
    setText(message, status === "unlocked"
      ? "Данные расшифрованы локально только для этой вкладки."
      : "Войдите в аккаунт, чтобы открыть Personal Vault на этом устройстве.");
  } catch {
    waiting.hidden = true;
    workspace.hidden = true;
    setText(message, "Локальное защищённое хранилище недоступно в этом браузере.");
  }
  return {
    get controller() { return controller; },
    get state() { return section.dataset.vaultState; },
    repository,
    mode,
    render,
    clearConflictUI,
    setConflictMode,
    closeEditor() {
      resetEditor();
      resetSnippetBrowser();
    },
    setFilter(value) {
      resetEditor();
      if (value !== activeRecordFilter) {
        resetSnippetBrowser();
        activeSmartFilter = null;
        for (const button of smartFilterButtons) button.classList.remove("active");
      }
      activeRecordFilter = ["all", "host", "credential", "snippet", "forwarding", "sshKey"].includes(value) ? value : "all";
      updateCreateButton();
      for (const button of filterButtons) {
        button.classList.toggle("active", button.dataset.recordFilter === activeRecordFilter);
      }
      if (!workspace.hidden) render();
    },
    setConflictResetListener(listener) {
      conflictResetListener = typeof listener === "function" ? listener : () => {};
    },
    setFilterChangeListener(listener) {
      filterChangeListener = typeof listener === "function" ? listener : () => {};
    },
    setLockListener(listener) {
      lockListener = typeof listener === "function" ? listener : async () => {};
    },
    useController(nextController) {
      if (!nextController || typeof nextController.status !== "function") {
        throw new Error("invalid_local_vault");
      }
      controller = nextController;
    },
    async restoreModeFromLocalStatus() {
      const status = await controller.status();
      mode(status === "unlocked" ? "unlocked" : "waiting");
    },
  };
}

export async function resolveTeamVaultFormat(client, scope) {
  const context = await client.accessClient().getContext(scope);
  if (!["V1_ACTIVE","V2_PREPARING","V2_READY","V2_ACTIVE"].includes(context?.formatState)) throw new Error("publication_format_unknown");
  return context.formatState;
}

export async function maintainAccessibleTeamVaultWrappers({
  client,
  identity,
  team,
  vaults = [],
  repositoryFactory = createIndexedDBTeamVaultRepository,
  controllerFactory = createTeamVaultController,
  synchronize = synchronizeTeamVault,
  provision = provisionTeamVaultWrappers,
  rotate = rotateTeamVault,
  isCurrent = () => true,
} = {}) {
  if (!client || !identity || !team?.id || !team?.role || !Array.isArray(vaults)) {
    throw new Error("invalid_team_vault_maintenance");
  }
  const outcome = { attempted: 0, synchronized: 0, rotated: 0, granted: 0, unavailable: 0, failed: 0 };
  for (const vault of vaults.slice(0, 256)) {
    if (!isCurrent()) return outcome;
    if (!vault?.id) continue;
    outcome.attempted += 1;
    const scope = { type: "team", teamID: team.id, vaultID: vault.id };
    let format;
    try { format = await resolveTeamVaultFormat(client, scope); }
    catch { if (!isCurrent()) return outcome; outcome.failed += 1; continue; }
    if (!isCurrent()) return outcome;
    if (format !== "V1_ACTIVE") { outcome.unavailable += 1; continue; }
    const maintenanceController = controllerFactory({
      repository: repositoryFactory(scope),
      identity,
      scope,
    });
    try {
      if (vault.rotationRequired) {
        if (!["owner", "admin"].includes(team.role)) {
          outcome.unavailable += 1;
          continue;
        }
        const rotation = await rotate({ client, controller: maintenanceController, role: team.role });
        if (!isCurrent()) return outcome;
        if (rotation.status === "rotated") outcome.rotated += 1;
        else outcome.failed += 1;
        continue;
      }
      const synchronization = await synchronize({
        client,
        controller: maintenanceController,
        role: team.role,
      });
      if (!isCurrent()) return outcome;
      if (["conflict", "remote_changed"].includes(synchronization.status)) {
        outcome.failed += 1;
        continue;
      }
      outcome.synchronized += 1;
      const provisioning = await provision({ client, controller: maintenanceController });
      if (!isCurrent()) return outcome;
      outcome.granted += provisioning?.granted ?? 0;
    } catch (error) {
      if (!isCurrent()) return outcome;
      if (["team_vault_key_unavailable", "device_approval_required", "team_vault_rotation_required"]
        .includes(String(error?.message ?? ""))) {
        outcome.unavailable += 1;
      } else {
        outcome.failed += 1;
      }
    } finally {
      maintenanceController?.lock?.();
    }
  }
  return outcome;
}

export async function preprovisionTeamInvitationWrappers({
  client,
  identity,
  team,
  invitation,
  repositoryFactory = createIndexedDBTeamVaultRepository,
  controllerFactory = createTeamVaultController,
  synchronize = synchronizeTeamVault,
  isCurrent = () => true,
} = {}) {
  const plan = invitation?.preprovisioning;
  if (!client || !identity || !team?.id || !team?.role || !invitation?.id || !plan) {
    throw new Error("invalid_team_invitation_preprovisioning");
  }
  const captured = captureTeamWorkspaceContext({ client, identity, activationEpoch: 0 });
  const requireCurrent = () => {
    if (!isCurrent() || !teamWorkspaceContextMatches(captured, { client, identity, activationEpoch: 0 })) {
      throw new Error("authentication_required");
    }
  };
  requireCurrent();
  const wrappers = [];
  for (const plannedVault of plan.vaults) {
    requireCurrent();
    const scope = { type: "team", teamID: team.id, vaultID: plannedVault.vaultID };
    const temporaryController = controllerFactory({
      repository: repositoryFactory(scope),
      identity,
      scope,
    });
    try {
      const outcome = await synchronize({ client, controller: temporaryController, role: team.role });
      requireCurrent();
      if (["conflict", "remote_changed"].includes(outcome.status)) {
        throw new Error("team_invitation_wrapper_preprovision_failed");
      }
      const state = await temporaryController.syncState();
      requireCurrent();
      if (state.keyGeneration !== plannedVault.keyGeneration) {
        throw new Error("team_invitation_wrapper_preprovision_failed");
      }
      for (const device of plan.devices) {
        const wrapper = await temporaryController.prepareWrapper({
          ...device,
          membershipID: plan.membershipID,
          membershipEpoch: plan.membershipEpoch,
        });
        requireCurrent();
        wrappers.push({
          vaultID: plannedVault.vaultID,
          keyGeneration: plannedVault.keyGeneration,
          wrapper,
        });
      }
    } finally {
      temporaryController?.lock?.();
    }
  }
  if (wrappers.length !== plan.devices.length * plan.vaults.length) {
    throw new Error("team_invitation_wrapper_preprovision_failed");
  }
  requireCurrent();
  const result = await client.preprovisionTeamInvitationWrappers({
    teamID: team.id,
    invitationID: invitation.id,
    wrappers,
  });
  requireCurrent();
  return result;
}

export function teamRoleLabel(role, locale = activeInterfaceLocale()) {
  const labels = {
    ru: { owner: "Владелец", admin: "Администратор", editor: "Редактор", viewer: "Просмотр" },
    en: { owner: "Owner", admin: "Administrator", editor: "Editor", viewer: "Viewer" },
  };
  return labels[activeInterfaceLocale(locale)][role] ?? String(role ?? "");
}

export function teamSyncOutcomeMessage(result) {
  const messages = {
    initialized: `Shared Vault инициализирован · ревизия ${result.revision}.`,
    uploaded: `Зашифрованная Team-ревизия ${result.revision} загружена.`,
    uploaded_with_new_local_changes: `Ревизия ${result.revision} загружена; новые локальные изменения останутся для следующего цикла.`,
    downloaded: `Team-ревизия ${result.revision} загружена и объединена локально.`,
    up_to_date: `Shared Vault синхронизирован · ревизия ${result.revision}.`,
    remote_changed: `Team Vault изменился до ревизии ${result.remoteRevision}. Следующий цикл повторит синхронизацию.`,
    conflict: result.status === "conflict"
      ? `Обнаружено конфликтов: ${result.conflicts.length}. Выберите версии явно.` : null,
  };
  return messages[result.status] ?? "Синхронизация завершена.";
}

export function teamDeviceAdmissionErrorMessage(admitted) {
  return admitted > 0
    ? `Допущено устройств: ${admitted}. Проверьте синхронизацию и выдачу ключей.`
    : "Не удалось подтвердить результат допуска. Обновите список устройств и проверьте доступ.";
}

export function teamArchiveErrorMessage(error, remotelyArchived = false) {
  if (remotelyArchived) return "Team архивирована, но локальную очистку или обновление списка не удалось завершить.";
  const code = String(error?.message ?? "");
  if (code === "invalid_credentials") {
    return "Текущий пароль неверен. Введите пароль текущего аккаунта и повторите.";
  }
  if (code === "team_name_mismatch") {
    return "Название не совпадает. Введите точное название Team и повторите.";
  }
  return "Team не архивирована. Проверьте полномочия Owner и повторите попытку.";
}

export function initializeTeamWorkspace({
  documentValue = document,
  client,
  deviceTrustRepository = null,
  teamIdentityRepository = null,
  confirmValue = null,
  initialInvitationToken = null,
  setIntervalValue = globalThis.setInterval,
  clearIntervalValue = globalThis.clearInterval,
  backgroundSyncIntervalMilliseconds = 15_000,
  workspaceRefreshIntervalMilliseconds = 10_000,
  accessResolveLabel = () => null,
  onAccessCommitted = () => {},
  onSessionRetired = () => {},
} = {}) {
  const section = documentValue.querySelector("#team-vault");
  if (!section || !client) return null;
  const requestConfirmation = createConfirmationRequester({ documentValue, confirmValue });
  const sectionTitle = documentValue.querySelector("#team-vault-title");
  const message = documentValue.querySelector("#team-vault-message");
  const devices = documentValue.querySelector("#team-devices");
  const deviceOrbit = documentValue.querySelector("#device-vault-orbit");
  const devicesRefresh = documentValue.querySelector("#team-devices-refresh");
  const deviceTrustContainer = documentValue.querySelector("#device-trust-panel");
  const createTeamForm = documentValue.querySelector("#team-create-form");
  const acceptInvitationForm = documentValue.querySelector("#team-invitation-accept-form");
  const pendingInvitations = documentValue.querySelector("#team-pending-invitations");
  const onboarding = documentValue.querySelector("#team-onboarding");
  const teamSelect = documentValue.querySelector("#team-select");
  const teamRefresh = documentValue.querySelector("#team-refresh");
  const selectedPanel = documentValue.querySelector("#team-selected");
  const teamSummary = documentValue.querySelector("#team-selected .team-summary");
  const teamRole = documentValue.querySelector("#team-role");
  const members = documentValue.querySelector("#team-members");
  const membersView = documentValue.querySelector("#team-members-view");
  const memberSearch = documentValue.querySelector("#team-member-search");
  const memberRoleFilter = documentValue.querySelector("#team-member-role-filter");
  const memberCount = documentValue.querySelector("#team-member-count");
  const memberMore = documentValue.querySelector("#team-member-more");
  const inviteForm = documentValue.querySelector("#team-invite-form");
  const inviteEmailSubmit = documentValue.querySelector("#team-invite-email-submit");
  const inviteLinkCreate = documentValue.querySelector("#team-invite-link-create");
  const inviteLinkResult = documentValue.querySelector("#team-invite-link-result");
  const inviteLinkValue = documentValue.querySelector("#team-invite-link-value");
  const inviteLinkCopy = documentValue.querySelector("#team-invite-link-copy");
  const activeInvitations = documentValue.querySelector("#team-active-invitations");
  const deviceAdmissionPolicyPanel = documentValue.querySelector("#team-device-admission-policy");
  const deviceAdmissionToggle = documentValue.querySelector("#team-device-admission-toggle");
  const deviceAdmissionStatus = documentValue.querySelector("#team-device-admission-status");
  const lifecyclePanel = documentValue.querySelector("#team-lifecycle");
  const renameTeamForm = documentValue.querySelector("#team-rename-form");
  const transferOwnershipForm = documentValue.querySelector("#team-ownership-transfer-form");
  const transferOwnershipMember = documentValue.querySelector("#team-ownership-member");
  const archiveTeamForm = documentValue.querySelector("#team-archive-form");
  const archiveTeamMessage = documentValue.querySelector("#team-archive-message");
  const createVaultForm = documentValue.querySelector("#team-vault-create-form");
  const vaultDirectoryView = documentValue.querySelector("#team-vault-directory-view");
  const vaultSelect = documentValue.querySelector("#team-vault-select");
  const vaultOpen = documentValue.querySelector("#team-vault-open");
  const workspace = documentValue.querySelector("#team-vault-workspace");
  const workspaceTitle = documentValue.querySelector("#team-vault-workspace-title");
  const workspaceStatus = documentValue.querySelector("#team-vault-workspace-status");
  const syncButton = documentValue.querySelector("#team-vault-sync");
  const rotateButton = documentValue.querySelector("#team-vault-rotate");
  const grantWrappersButton = documentValue.querySelector("#team-vault-grant-wrappers");
  const lockButton = documentValue.querySelector("#team-vault-lock");
  const recordForm = documentValue.querySelector("#team-vault-record-form");
  const recordEditor = documentValue.querySelector("#team-record-editor");
  const recordEditorSummary = documentValue.querySelector("#team-record-editor-summary");
  const recordCreate = documentValue.querySelector("#team-record-create");
  const recordCancel = documentValue.querySelector("#team-record-cancel");
  const recordType = documentValue.querySelector("#team-record-type");
  const recordTitle = documentValue.querySelector("#team-record-title");
  const recordTarget = documentValue.querySelector("#team-record-target");
  const recordSecret = documentValue.querySelector("#team-record-secret");
  const recordTargetLabel = documentValue.querySelector("#team-record-target-label");
  const recordSecretLabel = documentValue.querySelector("#team-record-secret-label");
  const recordTargetRow = documentValue.querySelector("#team-record-target-row");
  const recordSecretRow = documentValue.querySelector("#team-record-secret-row");
  const snippetFolderRow = documentValue.querySelector("#team-snippet-folder-row");
  const records = documentValue.querySelector("#team-vault-records");
  const hostFields = documentValue.querySelector("#team-host-fields");
  const hostProtocol = documentValue.querySelector("#team-host-protocol");
  const hostPort = documentValue.querySelector("#team-host-port");
  const hostUsername = documentValue.querySelector("#team-host-username");
  const hostPassword = documentValue.querySelector("#team-host-password");
  const hostRemovePassword = documentValue.querySelector("#team-host-remove-password");
  const hostFolder = documentValue.querySelector("#team-host-folder");
  const hostFolderOptions = documentValue.querySelector("#team-host-folder-options");
  const hostTags = documentValue.querySelector("#team-host-tags");
  const hostDescription = documentValue.querySelector("#team-host-description");
  const hostBrowser = documentValue.querySelector("#team-host-browser");
  const snippetBrowser = documentValue.querySelector("#team-snippet-browser");
  const snippetSearch = documentValue.querySelector("#team-snippet-search");
  const snippetFolderFilter = documentValue.querySelector("#team-snippet-folder-filter");
  const snippetSort = documentValue.querySelector("#team-snippet-sort");
  const snippetCount = documentValue.querySelector("#team-snippet-count");
  const snippetFolder = documentValue.querySelector("#team-snippet-folder");
  const snippetFolderOptions = documentValue.querySelector("#team-snippet-folder-options");
  const snippetCreate = documentValue.querySelector("#team-snippet-create");
  const snippetGroupCreate = documentValue.querySelector("#team-snippet-group-create");
  const snippetGroupEditor = documentValue.querySelector("#team-snippet-group-editor");
  const snippetGroupForm = documentValue.querySelector("#team-snippet-group-form");
  const snippetGroupParent = documentValue.querySelector("#team-snippet-group-parent");
  const snippetGroupName = documentValue.querySelector("#team-snippet-group-name");
  const snippetCollapsedFolders = new Set();
  const snippetFilteredCollapsedFolders = new Set();
  const hostSearch = documentValue.querySelector("#team-host-search");
  const hostFolderFilter = documentValue.querySelector("#team-host-folder-filter");
  const hostDetail = documentValue.querySelector("#host-detail-dialog");
  const hostDetailEyebrow = documentValue.querySelector("#host-detail-eyebrow");
  const hostDetailTitle = documentValue.querySelector("#host-detail-title");
  const hostDetailAddress = documentValue.querySelector("#host-detail-address");
  const hostDetailProtocol = documentValue.querySelector("#host-detail-protocol");
  const hostDetailPort = documentValue.querySelector("#host-detail-port");
  const hostDetailUsername = documentValue.querySelector("#host-detail-username");
  const hostDetailPasswordState = documentValue.querySelector("#host-detail-password-state");
  const hostDetailModified = documentValue.querySelector("#host-detail-modified");
  const hostDetailFolder = documentValue.querySelector("#host-detail-folder");
  const hostDetailTags = documentValue.querySelector("#host-detail-tags");
  const hostDetailDescription = documentValue.querySelector("#host-detail-description");
  const hostDetailCopy = documentValue.querySelector("#host-detail-copy");
  const hostDetailEdit = documentValue.querySelector("#host-detail-edit");
  const hostDetailCopyPassword = documentValue.querySelector("#host-detail-copy-password");
  const hostDetailOpenSSH = documentValue.querySelector("#host-detail-open-ssh");
  const hostDetailOpenSFTP = documentValue.querySelector("#host-detail-open-sftp");
  const conflictPanel = documentValue.querySelector("#team-vault-conflicts");
  const conflictForm = documentValue.querySelector("#team-vault-conflicts-form");
  const conflictList = documentValue.querySelector("#team-vault-conflicts-list");
  const conflictApply = documentValue.querySelector("#team-vault-conflicts-apply");
  const overviewTeamCount = documentValue.querySelector("#workspace-team-count");
  const overviewInvitationCount = documentValue.querySelector("#workspace-team-invitation-count");
  const overviewStatus = documentValue.querySelector("#workspace-team-overview-status");
  const activityView = documentValue.querySelector("#team-activity-view");
  const activityList = documentValue.querySelector("#team-activity-list");
  const activityRefresh = documentValue.querySelector("#team-activity-refresh");
  const activityMore = documentValue.querySelector("#team-activity-more");
  const smartFilterButtons = [...documentValue.querySelectorAll("#team-resource-filters [data-team-smart-filter]")];
  const bulkActions = documentValue.querySelector("#team-bulk-actions");
  let identity = null;
  let trustPanel = null;
  let teams = [];
  let vaults = [];
  let teamMembers = [];
  let ownershipMembers = [];
  let memberNextCursor = null;
  let memberTotal = 0;
  let memberSearchTimer = null;
  let memberRequestGeneration = 0;
  let teamActivationEpoch = 0, teamVaultLockEpoch = 0, teamListRequestGeneration = 0, selectedTeamRequestGeneration = 0;
  let teamVaultManuallyLocked = false;
  let teamInvitations = [];
  let accountInvitations = [];
  let notificationSourceSequence = 0;
  let deviceAdmissionPolicy = null;
  const accessView = documentValue.querySelector("#team-access-view");
  const accessManager = accessView && typeof client.accessClient === "function"
    ? createAccessManager({ root: accessView, client: client.accessClient(),
      resolveLabel: reference => {
        const model=publicationClient?.view()?.models.find(value=>value.resourceID===(reference.id??reference.resourceID)&&value.teamID===reference.teamID&&value.vaultID===reference.vaultID);
        return model ? (model.record?.data?.title??model.metadata?.title??model.folder?.path??null) : accessResolveLabel(reference);
      }, publicationDriver: scope => publicationDriverFor(scope), onCommitted: async (result, scope) => {
        onAccessCommitted(result, scope);
        if(result?.vaults && selectedTeam?.id === scope.teamID && selectedVault?.id === scope.vaultID) await openSelectedVault();
        if (activeView === "activity" && selectedTeam?.id === scope.teamID) {
          void loadActivity().catch(() => setText(message, "Не удалось обновить журнал активности."));
        }
      } }) : null;
  let selectedTeam = null;
  let selectedVault = null;
  let controller = null;
  let publicationClient = null;
  let publicationAccessDriver = null, publicationAccessTeamID = null, editingPublication = null;
  let publicationSelection = 0;
  let activeConflicts = null;
  let activeView = "teams";
  let activeRecordFilter = "all";
  let activeSmartFilter = null;
  let activityNextCursor = null;
  let activityEvents = [];
  let visibleRecordIDs = [];
  const selectedRecordIDs = new Set();
  const recentRecordIDs = [];
  let backgroundSyncTimer = null;
  let workspaceRefreshTimer = null;
  let workspaceRefreshOperation = null;
  let backgroundMaintenanceOperation = null;
  const transientTeamControllers = new Set();
  let vaultOperation = null;
  let editingRecordID = null;
  let editingRecordSnapshot = null;
  let draftRecordID = null;
  let draftCredentialID = null;
  let recordSavePending = false, recordSaveOperation = null;
  let inviteOperationGeneration = 0;
  let detailedHostID = null;

  function captureWorkspaceContext() {
    return captureTeamWorkspaceContext({ client, identity, activationEpoch: teamActivationEpoch });
  }

  function workspaceContextCurrent(captured) {
    return teamWorkspaceContextMatches(captured, { client, identity, activationEpoch: teamActivationEpoch });
  }

  function publicationDriverFor(scope,{recovery=false}={}) {
    if(!identity || !deviceTrustRepository || typeof client.wholePublicationTransport !== 'function' || selectedTeam?.id !== scope.teamID)return null;
    if(publicationAccessDriver && publicationAccessTeamID === scope.teamID)return publicationAccessDriver;
    if(!recovery&&!['owner','admin'].includes(selectedTeam?.role))return null;
    publicationAccessDriver?.dispose();const team=scope.teamID,publisherPins=createIndexedDBPublicationRepository();
    const pinnedTrust={loadPin:async(endpoint,account)=>account===client.session()?.id?deviceTrustRepository.loadPin(endpoint,account):publisherPins.loadPin(endpoint,team,account),
      advancePin:async(old,next)=>old.accountID===client.session()?.id?deviceTrustRepository.advancePin(old,next):publisherPins.advancePin(old.endpoint,team,old,next)};
    publicationAccessTeamID=team;
    publicationAccessDriver=createWholePublicationAccessDriver({transport:client.wholePublicationTransport(team),checkpointRepository:createIndexedDBWholePublicationRepository(),publicationRepository:publisherPins,
      sessionIdentity:()=>{const value=client.publicationIdentity?.();return value?{...value,selection:String(publicationSelection),teamID:selectedTeam?.id??null,vaultID:selectedVault?.id??null}:null;},
      getLocalKeys:async value=>({root:await deviceTrustRepository.loadRoot(value.endpoint,value.accountID),identity,pinnedTrust})});
    return publicationAccessDriver;
  }

  function renderOverviewSummary() {
    setText(overviewTeamCount, identity ? String(teams.length) : "—");
    setText(overviewInvitationCount, identity ? String(accountInvitations.length) : "—");
    setText(overviewStatus, !identity
      ? "Войдите, чтобы открыть командное пространство."
      : teams.length > 0
        ? `Команд: ${teams.length}. Новых приглашений: ${accountInvitations.length}.`
        : accountInvitations.length > 0
          ? "У вас есть новое приглашение в команду."
          : "Создайте первую команду или примите приглашение.");
  }

  function activityActionLabel(action) {
    const accessAction = accessAuditActionLabel(action, documentValue.documentElement?.lang);
    if (accessAction) return accessAction;
    return ({
      "team.created": "создал(а) команду", "team.renamed": "переименовал(а) команду",
      "team.archived": "архивировал(а) команду", "team.membership_role_changed": "изменил(а) роль участника",
      "team.membership_revoked": "удалил(а) участника", "team.member_account_deleted": "удалил(а) аккаунт участника",
      "team.member_device_admitted": "допустил(а) устройство участника",
      "team.invitation_created": "создал(а) приглашение", "team.invitation_accepted": "принял(а) приглашение",
      "team.invitation_cancelled": "отозвал(а) приглашение", "team.invitation_wrappers_preprovisioned": "подготовил(а) доступ приглашённому участнику",
      "team.vault_created": "создал(а) папку Vault", "team.vault_renamed": "переименовал(а) папку Vault",
      "team.vault_wrapper_granted": "выдал(а) доступ устройству к Team Vault",
      "team.device_admission_policy_updated": "изменил(а) режим допуска устройств",
      "team.ownership_transferred": "передал(а) владение командой",
    })[action] ?? "выполнил(а) действие в команде";
  }

  function renderActivity() {
    if (!activityList) return;
    activityList.replaceChildren();
    if (activityEvents.length === 0) {
      const empty = documentValue.createElement("p");
      empty.className = "vault-empty";
      empty.textContent = selectedTeam ? "В журнале пока нет событий." : "Выберите команду.";
      activityList.append(empty);
    }
    for (const event of activityEvents) {
      const row = documentValue.createElement("article");
      const titleValue = documentValue.createElement("strong");
      const time = documentValue.createElement("time");
      const actor = event.actor.displayName || `@${event.actor.username}`;
      titleValue.textContent = `${actor} ${activityActionLabel(event.action)}`;
      time.textContent = formatVaultTimestamp(event.createdAt);
      row.append(titleValue, time);
      activityList.append(row);
    }
    if (activityMore) activityMore.hidden = !activityNextCursor;
  }

  async function loadActivity({ append = false } = {}) {
    const captured = captureWorkspaceContext();
    if (!workspaceContextCurrent(captured)) return;
    if (!selectedTeam || !activityList) { activityEvents = []; activityNextCursor = null; renderActivity(); return; }
    const teamID = selectedTeam.id;
    setText(message, "Загружаем журнал активности без содержимого секретов…");
    let page;
    try { page = await client.listTeamActivity(teamID, { limit: 50, cursor: append ? activityNextCursor : null }); }
    catch (error) { if (!workspaceContextCurrent(captured) || selectedTeam?.id !== teamID) return; throw error; }
    if (!workspaceContextCurrent(captured) || selectedTeam?.id !== teamID) return;
    activityEvents = append ? [...activityEvents, ...page.events] : page.events;
    activityNextCursor = page.nextCursor;
    renderActivity();
    setText(message, "Журнал активности загружен. Содержимое Vault и секреты в него не входят.");
  }

  if (initialInvitationToken) acceptInvitationForm.elements.token.value = initialInvitationToken;

  function canManage() {
    return ["owner", "admin"].includes(selectedTeam?.role);
  }

  function canEdit() {
    return !teamVaultManuallyLocked && !publicationClient && ["owner", "admin", "editor"].includes(selectedTeam?.role);
  }

  function currentEditTarget() {
    return { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id, sessionID: client.session()?.id,
      sessionGeneration: client.sessionGeneration(), lockEpoch: teamVaultLockEpoch };
  }

  function renderDeviceAdmissionPolicy() {
    if (!deviceAdmissionToggle) return;
    const available = Boolean(selectedTeam && deviceAdmissionPolicy);
    deviceAdmissionToggle.checked = deviceAdmissionPolicy?.automaticDeviceAdmission !== false;
    deviceAdmissionToggle.disabled = !available || deviceAdmissionPolicy?.editable !== true;
    setText(deviceAdmissionStatus, !available
      ? ""
      : deviceAdmissionPolicy.editable
        ? deviceAdmissionToggle.checked
          ? "Автоматический режим активен. Ручная проверка остаётся доступна в меню участника."
          : "Ручной режим активен. Новые устройства допускает Owner или Admin."
        : deviceAdmissionToggle.checked
          ? "Автоматический режим включён владельцем Team."
          : "Владелец Team выбрал ручной допуск устройств.");
  }

  function setRecoveryControls(mode = "none") {
    const retriesSynchronization = mode === "synchronize" || mode === "access";
    syncButton.hidden = false;
    syncButton.disabled = !controller;
    syncButton.textContent = mode === "access"
      ? "Проверить доступ снова"
      : retriesSynchronization ? "Повторить безопасную синхронизацию" : "Синхронизировать";
    grantWrappersButton.hidden = mode !== "wrappers";
    grantWrappersButton.disabled = mode !== "wrappers" || !controller || selectedVault?.rotationRequired;
  }

  function updateTeamMessage() {
    if (!selectedTeam) return;
    if (activeView === "teams") {
      setText(message, `Team «${selectedTeam.name}» · участников: ${memberTotal}.`);
    } else if (activeView === "members") {
      setText(message, `Команда «${selectedTeam.name}» · участники и приглашения.`);
    } else if (activeView === "management") {
      setText(message, `Команда «${selectedTeam.name}» · управление.`);
    } else if (activeView === "vaults") {
      setText(message, `Команда «${selectedTeam.name}» · папок: ${vaults.length}.`);
    } else {
      const resourceNames = { all: "ресурсов", host: "хостов", credential: "учётных данных", snippet: "сниппетов", forwarding: "правил Forwarding" };
      setText(message, selectedVault
        ? `Команда «${selectedTeam.name}» · папка «${selectedVault.name}».`
        : `Команда «${selectedTeam.name}» · выберите папку для просмотра ${resourceNames[activeRecordFilter]}.`);
    }
  }

  function setWorkspaceControls(disabled) {
    disabled = disabled || teamVaultManuallyLocked;
    const publishedEdit = editingPublication?.driver === publicationAccessDriver
      && editingPublication?.selection === publicationSelection
      && publicationAccessDriver?.enabled === true && !publicationAccessDriver.pendingOperationID;
    for (const control of recordForm.querySelectorAll("input, select, textarea, button")) {
      control.disabled = disabled || !(canEdit() || publishedEdit);
    }
    // Folder disclosure is read-only navigation and must remain usable by Viewers.
    if (!publicationClient) for (const button of records.querySelectorAll(".record-actions button, [data-snippet-create-child]")) button.disabled = disabled || !canEdit();
    const creationDisabled = disabled || !canEdit() || !controller || Boolean(selectedVault?.rotationRequired);
    for (const button of [recordCreate, snippetCreate, snippetGroupCreate]) {
      if (button) button.disabled = creationDisabled;
    }
    recordType.disabled = disabled || !canEdit() || (activeView === "hosts" && activeRecordFilter !== "all");
  }

  function clearConflicts() {
    activeConflicts = null;
    conflictPanel.hidden = true;
    conflictForm.reset();
    conflictList.replaceChildren();
    conflictApply.disabled = true;
    setWorkspaceControls(false);
  }

  function updateRecordLabels() {
    const labels = {
      host: ["Адрес", "Дополнительные данные не требуются"],
      credential: ["Имя пользователя", "Пароль, токен или ключ"],
      snippet: ["", "Текст Snippet"],
      forwarding: ["Назначение", "Параметры"],
    };
    const [targetText, secretText] = labels[recordType.value] ?? labels.host;
    setText(recordTargetLabel, targetText);
    setText(recordSecretLabel, secretText);
    const visibility = recordFormFieldVisibility(recordType.value);
    snippetFolderRow.hidden = !visibility.snippetFolder;
    if (snippetFolder) snippetFolder.disabled = !visibility.snippetFolder || !canEdit();
    if (snippetBrowser) snippetBrowser.hidden = activeView !== "hosts" || activeRecordFilter !== "snippet";
    setText(documentValue.querySelector("#team-record-secret-help"), visibility.snippetFolder
      ? "Команда шифруется на устройстве и синхронизируется внутри выбранного Team Vault."
      : "Пароль, токен или ключ. Значение шифруется на устройстве до отправки.");
    recordSecret.rows = visibility.snippetFolder ? 6 : 3;
    recordTargetRow.hidden = !visibility.target;
    recordTarget.required = visibility.target;
    recordSecret.required = ["credential", "snippet"].includes(recordType.value);
    hostFields.hidden = !visibility.hostFields;
    recordSecretRow.hidden = !visibility.secret;
    hostBrowser.hidden = activeView !== "hosts" || activeRecordFilter !== "host";
    const createLabels = { all: "Добавить запись", host: "Добавить Host", credential: "Добавить Credential", snippet: "Добавить Snippet", forwarding: "Добавить Forwarding" };
    const createLabel = activeView === "hosts" ? createLabels[activeRecordFilter] : "Добавить запись";
    setText(recordCreate, createLabel);
    setText(recordEditorSummary, editingRecordID ? "Редактировать запись" : createLabel);
  }

  function resetRecordEditor() {
    editingPublication = null;
    editingRecordID = null;
    editingRecordSnapshot = null;
    draftRecordID = null;
    draftCredentialID = null;
    recordForm.querySelector("[data-team-vault-record-error]")?.remove();
    recordForm.reset();
    recordTitle.disabled = false;
    recordTarget.disabled = false;
    hostProtocol.disabled = false;
    hostPort.disabled = false;
    hostUsername.disabled = false;
    hostFolder.disabled = false;
    if(snippetFolder)snippetFolder.disabled=false;
    hostPassword.disabled=false;hostRemovePassword.disabled=false;
    if (activeView === "hosts" && activeRecordFilter !== "all") recordType.value = activeRecordFilter;
    recordType.disabled = activeView === "hosts" && activeRecordFilter !== "all";
    updateRecordLabels();
    recordEditor?.close?.();
  }

  function beginRecordCreate() {
    if (!controller || !canEdit() || activeConflicts || selectedVault?.rotationRequired || recordSavePending) return;
    resetRecordEditor();
    if (activeView === "hosts" && activeRecordFilter !== "all") recordType.value = activeRecordFilter;
    updateRecordLabels();
    if (recordType.value === "snippet" && snippetFolderFilter?.value.startsWith("folder:")) snippetFolder.value = snippetFolderFilter.value.slice(7);
    recordEditor?.showModal?.();
    recordTitle.focus();
  }

  function beginRecordEdit(record) {
    if (!controller || !(canEdit() || editingPublication?.record === record && publicationAccessDriver?.enabled) || activeConflicts || selectedVault?.rotationRequired || recordSavePending) return;
    setWorkspaceControls(false);
    const values = localVaultRecordFormValues(record);
    editingRecordID = record.id;
    editingRecordSnapshot = editingPublication ? null : captureTeamRecordEditorSnapshot(controller.document().records, record);
    recordType.value = record.type;
    recordType.disabled = true;
    recordTitle.value = values.title;
    recordTarget.value = values.target;
    recordSecret.value = values.secret;
    if (snippetFolder) snippetFolder.value = record.type === "snippet" ? teamSnippetFolder(record) : "";
    if (record.type === "host") {
      const connection = parseTeamHostConnection(record.data);
      const organization = teamHostOrganizationValues(record);
      recordTarget.value = connection.host;
      hostProtocol.value = connection.protocol;
      hostPort.value = String(connection.port);
      hostUsername.value = connection.username;
      hostPassword.value = "";
      hostRemovePassword.checked = false;
      hostFolder.value = organization.folder;
      hostTags.value = organization.tags.join(", ");
      hostDescription.value = organization.description;
      const advanced = Boolean(record.data.profile);
      recordTitle.disabled = advanced;
      recordTarget.disabled = advanced;
      hostProtocol.disabled = advanced;
      hostPort.disabled = advanced;
      hostUsername.disabled = advanced;
      setText(workspaceStatus, advanced
        ? "Полный профиль создан в приложении: в браузере можно менять папку, теги и описание."
        : "Измените Host и сохраните зашифрованную запись.");
    }
    updateRecordLabels();
    if(editingPublication){hostFolder.disabled=true;if(snippetFolder)snippetFolder.disabled=true;hostPassword.disabled=true;hostRemovePassword.disabled=true;}
    recordEditor?.showModal?.();
    recordTitle.focus();
  }

  async function beginPublishedRecordEdit(reference) {
    const active=publicationClient,driver=publicationAccessDriver,selection=publicationSelection;
    if(!active||!driver?.enabled||active.view()?.stale)return;
    const record=await accessManager.readPublishedRecord({...reference,role:selectedTeam?.role,deviceID:client.deviceID?.()});
    if(publicationClient!==active||publicationAccessDriver!==driver||selection!==publicationSelection)return;
    resetRecordEditor();editingPublication={record,reference:{...reference,role:selectedTeam?.role,deviceID:client.deviceID?.()},driver,selection};beginRecordEdit(record);
  }

  function hostCredentials(hostID) {
    return teamLinkedCredentials(controller?.document().records ?? [], hostID);
  }

  function detailConnectionURL(protocol) {
    const record = controller?.document().records.find((value) => value.id === detailedHostID);
    if (!record) return null;
    return teamHostConnectionData({ ...parseTeamHostConnection(record.data), protocol }).target;
  }

  function hostFolderName(record) {
    return teamHostOrganizationValues(record).folder.trim() || "Без папки";
  }

  function updateHostFolders(hosts) {
    const selected = hostFolderFilter.value;
    const folders = [...new Set(hosts.map(hostFolderName))].sort((a, b) => a.localeCompare(b));
    hostFolderOptions.replaceChildren(...folders.filter((value) => value !== "Без папки").map((value) => {
      const option = documentValue.createElement("option"); option.value = value; return option;
    }));
    hostFolderFilter.replaceChildren();
    for (const value of ["all", ...folders]) {
      const option = documentValue.createElement("option");
      option.value = value;
      option.textContent = value === "all" ? "Все папки" : value;
      hostFolderFilter.append(option);
    }
    hostFolderFilter.value = folders.includes(selected) || selected === "all" ? selected : "all";
  }

  function resetSnippetBrowser({ lock = false } = {}) {
    if (!snippetBrowser) return;
    snippetSearch.value = "";
    snippetFolderFilter.value = "all";
    snippetSort.value = "title-asc";
    snippetFilteredCollapsedFolders.clear();
    snippetGroupForm.reset();
    snippetGroupEditor.close?.();
    if (lock) {
      snippetCollapsedFolders.clear();
      snippetFolderOptions.replaceChildren();
      snippetFolderFilter.replaceChildren(newOption("all", "Все папки"), newOption("none", "Без папки"));
      snippetGroupParent.replaceChildren(newOption("", "Без родительской папки"));
      snippetCount.textContent = "";
      snippetFolder.value = "";
      selectedRecordIDs.clear();
      visibleRecordIDs = [];
      if (bulkActions) bulkActions.hidden = true;
    }
  }

  function newOption(value, title = value) {
    const option = documentValue.createElement("option");
    option.value = value;
    option.textContent = title;
    return option;
  }

  function updateSnippetFolders(snippets) {
    if (!snippetBrowser) return;
    const paths = teamSnippetFolderPaths(snippets);
    // Avoid replacing focused controls when an unrelated background sync renders again.
    const previous = [...snippetFolderOptions.options].map((option) => option.value);
    if (JSON.stringify(previous) === JSON.stringify(paths) && snippetFolderFilter.options.length === paths.length + 2) return;
    const selected = snippetFolderFilter.value;
    const parent = snippetGroupParent.value;
    snippetFolderOptions.replaceChildren(...paths.map((path) => newOption(path)));
    snippetFolderFilter.replaceChildren(newOption("all", "Все папки"), newOption("none", "Без папки"), ...paths.map((path) => newOption(`folder:${path}`, path)));
    snippetFolderFilter.value = [...snippetFolderFilter.options].some((option) => option.value === selected) ? selected : "all";
    snippetGroupParent.replaceChildren(newOption("", "Без родительской папки"), ...paths.map((path) => newOption(path)));
    snippetGroupParent.value = paths.includes(parent) ? parent : "";
    for (const path of [...snippetCollapsedFolders]) if (path && !paths.includes(path)) snippetCollapsedFolders.delete(path);
  }

  function activeSnippetCollapsedFolders() {
    return snippetSearch.value.trim() || snippetFolderFilter.value !== "all" || activeSmartFilter
      ? snippetFilteredCollapsedFolders : snippetCollapsedFolders;
  }

  function beginSnippetGroup(parent = null) {
    if (!controller || !canEdit() || activeConflicts || selectedVault?.rotationRequired || recordSavePending) return;
    snippetGroupForm.reset();
    snippetGroupName.setCustomValidity("");
    snippetGroupParent.value = parent ?? (snippetFolderFilter.value.startsWith("folder:") ? snippetFolderFilter.value.slice(7) : "");
    snippetGroupEditor.showModal();
    snippetGroupName.focus();
  }

  function renderRecords() {
    const english = activeInterfaceLocale(documentValue.documentElement?.lang) === "en";
    records.replaceChildren();
    if (!controller || teamVaultManuallyLocked) return;
    if (publicationClient) {
      const renderingClient = publicationClient;
      renderPublishedVault({documentValue,container:records,client:renderingClient,filter:activeRecordFilter,
        mutationAvailable:publicationAccessDriver?.enabled===true && !publicationAccessDriver.pendingOperationID,
        onStatus:value=>{if(publicationClient === renderingClient) setText(workspaceStatus,value);},onAccess:async(reference,action)=>{
          if(publicationClient !== renderingClient || !renderingClient.view()) return;
          if(action === 'edit'){await beginPublishedRecordEdit(reference);return;}
          setView("access");
          await accessManager?.openResource({...reference,role:selectedTeam?.role,deviceID:client.deviceID?.()},action);
        }});
      return;
    }
    const current = controller.document();
    const hosts = current.records.filter((value) => value.type === "host");
    const snippets = current.records.filter((value) => value.type === "snippet");
    const showingSnippets = Boolean(snippetBrowser && activeView === "hosts" && activeRecordFilter === "snippet");
    updateHostFolders(hosts);
    updateSnippetFolders(snippets);
    const query = hostSearch.value.trim().toLocaleLowerCase();
    const folder = hostFolderFilter.value;
    let visibleRecords = current.records.filter((value) => {
      if (activeView !== "hosts") return true;
      if (activeRecordFilter !== "all" && value.type !== activeRecordFilter) return false;
      if (activeSmartFilter === "favorites" && value.data?.favorite !== true) return false;
      if (activeSmartFilter === "recent" && !recentRecordIDs.includes(value.id)) return false;
      if (activeRecordFilter !== "host") return true;
      if (folder !== "all" && hostFolderName(value) !== folder) return false;
      const data = value.data ?? {};
      const organization = teamHostOrganizationValues(value);
      return !query || [data.title, data.address, organization.folder, organization.description, ...organization.tags]
        .some((part) => String(part ?? "").toLocaleLowerCase().includes(query));
    });
    if (showingSnippets) {
      visibleRecords = filterTeamSnippets(visibleRecords, { query: snippetSearch.value, folder: snippetFolderFilter.value, sort: snippetSort.value });
      setText(snippetCount, `Сниппеты: ${visibleRecords.length} / ${snippets.length}`);
    }
    visibleRecordIDs = visibleRecords.map((record) => record.id);
    for (const id of [...selectedRecordIDs]) {
      if (!current.records.some((record) => record.id === id)) selectedRecordIDs.delete(id);
    }
    if (bulkActions) {
      bulkActions.hidden = selectedRecordIDs.size === 0;
      setText(bulkActions.querySelector("[data-bulk-count]"), String(selectedRecordIDs.size));
    }
    if (visibleRecords.length === 0) {
      const empty = documentValue.createElement("p");
      empty.className = "vault-empty";
      const emptyLabels = { all: "записей", host: "хостов", credential: "учётных данных", snippet: "сниппетов", forwarding: "правил Forwarding" };
      empty.textContent = showingSnippets && snippets.length > 0
        ? "Ничего не найдено. Измените поиск, папку или быстрый фильтр."
        : activeView === "hosts"
        ? `В выбранном Team Vault пока нет ${emptyLabels[activeRecordFilter]}.`
        : "Папка команды пока пуста.";
      records.append(empty);
      return;
    }
    const snippetTree = showingSnippets ? renderTeamSnippetTree({
      documentValue, container: records, records: visibleRecords, collapsed: activeSnippetCollapsedFolders(),
      editable: canEdit() && !activeConflicts && !selectedVault?.rotationRequired,
      onToggle: (ids) => { visibleRecordIDs = ids; }, onCreateGroup: beginSnippetGroup,
    }) : null;
    if (snippetTree) visibleRecordIDs = snippetTree.visibleIDs;
    let renderedFolder = null;
    let folderContent = null;
    for (const record of visibleRecords.sort((a, b) => activeView === "hosts" && activeRecordFilter === "host" ? hostFolderName(a).localeCompare(hostFolderName(b)) : 0)) {
      const folderName = hostFolderName(record);
      if (activeView === "hosts" && activeRecordFilter === "host" && folderName !== renderedFolder) {
        renderedFolder = folderName;
        folderContent = appendVaultFolderGroup({
          documentValue, container: records, name: renderedFolder,
          scope: `team-hosts:${selectedTeam?.id ?? "unknown"}:${selectedVault?.id ?? "unknown"}`,
        });
      }
      const card = documentValue.createElement("article");
      const heading = documentValue.createElement("h4");
      const summary = documentValue.createElement("p");
      const metadata = documentValue.createElement("small");
      const edit = documentValue.createElement("button");
      const remove = documentValue.createElement("button");
      const favorite = documentValue.createElement("button");
      const selector = documentValue.createElement("input");
      const actions = documentValue.createElement("div");
      heading.textContent = String(record.data.title ?? "Без названия");
      summary.textContent = localVaultRecordSummary(record);
      const tags = Array.isArray(record.data.tags) ? record.data.tags.map((value) => `#${value}`).join(" ") : "";
      metadata.textContent = `${tags ? `${tags} · ` : ""}${formatVaultTimestamp(record.modifiedAt)}`;
      remove.type = "button";
      remove.className = "danger";
      remove.textContent = "Удалить";
      remove.disabled = !canEdit();
      edit.type = "button";
      edit.className = "secondary record-edit";
      edit.textContent = "Изменить";
      edit.disabled = !canEdit();
      edit.addEventListener("click", (event) => { event.stopPropagation(); beginRecordEdit(record); });
      remove.addEventListener("click", async (event) => {
        event.stopPropagation();
        const target = currentEditTarget();
        if (!teamVaultEditTargetMatches(target, target) || !canEdit() || activeConflicts || selectedVault?.rotationRequired) return;
        const before = target.controller.document();
        if (!await requestConfirmation({
          title: "Удалить запись?",
          message: `«${heading.textContent}» будет удалена из Team Vault у всех участников.`,
          confirmLabel: "Удалить",
          danger: true,
        })) return;
        if (!teamVaultEditTargetMatches(target, currentEditTarget()) || !canEdit() || activeConflicts || selectedVault?.rotationRequired) return;
        remove.disabled = true;
        try {
          const current = target.controller.document();
          if (JSON.stringify(current) !== JSON.stringify(before)) throw new Error("record_changed");
          await target.controller.applyBatch(teamVaultDeleteOperations(current.records, [record.id]));
          if (!teamVaultEditTargetMatches(target, currentEditTarget())) return;
          clearConflicts();
          renderRecords();
          setText(workspaceStatus, "Удаление зашифровано локально и будет синхронизировано автоматически.");
        } catch {
          if (!teamVaultEditTargetMatches(target, currentEditTarget())) return;
          setText(workspaceStatus, "Не удалось подтвердить удаление. Проверьте запись перед повтором.");
          remove.disabled = !canEdit();
        }
      });
      favorite.type = "button";
      favorite.className = "secondary record-favorite";
      favorite.textContent = record.data?.favorite === true ? "★" : "☆";
      favorite.disabled = !canEdit();
      favorite.setAttribute("aria-label", record.data?.favorite === true
        ? (english ? "Remove from favorites" : "Убрать из избранного")
        : (english ? "Add to favorites" : "Добавить в избранное"));
      favorite.addEventListener("click", async (event) => {
        event.stopPropagation();
        try {
          await controller.upsert({ id: record.id, type: record.type, data: { ...record.data, favorite: record.data?.favorite !== true } });
          renderRecords();
        } catch { setText(workspaceStatus, "Не удалось изменить избранное."); }
      });
      selector.type = "checkbox";
      selector.className = "record-select";
      selector.checked = selectedRecordIDs.has(record.id);
      selector.setAttribute("aria-label", `${english ? "Select" : "Выбрать"} ${heading.textContent}`);
      selector.addEventListener("click", (event) => event.stopPropagation());
      selector.addEventListener("change", () => {
        if (selector.checked) selectedRecordIDs.add(record.id); else selectedRecordIDs.delete(record.id);
        renderRecords();
      });
      card.classList.add("resource-card", "resource-card-clickable", `resource-card-${record.type}`);
      const openResource = () => {
        const recentIndex = recentRecordIDs.indexOf(record.id);
        if (recentIndex >= 0) recentRecordIDs.splice(recentIndex, 1);
        recentRecordIDs.unshift(record.id);
        recentRecordIDs.splice(24);
        if (record.type === "host") {
          const connection = parseTeamHostConnection(record.data);
          const organization = teamHostOrganizationValues(record);
          const credentials = hostCredentials(record.id);
          detailedHostID = record.id;
          setText(hostDetailEyebrow, "HOST · TEAM VAULT");
          setText(hostDetailTitle, String(record.data.title ?? "Host"));
          setText(hostDetailAddress, String(record.data.address ?? "—"));
          setText(hostDetailModified, formatVaultTimestamp(record.modifiedAt));
          setText(hostDetailProtocol, connection.protocol.toUpperCase());
          setText(hostDetailPort, String(connection.port));
          setText(hostDetailUsername, connection.username || "—");
          setText(hostDetailPasswordState, credentials.length ? "Сохранён в E2EE Team Vault" : "Не сохранён");
          setText(hostDetailFolder, hostFolderName(record));
          setText(hostDetailTags, organization.tags.length ? organization.tags.join(", ") : "—");
          setText(hostDetailDescription, organization.description || "—");
          hostDetailCopy.hidden = false;
          hostDetailEdit.hidden = !canEdit();
          hostDetailCopyPassword.hidden = credentials.length === 0;
          hostDetailOpenSSH.hidden = connection.protocol !== "ssh";
          hostDetailOpenSFTP.hidden = connection.protocol !== "ssh";
          hostDetailCopy.onclick = async () => {
            try {
              await documentValue.defaultView.navigator.clipboard.writeText(hostDetailAddress.textContent);
              setText(workspaceStatus, "Адрес Host скопирован без передачи в Cloud.");
            } catch { setText(workspaceStatus, "Браузер не разрешил доступ к буферу обмена."); }
          };
          hostDetailEdit.onclick = () => { hostDetail.close(); beginRecordEdit(record); };
          hostDetailCopyPassword.onclick = async () => {
            const credential = credentials[0];
            if (!credential) return;
            try {
              await documentValue.defaultView.navigator.clipboard.writeText(String(credential.data.secret ?? ""));
              setText(workspaceStatus, "Пароль Host скопирован локально. Cloud plaintext не получал.");
            } catch { setText(workspaceStatus, "Браузер не разрешил доступ к буферу обмена."); }
          };
          hostDetailOpenSSH.onclick = () => {
            const target = detailConnectionURL("ssh");
            if (target) documentValue.defaultView.location.href = target;
          };
          hostDetailOpenSFTP.onclick = () => {
            const target = detailConnectionURL("ssh");
            if (target) documentValue.defaultView.location.href = target.replace(/^ssh:/u, "sftp:");
          };
          hostDetail?.showModal();
          return;
        }
        showVaultResourceDetail({
          documentValue, record, scopeLabel: "TEAM VAULT", editable: canEdit(), onEdit: beginRecordEdit,
          onStatus: (value) => setText(workspaceStatus, value),
        });
      };
      actions.className = "record-actions";
      card.tabIndex = 0;
      card.setAttribute("aria-label", `${english ? "Open" : "Открыть"} ${record.type} ${heading.textContent}`);
      card.addEventListener("click", (event) => {
        if (event.target.closest?.("button, input, select, textarea, a, summary, label")) return;
        openResource();
      });
      card.addEventListener("keydown", (event) => {
        if (!["Enter", " "].includes(event.key) || event.target !== card) return;
        event.preventDefault();
        openResource();
      });
      actions.append(favorite, edit, remove);
      card.append(selector, heading, summary, metadata, actions);
      const snippetContainer = snippetTree?.containers.get(record.id);
      if (snippetContainer) snippetContainer.insertBefore(card, snippetContainer.querySelector(":scope > .snippet-folder-group"));
      else (folderContent ?? records).append(card);
    }
  }

  function renderConflicts(result) {
    activeConflicts = { revision: result.revision, ids: result.conflicts.map((conflict) => conflict.id) };
    conflictForm.reset();
    conflictList.replaceChildren();
    result.conflicts.forEach((conflict, index) => {
      const fieldset = documentValue.createElement("fieldset");
      const legend = documentValue.createElement("legend");
      legend.textContent = `Конфликт ${index + 1}`;
      fieldset.append(legend);
      for (const [choice, prefix] of [["local", "Оставить локальную"], ["remote", "Принять Team-версию"]]) {
        const label = documentValue.createElement("label");
        const input = documentValue.createElement("input");
        input.type = "radio";
        input.name = `team-conflict-${index}`;
        input.value = choice;
        input.required = true;
        label.append(input, ` ${prefix}: ${localVaultConflictSideSummary(conflict[choice])}`);
        fieldset.append(label);
        appendVaultConflictDetails({ documentValue, parent: fieldset, choice, entity: conflict[choice] });
      }
      conflictList.append(fieldset);
    });
    conflictApply.disabled = true;
    setWorkspaceControls(true);
    conflictPanel.hidden = false;
  }

  async function loadDevices() {
    const captured = captureWorkspaceContext();
    if (!workspaceContextCurrent(captured)) return;
    const sequence = ++notificationSourceSequence;
    const sessionID = captured.accountID;
    let values;
    try { values = await client.listDevices(); }
    catch (error) { if (!workspaceContextCurrent(captured)) return; throw error; }
    if (!workspaceContextCurrent(captured)) return;
    const trustRequests = client.deviceTrustRequests
      ? await client.deviceTrustRequests().catch(() => null) : null;
    if (!workspaceContextCurrent(captured)) return;
    const EventType = documentValue.defaultView?.CustomEvent;
    if (EventType) documentValue.dispatchEvent(new EventType(notificationSourceEvent, {
      detail: { recipient: sessionID, group: "devices", complete: trustRequests !== null, sequence,
        at: new Date().toISOString(),
        observations: deviceNotificationObservations(values, sessionID,
          trustRequests ?? [], client.deviceID()) },
    }));
    if (deviceTrustContainer && deviceTrustRepository) {
      try {
        if (!trustPanel) {
          const panelContainer = documentValue.createElement("div");
          panelContainer.style.display = "contents";
          deviceTrustContainer.replaceChildren(panelContainer);
          trustPanel = createBrowserDeviceTrustPanel({ container: panelContainer,
            documentValue, client, repository: deviceTrustRepository,
            identityRepository: teamIdentityRepository,
            endpoint: globalThis.location.origin, accountID: sessionID, identity,
            onUpdated: () => { if (workspaceContextCurrent(captured)) void loadDevices().catch(() => {}); },
            onRekeyCommitted: () => { if (workspaceContextCurrent(captured)) globalThis.location.reload(); } });
        }
        await trustPanel.refresh();
      } catch (error) {
        if (!workspaceContextCurrent(captured)) return;
        const failure = documentValue.createElement("p");
        failure.setAttribute("role", "alert");
        failure.textContent = deviceTrustFailureCopy(error, activeInterfaceLocale(documentValue.documentElement?.lang));
        deviceTrustContainer.replaceChildren(failure);
      }
      if (!workspaceContextCurrent(captured)) return;
    }
    const english = activeInterfaceLocale(documentValue.documentElement?.lang) === "en";
    devices.replaceChildren();
    if (deviceOrbit) {
      deviceOrbit.querySelectorAll("i").forEach((node) => node.remove());
      const visibleDevices = values.filter((device) => !device.revokedAt).slice(0, 10);
      visibleDevices.forEach((device, index) => {
        const node = documentValue.createElement("i");
        const angle = -Math.PI / 2 + (Math.PI * 2 * index) / Math.max(visibleDevices.length, 1);
        const radius = visibleDevices.length < 4 ? 45 : 48;
        node.style.setProperty("--device-x", `${50 + Math.cos(angle) * radius}%`);
        node.style.setProperty("--device-y", `${50 + Math.sin(angle) * radius}%`);
        node.classList.toggle("pending", device.keyApprovedAt === null);
        node.classList.toggle("current", device.id === client.deviceID());
        node.textContent = String(device.platform || device.name || "Web").slice(0, 8);
        node.title = `${device.name || (english ? "Unnamed" : "Без названия")}: ${device.keyApprovedAt === null ? (english ? "awaiting approval" : "ожидает одобрения") : (english ? "connected" : "подключено")}`;
        deviceOrbit.append(node);
      });
    }
    for (const device of values) {
      const card = documentValue.createElement("article");
      const name = documentValue.createElement("strong");
      const detail = documentValue.createElement("small");
      const fingerprint = documentValue.createElement("p");
      const approve = documentValue.createElement("button");
      const revoke = documentValue.createElement("button");
      const current = device.id === client.deviceID();
      const approved = device.keyApprovedAt !== null;
      name.textContent = `${device.name || (english ? "Unnamed" : "Без названия")}${current ? (english ? " · current" : " · текущее") : ""}`;
      const deviceState = device.revokedAt
        ? (english ? "revoked" : "отозвано")
        : approved
          ? (english ? "key approved" : "ключ одобрен")
          : device.keyRegistered
            ? (english ? "awaiting approval" : "ожидает одобрения")
            : (english ? "no Team key" : "без Team-ключа");
      detail.textContent = `${device.platform || "unknown"} ${device.appVersion || ""} · ${deviceState}`;
      fingerprint.className = "team-device-fingerprint";
      fingerprint.textContent = device.publicKey
        ? `SHA-256: ${await teamDevicePublicKeyFingerprint(device.publicKey)}`
        : "SHA-256: ключ не зарегистрирован";
      if (!workspaceContextCurrent(captured)) return;
      approve.type = "button";
      approve.textContent = "Одобрить ключ";
      approve.disabled = current || Boolean(device.revokedAt) || approved || !device.publicKey;
      approve.addEventListener("click", async () => {
        if (!await requestConfirmation({
          eyebrow: "НОВОЕ УСТРОЙСТВО",
          title: "Одобрить ключ устройства?",
          message: "Сравните SHA-256 отпечаток с новым устройством. После подтверждения оно сможет получать ключи аккаунта.",
          detail: fingerprint.textContent,
          confirmLabel: "Одобрить устройство",
        })) return;
        approve.disabled = true;
        try {
          await client.approveDeviceKey({
            deviceID: device.id,
            publicKey: device.publicKey,
            idempotencyKey: `web:device:approve:${globalThis.crypto.randomUUID()}`,
          });
          await loadDevices();
          setText(message, "Ключ устройства одобрен. Любой активный участник с текущим Team Vault key автоматически выдаст недостающий wrapper.");
        } catch {
          setText(message, "Ключ не одобрен: требуется уже одобренное текущее устройство и совпадающий отпечаток.");
          approve.disabled = false;
        }
      });
      revoke.type = "button";
      revoke.className = "danger";
      revoke.textContent = "Отозвать";
      revoke.disabled = current || Boolean(device.revokedAt);
      revoke.addEventListener("click", async () => {
        if (!await requestConfirmation({
          title: "Отозвать устройство?",
          message: `«${device.name || device.id}»: сессии завершатся, а затронутые Shared Vaults будут заморожены до ротации.`,
          confirmLabel: "Отозвать",
          danger: true,
        })) return;
        revoke.disabled = true;
        try {
          await client.revokeDevice(device.id);
          lockCurrentVault();
          await Promise.all([loadDevices(), loadTeams(selectedTeam?.id)]);
          setText(message, "Устройство отозвано. Завершите ротацию отмеченных Shared Vaults.");
        } catch {
          setText(message, "Устройство не отозвано: операция разрешена только с одобренного текущего устройства.");
          revoke.disabled = false;
        }
      });
      card.append(name, detail, fingerprint, approve, revoke);
      devices.append(card);
    }
  }

  function renderMembers(values) {
    members.replaceChildren();
    memberCount.textContent = `${values.length} из ${memberTotal}`;
    memberMore.hidden = !memberNextCursor;
    memberMore.disabled = false;
    if (values.length === 0) {
      const empty = documentValue.createElement("p");
      empty.className = "vault-empty";
      empty.textContent = "Участники не найдены.";
      members.append(empty);
      return;
    }
    for (const member of values) {
      const card = documentValue.createElement("article");
      const avatar = documentValue.createElement("span");
      const identityBlock = documentValue.createElement("div");
      const name = documentValue.createElement("strong");
      const detail = documentValue.createElement("small");
      const roleBadge = documentValue.createElement("span");
      const actions = documentValue.createElement("details");
      const actionsLabel = documentValue.createElement("summary");
      const actionMenu = documentValue.createElement("div");
      const role = documentValue.createElement("select");
      const save = documentValue.createElement("button");
      const admitDevices = documentValue.createElement("button");
      const revoke = documentValue.createElement("button");
      avatar.className = "team-member-avatar";
      avatar.textContent = (member.displayName || member.username).trim().slice(0, 1).toUpperCase();
      identityBlock.className = "team-member-identity";
      name.textContent = member.displayName || `@${member.username}`;
      detail.textContent = `@${member.username} · epoch ${member.epoch}`;
      identityBlock.append(name, detail);
      roleBadge.className = "team-member-role";
      roleBadge.textContent = teamRoleLabel(member.role);
      const editableByActor = selectedTeam.role === "owner"
        || (selectedTeam.role === "admin" && ["editor", "viewer"].includes(member.role));
      const self = member.id === selectedTeam.membershipID;
      for (const value of ["owner", "admin", "editor", "viewer"]) {
        const option = documentValue.createElement("option");
        option.value = value;
        option.textContent = teamRoleLabel(value);
        option.selected = member.role === value;
        option.disabled = selectedTeam.role !== "owner" && !["editor", "viewer"].includes(value);
        role.append(option);
      }
      role.disabled = !editableByActor || self;
      save.type = "button";
      save.className = "team-member-action-button";
      save.textContent = "Сохранить роль";
      save.disabled = !editableByActor || self;
      save.addEventListener("click", async () => {
        save.disabled = true;
        try {
          await client.updateTeamMemberRole({ teamID: selectedTeam.id, membershipID: member.id, role: role.value });
          ownershipMembers = [];
          await loadMemberPage({ reset: true });
          setText(message, "Роль участника обновлена.");
        } catch {
          setText(message, "Роль не изменена: проверьте полномочия и правило последнего Owner.");
          save.disabled = !editableByActor || self;
        }
      });
      admitDevices.type = "button";
      admitDevices.className = "team-member-action-button";
      admitDevices.textContent = "Допустить устройства";
      admitDevices.disabled = !editableByActor || self;
      admitDevices.addEventListener("click", async () => {
        const activeTeam = selectedTeam;
        if (!activeTeam) return;
        admitDevices.disabled = true;
        let admitted = 0;
        try {
          const memberDevices = await client.listTeamMembershipDevices({
            teamID: activeTeam.id,
            membershipID: member.id,
          });
          const pending = memberDevices.filter((device) => !device.accountKeyApproved && !device.admitted);
          let wrappersGranted = 0;
          for (const device of pending) {
            const fingerprint = await teamDevicePublicKeyFingerprint(device.publicKey);
            const approved = await requestConfirmation({
              eyebrow: "РУЧНОЙ РЕЖИМ",
              title: "Допустить устройство участника?",
              message: `@${member.username} · ${device.name || "Без названия"} · ${device.platform || "unknown"}\nДоступ будет ограничен текущим членством в этой Team.`,
              detail: `SHA-256\n${fingerprint}`,
              confirmLabel: "Допустить устройство",
            });
            if (!approved) continue;
            await client.admitTeamMembershipDevice({
              teamID: activeTeam.id,
              membershipID: member.id,
              deviceID: device.id,
              publicKey: device.publicKey,
            });
            admitted += 1;
          }
          if (selectedTeam?.id === activeTeam.id && controller && selectedVault) {
            const outcome = await synchronizeAndProvision();
            applySynchronizationOutcome(outcome);
            wrappersGranted = outcome?.wrapperProvisioning?.granted ?? 0;
          }
          if (pending.length === 0) {
            setText(message, `У @${member.username} нет новых недоверенных устройств. Недостающие wrappers безопасно проверены.`);
          } else if (admitted > 0) {
            setText(message, wrappersGranted > 0
              ? `Допущено устройств: ${admitted}. Для открытого Team Vault выдано wrappers: ${wrappersGranted}.`
              : `Допущено устройств: ${admitted}. Wrapper выдаст любой активный клиент, уже владеющий ключом Team Vault.`);
          } else {
            setText(message, "Допуск устройств отменён; ключи и wrappers не изменены.");
          }
        } catch {
          setText(message, teamDeviceAdmissionErrorMessage(admitted));
        } finally {
          admitDevices.disabled = !editableByActor || self;
        }
      });
      revoke.type = "button";
      revoke.className = "danger";
      revoke.textContent = "Отозвать доступ";
      revoke.disabled = !editableByActor || self;
      revoke.addEventListener("click", async () => {
        const captured = captureWorkspaceContext(), activeTeam = selectedTeam;
        let selectionGeneration = selectedTeamRequestGeneration;
        const isCurrent = () => workspaceContextCurrent(captured) && selectedTeam === activeTeam
          && selectedTeamRequestGeneration === selectionGeneration;
        if (!activeTeam || !isCurrent()) return;
        if (!await requestConfirmation({
          title: "Отозвать доступ участника?",
          message: `@${member.username} потеряет доступ. Ключи командных папок будут автоматически обновлены для оставшихся участников.`,
          confirmLabel: "Отозвать доступ",
          danger: true,
        })) return;
        if (!isCurrent()) return;
        revoke.disabled = true;
        let revoked = false;
        try {
          const result = await client.revokeTeamMember({ teamID: activeTeam.id, membershipID: member.id });
          revoked = true;
          if (!isCurrent()) return;
          ownershipMembers = [];
          const refreshing = loadSelectedTeam(captured);
          selectionGeneration = selectedTeamRequestGeneration;
          await refreshing;
          if (!isCurrent()) return;
          setText(message, result.rotationRequiredVaults > 0
            ? `Доступ отозван. Автоматически обновляем ключи папок: ${result.rotationRequiredVaults}.`
            : "Доступ отозван.");
          const maintenance = await maintainSelectedTeamVaults();
          if (!isCurrent()) return;
          const refreshedVaults = await client.listSharedVaults(activeTeam.id);
          if (!isCurrent()) return;
          vaults = refreshedVaults;
          populateVaults();
          const pendingRotations = vaults.filter((vault) => vault.rotationRequired).length;
          setText(message, pendingRotations === 0
            ? `Доступ отозван. Ключи обновлены автоматически: ${maintenance?.rotated ?? result.rotationRequiredVaults}.`
            : `Доступ отозван. Обновление ключей продолжится автоматически; осталось папок: ${pendingRotations}.`);
        } catch {
          if (!isCurrent()) return;
          setText(message, revoked
            ? "Доступ отозван. Не удалось подтвердить обновление ключей командных папок."
            : "Не удалось подтвердить отзыв доступа. Обновите список участников перед повтором.");
          revoke.disabled = !editableByActor || self;
        }
      });
      actions.className = "team-member-actions";
      actionsLabel.textContent = "•••";
      actionsLabel.setAttribute("aria-label", `Действия для @${member.username}`);
      actionMenu.className = "team-member-action-menu";
      actionMenu.append(role, save, admitDevices, revoke);
      actions.append(actionsLabel, actionMenu);
      actions.hidden = !editableByActor || self;
      card.append(avatar, identityBlock, roleBadge, actions);
      members.append(card);
    }
  }

  function renderOwnershipMembers(values) {
    transferOwnershipMember.replaceChildren();
    for (const member of values.filter((value) => value.id !== selectedTeam.membershipID)) {
      const option = documentValue.createElement("option");
      option.value = member.id;
      option.textContent = `${member.displayName || `@${member.username}`} · ${teamRoleLabel(member.role)}`;
      transferOwnershipMember.append(option);
    }
    transferOwnershipForm.querySelector("button").disabled = transferOwnershipMember.options.length === 0;
  }

  async function loadMemberPage({ reset = false } = {}) {
    const captured = captureWorkspaceContext();
    if (!workspaceContextCurrent(captured)) return;
    if (!selectedTeam) return;
    const teamID = selectedTeam.id;
    const generation = ++memberRequestGeneration;
    memberMore.disabled = true;
    let page;
    try {
      page = await client.listTeamMembersPage(teamID, {
        search: memberSearch.value,
        role: memberRoleFilter.value,
        limit: 50,
        cursor: reset ? null : memberNextCursor,
      });
    } catch (error) {
      if (!workspaceContextCurrent(captured) || generation !== memberRequestGeneration || selectedTeam?.id !== teamID) return;
      throw error;
    }
    if (!workspaceContextCurrent(captured) || generation !== memberRequestGeneration || selectedTeam?.id !== teamID) return;
    teamMembers = reset ? page.members : [...teamMembers, ...page.members];
    memberNextCursor = page.nextCursor;
    memberTotal = page.total;
    renderMembers(teamMembers);
  }

  async function loadOwnershipMembers(captured = captureWorkspaceContext()) {
    if (!workspaceContextCurrent(captured)) return;
    if (!selectedTeam || selectedTeam.role !== "owner" || ownershipMembers.length > 0) return;
    const teamID = selectedTeam.id;
    transferOwnershipForm.querySelector("button").disabled = true;
    let loaded;
    try { loaded = await client.listTeamMembers(teamID); }
    catch (error) { if (!workspaceContextCurrent(captured) || selectedTeam?.id !== teamID) return; throw error; }
    if (!workspaceContextCurrent(captured) || selectedTeam?.id !== teamID) return;
    ownershipMembers = loaded;
    renderOwnershipMembers(ownershipMembers);
  }

  function invitationTarget(invitation) {
    if (invitation.type === "username") return `@${invitation.targetUsername}`;
    if (invitation.type === "link") return "Одноразовая ссылка";
    return "Прежнее email-приглашение";
  }

  function renderPendingInvitations() {
    pendingInvitations.replaceChildren();
    if (accountInvitations.length === 0) {
      const empty = documentValue.createElement("p");
      empty.className = "vault-empty";
      empty.textContent = "Новых приглашений нет.";
      pendingInvitations.append(empty);
      return;
    }
    for (const invitation of accountInvitations) {
      const card = documentValue.createElement("article");
      const title = documentValue.createElement("strong");
      const detail = documentValue.createElement("small");
      const accept = documentValue.createElement("button");
      title.textContent = invitation.teamName || "Team";
      detail.textContent = `Роль: ${teamRoleLabel(invitation.role)} · до ${invitation.expiresAt}`;
      accept.type = "button";
      accept.textContent = "Принять";
      accept.addEventListener("click", async () => {
        accept.disabled = true;
        try {
          await client.acceptTeamInvitation({ invitationID: invitation.id });
          await Promise.all([loadPendingInvitations(), loadTeams(invitation.teamID)]);
          setText(message, `Приглашение в Team «${invitation.teamName || "Team"}» принято.`);
        } catch {
          setText(message, "Приглашение уже отозвано, использовано или истекло.");
          await loadPendingInvitations().catch(() => {});
        }
      });
      card.append(title, detail, accept);
      pendingInvitations.append(card);
    }
  }

  function renderTeamInvitations() {
    activeInvitations.replaceChildren();
    if (!canManage() || teamInvitations.length === 0) {
      const empty = documentValue.createElement("p");
      empty.className = "vault-empty";
      empty.textContent = canManage() ? "Активных приглашений нет." : "";
      activeInvitations.append(empty);
      return;
    }
    for (const invitation of teamInvitations) {
      const card = documentValue.createElement("article");
      const title = documentValue.createElement("strong");
      const detail = documentValue.createElement("small");
      const cancel = documentValue.createElement("button");
      title.textContent = invitationTarget(invitation);
      detail.textContent = `Роль: ${teamRoleLabel(invitation.role)} · до ${invitation.expiresAt}`;
      cancel.type = "button";
      cancel.className = "danger";
      cancel.textContent = "Отозвать";
      cancel.addEventListener("click", async () => {
        if (!await requestConfirmation({
          title: "Отозвать приглашение?",
          message: `«${invitationTarget(invitation)}» больше нельзя будет использовать.`,
          confirmLabel: "Отозвать",
          danger: true,
        })) return;
        cancel.disabled = true;
        try {
          await client.cancelTeamInvitation({
            teamID: invitation.teamID,
            invitationID: invitation.id,
          });
          if (invitation.type === "link") {
            inviteLinkResult.hidden = true;
            inviteLinkValue.value = "";
          }
          await loadSelectedTeam();
          setText(message, "Приглашение отозвано.");
        } catch {
          setText(message, "Приглашение не отозвано. Обновите список и повторите попытку.");
          cancel.disabled = false;
        }
      });
      card.append(title, detail, cancel);
      activeInvitations.append(card);
    }
  }

  async function loadPendingInvitations() {
    const captured = captureWorkspaceContext();
    if (!workspaceContextCurrent(captured)) return;
    const sequence = ++notificationSourceSequence;
    const sessionID = captured.accountID;
    let values;
    try { values = await client.listPendingTeamInvitations(); }
    catch (error) { if (!workspaceContextCurrent(captured)) return; throw error; }
    if (!workspaceContextCurrent(captured)) return;
    accountInvitations = values;
    const EventType = documentValue.defaultView?.CustomEvent;
    if (EventType) documentValue.dispatchEvent(new EventType(notificationSourceEvent, {
      detail: { recipient: sessionID, group: "invitations", complete: true, sequence,
        at: new Date().toISOString(),
        observations: invitationNotificationObservations(values) },
    }));
    renderPendingInvitations();
    renderOverviewSummary();
  }

  async function refreshWorkspaceActivity({ full = false } = {}) {
    const captured = captureWorkspaceContext();
    if (!workspaceContextCurrent(captured)) return null;
    if (workspaceRefreshOperation) return workspaceRefreshOperation;
    const activeIdentity = identity;
    const activeTeam = selectedTeam;
    const pending = (async () => {
      if (full) {
        await Promise.all([loadDevices(), loadPendingInvitations(), loadTeams(activeTeam?.id)]);
        return;
      }
      const sequence = ++notificationSourceSequence;
      const pendingForAccount = await client.listPendingTeamInvitations().catch(() => null);
      if (!workspaceContextCurrent(captured) || identity !== activeIdentity) return;
      if (pendingForAccount) {
        accountInvitations = pendingForAccount;
        const EventType = documentValue.defaultView?.CustomEvent;
        const sessionID = client.session()?.id;
        if (EventType && sessionID) documentValue.dispatchEvent(new EventType(notificationSourceEvent, {
          detail: { recipient: sessionID, group: "invitations", complete: true, sequence,
            at: new Date().toISOString(),
            observations: invitationNotificationObservations(pendingForAccount) },
        }));
        renderPendingInvitations();
        renderOverviewSummary();
      }
      const latestTeams = await client.listTeams();
      if (!workspaceContextCurrent(captured) || identity !== activeIdentity) return;
      const teamSignature = (values) => JSON.stringify(values.map((team) => [
        team.id, team.name, team.role, team.membershipID,
      ]));
      if (teamSignature(latestTeams) !== teamSignature(teams)) {
        await loadTeams(activeTeam?.id);
        return;
      }
      if (!activeTeam || selectedTeam?.id !== activeTeam.id) return;
      const [memberResult, invitationResult] = await Promise.allSettled([
        client.listTeamMembersPage(activeTeam.id, {
          search: memberSearch.value,
          role: memberRoleFilter.value,
          limit: 50,
        }),
        canManage() ? client.listTeamInvitations(activeTeam.id) : Promise.resolve([]),
      ]);
      if (!workspaceContextCurrent(captured) || identity !== activeIdentity || selectedTeam?.id !== activeTeam.id) return;
      if (memberResult.status === "fulfilled") {
        teamMembers = memberResult.value.members;
        memberNextCursor = memberResult.value.nextCursor;
        memberTotal = memberResult.value.total;
        renderMembers(teamMembers);
      }
      if (invitationResult.status === "fulfilled") {
        teamInvitations = invitationResult.value;
        renderTeamInvitations();
      }
      updateTeamMessage();
    })();
    workspaceRefreshOperation = pending;
    try {
      return await pending;
    } catch (error) {
      if (!workspaceContextCurrent(captured)) return null;
      throw error;
    } finally {
      if (workspaceRefreshOperation === pending) workspaceRefreshOperation = null;
    }
  }

  function stopWorkspaceRefresh() {
    if (workspaceRefreshTimer === null) return;
    clearIntervalValue(workspaceRefreshTimer);
    workspaceRefreshTimer = null;
  }

  function startWorkspaceRefresh() {
    stopWorkspaceRefresh();
    if (!identity || !Number.isFinite(workspaceRefreshIntervalMilliseconds)
      || workspaceRefreshIntervalMilliseconds <= 0) return;
    workspaceRefreshTimer = setIntervalValue(() => {
      void refreshWorkspaceActivity().catch(() => {});
    }, workspaceRefreshIntervalMilliseconds);
    workspaceRefreshTimer?.unref?.();
  }

  function populateVaults() {
    vaultSelect.replaceChildren();
    for (const vault of vaults) {
      const option = documentValue.createElement("option");
      option.value = vault.id;
      option.textContent = `${vault.name}${vault.rotationRequired ? " · обновляем ключи" : ""}`;
      vaultSelect.append(option);
    }
    vaultOpen.disabled = vaults.length === 0;
  }

  function stopBackgroundSync() {
    if (backgroundSyncTimer === null) return;
    clearIntervalValue(backgroundSyncTimer);
    backgroundSyncTimer = null;
  }

  function startBackgroundSync() {
    stopBackgroundSync();
    if (teamVaultManuallyLocked || !identity || !selectedTeam || vaults.length === 0
      || !Number.isFinite(backgroundSyncIntervalMilliseconds)
      || backgroundSyncIntervalMilliseconds <= 0) {
      return;
    }
    backgroundSyncTimer = setIntervalValue(() => {
      void runBackgroundTeamVaultSync();
    }, backgroundSyncIntervalMilliseconds);
    backgroundSyncTimer?.unref?.();
  }

  async function exclusiveVaultOperation(operation) {
    if (vaultOperation) return null;
    const pending = Promise.resolve().then(operation);
    vaultOperation = pending;
    try {
      return await pending;
    } finally {
      if (vaultOperation === pending) vaultOperation = null;
    }
  }

  function createTrackedTeamVaultController(options) {
    const temporary = createTeamVaultController(options);
    const lock = temporary.lock.bind(temporary);
    transientTeamControllers.add(temporary);
    temporary.lock = () => {
      transientTeamControllers.delete(temporary);
      return lock();
    };
    return temporary;
  }

  function lockTransientTeamControllers() {
    for (const temporary of [...transientTeamControllers]) temporary.lock();
  }

  async function maintainSelectedTeamVaults() {
    const captured = captureWorkspaceContext(), activeTeam = selectedTeam;
    const selectionGeneration = selectedTeamRequestGeneration;
    const lockEpoch = teamVaultLockEpoch;
    const isCurrent = () => workspaceContextCurrent(captured) && selectedTeam === activeTeam
      && selectedTeamRequestGeneration === selectionGeneration && teamVaultLockEpoch === lockEpoch
      && !teamVaultManuallyLocked;
    if (!isCurrent() || !activeTeam || vaults.length === 0) {
      return null;
    }
    if (backgroundMaintenanceOperation?.isCurrent()) return backgroundMaintenanceOperation.promise;
    const availableVaults = vaults.filter((vault) => (
      vault.id !== selectedVault?.id || vault.rotationRequired
    ));
    if (availableVaults.length === 0) return null;
    const pending = maintainAccessibleTeamVaultWrappers({
      client,
      identity,
      team: activeTeam,
      vaults: availableVaults,
      controllerFactory: createTrackedTeamVaultController,
      isCurrent,
    });
    const operation = { promise: pending, isCurrent };
    backgroundMaintenanceOperation = operation;
    let outcome;
    try {
      outcome = await pending;
    } finally {
      if (backgroundMaintenanceOperation === operation) backgroundMaintenanceOperation = null;
    }
    if (!isCurrent()) return null;
    if ((outcome?.rotated ?? 0) > 0) {
      let refreshedVaults;
      try { refreshedVaults = await client.listSharedVaults(activeTeam.id); }
      catch (error) { if (!isCurrent()) return null; throw error; }
      if (isCurrent()) {
        vaults = refreshedVaults;
        if (selectedVault) {
          selectedVault = vaults.find((vault) => vault.id === selectedVault.id) ?? null;
        }
        populateVaults();
        if (selectedVault) vaultSelect.value = selectedVault.id;
      }
    }
    return outcome;
  }

  async function synchronizeAndProvision(
    activeController = controller,
    activeTeam = selectedTeam,
    activeVault = selectedVault,
    { explicitUnlock = false } = {},
  ) {
    if ((teamVaultManuallyLocked && !explicitUnlock) || !activeController || !activeTeam || !activeVault) return null;
    if (publicationClient) throw new Error("publication_required");
    const captured = captureWorkspaceContext();
    const lockEpoch = teamVaultLockEpoch;
    const unlockAttempt = teamVaultManuallyLocked && explicitUnlock;
    const target = { controller: activeController, teamID: activeTeam.id, vaultID: activeVault.id };
    const currentTarget = () => ({ controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id });
    const isCurrent = () => workspaceContextCurrent(captured) && teamVaultLockEpoch === lockEpoch
      && teamSyncTargetMatches(target, currentTarget());
    const closeUnconfirmedVault = (error) => {
      const code = String(error?.message ?? "");
      if (!isPublicationAccessLoss(error) && ![403, 404].includes(error?.status)
          && !["team_vault_access_denied", "team_vault_key_unavailable", "team_vault_membership_changed",
            "team_vault_history_unverified"].includes(code)) return false;
      lockCurrentVault({ preserveUnsavedEditor: true });
      setText(message, "Доступ к Team Vault или его история не подтверждены. Vault заблокирован; локальная зашифрованная копия сохранена. Не очищайте данные браузера.");
      return true;
    };
    if (!isCurrent()) return null;
    let format;
    try { format = await resolveTeamVaultFormat(client, { teamID: activeTeam.id, vaultID: activeVault.id }); }
    catch (error) {
      if (sessionRetiredByError(client, error, captured?.generation)) {
        onSessionRetired(error, captured.generation);
        return null;
      }
      if (!isCurrent()) return null;
      if (closeUnconfirmedVault(error)) return null;
      throw error;
    }
    if (!isCurrent()) return null;
    if (format !== "V1_ACTIVE") throw new Error("publication_required");
    const recipient = captured.accountID;
    publishSyncObservation(documentValue, { scope: "team", type: "start", vaultID: activeVault.id, recipient });
    return exclusiveVaultOperation(async () => {
      if (!isCurrent()) return null;
      try {
      const result = await synchronizeTeamVault({
        client,
        controller: activeController,
        role: activeTeam.role,
      });
      if (!isCurrent()) return null;
      if (unlockAttempt) {
        const status = await activeController.status();
        if (!isCurrent()) return null;
        if (status !== "unlocked") throw new Error("team_vault_locked");
        teamVaultManuallyLocked = false;
      }
      let wrapperProvisioning = null;
      let wrapperProvisioningFailed = false;
      if (!["conflict", "remote_changed"].includes(result.status) && !activeVault.rotationRequired) {
        try {
          wrapperProvisioning = await provisionTeamVaultWrappers({
            client,
            controller: activeController,
          });
        } catch (error) {
          if (sessionRetiredByError(client, error, captured?.generation)) {
            onSessionRetired(error, captured.generation);
            return null;
          }
          if (!isCurrent()) return null;
          wrapperProvisioningFailed = true;
        }
      }
      if (!isCurrent()) return null;
      if (!["conflict", "remote_changed"].includes(result.status)) {
        const state = await activeController.syncState();
        if (!isCurrent()) return null;
        selectedVault = {
          ...selectedVault,
          revision: result.revision ?? selectedVault.revision,
          keyGeneration: state.keyGeneration,
        };
        vaults = vaults.map((value) => value.id === selectedVault.id ? selectedVault : value);
        populateVaults();
        vaultSelect.value = selectedVault.id;
      }
      return { result, wrapperProvisioning, wrapperProvisioningFailed, recipient, target };
      } catch (error) {
        if (sessionRetiredByError(client, error, captured?.generation)) {
          onSessionRetired(error, captured.generation);
          return null;
        }
        if (!isCurrent()) return null;
        if (closeUnconfirmedVault(error)) return null;
        throw error;
      }
    });
  }

  function applySynchronizationOutcome(outcome, { background = false } = {}) {
    if (!outcome || !teamSyncTargetMatches(outcome.target,
      { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id })) return;
    const { result, wrapperProvisioning, wrapperProvisioningFailed, recipient, target } = outcome;
    publishSyncObservation(documentValue, { scope: "team", type: "result", result, vaultID: target.vaultID, recipient });
    if (wrapperProvisioningFailed) {
      publishSyncObservation(documentValue, { scope: "team", type: "error", code: "wrapper_provisioning_failed", vaultID: target.vaultID, recipient });
    }
    if (result.status === "conflict") {
      renderConflicts(result);
    } else if (result.status === "remote_changed") {
      clearConflicts();
      setWorkspaceControls(true);
    } else {
      clearConflicts();
      renderRecords();
    }
    setRecoveryControls(teamVaultRecoveryMode({
      outcomeStatus: result.status,
      wrapperProvisioningFailed,
    }));
    if (background && result.status === "up_to_date"
      && !wrapperProvisioningFailed && (wrapperProvisioning?.granted ?? 0) === 0) {
      return;
    }
    let status = teamSyncOutcomeMessage(result);
    if (wrapperProvisioningFailed) {
      status += " Автоматическая выдача wrappers не подтверждена и будет безопасно повторена.";
    } else if ((wrapperProvisioning?.granted ?? 0) > 0) {
      status += ` Автоматически выдано недостающих wrappers: ${wrapperProvisioning.granted}.`;
    }
    setText(workspaceStatus, status);
  }

  async function runBackgroundTeamVaultSync() {
    if (teamVaultManuallyLocked || activeConflicts || vaultOperation || !identity || !selectedTeam) return;
    if (publicationClient) {
      const active = publicationClient;
      try { const view = await active.load(); if (publicationClient === active) { renderRecords(); setText(workspaceStatus,publicationCopy(documentValue,view.stale ? "stale" : "readonly")); } }
      catch(error) { if(publicationClient === active) { records.replaceChildren(); setText(workspaceStatus,error.message === "publication_repair_required" ? publicationCopy(documentValue,"repair") : publicationCopy(documentValue,"unverified")); } }
      return;
    }
    const recipient = client.session()?.id;
    if (controller && selectedVault && !selectedVault.rotationRequired) {
      const target = { controller, teamID: selectedTeam.id, vaultID: selectedVault.id };
      try {
        applySynchronizationOutcome(await synchronizeAndProvision(), { background: true });
      } catch (error) {
        if (!teamSyncTargetMatches(target,
          { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id })) return;
        const code = String(error?.message ?? "");
        publishSyncObservation(documentValue, { scope: "team", type: "error", code, vaultID: target.vaultID, recipient });
        if (code === "team_vault_rotation_required") {
          selectedVault = { ...selectedVault, rotationRequired: true };
          vaults = vaults.map((value) => value.id === selectedVault.id ? selectedVault : value);
          populateVaults();
          vaultSelect.value = selectedVault.id;
          rotateButton.hidden = true;
          rotateButton.disabled = true;
          setRecoveryControls("none");
          setText(workspaceStatus, "Автоматически обновляем ключ и доступы оставшихся участников…");
        } else if (code === "team_vault_key_unavailable") {
          setRecoveryControls(teamVaultRecoveryMode({ errorCode: code }));
          setText(workspaceStatus, "Ожидаем, пока устройство с текущим Team Vault key автоматически выдаст wrapper этому браузеру.");
        } else {
          setRecoveryControls(teamVaultRecoveryMode({ errorCode: code || "team_vault_sync_failed" }));
          if (recordEditor?.open && ["team_vault_stale_snapshot", "team_vault_legacy_conflict"].includes(code)) {
            showTeamVaultRecordSaveError({ documentValue, form: recordForm, status: workspaceStatus, error });
          } else setText(workspaceStatus, teamVaultSynchronizationErrorMessage(code));
        }
      }
    }
    if (!teamVaultManuallyLocked) await maintainSelectedTeamVaults();
  }

  function lockCurrentVault({ preserveUnsavedEditor = false } = {}) {
    const keepEditor = preserveUnsavedEditor && Boolean(recordEditor?.open);
    teamVaultLockEpoch += 1;
    teamVaultManuallyLocked = false;
    inviteOperationGeneration += 1;
    const inviteButton = inviteForm?.querySelector("button");
    if (inviteButton) inviteButton.disabled = false;
    recordSavePending = false;
    recordSaveOperation = null;
    const recordSubmit = recordForm?.querySelector('button[type="submit"]');
    if (recordSubmit) recordSubmit.disabled = keepEditor;
    lockTransientTeamControllers();
    stopBackgroundSync();
    vaultOperation = null;
    if (keepEditor) {
      editingPublication = null;
      editingRecordID = null;
      editingRecordSnapshot = null;
      draftRecordID = null;
      draftCredentialID = null;
      showTeamVaultRecordSaveError({ documentValue, form: recordForm, status: workspaceStatus,
        error: new Error("team_vault_access_lost_draft"), beforeSave: true });
    } else {
      delete workspace.dataset.draftRecovery;
      resetRecordEditor();
    }
    resetSnippetBrowser({ lock: true });
    publicationSelection++;
    publicationClient?.dispose();
    publicationClient = null;
    publicationAccessDriver?.dispose();publicationAccessDriver=null;publicationAccessTeamID=null;
    publishSyncObservation(documentValue, { scope: "team", type: "locked", vaultID: selectedVault?.id,
      recipient: client.session()?.id });
    controller?.lock();
    controller = null;
    selectedVault = null;
    workspace.hidden = !keepEditor;
    if (keepEditor) workspace.dataset.draftRecovery = "true";
    recordCreate.hidden = true;
    lockButton.disabled = false;
    rotateButton.hidden = true;
    rotateButton.disabled = true;
    setRecoveryControls("none");
    records.replaceChildren();
    clearConflicts();
    if (keepEditor) {
      for (const field of recordForm.querySelectorAll("input, textarea")) field.disabled = false;
      if (recordCancel) recordCancel.disabled = false;
      if (recordSubmit) recordSubmit.disabled = true;
    }
  }

  function setView(view, recordFilter = null) {
    if (view !== activeView || (recordFilter && recordFilter !== activeRecordFilter)) {
      resetSnippetBrowser();
      resetRecordEditor();
      selectedRecordIDs.clear();
    }
    activeView = ["teams", "members", "vaults", "hosts", "activity", "management", "access"].includes(view) ? view : "teams";
    if (activeView === "hosts") {
      activeRecordFilter = ["all", "host", "credential", "snippet", "forwarding"].includes(recordFilter)
        ? recordFilter
        : "all";
    }
    section.dataset.teamView = activeView;
    for (const button of documentValue.querySelectorAll("#team-view-tabs [data-team-view]")) {
      button.classList.toggle("active", button.dataset.teamView === activeView);
    }
    for (const button of documentValue.querySelectorAll("#team-resource-filters [data-team-record-filter]")) {
      const selected = button.dataset.teamRecordFilter === activeRecordFilter;
      button.classList.toggle("active", selected);
      button.setAttribute("aria-current", selected ? "page" : "false");
    }
    const resourceTitles = { all: "Командный Vault", host: "Хосты команд", credential: "Учётные данные команд", snippet: "Сниппеты команд", forwarding: "Forwarding команд" };
    setText(sectionTitle, {
      teams: "Команды", members: "Участники команд", vaults: "Папки команд",
      hosts: resourceTitles[activeRecordFilter], access: "Доступ и общий доступ", activity: "Журнал активности", management: "Управление командой",
    }[activeView]);
    onboarding.hidden = activeView !== "teams";
    membersView.hidden = activeView !== "members";
    if (activityView) activityView.hidden = activeView !== "activity";
    if (accessView) accessView.hidden = activeView !== "access";
    if (activeView === "access" && accessManager) {
      const current = accessManager.state().context;
      if (current.teamID !== selectedTeam?.id || current.role !== selectedTeam?.role) {
        accessManager.setContext({ teamID: selectedTeam?.id, role: selectedTeam?.role,
          vaultID: selectedVault?.id ?? null, deviceID: client.deviceID?.() });
      }
      void accessManager.refresh().catch(() => {});
    }
    vaultDirectoryView.hidden = !["vaults", "hosts"].includes(activeView);
    deviceAdmissionPolicyPanel.hidden = activeView !== "members" || !selectedTeam;
    lifecyclePanel.hidden = activeView !== "management" || selectedTeam?.role !== "owner";
    if (activeView === "management" && selectedTeam?.role === "owner") {
      void loadOwnershipMembers().catch(() => {
        setText(message, "Не удалось загрузить список для передачи владения.");
      });
    }
    if (activeView === "activity") void loadActivity().catch(() => setText(message, "Не удалось загрузить журнал активности."));
    createVaultForm.hidden = activeView !== "vaults" || !canManage();
    if (teamSummary) teamSummary.hidden = activeView === "hosts";
    workspace.hidden = activeView !== "hosts" || !controller;
    recordCreate.hidden = activeView !== "hosts" || activeRecordFilter === "snippet" || !controller;
    recordCreate.disabled = teamVaultManuallyLocked || !controller || !canEdit();
    if (activeView === "hosts" && activeRecordFilter !== "all") recordType.value = activeRecordFilter;
    updateRecordLabels();
    if (controller && !teamVaultManuallyLocked) {
      clearConflicts();
      renderRecords();
      setWorkspaceControls(false);
    } else if (!teamVaultManuallyLocked && activeView === "hosts" && vaults.length > 0) {
      void openSelectedVault();
    }
    updateTeamMessage();
  }

  async function openSelectedVault() {
    const captured = captureWorkspaceContext();
    if (!workspaceContextCurrent(captured)) return;
    const vault = vaults.find((value) => value.id === vaultSelect.value);
    if (!vault || !identity) return;
    const recipient = client.session()?.id;
    if (!recipient) return;
    const priorIdentity = client.publicationIdentity?.();
    lockCurrentVault();
    const openingLockEpoch = teamVaultLockEpoch;
    selectedVault = vault;
    const scope = { type: "team", teamID: selectedTeam.id, vaultID: vault.id };
    const selection = publicationSelection;
    const repository = createIndexedDBPublicationRepository();
    const priorCacheScope = priorIdentity ? {endpoint:priorIdentity.endpoint,accountID:priorIdentity.accountID,
      deviceID:priorIdentity.deviceID,teamID:scope.teamID,vaultID:scope.vaultID} : null;
    function retireOpenSession(error) {
      if (!sessionRetiredByError(client, error, captured?.generation)) return false;
      onSessionRetired(error, captured.generation);
      return true;
    }
    function ownsSelection(error = null) {
      if (teamVaultManuallyLocked || openingLockEpoch !== teamVaultLockEpoch || selection !== publicationSelection
        || selectedVault?.id !== vault.id || selectedTeam?.id !== scope.teamID || !priorIdentity) return false;
      const now = client.publicationIdentity?.();
      return now ? ["endpoint","accountID","deviceID","sessionEpoch"].every(key=>now[key] === priorIdentity[key]) :
        error?.invalidatedSessionEpoch === priorIdentity.sessionEpoch;
    }
    let priorPayloadReceipt = null;
    if (priorCacheScope) {
      try { priorPayloadReceipt = (await repository.load(priorCacheScope)).payloadReceipt; }
      catch { /* An unreadable protected cache never authorizes an unconditional delete. */ }
    }
    if (!ownsSelection()) return;
    async function clearLostPublication(error) {
      if (!isPublicationAccessLoss(error) || !ownsSelection(error)) return;
      try {
        await repository.clearPayload(priorCacheScope, priorPayloadReceipt, () => {
          if (!ownsSelection(error)) throw new Error("publication_session_changed");
        });
      } catch (cleanupError) {
        if (ownsSelection(error)) throw cleanupError;
      }
    }
    async function openPublication({staleOnly=false,deviceKeyVersion=null}={}) {
      if (!ownsSelection()) return;
      workspace.hidden = activeView !== "hosts";
      recordCreate.hidden = true;
      const active = createVaultPublicationClient({transport:client.publicationTransport(),identity:()=>client.publicationIdentity(),scope,
        privateKey:identity.privateKey,publicKey:identity.publicKey,deviceKeyVersion,ownTrustRepository:deviceTrustRepository,
        publisherTrustRepository:repository,repository,subscribeIdentityChange:listener=>client.subscribePublicationIdentity(listener),
        onInvalidate:()=>{if(publicationClient !== active) return;records.replaceChildren();closePublicationDialogs(active);}});
      publicationClient = active;
      controller = {lock:()=>active.lock(),document:()=>({records:[]})};
      workspaceTitle.textContent = `${selectedTeam.name} / ${vault.name}`;
      try {
        try { if(staleOnly)await active.loadStaleCache();else await active.load(); }
        catch(error) {
          if(staleOnly || error.message !== "publisher_verification_required") throw error;
          const fingerprint = await requestPublisherVerification(documentValue,error.verification,active);
          if(fingerprint === null) throw new Error("publisher_verification_required");
          await active.confirmPublisher(fingerprint); await active.load();
        }
        if (publicationClient !== active) return;
        let publicationAccessFailure=null;
        if(!staleOnly){try{await publicationDriverFor(scope)?.getContext(scope);}catch(error){publicationAccessFailure=error;publicationAccessDriver?.dispose();publicationAccessDriver=null;publicationAccessTeamID=null;}}
        if(publicationClient !== active || !ownsSelection())return;
        renderRecords();setWorkspaceControls(false);
        setText(workspaceStatus,publicationAccessFailure && publicationAccessFailure.message!=='publication_unavailable' ? accessErrorCopy(publicationAccessFailure,activeInterfaceLocale(documentValue.documentElement?.lang)) : publicationCopy(documentValue,active.view()?.stale ? "stale" : publicationAccessDriver?.enabled && !publicationAccessDriver.pendingOperationID ? 'editable' : "readonly"));
        if(!staleOnly)startBackgroundSync();
      } catch(error) {
        if (retireOpenSession(error)) return;
        if(publicationClient === active && ownsSelection(error)) { records.replaceChildren();setText(workspaceStatus,error.message === "publication_repair_required" ? publicationCopy(documentValue,"repair") : publicationCopy(documentValue,"unverified")); }
      }
    }
    // A READY operation can block normal reader/context routes. Recover its scoped
    // public operation metadata before requesting either route after a reload.
    if(deviceTrustRepository) {
      try {
        const saved=await createIndexedDBWholePublicationRepository().discover({...priorIdentity,teamID:scope.teamID},()=>{if(!ownsSelection())throw Error('publication_context_changed');});
        if(saved.length){const driver=publicationDriverFor(scope,{recovery:true});await driver.getContext(scope);if(!ownsSelection())return;
          if(driver.pendingOperationID){accessManager.setContext({...scope,role:selectedTeam.role,deviceID:client.deviceID()});setView('access');await accessManager.refresh();return;}}
      }catch(error){if(retireOpenSession(error))return;if(ownsSelection())setText(workspaceStatus,accessErrorCopy(error,activeInterfaceLocale(documentValue.documentElement?.lang)));return;}
    }
    let format;
    try { format = await resolveTeamVaultFormat(client,scope); }
    catch(error) {
      if (retireOpenSession(error)) return;
      if(isPublicationOfflineError(error))await openPublication({staleOnly:true});
      else { await clearLostPublication(error);if(ownsSelection(error))setText(workspaceStatus,publicationCopy(documentValue,"formatFailed")); }
      return;
    }
    if (!ownsSelection()) return;
    if (format !== "V1_ACTIVE") {
      workspace.hidden = activeView !== "hosts";
      recordCreate.hidden = true;
      if (format !== "V2_ACTIVE") { setText(workspaceStatus,publicationCopy(documentValue,"preparing")); return; }
      let deviceKeyVersion;
      try { deviceKeyVersion = await resolvePublicationDeviceKeyVersion({client,repository:deviceTrustRepository,identity,sessionIdentity:priorIdentity}); }
      catch(error) {
        if (retireOpenSession(error)) return;
        if(isPublicationOfflineError(error))await openPublication({staleOnly:true});
        else { await clearLostPublication(error);if(ownsSelection(error))setText(workspaceStatus,publicationCopy(documentValue,"localKeyFailed")); }
        return;
      }
      await openPublication({deviceKeyVersion});
      return;
    }
    controller = createTeamVaultController({
      repository: createIndexedDBTeamVaultRepository(scope),
      identity,
      scope,
    });
    const target = { controller, teamID: selectedTeam.id, vaultID: vault.id };
    publishSyncObservation(documentValue, { scope: "team", type: "selection", vaultID: selectedVault?.id,
      recipient: client.session()?.id });
    workspace.hidden = activeView !== "hosts";
    recordCreate.hidden = activeView !== "hosts" || activeRecordFilter === "snippet";
    recordCreate.disabled = !canEdit();
    rotateButton.hidden = true;
    rotateButton.disabled = true;
    setRecoveryControls("none");
    workspaceTitle.textContent = `${selectedTeam.name} / ${vault.name}`;
    setText(workspaceStatus, "Загружаем зашифрованную Team-ревизию…");
    try {
      const outcome = await synchronizeAndProvision();
      if (openingLockEpoch !== teamVaultLockEpoch || !workspaceContextCurrent(captured) || !teamSyncTargetMatches(target,
        { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id })) return;
      applySynchronizationOutcome(outcome);
    } catch (error) {
      if (openingLockEpoch !== teamVaultLockEpoch || !workspaceContextCurrent(captured) || !teamSyncTargetMatches(target,
        { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id })) return;
      const code = String(error?.message ?? "");
      publishSyncObservation(documentValue, { scope: "team", type: "error", code, vaultID: vault.id, recipient });
      setWorkspaceControls(true);
      rotateButton.hidden = true;
      rotateButton.disabled = true;
      setRecoveryControls(teamVaultRecoveryMode({ errorCode: code }));
      setText(workspaceStatus, code === "team_vault_rotation_required"
        ? "Запись временно приостановлена. Ключ и доступы оставшихся участников обновляются автоматически…"
        : code === "team_vault_key_unavailable"
          ? "Для этого устройства пока нет wrapper ключа. Ожидаем автоматическую выдачу от любого активного участника с текущим ключом."
          : teamVaultSynchronizationErrorMessage(code));
    } finally {
      if (openingLockEpoch === teamVaultLockEpoch && workspaceContextCurrent(captured) && teamSyncTargetMatches(target,
        { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id })) {
        startBackgroundSync();
        if (selectedVault?.rotationRequired) void runBackgroundTeamVaultSync();
      }
    }
  }

  async function loadSelectedTeam(captured = captureWorkspaceContext()) {
    if (!workspaceContextCurrent(captured)) return;
    const selectionGeneration = ++selectedTeamRequestGeneration;
    const memberGeneration = ++memberRequestGeneration;
    selectedTeam = teams.find((team) => team.id === teamSelect.value) ?? null;
    accessManager?.setContext({ teamID: selectedTeam?.id, role: selectedTeam?.role, deviceID: client.deviceID?.() });
    if (activeView === "access") void accessManager?.refresh().catch(() => {});
    lockCurrentVault();
    if (!selectedTeam) {
      teamMembers = [];
      ownershipMembers = [];
      memberNextCursor = null;
      memberTotal = 0;
      renderMembers(teamMembers);
      teamInvitations = [];
      renderTeamInvitations();
      selectedPanel.hidden = true;
      deviceAdmissionPolicy = null;
      renderDeviceAdmissionPolicy();
      deviceAdmissionPolicyPanel.hidden = true;
      return;
    }
    selectedPanel.hidden = false;
    teamRole.textContent = `${selectedTeam.name} · ${teamRoleLabel(selectedTeam.role)}`;
    teamSelect.title = "Роль определяет доступ к зашифрованным ресурсам.";
    inviteForm.hidden = !canManage();
    const adminInviteOption = [...inviteForm.elements.role.options]
      .find((option) => option.value === "admin");
    if (adminInviteOption) adminInviteOption.disabled = selectedTeam.role !== "owner";
    if (selectedTeam.role !== "owner" && inviteForm.elements.role.value === "admin") {
      inviteForm.elements.role.value = "viewer";
    }
    createVaultForm.hidden = activeView !== "vaults" || !canManage();
    lifecyclePanel.hidden = activeView !== "management" || selectedTeam.role !== "owner";
    renameTeamForm.elements.name.value = selectedTeam.name;
    archiveTeamForm.reset();
    setText(archiveTeamMessage, "");
    transferOwnershipForm.reset();
    const loadedTeamID = selectedTeam.id;
    ownershipMembers = [];
    transferOwnershipMember.replaceChildren();
    transferOwnershipForm.querySelector("button").disabled = true;
    let loaded;
    try {
      loaded = await Promise.all([
        client.listTeamMembersPage(selectedTeam.id, {
          search: memberSearch.value,
          role: memberRoleFilter.value,
          limit: 50,
        }),
        client.listSharedVaults(selectedTeam.id),
        canManage() ? client.listTeamInvitations(selectedTeam.id) : Promise.resolve([]),
        client.getTeamDeviceAdmissionPolicy(selectedTeam.id),
      ]);
    } catch (error) {
      if (!workspaceContextCurrent(captured) || selectionGeneration !== selectedTeamRequestGeneration || selectedTeam?.id !== loadedTeamID) return;
      throw error;
    }
    if (!workspaceContextCurrent(captured) || selectionGeneration !== selectedTeamRequestGeneration || selectedTeam?.id !== loadedTeamID) return;
    const [loadedMemberPage, sharedVaults, loadedInvitations, loadedDeviceAdmissionPolicy] = loaded;
    if (memberGeneration === memberRequestGeneration) {
      teamMembers = loadedMemberPage.members;
      memberNextCursor = loadedMemberPage.nextCursor;
      memberTotal = loadedMemberPage.total;
      renderMembers(teamMembers);
    }
    vaults = sharedVaults;
    teamInvitations = loadedInvitations;
    deviceAdmissionPolicy = loadedDeviceAdmissionPolicy;
    renderDeviceAdmissionPolicy();
    deviceAdmissionPolicyPanel.hidden = activeView !== "members";
    renderTeamInvitations();
    populateVaults();
    updateTeamMessage();
    if (activeView === "management" && selectedTeam.role === "owner") await loadOwnershipMembers(captured);
    if (!workspaceContextCurrent(captured) || selectionGeneration !== selectedTeamRequestGeneration || selectedTeam?.id !== loadedTeamID) return;
    if (activeView === "hosts" && vaults.length > 0) {
      await openSelectedVault();
    } else {
      startBackgroundSync();
      void runBackgroundTeamVaultSync();
    }
  }

  async function loadTeams(preferredID = null, captured = captureWorkspaceContext()) {
    if (!workspaceContextCurrent(captured)) return;
    const requestGeneration = ++teamListRequestGeneration;
    let loaded;
    try { loaded = await client.listTeams(); }
    catch (error) {
      if (!workspaceContextCurrent(captured) || requestGeneration !== teamListRequestGeneration) return;
      throw error;
    }
    if (!workspaceContextCurrent(captured) || requestGeneration !== teamListRequestGeneration) return;
    teams = loaded;
    renderOverviewSummary();
    teamSelect.replaceChildren();
    for (const team of teams) {
      const option = documentValue.createElement("option");
      option.value = team.id;
      option.textContent = `${team.name} · ${teamRoleLabel(team.role)}`;
      teamSelect.append(option);
    }
    if (preferredID && teams.some((team) => team.id === preferredID)) teamSelect.value = preferredID;
    if (teams.length > 0) await loadSelectedTeam(captured);
    else {
      selectedTeam = null;
      teamInvitations = [];
      selectedPanel.hidden = true;
      renderTeamInvitations();
      setText(message, "Команд пока нет. Создайте Team или примите приглашение.");
    }
  }

  createTeamForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = createTeamForm.querySelector("button");
    button.disabled = true;
    try {
      const team = await client.createTeam({ name: createTeamForm.elements.name.value });
      createTeamForm.reset();
      await loadTeams(team.id);
      setText(message, "Team создан. Вы назначены Owner.");
    } catch {
      setText(message, "Team не создан. Проверьте название и повторите попытку.");
    } finally {
      button.disabled = false;
    }
  });

  deviceAdmissionToggle?.addEventListener("change", async () => {
    if (!selectedTeam || !deviceAdmissionPolicy?.editable) {
      renderDeviceAdmissionPolicy();
      return;
    }
    const teamID = selectedTeam.id;
    const enabled = deviceAdmissionToggle.checked;
    if (enabled) {
      const accepted = await requestConfirmation({
        eyebrow: "ПОЛИТИКА TEAM",
        title: "Включить автоматический допуск?",
        message: "Новые зарегистрированные устройства активных участников будут допускаться к текущему членству автоматически. Вход участника на новом устройстве считается достаточным сигналом доверия.",
        detail: "Wrapper создаёт только доверенный клиент с Team Vault key. Сервер не получает и не расшифровывает ключ хранилища.",
        confirmLabel: "Включить",
      });
      if (!accepted) {
        deviceAdmissionToggle.checked = false;
        return;
      }
    }
    deviceAdmissionToggle.disabled = true;
    setText(deviceAdmissionStatus, "Сохраняем политику Team…");
    try {
      const result = await client.updateTeamDeviceAdmissionPolicy({
        teamID,
        automaticDeviceAdmission: enabled,
      });
      if (selectedTeam?.id !== teamID) return;
      deviceAdmissionPolicy = { ...deviceAdmissionPolicy, automaticDeviceAdmission: enabled };
      renderDeviceAdmissionPolicy();
      if (enabled && controller && selectedVault) {
        const outcome = await synchronizeAndProvision();
        applySynchronizationOutcome(outcome);
      }
      setText(deviceAdmissionStatus, enabled
        ? `Автоматический режим включён. Уже допущено новых устройств: ${result.admittedDevices}.`
        : "Автоматический режим выключен. Новые устройства потребуют ручного допуска.");
    } catch {
      deviceAdmissionToggle.checked = !enabled;
      setText(deviceAdmissionStatus, "Политика не изменена. Обновите страницу и повторите попытку.");
    } finally {
      deviceAdmissionToggle.disabled = deviceAdmissionPolicy?.editable !== true;
    }
  });

  acceptInvitationForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = acceptInvitationForm.querySelector("button");
    button.disabled = true;
    try {
      await client.acceptTeamInvitation({ token: acceptInvitationForm.elements.token.value });
      acceptInvitationForm.reset();
      await Promise.all([loadPendingInvitations(), loadTeams()]);
      setText(message, "Приглашение принято.");
    } catch {
      acceptInvitationForm.elements.token.value = "";
      setText(message, "Одноразовая ссылка недействительна, уже использована, отозвана или истекла.");
    } finally {
      button.disabled = false;
    }
  });

  inviteForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!selectedTeam || !canManage()) return;
    if (teamVaultManuallyLocked) {
      setText(message, "Сначала откройте Team Vault снова, чтобы подготовить доступ к папкам.");
      return;
    }
    const captured = captureWorkspaceContext(), activeTeam = selectedTeam;
    let selectionGeneration = selectedTeamRequestGeneration;
    let lockEpoch = teamVaultLockEpoch;
    const isCurrent = () => workspaceContextCurrent(captured) && selectedTeam?.id === activeTeam.id
      && selectedTeamRequestGeneration === selectionGeneration && teamVaultLockEpoch === lockEpoch
      && !teamVaultManuallyLocked;
    if (!isCurrent()) return;
    const username = inviteForm.elements.username.value, role = inviteForm.elements.role.value;
    const operation = ++inviteOperationGeneration;
    const button = inviteForm.querySelector("button");
    button.disabled = true;
    try {
      let invitation;
      for (let attempt = 0; attempt < 2; attempt += 1) {
        try {
          invitation = await client.inviteTeamMember({
            teamID: activeTeam.id,
            username,
            type: "username",
            role,
          });
          if (!isCurrent()) return;
          break;
        } catch (error) {
          if (sessionRetiredByError(client, error, captured?.generation)) {
            onSessionRetired(error, captured.generation);
            return;
          }
          if (!isCurrent()) return;
          if (attempt > 0 || String(error?.message ?? "") !== "team_vault_rotation_required") throw error;
          setText(message, "Автоматически обновляем ключи командных папок перед приглашением…");
          await maintainSelectedTeamVaults();
          if (!isCurrent()) return;
          const refreshed = await client.listSharedVaults(activeTeam.id);
          if (!isCurrent()) return;
          vaults = refreshed;
          populateVaults();
        }
      }
      if (!invitation) throw new Error("team_invitation_failed");
      if (invitation.preprovisioning) {
        try {
          const prepared = await exclusiveVaultOperation(() => preprovisionTeamInvitationWrappers({
            client,
            identity,
            team: activeTeam,
            invitation,
            controllerFactory: createTrackedTeamVaultController,
            isCurrent,
          }));
          if (!isCurrent()) return;
          if (!prepared?.ready) throw new Error("team_invitation_wrapper_preprovision_failed");
        } catch (error) {
          if (sessionRetiredByError(client, error, captured?.generation)) {
            onSessionRetired(error, captured.generation);
            return;
          }
          if (!isCurrent()) return;
          await client.cancelTeamInvitation({
            teamID: activeTeam.id,
            invitationID: invitation.id,
          }).catch(() => {});
          if (!isCurrent()) return;
          throw error;
        }
      }
      inviteForm.reset();
      inviteLinkResult.hidden = true;
      inviteLinkValue.value = "";
      const refresh = loadSelectedTeam();
      selectionGeneration = selectedTeamRequestGeneration;
      lockEpoch = teamVaultLockEpoch;
      await refresh;
      if (!isCurrent()) return;
      setText(message, invitation.preprovisioning
        ? "Приглашение создано. Доступ к текущим Team Vault подготовлен заранее — приглашающий может выйти."
        : "Приглашение по @username создано на 48 часов.");
    } catch (error) {
      if (sessionRetiredByError(client, error, captured?.generation)) {
        onSessionRetired(error, captured.generation);
        return;
      }
      if (!isCurrent()) return;
      const code = String(error?.message ?? "");
      setText(message, code === "team_vault_rotation_required"
        ? "Ключи командных папок ещё обновляются. Приглашение будет доступно автоматически после завершения; повторите через несколько секунд."
        : ["team_invitation_wrapper_preprovision_failed", "team_vault_key_unavailable"].includes(code)
          ? "Приглашение отменено: не удалось заранее подготовить доступ ко всем папкам команды. Синхронизируйте их и повторите."
          : code === "team_member_exists"
            ? "Этот пользователь уже состоит в команде."
            : "Приглашение не создано. Проверьте @username, роль и полномочия.");
    } finally {
      if (operation === inviteOperationGeneration) button.disabled = false;
    }
  });

  inviteEmailSubmit.addEventListener("click", async () => {
    if (!selectedTeam || !canManage()) return;
    const email = String(inviteForm.elements.email.value ?? "").trim();
    if (!email) { setText(message, "Укажите email участника."); return; }
    inviteEmailSubmit.disabled = true;
    try {
      await client.inviteTeamMember({ teamID: selectedTeam.id, email, type: "email", role: inviteForm.elements.role.value });
      inviteForm.elements.email.value = "";
      await loadSelectedTeam();
      setText(message, `Приглашение отправлено на ${email}. Оно действует 48 часов.`);
    } catch {
      setText(message, "Email-приглашение не отправлено. Проверьте адрес, роль и настройки почты.");
    } finally { inviteEmailSubmit.disabled = false; }
  });

  inviteLinkCreate.addEventListener("click", async () => {
    if (!selectedTeam || !canManage()) return;
    inviteLinkCreate.disabled = true;
    try {
      const invitation = await client.inviteTeamMember({
        teamID: selectedTeam.id,
        type: "link",
        role: inviteForm.elements.role.value,
      });
      if (!invitation.acceptanceURL) throw new Error("team_invitation_failed");
      inviteLinkValue.value = invitation.acceptanceURL;
      inviteLinkResult.hidden = false;
      await loadSelectedTeam();
      setText(message, "Одноразовая ссылка создана на 48 часов. Передайте её только нужному участнику.");
    } catch {
      inviteLinkResult.hidden = true;
      inviteLinkValue.value = "";
      setText(message, "Одноразовая ссылка не создана. Проверьте роль и полномочия.");
    } finally {
      inviteLinkCreate.disabled = false;
    }
  });

  inviteLinkCopy.addEventListener("click", async () => {
    if (!inviteLinkValue.value) return;
    try {
      await documentValue.defaultView.navigator.clipboard.writeText(inviteLinkValue.value);
      setText(message, "Одноразовая ссылка скопирована.");
    } catch {
      inviteLinkValue.select();
      setText(message, "Не удалось скопировать автоматически. Скопируйте выделенную ссылку вручную.");
    }
  });

  renameTeamForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (selectedTeam?.role !== "owner") return;
    const button = renameTeamForm.querySelector("button");
    button.disabled = true;
    try {
      const team = await client.renameTeam({ teamID: selectedTeam.id, name: renameTeamForm.elements.name.value });
      await loadTeams(team.id);
      setText(message, "Название Team обновлено.");
    } catch {
      setText(message, "Team не переименована: проверьте название и полномочия Owner.");
    } finally {
      button.disabled = false;
    }
  });

  transferOwnershipForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (selectedTeam?.role !== "owner") return;
    const currentTeamID = selectedTeam.id;
    const button = transferOwnershipForm.querySelector("button");
    button.disabled = true;
    try {
      if (!await requestConfirmation({
        title: "Передать владение Team?",
        message: "Выбранный участник станет Owner, а ваша роль изменится на Admin.",
        confirmLabel: "Передать владение",
      })) return;
      await client.transferTeamOwnership({
        teamID: currentTeamID,
        membershipID: transferOwnershipForm.elements.membershipID.value,
        password: transferOwnershipForm.elements.password.value,
      });
      lockCurrentVault();
      await loadTeams(currentTeamID);
      setText(message, "Владение передано. Ваша роль изменена на Admin.");
    } catch {
      setText(message, "Владение не передано: проверьте пароль, участника и полномочия Owner.");
    } finally {
      transferOwnershipForm.elements.password.value = "";
      button.disabled = transferOwnershipMember.options.length === 0;
    }
  });

  archiveTeamForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (selectedTeam?.role !== "owner") return;
    const archivedTeam = selectedTeam;
    const archivedVaults = [...vaults];
    const archivedDeviceID = identity?.deviceID;
    const button = archiveTeamForm.querySelector("button");
    let remotelyArchived = false;
    button.disabled = true;
    setText(archiveTeamMessage, "");
    try {
      if (!await requestConfirmation({
        title: "Архивировать Team?",
        message: `«${archivedTeam.name}» будет закрыта для всех участников.`,
        confirmLabel: "Архивировать",
        danger: true,
      })) return;
      await client.archiveTeam({
        teamID: archivedTeam.id,
        expectedName: archiveTeamForm.elements.expectedName.value,
        password: archiveTeamForm.elements.password.value,
      });
      remotelyArchived = true;
      lockCurrentVault();
      const removals = await Promise.allSettled(archivedVaults.map((vault) => (
        archivedDeviceID
          ? createIndexedDBTeamVaultRepository({ type: "team", teamID: archivedTeam.id, vaultID: vault.id }).remove(archivedDeviceID)
          : Promise.reject(new Error("team_vault_storage_unavailable"))
      )));
      await loadTeams();
      const failed = removals.filter((result) => result.status === "rejected").length;
      setText(message, failed === 0
        ? "Team архивирована; локальные зашифрованные снимки этого устройства удалены."
        : `Team архивирована, но ${failed} локальных зашифрованных снимков не удалось удалить.`);
    } catch (error) {
      const feedback = teamArchiveErrorMessage(error, remotelyArchived);
      setText(archiveTeamMessage, feedback);
      setText(message, feedback);
    } finally {
      archiveTeamForm.elements.password.value = "";
      button.disabled = false;
    }
  });

  createVaultForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = createVaultForm.querySelector("button");
    button.disabled = true;
    try {
      const vault = await client.createSharedVault({ teamID: selectedTeam.id, name: createVaultForm.elements.name.value });
      createVaultForm.reset();
      await loadSelectedTeam();
      vaultSelect.value = vault.id;
      setText(message, "Папка команды создана. Перейдите в «Хосты команд», чтобы добавить или открыть Host.");
    } catch {
      setText(message, "Shared Vault не создан или не инициализирован. Проверьте роль и одобрение устройства.");
    } finally {
      button.disabled = false;
    }
  });

  teamSelect.addEventListener("change", () => {
    inviteLinkResult.hidden = true;
    inviteLinkValue.value = "";
    loadSelectedTeam().catch(() => setText(message, "Не удалось загрузить Team."));
  });
  teamRefresh.addEventListener("click", async () => {
    if (teamRefresh.disabled) return;
    const label = teamRefresh.textContent;
    teamRefresh.disabled = true;
    teamRefresh.setAttribute("aria-busy", "true");
    teamRefresh.textContent = "Обновляем…";
    try {
      await refreshWorkspaceActivity({ full: true });
      setText(message, "Данные команды обновлены.");
    } catch {
      setText(message, "Не удалось обновить данные команды. Повторим автоматически.");
    } finally {
      teamRefresh.disabled = false;
      teamRefresh.removeAttribute("aria-busy");
      teamRefresh.textContent = label;
    }
  });
  memberSearch.addEventListener("input", () => {
    clearTimeout(memberSearchTimer);
    memberSearchTimer = setTimeout(() => {
      loadMemberPage({ reset: true }).catch(() => setText(message, "Не удалось выполнить поиск участников."));
    }, 250);
  });
  memberRoleFilter.addEventListener("change", () => {
    loadMemberPage({ reset: true }).catch(() => setText(message, "Не удалось применить фильтр роли."));
  });
  memberMore.addEventListener("click", () => {
    loadMemberPage().catch(() => {
      memberMore.disabled = false;
      setText(message, "Не удалось загрузить следующую страницу участников.");
    });
  });
  devicesRefresh.addEventListener("click", () => loadDevices().catch(() => setText(message, "Не удалось обновить устройства.")));
  vaultOpen.addEventListener("click", () => {
    if (activeView === "vaults") {
      documentValue.querySelector('[data-workspace-target="team-vault"][data-team-view="hosts"]')?.click();
      return;
    }
    void openSelectedVault();
  });
  rotateButton.addEventListener("click", async () => {
    if (!controller || !selectedVault || !canManage() || vaultOperation) return;
    const captured = captureWorkspaceContext();
    const lockEpoch = teamVaultLockEpoch;
    const target = { controller, teamID: selectedTeam?.id, vaultID: selectedVault.id };
    const isCurrent = () => workspaceContextCurrent(captured) && teamVaultLockEpoch === lockEpoch && teamSyncTargetMatches(target,
      { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id });
    if (!isCurrent()) return;
    if (!await requestConfirmation({
      title: "Завершить ротацию ключа?",
      message: "Полная текущая Team-ревизия будет зашифрована новым ключом, а wrappers получат только актуальные авторизованные устройства.",
      confirmLabel: "Завершить ротацию",
    })) return;
    if (!isCurrent() || !canManage() || vaultOperation) return;
    stopBackgroundSync();
    rotateButton.disabled = true;
    lockButton.disabled = true;
    setRecoveryControls("none");
    setWorkspaceControls(true);
    try {
      const result = await rotateTeamVault({ client, controller: target.controller, role: selectedTeam.role });
      if (!isCurrent()) return;
      if (result.status === "conflict") {
        renderConflicts(result);
        setText(workspaceStatus, `Перед ротацией разрешите конфликтов: ${result.conflicts.length}. Проверьте обе версии и выберите нужную.`);
      } else if (result.status === "remote_changed") {
        setText(workspaceStatus, `Другая ротация или запись уже изменила Vault до ревизии ${result.remoteRevision}. Повторно откройте Vault.`);
      } else {
        selectedVault = { ...selectedVault, rotationRequired: false, revision: result.revision, keyGeneration: result.keyGeneration };
        vaults = vaults.map((value) => value.id === selectedVault.id ? selectedVault : value);
        populateVaults();
        vaultSelect.value = selectedVault.id;
        rotateButton.hidden = true;
        setRecoveryControls("none");
        clearConflicts();
        renderRecords();
        setWorkspaceControls(false);
        setText(workspaceStatus, `Ротация завершена атомарно · ревизия ${result.revision} · поколение ключа ${result.keyGeneration}.`);
      }
    } catch (error) {
      if (sessionRetiredByError(client, error, captured?.generation)) {
        onSessionRetired(error, captured.generation);
        return;
      }
      if (!isCurrent()) return;
      const code = String(error?.message ?? "");
      if (["team_vault_access_denied", "team_vault_key_unavailable", "team_vault_membership_changed",
        "team_vault_history_unverified"].includes(code)) {
        lockCurrentVault({ preserveUnsavedEditor: true });
        setText(message, "Доступ к Team Vault или его история не подтверждены. Vault заблокирован; локальная зашифрованная копия сохранена. Не очищайте данные браузера.");
        return;
      }
      const integrityFailure = ["team_vault_content_hash_mismatch", "team_vault_decryption_failed",
        "team_vault_history_unverified", "team_vault_same_revision_changed", "team_vault_membership_changed",
        "team_vault_key_unavailable"].includes(code);
      setText(workspaceStatus, integrityFailure ? teamVaultSynchronizationErrorMessage(code)
        : "Ротация не подтверждена. Локальный snapshot не заменён; безопасно повторите операцию.");
    } finally {
      if (isCurrent()) {
        lockButton.disabled = false;
        rotateButton.disabled = rotateButton.hidden || !canManage() || Boolean(activeConflicts);
        setRecoveryControls("none");
        startBackgroundSync();
      }
    }
  });
  grantWrappersButton.addEventListener("click", async () => {
    if (!controller || !selectedVault || selectedVault.rotationRequired) return;
    setRecoveryControls("none");
    try {
      const result = await exclusiveVaultOperation(() => provisionTeamVaultWrappers({
        client,
        controller,
      }));
      if (!result) return;
      setText(workspaceStatus, result.granted === 0
        ? "Все актуальные авторизованные устройства уже имеют wrapper этой генерации."
        : `Автоматически выдано недостающих wrappers: ${result.granted}. Vault plaintext не покидал браузер.`);
    } catch {
      setRecoveryControls("wrappers");
      setText(workspaceStatus, "Не все wrappers подтверждены. Автоматический цикл безопасно повторит выдачу.");
    }
  });
  recordType.addEventListener("change", updateRecordLabels);
  snippetSearch?.addEventListener("input", () => { snippetFilteredCollapsedFolders.clear(); renderRecords(); });
  snippetFolderFilter?.addEventListener("change", () => { snippetFilteredCollapsedFolders.clear(); renderRecords(); });
  snippetSort?.addEventListener("change", renderRecords);
  snippetCreate?.addEventListener("click", beginRecordCreate);
  snippetGroupCreate?.addEventListener("click", () => beginSnippetGroup());
  snippetGroupName?.addEventListener("input", () => snippetGroupName.setCustomValidity(""));
  snippetGroupParent?.addEventListener("change", () => snippetGroupName.setCustomValidity(""));
  documentValue.querySelector("#team-snippet-group-cancel")?.addEventListener("click", () => { snippetGroupForm.reset(); snippetGroupEditor.close(); });
  snippetGroupForm?.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!controller || !canEdit() || activeConflicts || selectedVault?.rotationRequired || recordSavePending) return;
    try {
      const name = normalizeTeamSnippetFolder(snippetGroupName.value);
      if (!name || name.includes("/")) throw new Error("invalid_snippet_folder");
      const path = normalizeTeamSnippetFolder([snippetGroupParent.value, name].filter(Boolean).join("/"));
      if (teamSnippetFolderPaths(controller.document().records).includes(path)) throw new Error("snippet_folder_exists");
      snippetGroupEditor.close();
      beginRecordCreate();
      recordType.value = "snippet";
      snippetFolder.value = path;
      updateRecordLabels();
      recordTitle.focus();
    } catch {
      snippetGroupName.setCustomValidity("Укажите новое имя без /; полный путь — не более 120 символов.");
      snippetGroupName.reportValidity();
    }
  });
  for (const button of documentValue.querySelectorAll("[data-snippet-expand]")) {
    button.addEventListener("click", () => {
      const collapsed = activeSnippetCollapsedFolders();
      collapsed.clear();
      if (button.dataset.snippetExpand === "false" && controller) {
        for (const path of ["", ...teamSnippetFolderPaths(controller.document().records)]) collapsed.add(path);
      }
      renderRecords();
    });
  }
  recordEditor?.addEventListener("cancel", () => resetRecordEditor());
  hostSearch.addEventListener("input", renderRecords);
  hostFolderFilter.addEventListener("change", renderRecords);
  hostProtocol.addEventListener("change", () => {
    hostPort.value = hostProtocol.value === "ssh" ? "22" : "3389";
  });
  recordForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if(editingPublication) {
      const edited=editingPublication,button=recordForm.querySelector('button[type="submit"]');if(recordSavePending||!edited.driver.enabled||edited.selection!==publicationSelection)return;
      const captured = captureWorkspaceContext(), operation = {};
      const isCurrent = () => workspaceContextCurrent(captured) && edited.selection === publicationSelection;
      if (!isCurrent()) return;
      recordSaveOperation=operation;recordSavePending=true;button.disabled=true;
      try {
        const before=edited.record,connection=before.type==='host'&&!before.data.profile?teamHostConnectionData({protocol:hostProtocol.value,host:recordTarget.value,port:hostPort.value,username:hostUsername.value}):null;
        const data=before.type==='host'?teamHostRecordData({title:recordTitle.value,target:connection?.target??recordTarget.value,folder:hostFolder.value,tags:hostTags.value,description:hostDescription.value,baseData:before.data})
          :before.type==='snippet'?teamSnippetRecordData({title:recordTitle.value,body:recordSecret.value,folder:snippetFolder.value},before.data)
          :localVaultRecordData(before.type,{title:recordTitle.value,target:recordTarget.value,secret:recordSecret.value},before.data);
        const version=typeof before.version==='number'?before.version+1:{...before.version,[client.deviceID()]:Number(before.version?.[client.deviceID()]??0)+1};
        setView('access');
        await accessManager.previewPublishedEdit(edited.reference,{...before,data,version,modifiedAt:Date.now()});
        if(!isCurrent())return;resetRecordEditor();setText(workspaceStatus,activeInterfaceLocale(documentValue.documentElement?.lang)==='en'?'Review the impact and confirm the secure update.':'Проверьте последствия и подтвердите защищённое изменение.');
      }catch(error){if(isCurrent())setText(workspaceStatus,accessErrorCopy(error,activeInterfaceLocale(documentValue.documentElement?.lang)));}
      finally{if(recordSaveOperation===operation){recordSaveOperation=null;recordSavePending=false;if(isCurrent())button.disabled=false;}}
      return;
    }
    if (!controller || !canEdit() || activeConflicts || selectedVault?.rotationRequired || recordSavePending) return;
    const target = currentEditTarget();
    if (!teamVaultEditTargetMatches(target, target)) return;
    const editingController = target.controller;
    const submittedType = recordType.value;
    const operation = {};
    recordSaveOperation = operation;
    recordSavePending = true;
    const button = recordForm.querySelector('button[type="submit"]');
    button.disabled = true;
    let saveStarted = false;
    try {
      const records = editingController.document().records;
      const existingRecord = editingRecordID
        ? records.find((value) => value.id === editingRecordID)
        : null;
      if (editingRecordID && (!existingRecord || existingRecord.type !== recordType.value
        || !teamRecordEditorMatches(editingRecordSnapshot, records))) throw new Error("team_vault_editor_changed");
      const existingHost = existingRecord?.type === "host" ? existingRecord : null;
      const connection = recordType.value === "host" && !existingHost?.data?.profile
        ? teamHostConnectionData({
            protocol: hostProtocol.value, host: recordTarget.value,
            port: hostPort.value, username: hostUsername.value,
          })
        : null;
      const recordID = editingRecordID ?? (draftRecordID ??= globalThis.crypto.randomUUID());
      const record = {
        id: recordID,
        type: recordType.value,
        data: recordType.value === "host"
          ? teamHostRecordData({
              title: recordTitle.value, target: connection?.target ?? recordTarget.value, folder: hostFolder.value,
              tags: hostTags.value, description: hostDescription.value, baseData: existingHost?.data,
            })
          : recordType.value === "snippet"
            ? teamSnippetRecordData({ title: recordTitle.value, body: recordSecret.value, folder: snippetFolder.value }, existingRecord?.data)
            : localVaultRecordData(
                recordType.value,
                { title: recordTitle.value, target: recordTarget.value, secret: recordSecret.value },
                existingRecord?.data,
              ),
      };
      let credential = null;
      if (submittedType === "host") {
        if (hostRemovePassword.checked) {
          credential = { remove: true };
        } else if (hostPassword.value) {
          const connectionValue = connection ?? parseTeamHostConnection(existingHost?.data);
          credential = { record: {
            id: draftCredentialID ??= globalThis.crypto.randomUUID(), type: "credential",
            data: {
              title: `${recordTitle.value.trim()} · ${connectionValue.protocol}`,
              username: connectionValue.username, secret: hostPassword.value,
              kind: connectionValue.protocol, sourceID: recordID,
            },
          } };
        }
      }
      const operations = teamVaultRecordOperations({ records, record, credential });
      saveStarted = true;
      await editingController.applyBatch(operations);
      if (!teamVaultEditTargetMatches(target, currentEditTarget())) return;
      resetRecordEditor();
      clearConflicts();
      rotateButton.disabled = !selectedVault?.rotationRequired || !canManage();
      renderRecords();
      setText(workspaceStatus, "Изменение зашифровано локально и будет синхронизировано автоматически.");
    } catch (error) {
      if (teamVaultEditTargetMatches(target, currentEditTarget())) {
        showTeamVaultRecordSaveError({ documentValue, form: recordForm, status: workspaceStatus, error, beforeSave: !saveStarted });
      }
    } finally {
      if (recordSaveOperation === operation) {
        recordSaveOperation = null;
        recordSavePending = false;
        if (teamVaultEditTargetMatches(target, currentEditTarget())) button.disabled = !canEdit();
      }
    }
  });

  recordCreate.addEventListener("click", beginRecordCreate);
  recordCancel.addEventListener("click", () => {
    resetRecordEditor();
    setText(workspaceStatus, "Изменение отменено.");
  });

  recordEditor?.addEventListener("close", () => {
    if (workspace.dataset.draftRecovery !== "true") return;
    delete workspace.dataset.draftRecovery;
    workspace.hidden = true;
    resetRecordEditor();
  });

  syncButton.addEventListener("click", async () => {
    setRecoveryControls("none");
    const recipient = client.session()?.id;
    const target = { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id };
    try {
      applySynchronizationOutcome(await synchronizeAndProvision(undefined, undefined, undefined, { explicitUnlock: true }));
    } catch (error) {
      if (!teamSyncTargetMatches(target,
        { controller, teamID: selectedTeam?.id, vaultID: selectedVault?.id })) return;
      const code = String(error?.message ?? "");
      publishSyncObservation(documentValue, { scope: "team", type: "error", code, vaultID: target.vaultID, recipient });
      setRecoveryControls(teamVaultRecoveryMode({ errorCode: code }));
      setText(workspaceStatus, code === "team_vault_rotation_required"
        ? "Синхронизация временно приостановлена: ключ обновляется автоматически."
        : code === "team_vault_key_unavailable"
          ? "Wrapper ещё недоступен. Любой активный участник с текущим ключом выдаст его автоматически."
          : teamVaultSynchronizationErrorMessage(code));
    } finally {
      startBackgroundSync();
    }
  });

  lockButton.addEventListener("click", () => {
    teamVaultLockEpoch += 1;
    teamVaultManuallyLocked = true;
    recordSavePending = false;
    recordSaveOperation = null;
    lockTransientTeamControllers();
    stopBackgroundSync();
    vaultOperation = null;
    controller?.lock();
    publishSyncObservation(documentValue, { scope: "team", type: "locked", vaultID: selectedVault?.id,
      recipient: client.session()?.id });
    records.replaceChildren();
    clearConflicts();
    setWorkspaceControls(true);
    setRecoveryControls("none");
    setText(workspaceStatus, "Ключ Shared Vault удалён из памяти. Откройте выбранный Vault снова для локального unlock.");
  });

  conflictForm.addEventListener("change", () => {
    conflictApply.disabled = !activeConflicts || activeConflicts.ids.some((_id, index) => (
      !conflictForm.querySelector(`input[name="team-conflict-${index}"]:checked`)
    ));
  });
  conflictForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!activeConflicts) return;
    const captured = captureWorkspaceContext(), targetController = controller, targetConflicts = activeConflicts;
    const isCurrent = () => workspaceContextCurrent(captured)
      && controller === targetController && activeConflicts === targetConflicts;
    if (!isCurrent()) return;
    try {
      await targetController.resolveConflicts({
        revision: targetConflicts.revision,
        resolutions: targetConflicts.ids.map((id, index) => ({
          id,
          choice: conflictForm.querySelector(`input[name="team-conflict-${index}"]:checked`)?.value,
        })),
      });
      if (!isCurrent()) return;
      clearConflicts();
      rotateButton.disabled = !selectedVault?.rotationRequired || !canManage();
      renderRecords();
      setText(workspaceStatus, selectedVault?.rotationRequired
        ? "Конфликты разрешены локально. Повторите безопасную ротацию."
        : "Конфликты разрешены локально. Условная запись будет синхронизирована автоматически.");
    } catch {
      if (!isCurrent()) return;
      clearConflicts();
      setText(workspaceStatus, "Набор конфликтов устарел. Запустите синхронизацию ещё раз.");
    }
  });

  for (const button of smartFilterButtons) {
    button.addEventListener("click", () => {
      activeSmartFilter = activeSmartFilter === button.dataset.teamSmartFilter ? null : button.dataset.teamSmartFilter;
      snippetFilteredCollapsedFolders.clear();
      for (const candidate of smartFilterButtons) {
        candidate.classList.toggle("active", candidate.dataset.teamSmartFilter === activeSmartFilter);
      }
      renderRecords();
    });
  }
  bulkActions?.querySelector("[data-bulk-select-visible]")?.addEventListener("click", () => {
    for (const id of visibleRecordIDs) selectedRecordIDs.add(id);
    renderRecords();
  });
  bulkActions?.querySelector("[data-bulk-clear]")?.addEventListener("click", () => {
    selectedRecordIDs.clear(); renderRecords();
  });
  bulkActions?.querySelector("[data-bulk-favorite]")?.addEventListener("click", async () => {
    const target = currentEditTarget();
    if (!teamVaultEditTargetMatches(target, target) || !canEdit() || activeConflicts || selectedVault?.rotationRequired) return;
    try {
      const chosen = target.controller.document().records.filter((record) => selectedRecordIDs.has(record.id));
      if (!chosen.length || chosen.length !== selectedRecordIDs.size) throw new Error("record_changed");
      await target.controller.applyBatch(chosen.map((record) => ({ op: "upsert",
        record: { id: record.id, type: record.type, data: { ...record.data, favorite: true } } })));
      if (!teamVaultEditTargetMatches(target, currentEditTarget())) return;
      selectedRecordIDs.clear(); renderRecords();
      setText(workspaceStatus, `Добавлено в избранное: ${chosen.length}. Изменения синхронизируются автоматически.`);
    } catch {
      if (teamVaultEditTargetMatches(target, currentEditTarget())) {
        setText(workspaceStatus, "Не удалось подтвердить изменение избранного. Проверьте записи перед повтором.");
      }
    }
  });
  bulkActions?.querySelector("[data-bulk-delete]")?.addEventListener("click", async () => {
    const target = currentEditTarget();
    if (!teamVaultEditTargetMatches(target, target) || !canEdit() || activeConflicts || selectedVault?.rotationRequired || !selectedRecordIDs.size) return;
    const ids = [...selectedRecordIDs];
    const before = target.controller.document();
    if (!await requestConfirmation({
      title: "Удалить выбранные записи?", message: `Будет удалено записей: ${selectedRecordIDs.size}.`, confirmLabel: "Удалить", danger: true,
    })) return;
    if (!teamVaultEditTargetMatches(target, currentEditTarget()) || !canEdit() || activeConflicts || selectedVault?.rotationRequired) return;
    try {
      const current = target.controller.document();
      if (JSON.stringify(current) !== JSON.stringify(before)) throw new Error("record_changed");
      await target.controller.applyBatch(teamVaultDeleteOperations(current.records, ids));
      if (!teamVaultEditTargetMatches(target, currentEditTarget())) return;
      selectedRecordIDs.clear(); clearConflicts(); renderRecords();
      setText(workspaceStatus, "Выбранные записи удалены и будут синхронизированы автоматически.");
    } catch {
      if (teamVaultEditTargetMatches(target, currentEditTarget())) {
        setText(workspaceStatus, "Не удалось подтвердить удаление. Проверьте запись перед повтором.");
      }
    }
  });
  activityRefresh?.addEventListener("click", () => loadActivity().catch(() => setText(message, "Не удалось обновить журнал активности.")));
  activityMore?.addEventListener("click", () => loadActivity({ append: true }).catch(() => setText(message, "Не удалось загрузить следующую страницу журнала.")));

  updateRecordLabels();
  renderOverviewSummary();
  setView("teams");
  documentValue.addEventListener?.("visibilitychange", () => {
    if (!documentValue.hidden) void refreshWorkspaceActivity().catch(() => {});
  });
  globalThis.addEventListener?.("online", () => {
    void refreshWorkspaceActivity().catch(() => {});
  });
  return {
    accessManager,
    setView,
    async refreshNotificationSources() {
      if (!identity) return;
      await Promise.allSettled([loadDevices(), loadPendingInvitations()]);
    },
    selectVaultForNotification(vaultID) {
      const vault = vaults.find((value) => value.id === vaultID);
      if (!vault || !identity) return false;
      vaultSelect.value = vault.id;
      if (controller && selectedVault?.id !== vault.id) void openSelectedVault();
      return true;
    },
    renderLocaleSensitive() {
      const locale = activeInterfaceLocale(documentValue.documentElement?.lang);
      for (const option of teamSelect.options) {
        const team = teams.find((value) => value.id === option.value);
        if (team) option.textContent = `${team.name} · ${teamRoleLabel(team.role, locale)}`;
      }
      if (selectedTeam) teamRole.textContent = `${selectedTeam.name} · ${teamRoleLabel(selectedTeam.role, locale)}`;
      renderMembers(teamMembers);
      renderPendingInvitations();
      renderTeamInvitations();
      if (ownershipMembers.length > 0) renderOwnershipMembers(ownershipMembers);
      renderOverviewSummary();
      renderActivity();
      renderRecords();
      loadDevices().catch(() => {});
    },
    async activate(nextIdentity) {
      if (!client.session()?.id || !client.deviceID() || nextIdentity?.deviceID !== client.deviceID()) return;
      teamActivationEpoch += 1;
      identity = nextIdentity;
      const captured = captureWorkspaceContext();
      trustPanel = null;
      deviceTrustContainer?.replaceChildren();
      renderOverviewSummary();
      try { await Promise.all([loadDevices(), loadPendingInvitations(), loadTeams(null, captured)]); }
      catch (error) { if (!workspaceContextCurrent(captured)) return; throw error; }
      if (!workspaceContextCurrent(captured)) return;
      startWorkspaceRefresh();
    },
    deactivate() {
      teamActivationEpoch += 1;
      identity = null;
      trustPanel = null;
      deviceTrustContainer?.replaceChildren();
      stopWorkspaceRefresh();
      teams = [];
      vaults = [];
      teamMembers = [];
      ownershipMembers = [];
      memberNextCursor = null;
      memberTotal = 0;
      memberRequestGeneration += 1;
      clearTimeout(memberSearchTimer);
      teamInvitations = [];
      accountInvitations = [];
      selectedTeam = null;
      accessManager?.setContext({});
      workspaceRefreshOperation = null;
      lockCurrentVault();
      teamSelect.replaceChildren();
      devices.replaceChildren();
      members.replaceChildren();
      activeInvitations.replaceChildren();
      pendingInvitations.replaceChildren();
      acceptInvitationForm.reset();
      inviteLinkResult.hidden = true;
      inviteLinkValue.value = "";
      selectedPanel.hidden = true;
      renderOverviewSummary();
    },
  };
}

export function accountVaultPassphrase(password) {
  const normalized = String(password ?? "").normalize("NFC");
  if (new TextEncoder().encode(normalized).length < 12) throw new Error("invalid_account_password");
  return `selective-remote:account-password:v1:${normalized}`;
}

export function personalVaultLegacyUnverifiedMessage() {
  return "Найдена локальная копия Personal Vault без подтверждённого владельца. Она сохранена; автоматическая синхронизация остановлена. Не очищайте данные браузера.";
}

export function personalVaultRecoveryMessage(code) {
  if (code === "cloud_vault_copy_unavailable") {
    return "В Cloud пока нет копии Personal Vault для этого аккаунта. Локальная копия сохранена.";
  }
  if (code === "local_vault_changed" || code === "local_vault_owner_verified") {
    return "Состояние Personal Vault изменилось. Обновите страницу, чтобы увидеть текущие данные.";
  }
  if (code === "local_sync_recovery_required" || code === "invalid_local_vault_sync") {
    return "Локальный Personal Vault открыт, но сведения о его синхронизации повреждены. Синхронизация остановлена; сохраните доступные данные и не очищайте данные браузера.";
  }
  if (code === "local_vault_recovery_required" || code === "legacy_vault_unlock_failed") {
    return "Не удалось открыть локальный Personal Vault. Его зашифрованная копия сохранена и не заменена данными Cloud. Используйте устройство, на котором Vault ещё открыт, чтобы сохранить данные; не очищайте данные браузера.";
  }
  if (code === "remote_vault_recovery_required") {
    return "Не удалось открыть зашифрованный Personal Vault в Cloud. Он не изменён. Используйте устройство, на котором Vault ещё открыт, чтобы сохранить данные; не очищайте данные браузера.";
  }
  if (["remote_same_revision_changed", "vault_content_hash_mismatch", "vault_decryption_failed",
    "invalid_vault_payload", "invalid_vault_document", "invalid_vault_schema_version", "invalid_vault_record",
    "invalid_vault_tombstone", "invalid_record_data", "invalid_record_version", "invalid_record_type",
    "invalid_record_id", "invalid_modified_at", "invalid_deleted_at", "duplicate_record_id", "vault_too_large"].includes(code)) {
    return "Не удалось подтвердить целостность Personal Vault в Cloud; синхронизация остановлена. Локальная и облачная копии сохранены. Используйте доверенное устройство, чтобы сохранить данные; не очищайте данные браузера.";
  }
  if (code === "remote_history_unverified") {
    return "Не удалось подтвердить прежнюю Cloud-версию Personal Vault; синхронизация остановлена. Локальные изменения сохранены. Используйте доверенное устройство, чтобы сохранить данные; не очищайте данные браузера.";
  }
  return null;
}

function personalVaultOpenFailure(error) {
  return new Set([
    "invalid_recovery_passphrase", "invalid_wrapped_key", "invalid_vault_envelope",
    "invalid_local_vault", "invalid_remote_vault", "vault_content_hash_mismatch",
    "vault_decryption_failed", "invalid_vault_payload", "invalid_vault_document",
    "invalid_vault_schema_version", "invalid_vault_record", "invalid_vault_tombstone",
    "invalid_record_data", "invalid_record_version", "invalid_record_type", "invalid_record_id",
    "invalid_modified_at", "invalid_deleted_at", "duplicate_record_id", "vault_too_large",
  ]).has(String(error?.message ?? ""));
}

function personalVaultKeyMismatchMessage() {
  return "Ключ локального Personal Vault не совпадает с Cloud. Синхронизация остановлена; локальные данные сохранены.";
}

function personalVaultOwnershipError(code) {
  return code === "legacy_vault_owner_unverified" || code === "local_vault_owner_unverified";
}

export async function completeInteractivePersonalVaultLogin({
  user,
  password,
  activateAccountVault,
  unlockAndSyncPersonalVault,
  rememberSession,
  client = null,
  recoverCloudForAccount = null,
} = {}) {
  if (!user?.id || typeof activateAccountVault !== "function"
      || typeof unlockAndSyncPersonalVault !== "function"
      || typeof rememberSession !== "function") {
    throw new Error("invalid_personal_vault_login_flow");
  }
  const passphrase = accountVaultPassphrase(password);
  const session = client ? capturePersonalVaultSession(client) : null;
  const accountID = String(user.id).toLowerCase();
  if (session && session.accountID !== accountID) throw new Error("authentication_required");

  const recoverCloud = recoverCloudForAccount !== null;
  const recoveryIdentity = recoverCloud ? client?.publicationIdentity?.() : null;
  if (recoverCloud && (!recoveryIdentity || String(recoverCloudForAccount).toLowerCase() !== accountID)) {
    throw new Error("authentication_required");
  }

  const prepared = recoverCloud
    ? await activateAccountVault(user, null, { cloudRecoveryProbe: true })
    : await activateAccountVault(user, passphrase);
  session?.requireCurrent();
  const targetVault = prepared?.vault ?? null;
  let result;
  if (recoverCloud) {
    if (!prepared?.legacyOwnershipUnverified) throw new Error("local_vault_changed");
    const remote = await client.getVault();
    session.requireCurrent();
    if (!Number.isSafeInteger(remote?.revision) || remote.revision < 1) throw new Error("cloud_vault_copy_unavailable");
    try {
      await targetVault.recoverCloudCopy(remote, passphrase, {
        deviceID: recoveryIdentity.deviceID,
        requireCurrent: session.requireCurrent,
      });
    } catch (error) {
      session.requireCurrent();
      if (personalVaultOpenFailure(error)) throw new Error("remote_vault_recovery_required");
      throw error;
    }
    result = { status: "cloud_recovered", revision: remote.revision };
  } else {
    if (prepared?.legacyOwnershipUnverified) throw new Error("legacy_vault_owner_unverified");
    result = await unlockAndSyncPersonalVault(passphrase, targetVault);
  }
  session?.requireCurrent();
  if (["local_only", "enrollment_pending"].includes(result?.status)) return { result, remembered: false };
  let remembered = false;
  try { remembered = await rememberSession(user.id, targetVault) === true; } catch { session?.requireCurrent(); }
  session?.requireCurrent();
  return { result, remembered };
}

export function resolveRestoredPersonalVaultState({ localStatus, remoteRevision, restored }) {
  if (!["empty", "locked", "unlocked"].includes(localStatus)
      || !Number.isSafeInteger(remoteRevision) || remoteRevision < 0
      || typeof restored !== "boolean") {
    throw new Error("invalid_personal_vault_state");
  }
  if (restored || localStatus === "unlocked") return "unlocked";
  if (localStatus === "empty" && remoteRevision === 0) return "uninitialized";
  return "reauthentication_required";
}

export function personalVaultStatePresentation(state) {
  return ({
    uninitialized: {
      title: "Personal Vault ещё не создан для этого аккаунта",
      description: "Подтвердите пароль аккаунта, чтобы создать первый зашифрованный Vault.",
      action: "Подтвердить пароль и создать Vault",
    },
    locked: {
      title: "Personal Vault заблокирован",
      description: "Подтвердите пароль аккаунта, чтобы открыть личные подключения.",
      action: "Подтвердить пароль и открыть Vault",
    },
    reauthentication_required: {
      title: "Требуется восстановление доступа к Personal Vault",
      description: "Сессия аккаунта активна, но ключ Personal Vault недоступен. Попробуйте подтвердить пароль или открыть другую вкладку, где Vault уже открыт. После сброса пароля доступ к данным может не восстановиться.",
      action: "Восстановить доступ",
    },
    restoring: {
      title: "Восстанавливаем Personal Vault",
      description: "Проверяем локальный ключ и зашифрованную Cloud-ревизию.",
      action: null,
    },
    enrollment_pending: {
      title: "Создание Personal Vault отложено",
      description: "Cloud пока не разрешает запись. Оставьте вкладку открытой, и мы повторим попытку автоматически.",
      action: null,
    },
    ownership_unverified: {
      title: "Открыть облачную копию Personal Vault",
      description: "Подтвердите пароль, чтобы открыть записи из Cloud. Копия в этом браузере будет сохранена отдельно.",
      action: "Открыть копию из Cloud",
    },
    error: {
      title: "Personal Vault временно недоступен",
      description: "Сессия активна. Повторите подтверждение пароля или синхронизацию.",
      action: "Повторить подтверждение пароля",
    },
    unlocked: null,
  })[state] ?? null;
}

export async function bootstrapPersonalVault({
  vault,
  client,
  passphrase,
  synchronize = ({ recoveryPassphrase = null } = {}) => synchronizeVault({
    client,
    vault,
    recoveryPassphrase,
  }),
}) {
  if (!vault || !client || typeof passphrase !== "string") throw new Error("invalid_personal_vault_bootstrap");
  const session = capturePersonalVaultSession(client);
  const sessionGeneration = typeof client.sessionGeneration === "function" ? client.sessionGeneration() : null;
  const requireCurrentForError = error => {
    if (sessionGeneration !== null && sessionRetiredByError(client, error, sessionGeneration)) throw error;
    session.requireCurrent();
  };
  let status = await vault.status();
  session.requireCurrent();
  if (status === "locked") {
    try {
      await vault.unlock(passphrase);
    } catch (unlockError) {
      requireCurrentForError(unlockError);
      if (personalVaultOpenFailure(unlockError)) {
        throw new Error("local_vault_recovery_required");
      }
      throw unlockError;
    }
    session.requireCurrent();
    status = "unlocked";
  }
  let result;
  try {
    result = await synchronize({ recoveryPassphrase: passphrase });
  } catch (error) {
    requireCurrentForError(error);
    if (error?.message === "invalid_local_vault_sync") throw new Error("local_sync_recovery_required");
    if (error?.message === "invalid_local_vault") {
      throw new Error("local_vault_recovery_required");
    }
    if ((status === "empty" || status === "unlocked") && personalVaultOpenFailure(error)) {
      throw new Error("remote_vault_recovery_required");
    }
    throw error;
  }
  session.requireCurrent();
  if (status === "empty" && result.status === "empty") {
    const enrollment = await prepareInitialPersonalVaultEnrollment({ client, vault, vaultID: result.vaultID, passphrase });
    result = await enrollment.resume(passphrase);
    session.requireCurrent();
    if (result.status === "enrollment_pending") return { ...result, enrollment };
  }
  return result;
}

export function registrationAcceptedMessage() {
  return "Проверьте почту. Если для этого адреса требуется подтверждение, мы отправим дальнейшие инструкции.";
}

export function passwordResetAcceptedMessage() {
  return "Если адрес подходит для восстановления, проверьте почту и папку «Спам». Если письмо не пришло, повторите запрос позже.";
}

// Track controllers which may still be restoring an account while the UI is
// already signed in. A logout must invalidate those controllers as well.
export function createPendingAccountVaultActivations() {
  const entries = new Set();
  const forget = (vault) => {
    vault.lock();
    return forgetTrackedRememberedSession(vault);
  };
  return {
    begin(session) {
      const entry = { session, controllers: new Set(), cancelled: false, finishing: false, cleanupUnconfirmed: false };
      entries.add(entry);
      const requireCurrent = () => {
        if (entry.cancelled) throw new Error("authentication_required");
        session.requireCurrent();
      };
      return {
        async onController(vault) {
          try {
            requireCurrent();
          } catch {
            // Its first read may have captured a newer session's key.
            vault.lock();
            throw new Error("authentication_required");
          }
          entry.controllers.add(vault);
        },
        async finish(installed) {
          if (installed) { entries.delete(entry); return; }
          entry.cancelled = true;
          entry.finishing = true;
          try {
            const results = await Promise.all([...entry.controllers].map(forget));
            if (entry.controllers.size && results.every(result => result !== false)) entries.delete(entry);
            else entry.cleanupUnconfirmed = true;
          } catch (error) {
            entry.cleanupUnconfirmed = true;
            throw error;
          } finally { entry.finishing = false; }
        },
        requireCurrent,
      };
    },
    cancelCurrent() {
      const cleanup = [];
      for (const entry of entries) {
        entry.cancelled = true;
        if (entry.finishing || entry.cleanupUnconfirmed) {
          cleanup.push(Promise.resolve(false));
          continue;
        }
        if (!entry.controllers.size) cleanup.push(Promise.resolve(false));
        for (const vault of entry.controllers) cleanup.push(forget(vault));
      }
      return Promise.all(cleanup).then(results => results.every(result => result !== false));
    },
  };
}

function forgetTrackedRememberedSession(vault) {
  try {
    return Promise.resolve(typeof vault.forgetTrackedRememberedSession === "function"
      ? vault.forgetTrackedRememberedSession() : vault.forgetRememberedSession());
  } catch (error) { return Promise.reject(error); }
}

// Capture the old controller before any asynchronous logout response can switch accounts.
export async function completeBrowserSessionLogout({ client, vault, clearView, restoreView, documentValue = null,
  isCurrent = () => client.session() === null, cancelPendingActivations = () => {} }) {
  let pendingCleanup;
  try { pendingCleanup = Promise.resolve(cancelPendingActivations()); }
  catch (error) { pendingCleanup = Promise.reject(error); }
  const pending = client.logout();
  vault.lock();
  documentValue?.querySelectorAll("#host-detail-dialog, #resource-detail-dialog").forEach(dialog => dialog.close?.());
  clearView();
  const localCleanup = Promise.allSettled([forgetTrackedRememberedSession(vault), pendingCleanup]);
  let remoteRevoked = false;
  try { await pending; remoteRevoked = true; }
  finally {
    const cleanup = await localCleanup;
    const localCleanupConfirmed = cleanup.every(result => result.status === "fulfilled" && result.value !== false);
    if (isCurrent()) await restoreView({ remoteRevoked, localCleanupConfirmed });
  }
}

export function createBrowserLogoutRestoreView({ message, isCurrent, showReload = () => {} }) {
  return ({ remoteRevoked, localCleanupConfirmed }) => {
    if (!isCurrent()) return;
    const remoteMessage = remoteRevoked ? "Сеанс Cloud завершён на сервере."
      : "Не удалось подтвердить выход из Cloud. Проверьте соединение и обновите страницу. Перед повторным выходом проверьте, какой аккаунт открыт.";
    setText(message, localCleanupConfirmed ? remoteMessage
      : `${remoteMessage} Не удалось подтвердить удаление локального ключа доверенного браузера.`);
    showReload(!remoteRevoked);
  };
}

export async function completeBrowserAccountDeletion({ client, vault, email, password,
  isBeforeCurrent, isViewCurrent, cancelPendingActivations, clearView }) {
  if (!isBeforeCurrent()) return { deleted: false, sessionChanged: true };
  const result = await client.deleteAccount({ email, password });
  if (result?.deleted !== true) throw new Error("account_delete_unconfirmed");
  if (result.sessionChanged || client.session() !== null || !isViewCurrent()) {
    return { deleted: true, sessionChanged: true };
  }
  const generation = client.sessionGeneration();
  let pendingCleanup;
  try { pendingCleanup = Promise.resolve(cancelPendingActivations()); }
  catch (error) { pendingCleanup = Promise.reject(error); }
  let locked = true, viewCleared = true;
  try { vault.lock(); } catch { locked = false; }
  const localCleanup = Promise.allSettled([forgetTrackedRememberedSession(vault), pendingCleanup]);
  try { clearView(); } catch { viewCleared = false; }
  const cleanup = await localCleanup;
  const localCleanupConfirmed = cleanup.every(value => value.status === "fulfilled" && value.value !== false);
  const sessionChanged = client.session() !== null || client.sessionGeneration() !== generation || !isViewCurrent();
  return { deleted: true, localCleanupConfirmed, sessionChanged,
    ...(!locked ? { vaultLocked: false } : {}), ...(!viewCleared ? { viewCleared: false } : {}) };
}

export async function completeBrowserUsernameUpdate({ client, username, password, isCurrent, onSuccess, onError }) {
  let user;
  try { user = await client.updateUsername({ username, password }); }
  catch (error) { if (isCurrent()) onError(error); return; }
  if (!user?.sessionChanged && isCurrent()) onSuccess(user);
}

export async function completeBrowserPasswordUpdate({ client, currentPassword, newPassword, isCurrent, onSuccess, onError }) {
  try { await client.changePassword({ currentPassword, newPassword }); }
  catch (error) { if (isCurrent()) onError(error); return; }
  if (isCurrent()) onSuccess();
}

export function sessionRetiredByError(client, error, expectedGeneration) {
  const generation = Number(expectedGeneration);
  return error?.message === "authentication_required" && !client.session()
    && error.invalidatedSessionEpoch === expectedGeneration && Number.isSafeInteger(generation)
    && client.sessionGeneration() === String(generation + 1);
}

export async function initializeCloudAccount({
  documentValue = document,
  vaultUI,
  fetchValue = fetch,
  metadata = null,
  initialTeamInvitationToken = null,
  storageUnavailableCode = null,
  onSessionChange = () => {},
} = {}) {
  let vault = vaultUI?.controller;
  const pendingAccountVaultActivations = createPendingAccountVaultActivations();
  let pendingEnrollment = null;
  function cancelPendingEnrollment() {
    pendingEnrollment?.enrollment.cancel();
    pendingEnrollment = null;
  }
  const section = documentValue.querySelector("#cloud-account");
  if (!section || !vault) return null;
  const form = documentValue.querySelector("#cloud-login-form");
  const registrationForm = documentValue.querySelector("#cloud-registration-form");
  const recoveryFormAccount = documentValue.querySelector("#cloud-recovery-form");
  const loginPanel = documentValue.querySelector("#cloud-login-panel");
  const registrationPanel = documentValue.querySelector("#cloud-registration-panel");
  const loginTab = documentValue.querySelector("#cloud-login-tab");
  const registrationTab = documentValue.querySelector("#cloud-register-tab");
  const tabs = documentValue.querySelector(".auth-tabs");
  const registrationSuccess = documentValue.querySelector("#cloud-registration-success");
  const registrationSuccessMessage = documentValue.querySelector("#cloud-registration-success-message");
  const registrationDone = documentValue.querySelector("#cloud-registration-done");
  const showRecovery = documentValue.querySelector("#cloud-show-recovery");
  const hideRecovery = documentValue.querySelector("#cloud-hide-recovery");
  const signedIn = documentValue.querySelector("#cloud-signed-in");
  const accountName = documentValue.querySelector("#cloud-account-name");
  const message = documentValue.querySelector("#cloud-account-message");
  const logoutButton = documentValue.querySelector("#cloud-logout");
  const usernameForm = documentValue.querySelector("#account-username-form");
  const usernameAvailability = documentValue.querySelector("#account-username-availability");
  const usernameMessage = documentValue.querySelector("#account-username-message");
  const passwordForm = documentValue.querySelector("#account-password-form");
  const passwordMessage = documentValue.querySelector("#account-password-message");
  const deleteAccountForm = documentValue.querySelector("#account-delete-form");
  const deleteAccountMessage = documentValue.querySelector("#account-delete-message");
  const syncButton = documentValue.querySelector("#cloud-vault-sync");
  const vaultReauthenticateForm = documentValue.querySelector("#local-vault-reauthenticate-form");
  const vaultMessage = documentValue.querySelector("#local-vault-message");
  const conflictPanel = documentValue.querySelector("#local-vault-conflicts");
  const conflictForm = documentValue.querySelector("#local-vault-conflicts-form");
  const conflictList = documentValue.querySelector("#local-vault-conflicts-list");
  const conflictApply = documentValue.querySelector("#local-vault-conflicts-apply");
  const client = createAuthenticatedVaultClient({ fetchValue });
  const requestConfirmation = createConfirmationRequester({ documentValue });
  const teamDeviceRepository = storageUnavailableCode ? null : createIndexedDBTeamDeviceRepository();
  const deviceTrustRepository = !storageUnavailableCode && globalThis.indexedDB?.open
    ? createIndexedDBDeviceTrustRepository() : null;
  let retiredSessionGeneration = null;
  function retireCurrentTeamSession(error, generation) {
    if (!sessionRetiredByError(client, error, generation) || retiredSessionGeneration === generation) return;
    retiredSessionGeneration = generation;
    cancelPendingEnrollment();
    vault.lock();
    hideConflicts();
    vaultUI.mode("waiting");
    showSession(null);
    setAccountMessage("Сессия Cloud истекла. Войдите снова.", "error");
  }
  const teamWorkspace = storageUnavailableCode ? null : initializeTeamWorkspace({ documentValue, client,
    deviceTrustRepository, teamIdentityRepository: teamDeviceRepository,
    initialInvitationToken: initialTeamInvitationToken,
    onSessionRetired: retireCurrentTeamSession,
    onAccessCommitted(result, scope) {
      const recipient = client.session()?.id;
      const EventType = documentValue.defaultView?.CustomEvent;
      if (!recipient || !EventType) return;
      for (const observation of committedAccessObservations(result, scope, recipient)) {
        documentValue.dispatchEvent(new EventType(notificationSourceEvent, {
          detail: { ...observation, recipient, at: new Date().toISOString() },
        }));
      }
    },
  });
  client.subscribePublicationIdentity((cause) => {
    if (cause?.message === "authentication_required" && cause.retiredAuthenticatedSession === true
      && typeof cause.invalidatedSessionEpoch === "string") {
      retireCurrentTeamSession(cause, cause.invalidatedSessionEpoch);
    }
  });
  const accountDevices = createAccountDeviceCoordinator({
    repository: storageUnavailableCode ? unavailableVaultRepository(storageUnavailableCode) : createIndexedDBVaultRepository(),
    legacyDeviceID: () => vault.deviceID(),
  });
  let activeConflicts = null;
  let backgroundSyncing = false;
  const sessionTabID = globalThis.crypto?.randomUUID?.() ?? null;
  const sessionChannel = sessionTabID && typeof globalThis.BroadcastChannel === "function"
    ? new globalThis.BroadcastChannel("selective-remote.personal-vault.session.v1")
    : null;
  vaultUI.setConflictResetListener(() => {
    activeConflicts = null;
    conflictApply.disabled = true;
  });
  vaultUI.setLockListener(async () => {
    cancelPendingEnrollment();
    const results = await Promise.all([pendingAccountVaultActivations.cancelCurrent(), forgetTrackedRememberedSession(vault)]);
    if (results.some(result => result === false)) throw new Error("local_vault_cleanup_unconfirmed");
  });

  let startupCompatibilityMessage = null;
  const reloadLogin = documentValue.querySelector("#cloud-login-reload");
  const reloadWarning = reloadLogin && documentValue.createElement("p");
  if (reloadLogin) {
    // The previous login page already has the button, but no warning.
    reloadWarning.id = "cloud-reload-warning";
    reloadWarning.hidden = true;
    reloadWarning.textContent = "Сначала сохраните правки. При обновлении страницы несохранённые изменения в этой вкладке пропадут.";
    reloadLogin.before(reloadWarning);
    reloadLogin.setAttribute("aria-describedby", reloadWarning.id);
    reloadLogin.addEventListener("click", () => documentValue.defaultView.location.reload());
  }

  function showReload(visible) {
    if (!reloadLogin) return;
    reloadWarning.hidden = !visible;
    reloadLogin.hidden = !visible;
  }

  function setAccountMessage(value, tone = null) {
    showReload(Boolean(startupCompatibilityMessage) && value === startupCompatibilityMessage);
    setText(message, value);
    message.classList.toggle("error", tone === "error");
    message.classList.toggle("success", tone === "success");
  }

  async function activateAccountVault(user, passphrase = null, { cloudRecoveryProbe = false } = {}) {
    cancelPendingEnrollment();
    if (!user?.id || typeof vaultUI.repository?.forAccount !== "function") {
      throw new Error("account_vault_storage_unavailable");
    }
    const session = capturePersonalVaultSession(client);
    if (session.accountID !== String(user.id).toLowerCase()) throw new Error("authentication_required");
    const activation = pendingAccountVaultActivations.begin(session);
    let installed = false;
    try {
      const prepared = await prepareAccountScopedVault({
        accountID: user.id,
        accountRepository: vaultUI.repository.forAccount(user.id),
        legacyRepository: vaultUI.repository,
        passphrase,
        cloudRecoveryProbe,
        onController: activation.onController,
        requireCurrent: activation.requireCurrent,
      });
      activation.requireCurrent();
      if (vault !== prepared.vault) {
        vault.lock();
        hideConflicts();
      }
      vault = prepared.vault;
      vaultUI.useController(vault);
      installed = true;
      return prepared;
    } finally { await activation.finish(installed); }
  }

  async function unlockAndSyncPersonalVault(passphrase, targetVault = vault) {
    if (!targetVault || vault !== targetVault) throw new Error("authentication_required");
    const session = capturePersonalVaultSession(client);
    let result;
    try {
      result = await bootstrapPersonalVault({
        vault: targetVault,
        client,
        passphrase,
        synchronize: ({ recoveryPassphrase = null } = {}) => synchronizePersonalVault({ recoveryPassphrase, targetVault }),
      });
    } catch (error) {
      session.requireCurrent();
      if (vault !== targetVault) throw new Error("authentication_required");
      if (!["local_sync_recovery_required", "remote_history_unverified", "remote_same_revision_changed", "remote_vault_recovery_required",
        "remote_wrapped_key_changed", "vault_write_temporarily_unavailable"].includes(error?.message)) throw error;
      if (await targetVault.status() !== "unlocked") throw error;
      session.requireCurrent();
      if (vault !== targetVault) throw new Error("authentication_required");
      result = { status: "local_only", issue: error.message };
    }
    session.requireCurrent();
    if (vault !== targetVault) throw new Error("authentication_required");
    if (result.status === "enrollment_pending") {
      pendingEnrollment = { enrollment: result.enrollment, session, targetVault };
      vaultUI.mode("enrollment_pending");
      return { status: "enrollment_pending" };
    }
    vaultUI.mode("unlocked");
    vaultUI.render();
    if (result.status === "conflict") renderConflicts(result);
    return result;
  }

  async function synchronizePersonalVault({ recoveryPassphrase = null, targetVault = vault } = {}) {
    const session = capturePersonalVaultSession(client);
    const result = await synchronizeVault({ client, vault: targetVault, recoveryPassphrase });
    session.requireCurrent();
    return result;
  }

  function renderSynchronizedPersonalVault(result) {
    if (!Number.isSafeInteger(result.revision) || result.revision < 1) return;
    // Rendering checks that the current local Vault still has its decrypted document.
    vaultUI.render();
    vaultUI.mode("unlocked");
  }

  async function backgroundPersonalVaultSync() {
    const recipient = client.session()?.id;
    if (pendingEnrollment && !backgroundSyncing) {
      const pending = pendingEnrollment;
      const identity = client.publicationIdentity();
      backgroundSyncing = true;
      try {
        pending.session.requireCurrent();
        if (vault !== pending.targetVault) throw new Error("authentication_required");
        const result = await pending.enrollment.resume();
        pending.session.requireCurrent();
        if (pendingEnrollment !== pending || vault !== pending.targetVault) return;
        if (result.status === "enrollment_pending") return;
        renderSynchronizedPersonalVault(result);
        cancelPendingEnrollment();
        try { await pending.targetVault.rememberSession(recipient); } catch { /* Unlock remains available until reload. */ }
        pending.session.requireCurrent();
        if (vault !== pending.targetVault) return;
        publishSyncObservation(documentValue, { scope: "personal", type: "result", result, recipient });
        setVaultSynchronizationMessage(vaultMessage, { documentValue, revision: result.revision });
      } catch (error) {
        if (sessionRetiredByError(client, error, identity?.sessionEpoch)) {
          retireCurrentTeamSession(error, identity.sessionEpoch);
          return;
        }
        if (pendingEnrollment !== pending) return;
        if (isPublicationOfflineError(error)) return;
        cancelPendingEnrollment();
        try { pending.session.requireCurrent(); } catch { return; }
        vaultUI.mode("reauthentication_required", { allowReauthentication: true });
      } finally { backgroundSyncing = false; }
      return;
    }
    if (backgroundSyncing || activeConflicts || !recipient || await vault.status() !== "unlocked") return;
    let session;
    try { session = capturePersonalVaultSession(client); } catch { return; }
    const identity = client.publicationIdentity();
    const targetVault = vault;
    backgroundSyncing = true;
    publishSyncObservation(documentValue, { scope: "personal", type: "start", recipient });
    try {
      let result = await synchronizePersonalVault({ targetVault });
      if (result.status === "remote_changed") result = await synchronizePersonalVault({ targetVault });
      session.requireCurrent();
      if (vault !== targetVault) return;
      publishSyncObservation(documentValue, { scope: "personal", type: "result", result, recipient });
      if (result.status === "conflict") {
        renderConflicts(result);
        setText(vaultMessage, "Обнаружены несовпадающие изменения. Выберите версию каждого конфликта; до этого данные не отправляются.");
        return;
      }
      if (result.status === "remote_changed") {
        vaultUI.render();
      } else {
        hideConflicts();
        renderSynchronizedPersonalVault(result);
      }
      if (["uploaded_with_new_local_changes", "downloaded_with_new_local_changes"].includes(result.status)) {
        setText(vaultMessage, "Есть новые локальные изменения; синхронизация продолжится автоматически.");
      } else if (Number.isSafeInteger(result.revision)) {
        setVaultSynchronizationMessage(vaultMessage, { documentValue, revision: result.revision });
      }
    } catch (error) {
      const code = String(error?.message ?? "");
      if (sessionRetiredByError(client, error, identity?.sessionEpoch) && vault === targetVault) {
        retireCurrentTeamSession(error, identity.sessionEpoch);
        return;
      }
      try { session.requireCurrent(); } catch { return; }
      if (vault !== targetVault) return;
      publishSyncObservation(documentValue, { scope: "personal", type: "error", code, recipient });
      setText(vaultMessage, vaultStorageCompatibilityMessage(code) ?? personalVaultRecoveryMessage(code) ?? (personalVaultOwnershipError(code) ? personalVaultLegacyUnverifiedMessage()
        : code === "remote_wrapped_key_changed" ? personalVaultKeyMismatchMessage()
        : "Автосинхронизация временно недоступна; локальные данные сохранены, повторим автоматически."));
    } finally {
      backgroundSyncing = false;
    }
  }

  function canExchangePersonalVaultKey() {
    return vaultUI.state !== "ownership_unverified" && vaultUI.state !== "restoring";
  }

  async function requestUnlockedVaultFromOtherTab() {
    const user = client.session();
    if (!sessionChannel || !user || !canExchangePersonalVaultKey()
        || await vault.status() === "unlocked" || !canExchangePersonalVaultKey()) return;
    try {
      sessionChannel.postMessage({
        version: 1,
        type: "request",
        requester: sessionTabID,
        userID: user.id,
      });
    } catch {
      // Browser session remains signed in; manual account sign-in can still unlock the Vault.
    }
  }

  sessionChannel?.addEventListener("message", (event) => {
    const value = event?.data;
    const user = client.session();
    if (!value || value.version !== 1 || !user || value.userID !== user.id || !canExchangePersonalVaultKey()) return;
    const targetVault = vault;
    const sameHandoffContext = () => vault === targetVault && canExchangePersonalVaultKey();
    if (value.type === "request" && value.requester !== sessionTabID) {
      void (async () => {
        try {
          const session = capturePersonalVaultSession(client);
          if (!await targetVault.hasAccountOwnership(user.id) || !sameHandoffContext()) return;
          session.requireCurrent();
          sessionChannel.postMessage({
            version: 1,
            type: "key",
            requester: value.requester,
            responder: sessionTabID,
            userID: user.id,
            key: targetVault.sessionKey(),
          });
        } catch {
          // The tab is locked or the browser cannot clone CryptoKey values.
        }
      })();
      return;
    }
    if (value.type !== "key" || value.requester !== sessionTabID || value.responder === sessionTabID) return;
    void (async () => {
      try {
        const session = capturePersonalVaultSession(client);
        if (await targetVault.status() !== "locked" || !sameHandoffContext()) return;
        session.requireCurrent();
        await targetVault.unlockWithSessionKey(value.key);
        session.requireCurrent();
        if (!sameHandoffContext() || !await targetVault.hasAccountOwnership(user.id) || !sameHandoffContext()) {
          targetVault.lock();
          return;
        }
        session.requireCurrent();
        let remembered = false;
        try { remembered = await targetVault.rememberSession(user.id) === true; } catch {}
        session.requireCurrent();
        if (!sameHandoffContext()) { targetVault.lock(); return; }
        vaultUI.mode("unlocked");
        vaultUI.render();
        setText(vaultMessage, remembered
          ? "Personal Vault разблокирован активной вкладкой и синхронизируется автоматически."
          : "Personal Vault разблокирован активной вкладкой только для этой страницы; после перезагрузки может потребоваться восстановление доступа.");
        await backgroundPersonalVaultSync();
      } catch {
        // Only a key that decrypts this local encrypted snapshot is accepted.
      }
    })();
  });
  globalThis.addEventListener?.("pagehide", () => {
    if (pendingEnrollment) {
      cancelPendingEnrollment();
      vaultUI.mode("reauthentication_required", { allowReauthentication: true });
    }
    sessionChannel?.close();
  }, { once: true });

  const personalVaultTimer = globalThis.setInterval(
    () => { void backgroundPersonalVaultSync(); },
    15_000
  );
  personalVaultTimer?.unref?.();
  documentValue.addEventListener?.("visibilitychange", () => {
    if (!documentValue.hidden) void backgroundPersonalVaultSync();
  });
  globalThis.addEventListener?.("online", () => { void backgroundPersonalVaultSync(); });

  function setAuthMode(mode) {
    const registrationAvailable = metadata?.registrationEnabled === true || Boolean(initialTeamInvitationToken);
    const registrationSelected = mode === "registration";
    loginPanel.hidden = registrationSelected;
    registrationPanel.hidden = !registrationSelected;
    form.hidden = mode !== "login";
    registrationForm.hidden = !registrationSelected;
    recoveryFormAccount.hidden = mode !== "recovery";
    registrationSuccess.hidden = true;
    loginTab.setAttribute("aria-selected", String(!registrationSelected));
    registrationTab.setAttribute("aria-selected", String(registrationSelected));
    loginTab.tabIndex = registrationSelected ? -1 : 0;
    registrationTab.tabIndex = registrationSelected ? 0 : -1;
    for (const control of registrationForm.querySelectorAll("input, button")) {
      control.disabled = mode === "registration" && !registrationAvailable;
    }
    if (mode === "registration") {
      setAccountMessage(registrationAvailable
        ? initialTeamInvitationToken
          ? "Создайте аккаунт по приглашению. После подтверждения email войдите и снова откройте ссылку приглашения."
          : "Создайте пароль Selective Remote. Если потребуется подтверждение адреса, дальнейшие инструкции придут по электронной почте."
        : "Регистрация временно закрыта. Уже подтверждённые аккаунты могут войти.", registrationAvailable ? null : "error");
    } else if (mode === "recovery") {
      setAccountMessage("Мы отправим одноразовую ссылку для смены пароля, если аккаунт существует.");
    } else {
      setAccountMessage(startupCompatibilityMessage
        ?? "Сессия восстанавливается защищённой HttpOnly cookie; пароль в браузере не сохраняется.",
        startupCompatibilityMessage ? "error" : null);
    }
  }

  function hideConflicts() {
    activeConflicts = null;
    vaultUI.clearConflictUI();
    conflictApply.disabled = true;
  }

  function renderConflicts(result) {
    activeConflicts = { revision: result.revision, ids: result.conflicts.map((conflict) => conflict.id) };
    conflictForm.reset();
    conflictList.replaceChildren();
    conflictApply.disabled = true;
    result.conflicts.forEach((conflict, index) => {
      const fieldset = documentValue.createElement("fieldset");
      const legend = documentValue.createElement("legend");
      legend.textContent = `Конфликт ${index + 1}`;
      fieldset.append(legend);
      for (const [choice, prefix] of [["local", "Оставить локальную"], ["remote", "Принять Cloud-версию"]]) {
        const label = documentValue.createElement("label");
        const input = documentValue.createElement("input");
        input.type = "radio";
        input.name = `conflict-${index}`;
        input.value = choice;
        input.required = true;
        label.append(input, ` ${prefix}: ${localVaultConflictSideSummary(conflict[choice])}`);
        fieldset.append(label);
        appendVaultConflictDetails({ documentValue, parent: fieldset, choice, entity: conflict[choice] });
      }
      conflictList.append(fieldset);
    });
    vaultUI.setConflictMode(true);
    conflictPanel.hidden = false;
  }

  function updateConflictApplyState() {
    if (!activeConflicts) {
      conflictApply.disabled = true;
      return;
    }
    conflictApply.disabled = activeConflicts.ids.some((_id, index) => (
      !conflictForm.querySelector(`input[name="conflict-${index}"]:checked`)
    ));
  }

  let sessionPresentationEpoch = 0, presentedSessionGeneration = null, presentedAccountID = null;
  function showSession(user, personalResult = null) {
    const generation = client.sessionGeneration(), accountID = user?.id ?? null;
    if (pendingEnrollment && pendingEnrollment.session.accountID !== accountID) cancelPendingEnrollment();
    if (presentedSessionGeneration !== generation || presentedAccountID !== accountID) teamWorkspace?.deactivate();
    presentedSessionGeneration = generation;
    presentedAccountID = accountID;
    sessionPresentationEpoch += 1;
    tabs.hidden = Boolean(user);
    form.hidden = Boolean(user);
    registrationForm.hidden = true;
    recoveryFormAccount.hidden = true;
    registrationSuccess.hidden = true;
    signedIn.hidden = !user;
    syncButton.disabled = !user;
    setText(accountName, user ? `@${user.username}` : "");
    if (user && usernameForm) usernameForm.elements.username.value = user.username;
    onSessionChange(user);
    // Navigation resets the previous account's indicators in onSessionChange.
    // Publish only after that reset, including when the next sync is waiting for a conflict.
    if (!user || !personalResult || personalResult.status === "enrollment_pending") return;
    const observation = { scope: "personal", recipient: user.id };
    if (personalResult.status === "local_only") {
      publishSyncObservation(documentValue, { ...observation, type: "error", code: personalResult.issue });
    } else {
      const result = personalResult.status === "cloud_recovered"
        ? { status: "downloaded", revision: personalResult.revision } : personalResult;
      publishSyncObservation(documentValue, { ...observation, type: "result", result });
    }
  }

  function setSettingsMessage(element, value, tone = null) {
    setText(element, value);
    element.classList.toggle("error", tone === "error");
    element.classList.toggle("success", tone === "success");
  }

  loginTab.addEventListener("click", () => setAuthMode("login"));
  registrationTab.addEventListener("click", () => setAuthMode("registration"));
  tabs.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (event.target !== loginTab && event.target !== registrationTab) return;
    let nextTab;
    switch (event.key) {
    case "Home": nextTab = loginTab; break;
    case "End": nextTab = registrationTab; break;
    case "ArrowLeft":
    case "ArrowRight": nextTab = event.target === loginTab ? registrationTab : loginTab; break;
    default: return;
    }
    event.preventDefault();
    nextTab.click();
    nextTab.focus();
  });
  showRecovery.addEventListener("click", () => {
    setAuthMode("recovery");
    recoveryFormAccount.elements.email.focus();
  });
  function focusLoginForm() {
    setAuthMode("login");
    form.elements.email.focus();
  }
  hideRecovery.addEventListener("click", focusLoginForm);
  registrationDone.addEventListener("click", focusLoginForm);

  registrationForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (storageUnavailableCode) {
      setAccountMessage(vaultStorageCompatibilityMessage(storageUnavailableCode)
        ?? "Защищённое хранилище браузера недоступно. Проверьте настройки браузера и повторите попытку; сохранённые данные не изменены.", "error");
      return;
    }
    if (metadata?.registrationEnabled !== true && !initialTeamInvitationToken) {
      setAccountMessage("Регистрация временно закрыта. Обновите страницу после открытия регистрационного окна.", "error");
      return;
    }
    const button = registrationForm.querySelector('button[type="submit"]');
    const password = registrationForm.elements.password.value;
    if (password !== registrationForm.elements.confirmation.value) {
      setAccountMessage("Пароли не совпадают.", "error");
      return;
    }
    button.disabled = true;
    try {
      await registerWithDeviceConflictRetry({
        input: {
          displayName: registrationForm.elements.displayName.value,
          username: registrationForm.elements.username.value,
          email: registrationForm.elements.email.value,
          password,
          invitationToken: initialTeamInvitationToken,
        },
        accountDevices,
        ensureIdentity: (deviceID) => ensureTeamDeviceIdentity({ repository: teamDeviceRepository, deviceID }),
        register: (input) => client.register(input),
      });
      registrationForm.reset();
      registrationForm.hidden = true;
      registrationSuccess.hidden = false;
      setText(registrationSuccessMessage, registrationAcceptedMessage());
      setAccountMessage(registrationAcceptedMessage(), "success");
    } catch (error) {
      const code = String(error?.message ?? "");
      const messages = {
        vault_storage_upgrade_blocked: vaultStorageCompatibilityMessage(code),
        registration_disabled: "Регистрационное окно уже закрыто. Обновите страницу позже.",
        invalid_team_invitation: "Приглашение недействительно, уже использовано, отозвано или истекло.",
        rate_limited: "Слишком много попыток. Повторите позже.",
        smtp_not_configured: "Почтовый сервис временно не настроен.",
      };
      setAccountMessage(messages[code] ?? "Не удалось создать аккаунт. Проверьте поля и повторите попытку.", "error");
    } finally {
      registrationForm.elements.password.value = "";
      registrationForm.elements.confirmation.value = "";
      button.disabled = false;
    }
  });

  recoveryFormAccount.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = recoveryFormAccount.querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      await client.requestPasswordReset(recoveryFormAccount.elements.email.value);
      recoveryFormAccount.reset();
      setAccountMessage(passwordResetAcceptedMessage(), "success");
    } catch {
      setAccountMessage("Не удалось запросить восстановление. Повторите позже.", "error");
    } finally {
      button.disabled = false;
    }
  });

  let loginAttempt = 0, loginInputRevision = 0;
  form.elements.password?.addEventListener?.("input", () => { loginInputRevision += 1; });
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (storageUnavailableCode) {
      setAccountMessage(vaultStorageCompatibilityMessage(storageUnavailableCode)
        ?? "Защищённое хранилище браузера недоступно. Проверьте настройки браузера и повторите попытку; сохранённые данные не изменены.", "error");
      return;
    }
    const button = form.querySelector("button");
    const attempt = ++loginAttempt, inputRevision = loginInputRevision;
    if (startupCompatibilityMessage) {
      startupCompatibilityMessage = null;
      setAccountMessage("");
    }
    let operationGeneration = client.sessionGeneration(), authenticatedAccountID = null;
    const isCurrent = () => attempt === loginAttempt && client.sessionGeneration() === operationGeneration
      && (authenticatedAccountID === null || client.session()?.id === authenticatedAccountID);
    button.disabled = true;
    try {
      const password = form.elements.password.value;
      const email = form.elements.email.value;
      const { user, identity } = await loginWithDeviceConflictRetry({
        input: { email, password },
        accountDevices,
        ensureIdentity: (deviceID) => ensureTeamDeviceIdentity({ repository: teamDeviceRepository, deviceID }),
        login: (input) => {
          if (!isCurrent()) throw new Error("authentication_required");
          teamWorkspace?.deactivate();
          const pending = client.login(input);
          operationGeneration = client.sessionGeneration();
          return pending;
        },
      });
      authenticatedAccountID = user.id;
      if (!isCurrent()) return;
      let personalVaultReady = false;
      let personalVaultRemembered = false;
      let personalVaultError = null;
      let personalVaultOutcome = null;
      try {
        const outcome = await completeInteractivePersonalVaultLogin({
          user,
          password,
          client,
          activateAccountVault,
          unlockAndSyncPersonalVault,
          rememberSession: (accountID, targetVault) => (targetVault ?? vault).rememberSession(accountID),
        });
        if (!isCurrent()) return;
        personalVaultReady = true;
        personalVaultRemembered = outcome.remembered;
        personalVaultOutcome = outcome.result;
      } catch (error) {
        if (!isCurrent()) throw error;
        personalVaultError = String(error?.message ?? "");
        vaultUI.mode(personalVaultOwnershipError(personalVaultError) ? "ownership_unverified" : "error",
          { allowReauthentication: true });
      }
      if (identity) {
        try {
          await client.bootstrapDeviceKey({
            password,
            publicKey: identity.publicKey,
            idempotencyKey: `web:device:bootstrap:${globalThis.crypto.randomUUID()}`,
          });
          if (!isCurrent()) return;
        } catch (error) {
          if (!isCurrent()) throw error;
          // Existing accounts with an approved device must use device-to-device approval.
        }
      }
      if (!isCurrent()) return;
      if (loginInputRevision === inputRevision) form.elements.password.value = "";
      showSession(user, personalVaultOutcome);
      if (!identity) {
        setText(message, "Вход выполнен. Team-ключ недоступен в этом браузере; личный Vault продолжает работать.");
      } else {
        try {
          await teamWorkspace?.activate(identity);
          if (!isCurrent()) return;
          setText(message, "Вход выполнен. Сессия защищена HttpOnly cookie; пароль не сохранён.");
        } catch (error) {
          if (!isCurrent()) throw error;
          setText(message, "Вход выполнен. Team-раздел временно недоступен; личный Vault и сессия продолжают работать.");
        }
      }
      if (!isCurrent()) return;
      setText(
        vaultMessage,
        personalVaultOutcome?.status === "enrollment_pending" ? ""
        : personalVaultOutcome?.status === "local_only"
          ? vaultStorageCompatibilityMessage(personalVaultOutcome.issue) ?? personalVaultRecoveryMessage(personalVaultOutcome.issue) ?? personalVaultKeyMismatchMessage()
          : personalVaultOutcome?.status === "conflict"
            ? "Обнаружены несовпадающие изменения. Выберите версию каждого конфликта; до этого данные не отправляются."
        : !personalVaultReady
          ? vaultStorageCompatibilityMessage(personalVaultError) ?? personalVaultRecoveryMessage(personalVaultError) ?? (personalVaultOwnershipError(personalVaultError)
            ? personalVaultLegacyUnverifiedMessage()
            : personalVaultError === "remote_wrapped_key_changed"
              ? personalVaultKeyMismatchMessage()
            : "Personal Vault пока недоступен. Повторите вход или синхронизацию.")
          : personalVaultRemembered
            ? "Personal Vault открыт паролем аккаунта и синхронизируется автоматически."
            : "Personal Vault открыт только для этой страницы; сохранить ключ доверенного браузера не удалось. После перезагрузки потребуется восстановить доступ."
      );
    } catch (error) {
      if (attempt !== loginAttempt) return;
      const retiredCurrent = sessionRetiredByError(client, error, operationGeneration);
      if (client.sessionGeneration() !== operationGeneration && !retiredCurrent) return;
      if (retiredCurrent) {
        retireCurrentTeamSession(error, operationGeneration);
        return;
      }
      const code = String(error?.message ?? "");
      if (code === "cloud_upgrade_required" || error?.refreshLoginPage === true) {
        startupCompatibilityMessage = cloudCompatibilityMessage(code) ?? "Сервер отклонил вход. Обновите страницу и войдите снова.";
        if (loginInputRevision === inputRevision) form.elements.password.value = "";
      }
      const messages = {
        vault_storage_upgrade_blocked: vaultStorageCompatibilityMessage(code),
        invalid_credentials: "Неверная электронная почта или пароль.",
        email_not_verified: "Сначала подтвердите почту по ссылке из письма.",
        rate_limited: "Слишком много попыток входа. Повторите позже.",
        device_conflict: "Сохранённое устройство связано с другим аккаунтом. Войдите в отдельном профиле браузера; сохранённые ключи не изменены.",
        invalid_device: "Устройство отозвано или его ключ не совпадает. Войдите с доверенного устройства.",
      };
      setAccountMessage(startupCompatibilityMessage ?? messages[code] ?? "Не удалось войти. Проверьте соединение и повторите попытку.", "error");
    } finally {
      if (attempt === loginAttempt) button.disabled = false;
    }
  });

  let reauthenticationAttempt = 0, reauthenticationInputRevision = 0;
  vaultReauthenticateForm?.elements.password?.addEventListener?.("input", () => { reauthenticationInputRevision += 1; });
  vaultReauthenticateForm?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const currentUser = client.session();
    const button = vaultReauthenticateForm.querySelector('button[type="submit"]');
    const password = vaultReauthenticateForm.elements.password.value;
    if (!currentUser) return;
    const recoverCloudForAccount = vaultUI.state === "ownership_unverified" ? currentUser.id : null;
    const attempt = ++reauthenticationAttempt, inputRevision = reauthenticationInputRevision;
    let operationGeneration = client.sessionGeneration();
    button.disabled = true;
    vaultUI.mode("restoring");
    try {
      let identity = null;
      try {
        identity = await ensureTeamDeviceIdentity({ repository: teamDeviceRepository, deviceID: client.deviceID() });
      } catch {
        // Team keys are independent from Personal Vault reauthentication.
      }
      if (client.sessionGeneration() !== operationGeneration) return;
      teamWorkspace?.deactivate();
      const pendingLogin = client.login({
        email: currentUser.email,
        password,
        deviceID: client.deviceID(),
        publicKey: identity?.publicKey ?? null,
      });
      operationGeneration = client.sessionGeneration();
      const user = await pendingLogin;
      if (client.sessionGeneration() !== operationGeneration) return;
      const outcome = await completeInteractivePersonalVaultLogin({
        user,
        password,
        client,
        recoverCloudForAccount,
        activateAccountVault,
        unlockAndSyncPersonalVault,
        rememberSession: (accountID, targetVault) => (targetVault ?? vault).rememberSession(accountID),
      });
      if (client.sessionGeneration() !== operationGeneration) return;
      showSession(user, outcome.result);
      if (client.sessionGeneration() !== operationGeneration) return;
      if (identity) {
        try { await teamWorkspace?.activate(identity); } catch {}
      }
      if (client.sessionGeneration() !== operationGeneration) return;
      if (outcome.result?.status === "cloud_recovered") {
        vaultUI.mode("unlocked");
        vaultUI.render();
        setText(vaultMessage, outcome.remembered
          ? "Облачная копия Personal Vault открыта. Прежняя локальная копия сохранена."
          : "Облачная копия Personal Vault открыта для этой страницы. Прежняя локальная копия сохранена.");
        documentValue.querySelector("#local-vault-title")?.focus?.();
        return;
      }
      setText(vaultMessage, outcome.result?.status === "enrollment_pending" ? ""
        : outcome.result?.status === "local_only"
        ? vaultStorageCompatibilityMessage(outcome.result.issue) ?? personalVaultRecoveryMessage(outcome.result.issue) ?? personalVaultKeyMismatchMessage()
        : outcome.result?.status === "conflict"
          ? "Обнаружены несовпадающие изменения. Выберите версию каждого конфликта; до этого данные не отправляются."
          : outcome.remembered
            ? "Personal Vault открыт паролем аккаунта и синхронизируется автоматически."
            : "Personal Vault открыт только для этой страницы; сохранить ключ доверенного браузера не удалось. После перезагрузки потребуется восстановить доступ.");
    } catch (error) {
      const retiredCurrent = sessionRetiredByError(client, error, operationGeneration);
      if (client.sessionGeneration() !== operationGeneration && !retiredCurrent) return;
      if (retiredCurrent) {
        retireCurrentTeamSession(error, operationGeneration);
        return;
      }
      if (!client.session()) {
        vault.lock();
        showSession(null);
        setAccountMessage("Не удалось подтвердить вход. Войдите в Cloud повторно; Personal Vault не изменён.", "error");
        return;
      }
      const code = String(error?.message ?? "");
      const ownershipRecovery = recoverCloudForAccount !== null || personalVaultOwnershipError(code);
      vaultUI.mode(ownershipRecovery ? "ownership_unverified" : "error", { allowReauthentication: true });
      setText(vaultMessage, vaultStorageCompatibilityMessage(code) ?? personalVaultRecoveryMessage(code) ?? (personalVaultOwnershipError(code)
        ? personalVaultLegacyUnverifiedMessage()
        : code === "remote_wrapped_key_changed"
          ? personalVaultKeyMismatchMessage()
          : code === "invalid_credentials"
        ? "Пароль не подтверждён. Сессия остаётся активной; Personal Vault не изменён."
        : "Personal Vault не изменён. Повторите подтверждение пароля позже."));
      if (ownershipRecovery) vaultReauthenticateForm.elements.password.focus?.();
    } finally {
      if (reauthenticationAttempt === attempt) {
        if (reauthenticationInputRevision === inputRevision) vaultReauthenticateForm.elements.password.value = "";
        button.disabled = false;
      }
    }
  });

  logoutButton.addEventListener("click", async () => {
    logoutButton.disabled = true;
    cancelPendingEnrollment();
    const logoutVault = vault;
    let presentationEpoch;
    const isCurrent = () => client.session() === null && sessionPresentationEpoch === presentationEpoch;
    try {
      await completeBrowserSessionLogout({ client, vault: logoutVault, isCurrent, documentValue,
        cancelPendingActivations: () => pendingAccountVaultActivations.cancelCurrent(),
        clearView() {
          showSession(null);
          presentationEpoch = sessionPresentationEpoch;
          teamWorkspace?.deactivate();
          hideConflicts();
          vaultUI.mode("waiting");
        },
        restoreView: createBrowserLogoutRestoreView({ message, isCurrent, showReload }),
      });
    } catch { /* The local Vault is locked; restoreView reports remote failure. */ }
    finally { logoutButton.disabled = false; }
  });

  let usernameInputRevision = 0;
  usernameForm.addEventListener("input", async () => {
    const revision = ++usernameInputRevision;
    const generation = client.sessionGeneration();
    const accountID = client.session()?.id;
    const presentationEpoch = sessionPresentationEpoch;
    const isCurrent = () => Boolean(accountID) && client.session()?.id === accountID
      && client.sessionGeneration() === generation && sessionPresentationEpoch === presentationEpoch
      && usernameInputRevision === revision;
    if (!isCurrent()) return;
    const username = usernameForm.elements.username.value.trim().toLowerCase();
    if (username.length < 3) return setSettingsMessage(usernameAvailability, "Минимум 3 символа.");
    if (username === client.session()?.username.toLowerCase()) {
      return setSettingsMessage(usernameAvailability, `@${username} — ваш текущий username.`);
    }
    try {
      const result = await client.usernameAvailability(username);
      if (!isCurrent()) return;
      setSettingsMessage(usernameAvailability, result.available ? `@${result.username} свободен` : `@${result.username} уже занят`, result.available ? "success" : "error");
    } catch {
      if (!isCurrent()) return;
      setSettingsMessage(usernameAvailability, "Допустимы латинские буквы, цифры, точка, дефис и подчёркивание.", "error");
    }
  });

  usernameForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const accountID = client.session()?.id;
    if (!accountID) return;
    const generation = client.sessionGeneration();
    let presentationEpoch = sessionPresentationEpoch;
    const isCurrent = () => client.session()?.id === accountID && client.sessionGeneration() === generation
      && sessionPresentationEpoch === presentationEpoch;
    const inputRevision = usernameInputRevision;
    const requestedUsername = usernameForm.elements.username.value.trim().toLowerCase();
    if (requestedUsername === client.session()?.username.toLowerCase()) {
      setSettingsMessage(usernameMessage, "Username уже установлен для этого аккаунта.");
      usernameForm.elements.password.value = "";
      return;
    }
    const button = usernameForm.querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      await completeBrowserUsernameUpdate({ client, username: usernameForm.elements.username.value,
        password: usernameForm.elements.password.value, isCurrent,
        onSuccess(user) {
          showSession(user);
          presentationEpoch = sessionPresentationEpoch;
          setSettingsMessage(usernameMessage, `Username изменён на @${user.username}.`, "success");
        },
        onError(error) {
          const messages = { username_exists: "Этот username уже занят.", invalid_username: "Проверьте формат username.", invalid_credentials: "Текущий пароль неверен." };
          setSettingsMessage(usernameMessage, messages[String(error?.message ?? "")] ?? "Не удалось изменить username.", "error");
        } });
    } finally {
      if (isCurrent() && usernameInputRevision === inputRevision) usernameForm.elements.password.value = "";
      button.disabled = false;
    }
  });

  let passwordInputRevision = 0;
  passwordForm.addEventListener("input", () => { passwordInputRevision += 1; });
  passwordForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const accountID = client.session()?.id;
    if (!accountID) return;
    const generation = client.sessionGeneration(), presentationEpoch = sessionPresentationEpoch;
    const isCurrent = () => client.session()?.id === accountID && client.sessionGeneration() === generation
      && sessionPresentationEpoch === presentationEpoch;
    const inputRevision = passwordInputRevision;
    const button = passwordForm.querySelector('button[type="submit"]');
    if (passwordForm.elements.newPassword.value !== passwordForm.elements.confirmation.value) {
      return setSettingsMessage(passwordMessage, "Новые пароли не совпадают.", "error");
    }
    button.disabled = true;
    try {
      await completeBrowserPasswordUpdate({ client, currentPassword: passwordForm.elements.currentPassword.value,
        newPassword: passwordForm.elements.newPassword.value, isCurrent,
        onSuccess() {
          if (pendingEnrollment) {
            cancelPendingEnrollment();
            vaultUI.mode("reauthentication_required", { allowReauthentication: true });
          }
          if (passwordInputRevision === inputRevision) passwordForm.reset();
          setSettingsMessage(passwordMessage, "Пароль изменён. Остальные сессии завершены.", "success");
        },
        onError(error) {
          const messages = { invalid_password: "Новый пароль должен содержать не менее 12 символов.", invalid_credentials: "Текущий пароль неверен.", personal_vault_rewrap_required: "Смена пароля временно недоступна для сохранения доступа к личным данным. Пароль не изменён." };
          setSettingsMessage(passwordMessage, messages[String(error?.message ?? "")] ?? "Не удалось изменить пароль.", "error");
        } });
    } finally {
      if (isCurrent() && passwordInputRevision === inputRevision) {
        passwordForm.elements.currentPassword.value = "";
        passwordForm.elements.newPassword.value = "";
        passwordForm.elements.confirmation.value = "";
      }
      button.disabled = false;
    }
  });

  deleteAccountForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const currentUser = client.session();
    const email = deleteAccountForm.elements.email.value.trim().toLowerCase();
    const password = deleteAccountForm.elements.password.value;
    const button = deleteAccountForm.querySelector('button[type="submit"]');
    if (!currentUser || email !== currentUser.email.toLowerCase()) {
      setText(deleteAccountMessage, "Email должен точно совпадать с адресом текущего аккаунта.");
      return;
    }
    const targetVault = vault;
    const generation = client.sessionGeneration();
    let presentationEpoch = sessionPresentationEpoch;
    const isViewCurrent = () => vault === targetVault && sessionPresentationEpoch === presentationEpoch;
    const isBeforeCurrent = () => isViewCurrent() && client.sessionGeneration() === generation
      && client.session()?.id === currentUser.id;
    if (!await requestConfirmation({
      eyebrow: "НЕОБРАТИМОЕ ДЕЙСТВИЕ",
      title: "Удалить аккаунт?",
      message: `${currentUser.email} и Personal Vault будут удалены без возможности восстановления.`,
      confirmLabel: "Удалить аккаунт",
      danger: true,
    })) return;
    if (!isBeforeCurrent()) return;
    button.disabled = true;
    try {
      const result = await completeBrowserAccountDeletion({ client, vault: targetVault, email, password,
        isBeforeCurrent, isViewCurrent, cancelPendingActivations: () => pendingAccountVaultActivations.cancelCurrent(),
        clearView() {
          deleteAccountForm.reset();
          teamWorkspace?.deactivate();
          hideConflicts();
          vaultUI.mode("waiting");
          showSession(null);
          presentationEpoch = sessionPresentationEpoch;
          setAccountMessage("Аккаунт удалён. Все Cloud-сессии завершены.", "success");
        } });
      if (result.deleted && !result.sessionChanged && isViewCurrent()) {
        const warnings = [];
        if (result.vaultLocked === false) warnings.push("Не удалось заблокировать локальный Vault.");
        if (result.viewCleared === false) warnings.push("Не удалось обновить экран.");
        if (!result.localCleanupConfirmed) warnings.push("Не удалось подтвердить удаление локального ключа доверенного браузера.");
        if (warnings.length) setAccountMessage(`Аккаунт удалён. ${warnings.join(" ")}`, "error");
      }
    } catch (error) {
      if (!isBeforeCurrent()) return;
      const messages = {
        invalid_credentials: "Текущий пароль неверен.",
        account_email_mismatch: "Email не совпадает с адресом аккаунта.",
        account_owns_teams: "Сначала передайте владение активной Team или архивируйте её.",
      };
      setText(deleteAccountMessage, messages[String(error?.message ?? "")]
        ?? "Не удалось подтвердить удаление аккаунта. Проверьте состояние перед повтором.");
    } finally {
      if (isBeforeCurrent() || (client.session() === null && isViewCurrent())) deleteAccountForm.elements.password.value = "";
      button.disabled = false;
    }
  });

  syncButton.addEventListener("click", async () => {
    if (pendingEnrollment) {
      await backgroundPersonalVaultSync();
      return;
    }
    let session;
    try { session = capturePersonalVaultSession(client); } catch { return; }
    const identity = client.publicationIdentity();
    const targetVault = vault;
    syncButton.disabled = true;
    const recipient = client.session()?.id;
    publishSyncObservation(documentValue, { scope: "personal", type: "start", recipient });
    try {
      const result = await synchronizePersonalVault({ targetVault });
      session.requireCurrent();
      if (vault !== targetVault) return;
      publishSyncObservation(documentValue, { scope: "personal", type: "result", result, recipient });
      if (result.status === "conflict") {
        renderConflicts(result);
        setText(vaultMessage, "Обнаружены несовпадающие изменения. Выберите версию каждого конфликта; до этого данные не отправляются.");
        return;
      }
      const messages = {
        empty: "Сначала создайте локальный Vault.",
        uploaded: `Зашифрованная ревизия ${result.revision} загружена.`,
        uploaded_with_new_local_changes: `Ревизия ${result.revision} загружена; появились новые локальные изменения — синхронизируйте ещё раз.`,
        downloaded: `Зашифрованная ревизия ${result.revision} загружена и объединена локально.`,
        downloaded_with_new_local_changes: `Ревизия ${result.revision} получена; новые локальные изменения ожидают синхронизации.`,
        up_to_date: `Vault уже синхронизирован на ревизии ${result.revision}.`,
        remote_changed: `Удалённый Vault изменился до ревизии ${result.remoteRevision}. Повторите синхронизацию для безопасного merge.`,
      };
      renderSynchronizedPersonalVault(result);
      hideConflicts();
      const automaticSuffix = result.automaticallyResolved
        ? ` Автоматически разрешено конфликтов: ${result.automaticallyResolved}.`
        : "";
      const synchronizationMessage = `${messages[result.status] ?? "Синхронизация завершена."}${automaticSuffix}`;
      if (Number.isSafeInteger(result.revision)) {
        setVaultSynchronizationMessage(vaultMessage, { documentValue, message: synchronizationMessage, revision: result.revision });
      } else {
        setText(vaultMessage, synchronizationMessage);
      }
    } catch (error) {
      const code = String(error?.message ?? "");
      const retiredCurrent = sessionRetiredByError(client, error, identity?.sessionEpoch) && vault === targetVault;
      if (!retiredCurrent) {
        try { session.requireCurrent(); } catch { return; }
        if (vault !== targetVault) return;
      }
      publishSyncObservation(documentValue, { scope: "personal", type: "error", code, recipient });
      if (code === "local_vault_locked") setText(vaultMessage, "Сначала разблокируйте локальный Vault.");
      else if (code === "authentication_required") {
        if (retiredCurrent) {
          retireCurrentTeamSession(error, identity.sessionEpoch);
          setText(vaultMessage, "Сессия истекла. Войдите снова.");
        } else setText(vaultMessage, "Не удалось подтвердить сессию. Повторите синхронизацию позже.");
      } else if (code === "recovery_passphrase_required") {
        hideConflicts();
        vaultUI.mode("locked", { allowReauthentication: true });
        setText(vaultMessage, "Сессия активна, но ключ Personal Vault не восстановлен. Подтвердите пароль или откройте другую доверенную вкладку.");
      } else if (personalVaultRecoveryMessage(code)) {
        setText(vaultMessage, personalVaultRecoveryMessage(code));
      } else if (vaultStorageCompatibilityMessage(code)) {
        setText(vaultMessage, vaultStorageCompatibilityMessage(code));
      } else if (personalVaultOwnershipError(code)) {
        setText(vaultMessage, personalVaultLegacyUnverifiedMessage());
      } else if (code === "remote_wrapped_key_changed") {
        setText(vaultMessage, personalVaultKeyMismatchMessage());
      } else {
        setText(vaultMessage, "Локальные данные сохранены. Синхронизация продолжится автоматически.");
      }
    } finally {
      if (client.publicationIdentity()?.sessionEpoch === identity?.sessionEpoch || !client.session()) {
        syncButton.disabled = !client.session();
      }
    }
  });

  conflictForm.addEventListener("change", updateConflictApplyState);
  conflictForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!activeConflicts) return;
    let session;
    try { session = capturePersonalVaultSession(client); } catch { return; }
    const targetVault = vault, targetConflicts = activeConflicts;
    const sameSession = () => {
      try { session.requireCurrent(); } catch { return false; }
      return vault === targetVault;
    };
    const isCurrent = () => sameSession() && activeConflicts === targetConflicts;
    let cleared = false;
    conflictApply.disabled = true;
    try {
      const resolutions = targetConflicts.ids.map((id, index) => ({
        id,
        choice: conflictForm.querySelector(`input[name="conflict-${index}"]:checked`)?.value,
      }));
      if (!isCurrent()) return;
      const result = await targetVault.resolveConflicts({ revision: targetConflicts.revision, resolutions,
        requireCurrent: () => { if (!isCurrent()) throw new Error("authentication_required"); } });
      if (!isCurrent()) return;
      hideConflicts();
      cleared = true;
      vaultUI.render();
      setText(vaultMessage, `${result.conflictsResolved} конфликт(а) разрешено локально. Синхронизируйте ещё раз для условной загрузки.`);
    } catch {
      if (!isCurrent()) return;
      setText(vaultMessage, "Набор конфликтов устарел или выбран не полностью. Запустите синхронизацию ещё раз.");
      hideConflicts();
      cleared = true;
    } finally {
      if (sameSession() && (isCurrent() || (cleared && !activeConflicts))) syncButton.disabled = !client.session();
    }
  });

  setAuthMode("login");
  let startupSession = null, startupGeneration = null;
  try {
    if (storageUnavailableCode) throw new Error(storageUnavailableCode);
    const pendingRestore = client.restoreSession();
    startupGeneration = client.sessionGeneration();
    const restoredUser = await pendingRestore;
    if (client.sessionGeneration() !== startupGeneration || client.session()?.id !== restoredUser?.id) throw new Error("authentication_required");
    startupSession = capturePersonalVaultSession(client);
    showSession(restoredUser);
    const prepared = await activateAccountVault(restoredUser);
    startupSession.requireCurrent();
    let restoredVault = prepared.restored || await vault.status() === "unlocked";
    if (!restoredVault && !prepared.legacyOwnershipUnverified) restoredVault = await vault.restoreRememberedSession(restoredUser.id);
    startupSession.requireCurrent();
    if (prepared.legacyOwnershipUnverified) {
      vaultUI.mode("ownership_unverified", { allowReauthentication: true });
      setText(vaultMessage, personalVaultLegacyUnverifiedMessage());
    } else if (restoredVault) {
      vaultUI.mode("unlocked");
      vaultUI.render();
      setText(vaultMessage, "Personal Vault восстановлен на этом доверенном браузере. Синхронизируем изменения…");
      await backgroundPersonalVaultSync();
      startupSession.requireCurrent();
    } else {
      const remote = await client.getVault();
      startupSession.requireCurrent();
      const state = resolveRestoredPersonalVaultState({
        localStatus: await vault.status(),
        remoteRevision: remote.revision,
        restored: false,
      });
      startupSession.requireCurrent();
      vaultUI.mode(state, { allowReauthentication: true });
      setText(vaultMessage, state === "uninitialized"
        ? "Сессия активна. Подтвердите пароль, чтобы создать первый зашифрованный Personal Vault."
        : "Сессия активна, но ключ Personal Vault недоступен. Попробуйте подтвердить пароль или открыть другую вкладку, где Vault уже открыт. Сброс пароля не восстанавливает ключи.");
      if (state === "reauthentication_required") {
        publishSyncObservation(documentValue, { scope: "personal", type: "locked", recipient: restoredUser.id });
        await requestUnlockedVaultFromOtherTab();
      }
      startupSession.requireCurrent();
    }
    let identity = null;
    try {
      identity = await ensureTeamDeviceIdentity({ repository: teamDeviceRepository, deviceID: client.deviceID() });
      startupSession.requireCurrent();
      await teamWorkspace?.activate(identity);
    } catch {
      // A valid account session remains usable when this browser has no approved Team key.
    }
    startupSession.requireCurrent();
    setAccountMessage(identity
      ? "Сессия восстановлена. Team-раздел готов к работе."
      : "Сессия восстановлена. Для Team Vault может потребоваться одобрение устройства.", "success");
  } catch (error) {
    const retiredCurrent = sessionRetiredByError(client, error, startupGeneration);
    let stale = startupGeneration !== null && client.sessionGeneration() !== startupGeneration && !retiredCurrent;
    try { startupSession?.requireCurrent(); } catch { stale = true; }
    if (retiredCurrent && startupSession) {
      retireCurrentTeamSession(error, startupGeneration);
    } else if (stale) {
      // The newer session, or its own authentication-loss handler, owns the UI.
    } else if (client.session()) {
      vaultUI.mode("error", { allowReauthentication: true });
      setText(vaultMessage, vaultStorageCompatibilityMessage(String(error?.message ?? "")) ?? personalVaultRecoveryMessage(String(error?.message ?? ""))
        ?? "Сессия активна, но состояние Personal Vault не удалось проверить.");
    } else {
      showSession(null);
      const compatibilityMessage = cloudCompatibilityMessage(String(error?.message ?? ""));
      if (compatibilityMessage) {
        startupCompatibilityMessage = compatibilityMessage;
        setAccountMessage(compatibilityMessage, "error");
      }
    }
  }
  return {
    client,
    showAuth: setAuthMode,
    teamWorkspace,
    refreshVaultSynchronizationLocale: () => refreshVaultSynchronizationMessage(vaultMessage, {
      locale: activeInterfaceLocale(documentValue.documentElement?.lang),
    }),
  };
}

export function initializeHeroPreview({ documentValue = document } = {}) {
  const preview = documentValue.querySelector("#cloud-hero-preview");
  const overview = documentValue.querySelector("#hero-preview-overview");
  const stage = documentValue.querySelector("#hero-preview-stage");
  const back = documentValue.querySelector("[data-hero-preview-back]");
  if (!preview || !overview || !stage || !back) return null;

  const sceneOrder = ["hosts", "credentials", "snippets", "devices"];
  const sceneButtons = [...documentValue.querySelectorAll("[data-hero-preview-scene]")];
  const scopeButtons = [...documentValue.querySelectorAll("[data-hero-preview-scope]")];
  const scopeLabels = [...documentValue.querySelectorAll("[data-preview-scope-label]")];
  const scenePanels = [...documentValue.querySelectorAll("[data-preview-scene-panel]")];
  const sidebarItems = [...preview.querySelectorAll(".preview-sidebar span")];
  let activeScene = null;
  let activeScope = "personal";

  function selectScope(scope) {
    if (!["personal", "team"].includes(scope)) return;
    activeScope = scope;
    preview.dataset.scope = scope;
    for (const button of scopeButtons) {
      button.setAttribute("aria-pressed", String(button.dataset.heroPreviewScope === scope));
    }
    for (const label of scopeLabels) label.textContent = scope === "team" ? "Team Vault" : "Personal Vault";
  }

  function selectScene(scene) {
    if (!sceneOrder.includes(scene)) return;
    activeScene = scene;
    preview.dataset.scene = scene;
    preview.classList.add("preview-scene-active");
    overview.hidden = true;
    stage.hidden = false;
    for (const button of sceneButtons) {
      button.setAttribute("aria-selected", String(button.dataset.heroPreviewScene === scene));
    }
    for (const panel of scenePanels) panel.hidden = panel.dataset.previewScenePanel !== scene;
    sidebarItems.forEach((item, index) => item.classList.toggle("active", index === sceneOrder.indexOf(scene)));
  }

  function showOverview({ focus = false } = {}) {
    activeScene = null;
    delete preview.dataset.scene;
    preview.classList.remove("preview-scene-active");
    stage.hidden = true;
    overview.hidden = false;
    for (const button of sceneButtons) button.setAttribute("aria-selected", "false");
    for (const panel of scenePanels) panel.hidden = true;
    sidebarItems.forEach((item, index) => item.classList.toggle("active", index === 0));
    if (focus) documentValue.querySelector('[data-hero-preview-scene="hosts"]')?.focus();
  }

  for (const button of sceneButtons) {
    button.addEventListener("click", () => selectScene(button.dataset.heroPreviewScene));
  }
  for (const button of scopeButtons) {
    button.addEventListener("click", () => selectScope(button.dataset.heroPreviewScope));
  }
  back.addEventListener("click", () => showOverview({ focus: true }));

  for (const tablist of documentValue.querySelectorAll(".hero-preview-grid, .preview-scene-tabs")) {
    const buttons = [...tablist.querySelectorAll("[data-hero-preview-scene]")];
    tablist.addEventListener("keydown", (event) => {
      if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
      event.preventDefault();
      const currentIndex = Math.max(0, buttons.indexOf(documentValue.activeElement));
      const nextIndex = event.key === "Home" ? 0
        : event.key === "End" ? buttons.length - 1
          : (currentIndex + (event.key === "ArrowRight" ? 1 : -1) + buttons.length) % buttons.length;
      buttons[nextIndex]?.focus();
    });
  }

  selectScope(activeScope);
  return { scene: () => activeScene, scope: () => activeScope, selectScene, selectScope, showOverview };
}

export function initializePortalNavigation({
  documentValue = document,
  locationValue = location,
  historyValue = history,
  hasRestoredSession = false,
  deferredInvitationFragment = "",
  vaultUI = null,
  teamUI = null,
  refreshVaultSynchronizationLocale = () => {},
  showAuthMode = () => {},
} = {}) {
  const brand = documentValue.querySelector("#site-brand");
  const siteNav = documentValue.querySelector(".site-nav");
  const publicActions = documentValue.querySelector("#public-actions");
  const hero = documentValue.querySelector("#public-hero");
  const heroCopy = documentValue.querySelector("#public-hero-copy");
  const heroPreview = documentValue.querySelector("#cloud-hero-preview");
  const auth = documentValue.querySelector("#cloud-account");
  const authBack = documentValue.querySelector("#cloud-auth-back");
  const publicGrid = documentValue.querySelector("#public-grid");
  const publicAccess = documentValue.querySelector("#public-access");
  const workspace = documentValue.querySelector("#cloud-workspace");
  const workspaceTitle = documentValue.querySelector("#workspace-title");
  const workspacePanels = [...documentValue.querySelectorAll(".workspace-panel")];
  const vaultMenus = [...documentValue.querySelectorAll(".vault-utility-menu")];
  const workspaceButtons = [...documentValue.querySelectorAll("[data-workspace-target]")];
  const sidebarButtons = [...documentValue.querySelectorAll(".workspace-sidebar [data-workspace-target]")];
  const titles = {
    "workspace-overview": "Обзор",
    "local-vault": "Personal Vault",
    "team-vault": "Команды",
    "workspace-devices": "Устройства",
    "workspace-settings": "Настройки",
    "workspace-about": "О проекте",
  };
  const resourceTitles = {
    host: "Хосты",
    snippet: "Сниппеты",
    credential: "Учётные данные",
    forwarding: "Forwarding",
    sshKey: "SSH-ключи",
    all: "Personal Vault",
  };
  const teamTitles = {
    teams: "Команды", members: "Участники команд", vaults: "Папки команд",
    hosts: "Хосты команд", activity: "Журнал активности", access: "Доступ и общий доступ", management: "Управление командой",
  };
  const teamResourceTitles = {
    all: "Командный Vault",
    host: "Хосты команд", snippet: "Сниппеты команд",
    credential: "Учётные данные команд", forwarding: "Forwarding команд",
  };
  const workspaceRoutes = {
    "/app": ["workspace-overview", null, null, null],
    "/app/hosts": ["local-vault", "host", null, null],
    "/app/snippets": ["local-vault", "snippet", null, null],
    "/app/credentials": ["local-vault", "credential", null, null],
    "/app/forwarding": ["local-vault", "forwarding", null, null],
    "/app/personal-vault": ["local-vault", "all", null, null],
    "/app/teams": ["team-vault", null, "teams", null],
    "/app/team-members": ["team-vault", null, "members", null],
    "/app/team-folders": ["team-vault", null, "vaults", null],
    "/app/team-vault": ["team-vault", null, "hosts", "all"],
    "/app/team-hosts": ["team-vault", null, "hosts", "host"],
    "/app/team-snippets": ["team-vault", null, "hosts", "snippet"],
    "/app/team-credentials": ["team-vault", null, "hosts", "credential"],
    "/app/team-forwarding": ["team-vault", null, "hosts", "forwarding"],
    "/app/team-activity": ["team-vault", null, "activity", null],
    "/app/team-management": ["team-vault", null, "management", null],
    "/app/team-access": ["team-vault", null, "access", null],
    "/app/devices": ["workspace-devices", null, null, null],
    "/app/settings": ["workspace-settings", null, null, null],
    "/app/about": ["workspace-about", null, null, null],
  };
  let sessionActive = false;
  let requestedWorkspaceRoute = "/app";
  let activePersonalRecordFilter = "all";
  let activeTeamRecordFilter = "all";

  const workspaceHeader = documentValue.querySelector(".workspace-header");
  if (workspaceHeader) workspaceHeader.hidden = false;

  function setPath(path, replace = false, search = null) {
    if (locationValue.pathname === path && (search === null || locationValue.search === search)
      && (!deferredInvitationFragment || locationValue.hash === deferredInvitationFragment)) return;
    const method = replace ? "replaceState" : "pushState";
    historyValue[method]?.({}, "", `${path}${search ?? ""}${deferredInvitationFragment}`);
  }

  function locationLanguage() {
    return new URLSearchParams(locationValue.search).get("lang")?.toLowerCase();
  }

  function setAuthenticationPath(mode, replace = false) {
    const query = new URLSearchParams();
    if (mode === "registration") query.set("auth", "registration");
    const language = locationLanguage();
    if (language === "ru" || language === "en") query.set("lang", language);
    const search = query.toString();
    setPath("/login", replace, search ? `?${search}` : "");
  }

  function selectWorkspacePanel(target, recordFilter = null, teamView = null, teamRecordFilter = null) {
    for (const menu of vaultMenus) menu.open = false;
    const panelID = Object.hasOwn(titles, target) ? target : "workspace-overview";
    if (panelID === "local-vault" && recordFilter) activePersonalRecordFilter = recordFilter;
    if (panelID === "team-vault" && teamView === "hosts") activeTeamRecordFilter = teamRecordFilter || "all";
    if (panelID !== "local-vault") vaultUI?.closeEditor();
    for (const panel of workspacePanels) panel.hidden = panel.id !== panelID;
    for (const button of [...sidebarButtons, ...documentValue.querySelectorAll("[data-mobile-nav]")]) {
      const current = button.dataset.workspaceTarget === panelID;
      button.classList.toggle("active", current);
      if (current) button.setAttribute("aria-current", "page");
      else button.removeAttribute("aria-current");
    }
    if (workspaceCreate) workspaceCreate.hidden = panelID !== "workspace-overview";
    setText(workspaceTitle, panelID === "local-vault"
      ? resourceTitles[recordFilter || "all"]
      : panelID === "team-vault"
        ? teamView === "hosts" ? teamResourceTitles[activeTeamRecordFilter] : teamTitles[teamView || "teams"]
        : titles[panelID]);
    if (panelID === "local-vault") vaultUI?.setFilter(recordFilter || "all");
    if (panelID === "team-vault") teamUI?.setView(teamView || "teams", activeTeamRecordFilter);
  }

  function routeForWorkspace(target, recordFilter = null, teamView = null, teamRecordFilter = null) {
    const normalizedFilter = target === "local-vault" ? recordFilter || "all" : null;
    const normalizedTeamView = target === "team-vault" ? teamView || "teams" : null;
    const normalizedTeamFilter = target === "team-vault" && normalizedTeamView === "hosts"
      ? teamRecordFilter || "all"
      : null;
    return Object.entries(workspaceRoutes).find(([, value]) => value[0] === target
      && value[1] === normalizedFilter && value[2] === normalizedTeamView
      && value[3] === normalizedTeamFilter)?.[0] ?? "/app";
  }

  function selectWorkspaceRoute(pathname) {
    const [target, recordFilter, teamView, teamRecordFilter] = workspaceRoutes[pathname] ?? workspaceRoutes["/app"];
    selectWorkspacePanel(target, recordFilter, teamView, teamRecordFilter);
  }

  vaultUI?.setFilterChangeListener((recordFilter) => {
    selectWorkspacePanel("local-vault", recordFilter, null);
    requestedWorkspaceRoute = routeForWorkspace("local-vault", recordFilter, null);
    setPath(requestedWorkspaceRoute);
  });

  function showLanding({ replace = false } = {}) {
    vaultUI?.closeEditor();
    brand.hidden = false;
    if (siteNav) siteNav.hidden = false;
    publicActions.hidden = false;
    hero.hidden = false;
    hero.classList.remove("auth-active");
    heroCopy.hidden = false;
    heroPreview.hidden = false;
    auth.hidden = true;
    publicGrid.hidden = false;
    publicAccess.hidden = false;
    workspace.hidden = true;
    setPath("/", replace);
  }

  function showAuthentication(mode = "login", { replace = false } = {}) {
    vaultUI?.closeEditor();
    brand.hidden = false;
    if (siteNav) siteNav.hidden = true;
    publicActions.hidden = true;
    hero.hidden = false;
    hero.classList.add("auth-active");
    heroCopy.hidden = true;
    heroPreview.hidden = true;
    auth.hidden = false;
    publicGrid.hidden = true;
    publicAccess.hidden = true;
    workspace.hidden = true;
    showAuthMode(mode);
    setAuthenticationPath(mode, replace);
    documentValue.querySelector(mode === "registration" ? "#cloud-registration-name" : "#cloud-email")?.focus();
  }

  function showWorkspace({ replace = false } = {}) {
    brand.hidden = true;
    if (siteNav) siteNav.hidden = true;
    hero.hidden = true;
    publicGrid.hidden = true;
    publicAccess.hidden = true;
    workspace.hidden = false;
    const route = Object.hasOwn(workspaceRoutes, locationValue.pathname)
      ? locationValue.pathname
      : requestedWorkspaceRoute;
    requestedWorkspaceRoute = route;
    selectWorkspaceRoute(route);
    setPath(route, replace);
  }

  for (const button of documentValue.querySelectorAll("[data-open-auth]")) {
    button.addEventListener("click", () => showAuthentication(button.dataset.openAuth || "login"));
  }
  for (const [selector, mode] of [
    ["#cloud-login-tab", "login"], ["#cloud-register-tab", "registration"], ["#cloud-registration-done", "login"],
  ]) {
    documentValue.querySelector(selector)?.addEventListener("click", () => setAuthenticationPath(mode));
  }
  authBack.addEventListener("click", () => showLanding());
  for (const button of workspaceButtons) {
    button.addEventListener("click", () => {
      const target = button.dataset.workspaceTarget;
      const preserveRecordFilter = button.hasAttribute("data-preserve-record-filter");
      const scopeFilter = button.closest("#local-vault") ? activePersonalRecordFilter : activeTeamRecordFilter;
      const recordFilter = button.dataset.recordFilter || (preserveRecordFilter && target === "local-vault" ? scopeFilter : null);
      const teamView = button.dataset.teamView || null;
      const teamRecordFilter = button.dataset.teamRecordFilter || (preserveRecordFilter && target === "team-vault" ? scopeFilter : null);
      selectWorkspacePanel(target, recordFilter, teamView, teamRecordFilter);
      requestedWorkspaceRoute = routeForWorkspace(target, recordFilter, teamView, teamRecordFilter);
      setPath(requestedWorkspaceRoute);
      button.closest("dialog")?.close?.();
      if (!button.hasAttribute("data-preserve-scroll")) workspace.scrollIntoView?.({ block: "start" });
      if (mobileAccount?.contains(button)) documentValue.getElementById(target)?.querySelector(".vault-heading h2")?.focus();
      if (button.hasAttribute("data-focus-team-invitations")) documentValue.querySelector("#team-pending-invitations")?.focus?.();
    });
  }

  const commandDialog = documentValue.querySelector("#workspace-command-dialog");
  const commandSearch = documentValue.querySelector("#workspace-command-search");
  const commandResults = documentValue.querySelector("#workspace-command-results");
  const commandOpen = documentValue.querySelector("#workspace-command-open");
  const browser = documentValue.defaultView?.navigator;
  const platform = browser?.userAgentData?.platform || browser?.platform || "";
  const commandShortcut = /Mac|iPhone|iPad|iPod/i.test(platform) ? "⌘K" : "Ctrl+K";
  setText(commandOpen?.querySelector?.(".workspace-command-shortcut"), commandShortcut);
  const workspaceCreate = documentValue.querySelector("#workspace-create");
  const mobileAccount = documentValue.querySelector("#workspace-mobile-account");
  const mobileAccountOpen = documentValue.querySelector("#workspace-mobile-account-open");
  const syncState = documentValue.querySelector("#workspace-sync-state");
  const syncDetails = documentValue.querySelector("#workspace-sync-details");
  let syncPresentation = createSyncPresentationState();
  let notificationRecipient = null;
  const notificationCenter = createNotificationCenter({ documentValue, onRoute: (item) => {
    if (item.kind === "deviceApproval") {
      selectWorkspacePanel("workspace-devices");
      requestedWorkspaceRoute = "/app/devices";
    } else if (item.kind === "invitation") {
      selectWorkspacePanel("team-vault", null, "teams");
      requestedWorkspaceRoute = "/app/teams";
      documentValue.querySelector("#team-pending-invitations")?.scrollIntoView?.({ block: "center" });
    } else if (item.group === "sync:personal") {
      selectWorkspacePanel("local-vault", "all");
      requestedWorkspaceRoute = "/app/personal-vault";
    } else if (item.group?.startsWith("access:")) {
      selectWorkspacePanel("team-vault", null, "access");
      requestedWorkspaceRoute = "/app/team-access";
    } else if (item.group?.startsWith("sync:team:")) {
      const exactVaultAvailable = teamUI?.selectVaultForNotification?.(item.sourceID) === true;
      selectWorkspacePanel("team-vault", null, exactVaultAvailable ? "hosts" : "teams");
      requestedWorkspaceRoute = exactVaultAvailable ? "/app/team-vault" : "/app/teams";
    }
    setPath(requestedWorkspaceRoute);
  } });
  const interfaceLocale = () => activeInterfaceLocale(documentValue.documentElement?.lang);
  function renderCommands() {
    if (!commandResults) return;
    const query = String(commandSearch?.value ?? "").trim().toLocaleLowerCase();
    const locale = interfaceLocale();
    const entries = filterWorkspaceCommands(query, locale).map(({ label, target, recordFilter, teamView, route }) => ({
      label, detail: locale === "en" ? "Section" : "Раздел", matchesQuery: true, run: () => {
        selectWorkspacePanel(target, recordFilter, teamView, null);
        requestedWorkspaceRoute = route;
        setPath(requestedWorkspaceRoute); commandDialog?.close?.();
      },
    }));
    for (const card of documentValue.querySelectorAll(".workspace-panel:not([hidden]) .resource-card")) {
      const label = card.querySelector("h4")?.textContent?.trim();
      if (label) entries.push({ label, detail: "Запись текущего Vault", run: () => { commandDialog?.close?.(); card.click(); } });
    }
    commandResults.replaceChildren();
    for (const entry of entries.filter((value) => value.matchesQuery || !query || `${value.label} ${value.detail}`.toLocaleLowerCase().includes(query)).slice(0, 24)) {
      const button = documentValue.createElement("button");
      const label = documentValue.createElement("strong");
      const detail = documentValue.createElement("small");
      button.type = "button"; button.setAttribute("role", "option");
      label.textContent = entry.label; detail.textContent = entry.detail;
      button.append(label, detail); button.addEventListener("click", entry.run); commandResults.append(button);
    }
    if (!commandResults.children.length) {
      const empty = documentValue.createElement("p"); empty.textContent = locale === "en" ? "Nothing found." : "Ничего не найдено."; commandResults.append(empty);
    }
  }
  function dismissMenu(menu) {
    menu.open = false;
    menu.querySelector("summary")?.focus();
  }
  function openCommandPalette({ fromKeyboard = false } = {}) {
    // Let the dialog remember a visible return target before it moves focus.
    const menu = documentValue.activeElement?.closest?.("#cloud-workspace details[open]");
    if (menu) dismissMenu(menu);
    renderCommands();
    commandDialog?.showModal?.();
    const windowValue = documentValue.defaultView;
    const coarsePointer = windowValue?.matchMedia?.("(pointer: coarse)")?.matches === true;
    if (shouldFocusCommandPaletteSearch({
      fromKeyboard,
      coarsePointer,
      viewportWidth: Number(windowValue?.innerWidth ?? 0),
    })) commandSearch?.focus?.();
  }
  commandOpen?.addEventListener("click", () => openCommandPalette());
  commandSearch?.addEventListener("input", renderCommands);
  commandSearch?.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.defaultPrevented || event.isComposing) return;
    event.preventDefault();
    if (event.repeat || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    commandResults?.querySelector('button[role="option"]:enabled:not([hidden]):not([aria-disabled="true"])')?.click();
  });
  commandDialog?.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    const results = [...commandResults.querySelectorAll("button")];
    const index = results.indexOf(event.target);
    if (!results.length || (index < 0 && event.target !== commandSearch)) return;
    event.preventDefault();
    const target = event.key === "ArrowDown"
      ? results[index + 1] ?? results[0]
      : index < 0 ? results.at(-1) : results[index - 1] ?? commandSearch;
    target?.focus();
  });
  documentValue.addEventListener("keydown", (event) => {
    if (!sessionActive || !(event.metaKey || event.ctrlKey) || event.key.toLocaleLowerCase() !== "k") return;
    if (documentValue.querySelector("dialog[open]")) return;
    event.preventDefault();
    openCommandPalette({ fromKeyboard: true });
  });
  workspaceCreate?.addEventListener("click", () => {
    selectWorkspacePanel("local-vault", "all");
    requestedWorkspaceRoute = "/app/personal-vault";
    setPath(requestedWorkspaceRoute);
    const create = documentValue.querySelector("#local-record-create");
    if (!create || create.disabled || create.closest("[hidden]")) {
      const blockedHeading = documentValue.querySelector(
        "#local-vault-waiting:not([hidden]) #local-vault-state-title, #local-vault-conflicts:not([hidden]) #local-vault-conflicts-title",
      );
      (blockedHeading ?? documentValue.querySelector("#local-vault-title"))?.focus();
      return;
    }
    create.focus();
    create.click();
  });
  mobileAccountOpen?.addEventListener("click", () => {
    setText(documentValue.querySelector("#workspace-mobile-account-name"), documentValue.querySelector("#cloud-account-name")?.textContent ?? "");
    mobileAccountOpen.focus();
    mobileAccount?.showModal?.();
  });
  documentValue.querySelector("#workspace-mobile-logout")?.addEventListener("click", () => {
    mobileAccount?.close?.(); documentValue.querySelector("#cloud-logout")?.click();
  });
  function syncRetrySource(scope) {
    if (scope === "personal" && vaultUI?.state !== "unlocked") return null;
    const source = documentValue.querySelector(scope === "personal" ? "#cloud-vault-sync" : "#team-vault-sync");
    return source && !source.disabled && !source.hidden ? source : null;
  }
  function updateSyncState() {
    if (!syncState) return;
    const summary = summarizeSyncPresentationState(syncPresentation, {
      online: documentValue.defaultView?.navigator?.onLine !== false,
    });
    const labels = syncPresentationLabels(summary, interfaceLocale());
    syncState.dataset.state = summary.status;
    setText(syncState.querySelector("span"), labels.summary);
    setText(documentValue.querySelector("#workspace-sync-personal"), labels.personal);
    setText(documentValue.querySelector("#workspace-sync-team"), labels.team);
    setText(documentValue.querySelector("#workspace-sync-note"), labels.note);
    for (const scope of ["personal", "team"]) {
      const retry = documentValue.querySelector(`[data-sync-retry="${scope}"]`);
      if (retry) retry.disabled = summary[scope].status === "syncing" || !syncRetrySource(scope);
    }
  }
  documentValue.addEventListener(syncObservationEvent, (event) => {
    if (!matchesSyncRecipient(event.detail, notificationRecipient)) return;
    syncPresentation = reduceSyncPresentationState(syncPresentation, event.detail);
    updateSyncState();
    if (notificationRecipient) {
      const decision = syncNotificationDecision(syncPresentation[event.detail.scope], {
        scope: event.detail.scope, recipient: notificationRecipient,
        teamVaultID: event.detail.vaultID ?? null,
      });
      if (decision) notificationCenter.observe({ ...decision,
        recipient: notificationRecipient, at: new Date().toISOString() });
    }
  });
  documentValue.addEventListener(notificationSourceEvent, (event) => notificationCenter.observe(event.detail));
  syncDetails?.addEventListener("toggle", updateSyncState);
  const disclosures = [syncDetails, ...vaultMenus].filter(Boolean);
  for (const menu of disclosures) {
    menu.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && menu.open) dismissMenu(menu);
    });
  }
  const workspaceMenus = [...disclosures, documentValue.querySelector("#workspace-notification-details")].filter(Boolean);
  function closeOutsideMenus(event) {
    for (const menu of workspaceMenus) {
      if (menu.open && !menu.contains(event.target)) menu.open = false;
    }
  }
  // Notifications stop click propagation, so dismiss other menus during capture.
  documentValue.addEventListener("click", closeOutsideMenus, true);
  documentValue.addEventListener("focusin", closeOutsideMenus);
  for (const button of syncDetails?.querySelectorAll("[data-sync-route]") ?? []) {
    button.addEventListener("click", () => {
      const personal = button.dataset.syncRoute === "personal";
      selectWorkspacePanel(personal ? "local-vault" : "team-vault", personal ? "all" : null, personal ? null : "hosts");
      requestedWorkspaceRoute = personal ? "/app/personal-vault" : "/app/team-vault";
      setPath(requestedWorkspaceRoute);
      dismissMenu(syncDetails);
    });
  }
  for (const button of syncDetails?.querySelectorAll("[data-sync-retry]") ?? []) {
    button.addEventListener("click", () => {
      const source = syncRetrySource(button.dataset.syncRetry);
      dismissMenu(syncDetails);
      source?.click();
    });
  }
  documentValue.defaultView?.addEventListener("online", updateSyncState);
  documentValue.defaultView?.addEventListener("offline", updateSyncState);
  documentValue.addEventListener("selective-remote:locale-changed", () => {
    updateSyncState();
    notificationCenter.render();
    if (vaultUI?.state === "unlocked") vaultUI.render();
    teamUI?.renderLocaleSensitive?.();
    refreshVaultSynchronizationLocale();
    if (commandDialog?.open) renderCommands();
  });
  updateSyncState();

  const view = {
    sessionChanged(user, initialSync = createSyncPresentationState()) {
      if (user) {
        sessionActive = true;
        notificationRecipient = user.id;
        notificationCenter.sessionChanged(user);
        syncPresentation = initialSync;
        updateSyncState();
        showWorkspace();
      } else if (sessionActive) {
        sessionActive = false;
        notificationRecipient = null;
        notificationCenter.sessionChanged(null);
        syncPresentation = reduceSyncPresentationState(syncPresentation, { type: "signedOut" });
        updateSyncState();
        showAuthentication("login", { replace: true });
      }
    },
    showAuthentication,
    showLanding,
    showWorkspace,
    selectWorkspacePanel,
  };

  const initialPath = String(locationValue.pathname || "/");
  const requestedAuthMode = new URLSearchParams(locationValue.search).get("auth");
  const workspaceEntry = Object.hasOwn(workspaceRoutes, initialPath);
  if (requestedAuthMode === "login" || requestedAuthMode === "registration") {
    showAuthentication(requestedAuthMode, { replace: true });
  } else if (initialPath === "/login" || workspaceEntry) {
    if (workspaceEntry) requestedWorkspaceRoute = initialPath;
    if (!workspaceEntry || !hasRestoredSession) showAuthentication("login", { replace: false });
  } else {
    showLanding({ replace: initialPath !== "/" });
  }
  documentValue.defaultView?.addEventListener("popstate", () => {
    documentValue.defaultView.SelectiveRemoteI18n?.setLocale(locationLanguage());
    if (sessionActive && Object.hasOwn(workspaceRoutes, locationValue.pathname)) showWorkspace({ replace: true });
    else if (locationValue.pathname === "/login") {
      const mode = new URLSearchParams(locationValue.search).get("auth") === "registration" ? "registration" : "login";
      showAuthentication(mode, { replace: true });
    } else showLanding({ replace: true });
  });
  return view;
}

async function updateServiceStatus(documentValue, fetchValue) {
  const status = documentValue.querySelector("#service-status");
  const label = status.querySelector?.("span") ?? status;
  try {
    const response = await fetchValue("/v1/meta", {
      headers: { Accept: "application/json" },
      cache: "no-store",
    });
    if (!response.ok) throw new Error("unavailable");
    const meta = await response.json();
    label.textContent = "Online";
    status.title = `Cloud API v${meta.apiVersion} доступен`;
    status.classList.remove("error");
    status.classList.add("ok");
    return meta;
  } catch {
    label.textContent = "Offline";
    status.title = "Cloud недоступен";
    status.classList.remove("ok");
    status.classList.add("error");
    return null;
  }
}

const accountLinkUnavailableMessage = "Не удалось связаться с Cloud. Повторите попытку в этой вкладке.";

function showEmailVerification(documentValue, token, fetchValue) {
  const panel = documentValue.querySelector("#email-verification");
  const title = documentValue.querySelector("#verification-title");
  const message = documentValue.querySelector("#verification-message");
  const retry = documentValue.querySelector("#verification-retry");
  const home = documentValue.querySelector("#verification-home");
  panel.hidden = false;

  const showInvalid = () => {
    panel.classList.add("error");
    title.textContent = "Ссылка недействительна";
    message.textContent = "Она могла истечь или уже была использована. Запросите новое письмо позже.";
    retry.hidden = true;
    home.hidden = false;
  };
  if (!token) {
    showInvalid();
    return;
  }

  const verify = async () => {
    if (!token || retry.disabled) return;
    retry.disabled = true;
    panel.classList.remove("error");
    title.textContent = "Проверяем ссылку…";
    message.textContent = "Это займёт несколько секунд.";
    try {
      await submitEmailVerification(token, fetchValue);
      token = null;
      panel.classList.add("success");
      title.textContent = "Email подтверждён";
      message.textContent = "Теперь можно вернуться в Selective Remote и войти в аккаунт.";
      retry.hidden = true;
    } catch (error) {
      if (error.message === "invalid_verification_token") {
        token = null;
        showInvalid();
      } else {
        panel.classList.add("error");
        title.textContent = "Не удалось подтвердить адрес";
        message.textContent = accountLinkUnavailableMessage;
        retry.hidden = false;
      }
    } finally {
      retry.disabled = false;
      home.hidden = false;
      queueMicrotask(() => title.focus());
    }
  };
  retry.addEventListener("click", verify);
  void verify();
}

function showPasswordReset(documentValue, token, fetchValue) {
  const panel = documentValue.querySelector("#password-reset");
  const form = documentValue.querySelector("#password-reset-form");
  const title = documentValue.querySelector("#password-reset-title");
  const message = documentValue.querySelector("#password-reset-message");
  const password = documentValue.querySelector("#new-password");
  const confirmation = documentValue.querySelector("#confirm-password");
  const button = form.querySelector('button[type="submit"]');
  const home = documentValue.querySelector("#password-reset-home");
  panel.hidden = false;

  const finish = () => {
    token = null;
    form.reset();
    form.hidden = true;
    home.hidden = false;
  };
  const showInvalid = () => {
    finish();
    panel.classList.add("error");
    title.textContent = "Ссылка недействительна";
    message.textContent = "Она могла истечь или уже была использована.";
  };
  if (!token) {
    showInvalid();
    return;
  }

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!token || button.disabled) return;
    if (password.value !== confirmation.value) {
      message.textContent = "Пароли не совпадают.";
      return;
    }
    button.disabled = true;
    panel.classList.remove("error");
    try {
      await submitPasswordReset(token, password.value, fetchValue);
      finish();
      panel.classList.add("success");
      title.textContent = "Пароль изменён";
      message.textContent = "Все прежние сессии отозваны. Войдите с новым паролем. Ключи существующего Personal Vault не изменены и не восстановлены.";
    } catch (error) {
      if (error.message === "invalid_password_reset_token") {
        showInvalid();
      } else {
        panel.classList.add("error");
        message.textContent = error.message === "invalid_password"
          ? "Новый пароль должен содержать не менее 12 символов."
          : accountLinkUnavailableMessage;
      }
    } finally {
      button.disabled = false;
      if (form.hidden) queueMicrotask(() => title.focus());
      else if (documentValue.activeElement === documentValue.body) button.focus();
    }
  });
}

export async function initializePortal({
  documentValue = document,
  locationValue = location,
  historyValue = history,
  fetchValue = fetch,
} = {}) {
  initializeHeroPreview({ documentValue });
  const verification = consumeVerificationFragment(locationValue, historyValue);
  const passwordReset = consumePasswordResetFragment(locationValue, historyValue);
  if (verification.present || passwordReset.present) {
    documentValue.documentElement.dataset.accountActionOnly = "true";
    if (verification.present) showEmailVerification(documentValue, verification.token, fetchValue);
    else showPasswordReset(documentValue, passwordReset.token, fetchValue);
    return;
  }
  let storageError = null;
  const deferredInvitationFragment = String(locationValue.hash ?? "").startsWith(teamInvitationPrefix)
    ? locationValue.hash : "";
  try {
    const confirmStorageUpgrade = createConfirmationRequester({ documentValue });
    const stopWaiting = documentValue.querySelector("#vault-storage-wait-cancel");
    await prepareVaultStorageForPortal({
      requestApproval: () => {
        if (stopWaiting) { stopWaiting.hidden = true; stopWaiting.onclick = null; }
        return confirmStorageUpgrade({
        eyebrow: "БЕЗОПАСНЫЙ ЗАПУСК",
        title: "Проверьте другие вкладки",
        message: "Если в других вкладках открыт Selective Remote Cloud, сохраните или скопируйте незавершённые изменения и закройте эти вкладки. После продолжения старая версия вкладки не сможет сохранять. Сохранённые зашифрованные данные останутся.",
        confirmLabel: "Продолжить",
      }); },
      onBlocked: () => {
        setText(documentValue.querySelector("#app-boot-screen .app-boot-card div span"),
          "Другая вкладка удерживает хранилище. Если сохранить изменения не удаётся, скопируйте незавершённые поля и закройте другие вкладки Cloud. Ожидаем закрытия хранилища…");
        if (!stopWaiting) return;
        stopWaiting.hidden = false;
        return new Promise(resolve => { stopWaiting.onclick = resolve; });
      },
    });
  } catch (error) {
    storageError = error?.message === "vault_storage_upgrade_cancelled"
      ? "vault_storage_upgrade_confirmation_required"
      : error?.message === "vault_storage_probe_waiting" ? error.message : "local_vault_storage_unavailable";
    deferVaultStorageForPortal({ documentValue, locationValue, historyValue, invitationFragment: deferredInvitationFragment,
      unavailable: !["vault_storage_upgrade_cancelled", "vault_storage_probe_waiting"].includes(error?.message) });
  }
  const teamInvitation = storageError ? { present: false, token: null }
    : consumeTeamInvitationFragment(locationValue, historyValue);
  const metadata = await updateServiceStatus(documentValue, fetchValue);
  const vaultUI = await initializeLocalVault({ documentValue,
    ...(storageError ? { repository: unavailableVaultRepository(storageError) } : {}) });
  if (!vaultUI) return;
  let navigation = null;
  // Restoring a trusted Vault can finish before the workspace subscribes.
  // Retain only the display state for this session, never the Vault payload.
  let startupRecipient = null;
  let startupSync = createSyncPresentationState();
  const observeStartup = ({ detail }) => {
    if (!startupRecipient || !matchesSyncRecipient(detail, startupRecipient)) return;
    startupSync = reduceSyncPresentationState(startupSync, detail);
  };
  documentValue.addEventListener(syncObservationEvent, observeStartup);
  const account = await initializeCloudAccount({
    documentValue,
    vaultUI,
    fetchValue,
    metadata,
    initialTeamInvitationToken: teamInvitation.token,
    storageUnavailableCode: storageError,
    onSessionChange(user) {
      if (navigation) return navigation.sessionChanged(user);
      startupRecipient = user?.id ?? null;
      startupSync = createSyncPresentationState();
    },
  }).finally(() => documentValue.removeEventListener(syncObservationEvent, observeStartup));
  const restoredSession = account?.client.session();
  navigation = initializePortalNavigation({
    documentValue,
    locationValue,
    historyValue,
    hasRestoredSession: Boolean(restoredSession),
    deferredInvitationFragment: storageError ? deferredInvitationFragment : "",
    vaultUI,
    teamUI: account?.teamWorkspace,
    refreshVaultSynchronizationLocale: account?.refreshVaultSynchronizationLocale,
    showAuthMode: account?.showAuth,
  });
  navigation?.sessionChanged(restoredSession, startupRecipient === restoredSession?.id ? startupSync : undefined);
  startupRecipient = null;
  startupSync = null;
  if (restoredSession) {
    await account.teamWorkspace?.refreshNotificationSources?.();
  }
  if (teamInvitation.present) {
    navigation?.showAuthentication("login", { replace: true });
    const accountMessage = documentValue.querySelector("#cloud-account-message");
    if (accountMessage) accountMessage.textContent = teamInvitation.token
      ? "Войдите в аккаунт, затем примите одноразовое Team-приглашение в разделе «Команды»."
      : "Одноразовая ссылка приглашения недействительна.";
  }
}

export function appearancePreference(cookieValue = "") {
  const match = String(cookieValue).match(/(?:^|;\s*)sr_theme=(graphite|emerald|light)(?:;|$)/u);
  return match?.[1] ?? "graphite";
}

export function shouldFocusCommandPaletteSearch({ fromKeyboard = false, coarsePointer = false, viewportWidth = 0 } = {}) {
  const compactViewport = Number(viewportWidth) > 0 && Number(viewportWidth) <= 880;
  return fromKeyboard || (!coarsePointer && !compactViewport);
}

export function initializeAppearance({ documentValue = document } = {}) {
  const allowed = new Set(["graphite", "emerald", "light"]);
  let selected = appearancePreference(documentValue.cookie);
  const controls = [...documentValue.querySelectorAll("[data-theme-select]")];
  const apply = (theme) => {
    selected = allowed.has(theme) ? theme : "graphite";
    documentValue.documentElement.dataset.theme = selected;
    for (const control of controls) control.value = selected;
    const secure = documentValue.defaultView?.location?.protocol === "https:" ? "; Secure" : "";
    documentValue.cookie = `sr_theme=${selected}; Max-Age=31536000; Path=/; SameSite=Lax${secure}`;
  };
  for (const control of controls) control.addEventListener("change", () => apply(control.value));
  apply(selected);
  return { theme: () => selected, apply };
}

export function finishPortalBootstrap({ documentValue = document } = {}) {
  documentValue.documentElement.classList.remove("app-booting");
  const bootScreen = documentValue.querySelector("#app-boot-screen");
  if (bootScreen) bootScreen.hidden = true;
}

if (typeof document !== "undefined") {
  try {
    initializeAppearance();
    initializeModernSelects();
    await initializePortal();
  } finally {
    finishPortalBootstrap();
  }
}
