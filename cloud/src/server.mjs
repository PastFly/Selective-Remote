import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { loadConfig } from "./config.mjs";
import { createVerificationMailer } from "./mailer.mjs";
import { PostgresStore } from "./postgres-store.mjs";
import { AuthRateLimiter } from "./rate-limiter.mjs";
import { clientIPAddress, secretsMatch } from "./request-security.mjs";
import { isUUID, normalizeEmail } from "./security.mjs";
import { CloudService, publicDisplayName } from "./service.mjs";
import { DeviceTrustStore } from "./device-trust-store.mjs";
import { DeviceTrustService } from "./device-trust-service.mjs";
import { publicOperationError } from "./service-error.mjs";
import {wholePublicationRoute,runWholePublicationRoute} from './whole-publication-http.mjs';
import { createConfiguredMigrationFence } from './configured-migration-fence.mjs';
import { createDeploymentGuard, currentCapabilities, supportsTeamAuthorizationRuntime, verifyDeploymentCompatibility } from './deployment-compatibility.mjs';
import { browserSessionBinding } from './browser-session-binding.mjs';
import { isolatedTeamAcceptance, isolatedTeamWindowOpen, isolatedTeamRouteAllowed, verifyIsolatedTeamAccounts } from './isolated-team-acceptance.mjs';
import { v1TeamRouteAllowed } from './v1-team-routes.mjs';
import { v1WriteFenceHeader, v1WriteFenceValue, v1WriteRequiresFence, v1WriteFenceAccepted, unwrapV1Write,
  personalVaultPilotHeader, personalVaultPilotValue, currentPersonalWritePilot, currentProductionPersonalAdmission } from './v1-write-fence.mjs';

const config = loadConfig();
const teamAcceptance = isolatedTeamAcceptance(config, process.argv.slice(2), process.env);
const configuredFence = createConfiguredMigrationFence(config.deployment);
const deploymentFence = configuredFence.fence;
const retainTeamAuthorization = Boolean(deploymentFence?.anchor)
  && supportsTeamAuthorizationRuntime(config, currentCapabilities)
  && (await deploymentFence.snapshot()).v1TeamAuthorization?.protocol === currentCapabilities.v1TeamAuthorizationProtocol;
const store = new PostgresStore(config.databaseURL, null, { v1Fence: deploymentFence, retainTeamAuthorization });
const mailer = config.smtp ? createVerificationMailer(config) : null;
const runtimeConfig = deploymentFence ? Object.freeze({ ...config,
  publication: Object.freeze({ ...config.publication, fence: deploymentFence }),
  wholePublication: Object.freeze({ ...config.wholePublication, fence: deploymentFence }),
}) : config;
const service = new CloudService(store, runtimeConfig, mailer);
const checkDeployment = deploymentFence
  ? createDeploymentGuard(() => verifyDeploymentCompatibility({ query: (text, values) => store.pool.query(text, values),
    fence: deploymentFence, candidate: currentCapabilities, teamAuthorizationEnabled: retainTeamAuthorization,
    productionTeamEnabled: config.productionTeamEnabled }))
  : async () => { throw Error('deployment_fence_required'); };
const deviceTrust = new DeviceTrustService(new DeviceTrustStore(store.pool, { v1Fence: deploymentFence, retainTeamAuthorization }),
  (session, password) => service.requirePasswordReauthentication(session, password));
const authRateLimiter = new AuthRateLimiter(store, config);
const publicDirectory = fileURLToPath(new URL("../public/", import.meta.url));
const maxBodyBytes = 34 * 1024 * 1024;
const maxTeamBodyBytes = 16 * 1024;
const maxInvitationWrapperBodyBytes = 1024 * 1024;
const browserSessionCookie = "sr_session";
const v1WriteStopReason = "vault_write_temporarily_unavailable";

const server = createServer(async (request, response) => {
  const requestID = crypto.randomUUID();
  response.setHeader("X-Request-ID", requestID);
  response.setHeader("Cache-Control", "no-store");
  response.setHeader("X-Content-Type-Options", "nosniff");
  response.setHeader("Referrer-Policy", "no-referrer");
  try {
    await route(request, response);
  } catch (error) {
    const errorCode = /^[A-Za-z0-9_-]{1,40}$/.test(String(error?.code ?? "")) ? error.code : undefined;
    console.error(JSON.stringify({ level: "error", requestID, message: "Unhandled request error", errorCode }));
    sendError(response, 500, "internal_error");
  }
});

async function route(request, response) {
  const url = new URL(request.url, config.publicOrigin);
  const method = request.method ?? "GET";
  if (method === "GET" && url.pathname === "/healthz") return sendJSON(response, 200, { status: "ok" });
  let deploymentEvidence;
  try { deploymentEvidence = await checkDeployment(); }
  catch { return sendError(response, 503, "publication_guard_unavailable"); }
  const pilot = currentPersonalWritePilot(config, deploymentEvidence, currentCapabilities);
  const admission = currentProductionPersonalAdmission(config, deploymentEvidence, currentCapabilities);
  if (method === "GET" && url.pathname === "/readyz") {
    await store.ready();
    return sendJSON(response, 200, { status: "ready" });
  }
  if (method === "GET" && url.pathname === "/v1/meta") {
    if (deploymentEvidence?.writerFloor === 1) response.setHeader(v1WriteFenceHeader, v1WriteFenceValue);
    // Released native clients query public metadata without credentials. The
    // actual write always checks the authenticated account and the Vault ACL.
    if (!deploymentEvidence.productionTeamEnabled && !isolatedTeamWindowOpen(teamAcceptance, deploymentEvidence))
      response.setHeader("X-Selective-V1-Write-Status", v1WriteStopReason);
    // The existing header tells Personal clients to check authenticated write availability.
    if (pilot || admission || config.productionPersonalWritesEnabled) {
      response.setHeader(personalVaultPilotHeader, personalVaultPilotValue);
    }
    return sendJSON(response, 200, { apiVersion: 1, vaultSchemaVersion: 1, registrationEnabled: config.allowRegistration });
  }
  if (method === "GET" && url.pathname === "/v1/auth/username-availability") {
    return handleOperation(response, async () => {
      await authRateLimiter.require(
        "username_availability_ip",
        clientIPAddress(request, config.proxySharedSecret),
      );
      return service.usernameAvailability(null, { username: url.searchParams.get("username") });
    });
  }
  if (method === "POST" && url.pathname === "/v1/auth/register") {
    return handleAuthOperation(request, response, "register_ip", "register_email", service.register.bind(service), 201);
  }
  if (method === "POST" && ["/v1/auth/login", "/v1/auth/browser/login"].includes(url.pathname)) {
    const browser = url.pathname === "/v1/auth/browser/login";
    if (browser) {
      const site = request.headers["sec-fetch-site"];
      if (!hasTrustedOrigin(request) || (site !== undefined && site !== "same-origin")) {
        return sendError(response, 403, "invalid_origin");
      }
      if (request.headers.authorization !== undefined) {
        return sendError(response, 400, "invalid_browser_authentication");
      }
    } else if (isBrowserRequest(request)) {
      // Cached browser code must fail before issuing a session.
      return sendError(response, 426, "cloud_upgrade_required");
    }
    return handleAuthOperation(request, response, "login_ip", "login_email", async input => {
      const result = await service.login(input);
      const authenticated = await service.authenticate(result.token);
      if (!authenticated || authenticated.user_id !== result.user?.id || authenticated.device_id !== result.deviceID) {
        throw Error("login_session_invalid");
      }
      response.setHeader("X-Selective-Session-Binding", authenticated.session_id);
      setBrowserSessionCookie(response, result.token, browser);
      return browser ? { user: result.user, deviceID: result.deviceID } : result;
    });
  }
  if (method === "POST" && url.pathname === "/v1/auth/verify-email") {
    return handleAuthOperation(request, response, "verify_email_ip", null, service.verifyEmail.bind(service));
  }
  if (method === "POST" && url.pathname === "/v1/auth/resend-verification") {
    return handleAuthOperation(
      request,
      response,
      "resend_verification_ip",
      "resend_verification_email",
      service.resendEmailVerification.bind(service),
      202,
    );
  }
  if (method === "POST" && url.pathname === "/v1/auth/request-password-reset") {
    return handleAuthOperation(
      request,
      response,
      "request_password_reset_ip",
      "request_password_reset_email",
      service.requestPasswordReset.bind(service),
      202,
    );
  }
  if (method === "POST" && url.pathname === "/v1/auth/reset-password") {
    return handleAuthOperation(request, response, "reset_password_ip", null, service.resetPassword.bind(service));
  }

  if (url.pathname.startsWith("/v1/")) {
    const bearer = bearerToken(request);
    if (bearer !== null && isBrowserRequest(request)) {
      // Before its first reload, web 213 sends the session in both headers
      // instead of a binding ID. Allow only revocation of the same cookie.
      const cookie = cookieToken(request);
      const site = request.headers["sec-fetch-site"];
      if (method !== "POST" || url.pathname !== "/v1/auth/logout" || !hasTrustedOrigin(request)
        || (site !== undefined && site !== "same-origin")
        || request.headers["x-selective-session-binding"] !== undefined
        || !cookie || !secretsMatch(bearer, cookie)) {
        return sendError(response, 426, "cloud_upgrade_required");
      }
      const session = await service.authenticate(cookie);
      if (!session) return sendError(response, 401, "unauthorized");
      return logout(response, session);
    }
    const cookie = bearer ? null : cookieToken(request);
    if (cookie && !["GET", "HEAD"].includes(method) && !hasTrustedOrigin(request)) {
      return sendError(response, 403, "invalid_origin");
    }
    const session = await service.authenticate(bearer ?? cookie);
    if (!session) {
      // A delayed response must not clear a cookie installed by another tab.
      // Invalid and revoked sessions are rejected server-side.
      return sendError(response, 401, "unauthorized");
    }
    const browserBinding = browserSessionBinding({ sessionID: session.session_id, bearer, cookie, method,
      path: url.pathname, supplied: request.headers["x-selective-session-binding"] });
    if (!browserBinding.allowed) return sendError(response, 409, "browser_session_changed");
    if (v1WriteRequiresFence(method, url.pathname) && !v1WriteFenceAccepted(request.headers, url.pathname)) {
      return sendError(response, 426, "vault_client_upgrade_required");
    }
    if (v1WriteRequiresFence(method, url.pathname) && deploymentEvidence?.writerFloor !== 1) {
      return sendError(response, 503, "vault_write_fence_unavailable");
    }
    const personalWriteAccess = admission ? { admissionID: admission.admissionID }
      : pilot?.ownerID === session.user_id ? { pilotID: pilot.pilotID, pilotType: pilot.type } : null;
    const teamRouteAllowed = (deploymentEvidence.productionTeamEnabled === true && v1TeamRouteAllowed(method, url.pathname, true))
      || isolatedTeamRouteAllowed(teamAcceptance, deploymentEvidence, session.user_id, method, url.pathname);
    if (v1WriteRequiresFence(method, url.pathname)
      && !(url.pathname === "/v1/vault" ? personalWriteAccess : teamRouteAllowed)) {
      return sendError(response, 503, v1WriteStopReason);
    }
    // Deny unpublished surfaces before dispatch, even for a valid session.
    if (!teamRouteAllowed && (/^\/v1\/(?:teams|team-invitations)(?:\/|$)/i.test(url.pathname)
      || (!['GET','HEAD'].includes(method) && /^\/v1\/(?:devices|device-trust)(?:\/|$)/i.test(url.pathname)))) {
      return sendError(response, 503, "team_security_temporarily_unavailable");
    }
    if (method === "GET" && url.pathname === "/v1/me") {
      response.setHeader("X-Selective-Session-Binding", browserBinding.binding);
    }
    const wholeRoute=wholePublicationRoute(url.pathname,method);
    if(wholeRoute)return handleOperation(response,()=>runWholePublicationRoute(request,url,session,service,wholeRoute));
    const publicationRoute=url.pathname.match(/^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/publication\/(header|publisher|directory|inspection|resources\/([^/]+)\/parts\/([^/]+))$/u);
    if(publicationRoute&&method==="GET")return handleOperation(response,async()=>{
      if(request.headers['x-vault-schema-version']!=='2'||request.headers['x-vault-capability']!=='resource_acl_v2'||request.headers['x-publication-version']!=='1')throw Error('vault_upgrade_required');
      const operation=publicationRoute[3].startsWith("resources/")?"part":publicationRoute[3];
      const permitted=new Set(operation==="header"?[]:["generationID","headerHash",...(operation==="directory"?["cursor","limit"]:operation==="inspection"?["inspection","resourceID","subjectUserID","subjectDeviceID","principalKind","principalID","cursor","limit"]:[])]);
      const input={};
      for(const [key,value]of url.searchParams){if(!permitted.has(key)||Object.hasOwn(input,key))throw Error("invalid_access_request");input[key]=value;}
      if(input.limit!==undefined){if(!/^[1-9][0-9]{0,2}$/.test(input.limit))throw Error("invalid_access_page");input.limit=Number(input.limit);}
      if(operation==="part"){input.resourceID=publicationRoute[4];input.part=publicationRoute[5];}
      return service.getPublication(session,publicationRoute[1],publicationRoute[2],operation,input);
    });
    if (method === "POST" && url.pathname === "/v1/auth/logout") {
      return logout(response, session);
    }
    if (method === "GET" && url.pathname === "/v1/me") {
      return sendJSON(response, 200, {
        id: session.user_id,
        email: session.email,
        username: session.username,
        displayName: publicDisplayName(session),
        deviceID: session.device_id,
      });
    }
    if (method === "GET" && url.pathname === "/v1/account/username-availability") {
      return handleOperation(response, async () => service.usernameAvailability(session, { username: url.searchParams.get("username") }));
    }
    if (method === "PATCH" && url.pathname === "/v1/account/username") {
      return handleOperation(response, async () => service.updateUsername(session, await readJSON(request, maxTeamBodyBytes)));
    }
    if (method === "PATCH" && url.pathname === "/v1/account/password") {
      return handleOperation(response, async () => service.changePassword(session, await readJSON(request, maxTeamBodyBytes)));
    }
    if (method === "DELETE" && url.pathname === "/v1/me") {
      return handleOperation(
        response,
        async () => {
          const result = await service.deleteAccount(session, await readJSON(request, maxTeamBodyBytes));
          return result;
        },
      );
    }
    if (method === "GET" && url.pathname === "/v1/devices") {
      return sendJSON(response, 200, { devices: await store.listDevices(session.user_id) });
    }
    if (url.pathname === "/v1/device-trust") {
      if (method === "GET") return handleOperation(response, () => deviceTrust.snapshot(session));
      if (method === "POST") return handleOperation(response, async () => {
        await requireDeviceTrustRateLimits(request, session);
        const input = await readJSON(request, maxTeamBodyBytes);
        return deviceTrust.publishRoot(session, input, idempotencyKey(request));
      }, 201);
    }
    if (url.pathname === "/v1/device-trust/requests") {
      if (method === "GET") return handleOperation(response, () => deviceTrust.requests(session));
      if (method === "POST") return handleOperation(response, async () => {
        await requireDeviceTrustRateLimits(request, session);
        return deviceTrust.request(session, await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request));
      }, 201);
    }
    const trustRequest = url.pathname.match(
      /^\/v1\/device-trust\/requests\/([^/]+)\/(approve|reject|challenges)$/u);
    if (trustRequest && method === "POST") return handleOperation(response, async () => {
      await requireDeviceTrustRateLimits(request, session);
      if (trustRequest[2] === "approve") return deviceTrust.approve(session, trustRequest[1],
        await readJSON(request, maxTeamBodyBytes), idempotencyKey(request));
      if (trustRequest[2] === "reject") return deviceTrust.reject(session, trustRequest[1],
        idempotencyKey(request));
      return deviceTrust.startChallenge(session, trustRequest[1],
        await readJSON(request, maxTeamBodyBytes), idempotencyKey(request));
    });
    const trustChallenge = url.pathname.match(
      /^\/v1\/device-trust\/requests\/([^/]+)\/challenges\/([^/]+)$/u);
    if (trustChallenge) {
      if (method === "GET") return handleOperation(response, () => deviceTrust.challenge(
        session, trustChallenge[1], trustChallenge[2]));
      if (method === "POST") return handleOperation(response, async () => {
        await requireDeviceTrustRateLimits(request, session);
        return deviceTrust.answerChallenge(session, trustChallenge[1], trustChallenge[2],
          await readJSON(request, maxTeamBodyBytes), idempotencyKey(request));
      });
    }
    const trustedDevice = url.pathname.match(/^\/v1\/device-trust\/devices\/([^/]+)\/revoke$/u);
    if (trustedDevice && method === "POST") return handleOperation(response, async () => {
      await requireDeviceTrustRateLimits(request, session);
      return deviceTrust.revoke(session, trustedDevice[1],
        await readJSON(request, maxTeamBodyBytes), idempotencyKey(request));
    });
    if (method === "POST" && url.pathname === "/v1/devices/bootstrap-key") {
      return handleOperation(
        response,
        async () => {
          await authRateLimiter.require("device_key_bootstrap_user", session.user_id);
          await authRateLimiter.require(
            "device_key_bootstrap_ip",
            clientIPAddress(request, config.proxySharedSecret),
          );
          return service.bootstrapDeviceKey(
            session,
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          );
        },
      );
    }
    const deviceMatch = url.pathname.match(/^\/v1\/devices\/([^/]+)$/i);
    if (deviceMatch && method === "POST") {
      if (!isUUID(deviceMatch[1])) return sendError(response, 400, "invalid_device");
      return handleOperation(
        response,
        async () => service.approveDeviceKey(
          session,
          deviceMatch[1],
          await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request),
        ),
      );
    }
    if (method === "DELETE" && deviceMatch) {
      if (!isUUID(deviceMatch[1])) return sendError(response, 400, "invalid_device");
      try {
        if (await deviceTrust.store.hasSignedIdentity(session.user_id, deviceMatch[1])) {
          return sendError(response, 409, "device_trust_signed_revoke_required");
        }
        const revoked = await store.revokeDevice(session.user_id, deviceMatch[1], session.device_id);
        return revoked ? empty(response, 204) : sendError(response, 404, "device_not_found");
      } catch (error) {
        return handleOperationError(response, error);
      }
    }
    if (method === "GET" && url.pathname === "/v1/vault") {
      return sendJSON(response, 200, await service.getVault(session));
    }
    if (method === "GET" && url.pathname === "/v1/vault/write-availability") {
      return personalWriteAccess && await store.personalVaultMatchesScope(session.user_id, pilot?.vaultID ?? null)
        ? empty(response, 204) : sendError(response, 503, v1WriteStopReason);
    }
    const vaultRevision = /^\/v1\/vault\/revisions\/([1-9][0-9]*)$/u.exec(url.pathname);
    if (method === "GET" && vaultRevision) {
      const revision = Number(vaultRevision[1]);
      if (!Number.isSafeInteger(revision)) return sendError(response, 400, "invalid_request");
      const vault = await service.getVaultRevision(session, revision, url.searchParams.get("thisDevice") === "1");
      return vault ? sendJSON(response, 200, vault) : sendError(response, 404, "vault_revision_not_found");
    }
    if (method === "PUT" && url.pathname === "/v1/vault") {
      try {
        const result = await service.putVault(session, unwrapV1Write(await readJSON(request)), personalWriteAccess);
        return result.conflict ? sendJSON(response, 409, result) : sendJSON(response, 200, result);
      } catch (error) {
        return handleOperationError(response, error);
      }
    }
    if (method === "GET" && url.pathname === "/v1/teams") {
      return handleOperation(response, () => service.listTeams(session));
    }
    if (method === "POST" && url.pathname === "/v1/teams") {
      return handleOperation(
        response,
        async () => service.createTeam(session, await readJSON(request, maxTeamBodyBytes), idempotencyKey(request)),
        201,
      );
    }
    const teamDeviceAdmissionPolicyMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/device-admission-policy$/i,
    );
    if (teamDeviceAdmissionPolicyMatch) {
      if (!isUUID(teamDeviceAdmissionPolicyMatch[1])) {
        return sendError(response, 404, "team_not_found");
      }
      if (method === "GET") {
        return handleOperation(
          response,
          () => service.getTeamDeviceAdmissionPolicy(session, teamDeviceAdmissionPolicyMatch[1]),
        );
      }
      if (method === "PUT") {
        return handleOperation(
          response,
          async () => service.updateTeamDeviceAdmissionPolicy(
            session,
            teamDeviceAdmissionPolicyMatch[1],
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          ),
        );
      }
      return sendError(response, 404, "not_found");
    }
    const teamMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)$/i);
    if (teamMatch) {
      if (!isUUID(teamMatch[1])) return sendError(response, 404, "team_not_found");
      if (method === "PATCH") {
        return handleOperation(
          response,
          async () => service.renameTeam(
            session,
            teamMatch[1],
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          ),
        );
      }
      if (method === "DELETE") {
        return handleOperation(response, async () => {
          await requireTeamSensitiveRateLimits(request, session);
          return service.archiveTeam(
            session,
            teamMatch[1],
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          );
        });
      }
    }
    const teamOwnershipMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/ownership-transfer$/i);
    if (method === "POST" && teamOwnershipMatch) {
      if (!isUUID(teamOwnershipMatch[1])) return sendError(response, 404, "team_not_found");
      return handleOperation(response, async () => {
        await requireTeamSensitiveRateLimits(request, session);
        return service.transferTeamOwnership(
          session,
          teamOwnershipMatch[1],
          await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request),
        );
      });
    }
    if (method === "POST" && url.pathname === "/v1/team-invitations/accept") {
      return handleOperation(
        response,
        async () => {
          await authRateLimiter.require(
            "team_invitation_accept_ip",
            clientIPAddress(request, config.proxySharedSecret),
          );
          return service.acceptTeamInvitation(
            session,
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          );
        },
      );
    }
    if (method === "GET" && url.pathname === "/v1/team-invitations") {
      return handleOperation(response, () => service.listPendingTeamInvitations(session));
    }
    const teamMembersMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/members$/i);
    if (method === "GET" && teamMembersMatch) {
      if (!isUUID(teamMembersMatch[1])) return sendError(response, 404, "team_not_found");
      const paged = ["search", "role", "limit", "cursor"]
        .some((name) => url.searchParams.has(name));
      return handleOperation(
        response,
        () => service.listTeamMembers(
          session,
          teamMembersMatch[1],
          paged ? {
            search: url.searchParams.get("search"),
            role: url.searchParams.get("role"),
            limit: url.searchParams.get("limit"),
            cursor: url.searchParams.get("cursor"),
          } : null,
        ),
      );
    }
    const teamActivityMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/activity$/i);
    if (method === "GET" && teamActivityMatch) {
      if (!isUUID(teamActivityMatch[1])) return sendError(response, 404, "team_not_found");
      return handleOperation(response, () => service.listTeamAuditEvents(session, teamActivityMatch[1], {
        limit: url.searchParams.get("limit"), cursor: url.searchParams.get("cursor"),
      }));
    }
    const accessVaultsMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/access-vaults$/i);
    if (method === "GET" && accessVaultsMatch) {
      if (!isUUID(accessVaultsMatch[1])) return sendError(response,404,"team_not_found");
      return handleOperation(response,()=>service.listAccessVaults(session,accessVaultsMatch[1],{
        limit:url.searchParams.get("limit") ?? 50,cursor:url.searchParams.get("cursor")}));
    }
    const accessResourceMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/access-resources\/([^/]+)$/i);
    if (method === "GET" && accessResourceMatch) {
      if (!accessResourceMatch.slice(1).every(isUUID)) return sendError(response,404,"team_not_found");
      return handleOperation(response,()=>service.getAccessResource(session,...accessResourceMatch.slice(1)));
    }
    const accessSurfaceMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/(access-context|access-resources|access-devices|access-group-preview|access-group-commit)$/i);
    if (accessSurfaceMatch) {
      const [,teamID,vaultID,operation] = accessSurfaceMatch;
      if (!isUUID(teamID) || !isUUID(vaultID)) return sendError(response,404,"team_not_found");
      const page = {limit:url.searchParams.get("limit") ?? 50,cursor:url.searchParams.get("cursor")};
      if (method === "GET" && operation === "access-context") return handleOperation(response,()=>service.getAccessContext(session,teamID,vaultID));
      if (method === "GET" && operation === "access-resources") return handleOperation(response,()=>service.listAccessResources(session,teamID,vaultID,{...page,kind:url.searchParams.get("kind")}));
      if (method === "GET" && operation === "access-devices") return handleOperation(response,()=>service.listAccessDevices(session,teamID,vaultID,{...page,subjectUserID:url.searchParams.get("subjectUserID")}));
      if (method === "POST" && operation === "access-group-preview") return handleOperation(response,async()=>service.previewAccessGroupChange(session,teamID,vaultID,await readJSON(request,maxTeamBodyBytes)));
      if (method === "POST" && operation === "access-group-commit") return handleOperation(response,async()=>service.commitAccessGroupChange(session,teamID,vaultID,await readJSON(request,maxTeamBodyBytes),idempotencyKey(request)));
    }
    const accessGroupMemberMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/access-groups\/([^/]+)\/members\/([^/]+)$/i,
    );
    if (method === "DELETE" && accessGroupMemberMatch) {
      if (!accessGroupMemberMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, async () => service.removeAccessGroupMember(
        session, accessGroupMemberMatch[1], accessGroupMemberMatch[2],
        accessGroupMemberMatch[3], await readJSON(request, maxTeamBodyBytes),
        idempotencyKey(request),
      ));
    }
    const accessGroupMembersMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/access-groups\/([^/]+)\/members$/i,
    );
    if (method === "GET" && accessGroupMembersMatch) {
      if (!accessGroupMembersMatch.slice(1).every(isUUID)) return sendError(response,404,"team_not_found");
      return handleOperation(response,()=>service.listAccessGroupMembers(session,accessGroupMembersMatch[1],accessGroupMembersMatch[2],{
        limit:url.searchParams.get("limit") ?? 50,cursor:url.searchParams.get("cursor")}));
    }
    if (method === "POST" && accessGroupMembersMatch) {
      if (!accessGroupMembersMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, async () => service.addAccessGroupMember(
        session, accessGroupMembersMatch[1], accessGroupMembersMatch[2],
        await readJSON(request, maxTeamBodyBytes), idempotencyKey(request),
      ), 201);
    }
    const accessGroupMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/access-groups\/([^/]+)$/i,
    );
    if (accessGroupMatch) {
      if (!accessGroupMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      if (method === "PATCH") return handleOperation(response,
        async () => service.renameAccessGroup(session, accessGroupMatch[1],
          accessGroupMatch[2], await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request)));
      if (method === "DELETE") return handleOperation(response,
        async () => service.deleteAccessGroup(session, accessGroupMatch[1],
          accessGroupMatch[2], await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request)));
    }
    const accessGroupsMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/access-groups$/i);
    if (accessGroupsMatch) {
      if (!isUUID(accessGroupsMatch[1])) return sendError(response, 404, "team_not_found");
      if (method === "GET") return handleOperation(response,
        () => service.listAccessGroups(session, accessGroupsMatch[1], {
          limit: url.searchParams.get("limit") ?? 50,
          cursor: url.searchParams.get("cursor"),
          search: url.searchParams.get("search") ?? "",
        }));
      if (method === "POST") return handleOperation(response,
        async () => service.createAccessGroup(session, accessGroupsMatch[1],
          await readJSON(request, maxTeamBodyBytes), idempotencyKey(request)), 201);
    }
    const teamInvitationsMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/invitations$/i);
    if (teamInvitationsMatch) {
      if (!isUUID(teamInvitationsMatch[1])) return sendError(response, 404, "team_not_found");
      if (method === "GET") {
        return handleOperation(
          response,
          () => service.listTeamInvitations(session, teamInvitationsMatch[1]),
        );
      }
      if (method !== "POST") return sendError(response, 404, "not_found");
      return handleOperation(
        response,
        async () => {
          await authRateLimiter.require("team_invitation_create_user", session.user_id);
          const input = await readJSON(request, maxTeamBodyBytes);
          // Only direct invitations to an existing fixture account are in scope.
          if (teamAcceptance && (typeof input?.username !== "string" || input.email !== undefined
              || (input.type !== undefined && input.type !== "username"))) throw Error("invalid_team_invitation");
          return service.createTeamInvitation(
            session,
            teamInvitationsMatch[1],
            input,
            idempotencyKey(request),
          );
        },
        201,
      );
    }
    const teamInvitationMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/invitations\/([^/]+)$/i);
    const teamInvitationWrappersMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/invitations\/([^/]+)\/wrappers$/i,
    );
    if (method === "POST" && teamInvitationWrappersMatch) {
      if (!teamInvitationWrappersMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(
        response,
        async () => service.preprovisionTeamInvitationWrappers(
          session,
          teamInvitationWrappersMatch[1],
          teamInvitationWrappersMatch[2],
          await readJSON(request, maxInvitationWrapperBodyBytes),
          idempotencyKey(request),
        ),
      );
    }
    if (method === "DELETE" && teamInvitationMatch) {
      if (!isUUID(teamInvitationMatch[1]) || !isUUID(teamInvitationMatch[2])) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(
        response,
        () => service.cancelTeamInvitation(
          session,
          teamInvitationMatch[1],
          teamInvitationMatch[2],
          idempotencyKey(request),
        ),
      );
    }
    const teamMemberDeviceMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/members\/([^/]+)\/devices\/([^/]+)$/i,
    );
    if (method === "POST" && teamMemberDeviceMatch) {
      if (!teamMemberDeviceMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(
        response,
        async () => service.admitTeamMembershipDevice(
          session,
          teamMemberDeviceMatch[1],
          teamMemberDeviceMatch[2],
          teamMemberDeviceMatch[3],
          await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request),
        ),
      );
    }
    const teamMemberDevicesMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/members\/([^/]+)\/devices$/i,
    );
    if (method === "GET" && teamMemberDevicesMatch) {
      if (!teamMemberDevicesMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(
        response,
        () => service.listTeamMembershipDevices(
          session,
          teamMemberDevicesMatch[1],
          teamMemberDevicesMatch[2],
        ),
      );
    }
    const teamMemberMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/members\/([^/]+)$/i);
    if (teamMemberMatch) {
      if (!isUUID(teamMemberMatch[1]) || !isUUID(teamMemberMatch[2])) {
        return sendError(response, 404, "team_not_found");
      }
      if (method === "PATCH") {
        return handleOperation(
          response,
          async () => service.updateTeamMembershipRole(
            session,
            teamMemberMatch[1],
            teamMemberMatch[2],
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          ),
        );
      }
      if (method === "DELETE") {
        return handleOperation(
          response,
          () => service.revokeTeamMembership(
            session,
            teamMemberMatch[1],
            teamMemberMatch[2],
            idempotencyKey(request),
          ),
        );
      }
    }
    const teamVaultsMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/vaults$/i);
    if (teamVaultsMatch) {
      if (!isUUID(teamVaultsMatch[1])) return sendError(response, 404, "team_not_found");
      if (method === "GET") {
        return handleOperation(response, () => service.listSharedVaults(session, teamVaultsMatch[1]));
      }
      if (method === "POST") {
        return handleOperation(
          response,
          async () => service.createSharedVault(
            session,
            teamVaultsMatch[1],
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          ),
          201,
        );
      }
    }
    const teamVaultDevicesMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/key-devices$/i,
    );
    if (method === "GET" && teamVaultDevicesMatch) {
      if (!isUUID(teamVaultDevicesMatch[1]) || !isUUID(teamVaultDevicesMatch[2])) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(
        response,
        () => service.listTeamKeyDevices(session, teamVaultDevicesMatch[1], teamVaultDevicesMatch[2]),
      );
    }
    const teamVaultWrappersMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/wrappers$/i,
    );
    if (method === "POST" && teamVaultWrappersMatch) {
      if (!isUUID(teamVaultWrappersMatch[1]) || !isUUID(teamVaultWrappersMatch[2])) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(
        response,
        async () => service.grantSharedVaultWrapper(
          session,
          teamVaultWrappersMatch[1],
          teamVaultWrappersMatch[2],
          await readJSON(request, maxTeamBodyBytes),
          idempotencyKey(request),
        ),
        201,
      );
    }
    const whoHasAccessMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/who-has-access\/([^/]+)$/i,
    );
    if (method === "GET" && whoHasAccessMatch) {
      if (!whoHasAccessMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, () => service.listWhoHasAccess(
        session, whoHasAccessMatch[1], whoHasAccessMatch[2], whoHasAccessMatch[3], {
          limit: url.searchParams.get("limit") ?? 50,
          cursor: url.searchParams.get("cursor"),
        },
      ));
    }
    const resourcesByPrincipalMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/resources-by-principal\/([^/]+)\/([^/]+)$/i,
    );
    if (method === "GET" && resourcesByPrincipalMatch) {
      if (!isUUID(resourcesByPrincipalMatch[1]) || !isUUID(resourcesByPrincipalMatch[2])
        || !isUUID(resourcesByPrincipalMatch[4])) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, () => service.listResourcesByPrincipal(
        session, resourcesByPrincipalMatch[1], resourcesByPrincipalMatch[2],
        resourcesByPrincipalMatch[3].toUpperCase(), resourcesByPrincipalMatch[4], {
          limit: url.searchParams.get("limit") ?? 50,
          cursor: url.searchParams.get("cursor"),
        },
      ));
    }
    const effectiveAccessMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/effective-access\/([^/]+)$/i,
    );
    if (method === "GET" && effectiveAccessMatch) {
      if (!effectiveAccessMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, () => service.getEffectiveAccess(
        session, effectiveAccessMatch[1], effectiveAccessMatch[2],
        effectiveAccessMatch[3], url.searchParams.get("subjectUserID"),
        url.searchParams.get("subjectDeviceID"),
      ));
    }
    const accessGrantsMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/access-grants$/i,
    );
    if (method === "GET" && accessGrantsMatch) {
      if (!accessGrantsMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, () => service.listAccessGrants(
        session, accessGrantsMatch[1], accessGrantsMatch[2], {
          limit: url.searchParams.get("limit") ?? 50,
          cursor: url.searchParams.get("cursor"),
        },
      ));
    }
    const accessPreviewMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/access-preview$/i,
    );
    if (method === "POST" && accessPreviewMatch) {
      if (!accessPreviewMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, async () => service.previewAccessChange(
        session, accessPreviewMatch[1], accessPreviewMatch[2],
        await readJSON(request, maxTeamBodyBytes),
      ));
    }
    const accessCommitMatch = url.pathname.match(
      /^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)\/access-commit$/i,
    );
    if (method === "POST" && accessCommitMatch) {
      if (!accessCommitMatch.slice(1).every(isUUID)) {
        return sendError(response, 404, "team_not_found");
      }
      return handleOperation(response, async () => service.commitAccessChange(
        session, accessCommitMatch[1], accessCommitMatch[2],
        await readJSON(request, maxTeamBodyBytes), idempotencyKey(request),
      ));
    }
    const teamVaultMatch = url.pathname.match(/^\/v1\/teams\/([^/]+)\/vaults\/([^/]+)$/i);
    if (teamVaultMatch) {
      if (!isUUID(teamVaultMatch[1]) || !isUUID(teamVaultMatch[2])) {
        return sendError(response, 404, "team_not_found");
      }
      if (method === "GET") {
        return handleOperation(
          response,
          () => service.getSharedVault(session, teamVaultMatch[1], teamVaultMatch[2]),
        );
      }
      if (method === "PATCH") {
        return handleOperation(
          response,
          async () => service.renameSharedVault(
            session,
            teamVaultMatch[1],
            teamVaultMatch[2],
            await readJSON(request, maxTeamBodyBytes),
            idempotencyKey(request),
          ),
        );
      }
      if (method === "PUT") {
        try {
          const result = await service.putSharedVault(
            session,
            teamVaultMatch[1],
            teamVaultMatch[2],
            unwrapV1Write(await readJSON(request)),
            idempotencyKey(request),
          );
          return sendJSON(response, result.conflict ? 409 : 200, result);
        } catch (error) {
          return handleOperationError(response, error);
        }
      }
    }
    return sendError(response, 404, "not_found");
  }

  if (method === "GET" || method === "HEAD") return serveStatic(url.pathname, response, method === "HEAD");
  return sendError(response, 404, "not_found");
}

async function requireTeamSensitiveRateLimits(request, session) {
  await authRateLimiter.require("team_sensitive_user", session.user_id);
  await authRateLimiter.require("team_sensitive_ip", clientIPAddress(request, config.proxySharedSecret));
}

async function requireDeviceTrustRateLimits(request, session) {
  await authRateLimiter.require("device_trust_user", session.user_id);
  await authRateLimiter.require("device_trust_ip", clientIPAddress(request, config.proxySharedSecret));
}

async function handleAuthOperation(request, response, ipScope, emailScope, operation, successStatus = 200) {
  return handleOperation(response, async () => {
    await authRateLimiter.require(ipScope, clientIPAddress(request, config.proxySharedSecret));
    const input = await readJSON(request);
    if (emailScope) {
      let email = null;
      try { email = normalizeEmail(input.email); } catch {}
      if (email) await authRateLimiter.require(emailScope, email);
    }
    return operation(input);
  }, successStatus);
}

async function handleOperation(response, operation, successStatus = 200) {
  try {
    return sendJSON(response, successStatus, await operation());
  } catch (error) {
    return handleOperationError(response, error);
  }
}

function handleOperationError(response, error) {
  const publicError = publicOperationError(error);
  if (!publicError) throw error;
  if (publicError.code === "rate_limited" && Number.isInteger(error.retryAfterSeconds)) {
    response.setHeader("Retry-After", String(Math.max(1, error.retryAfterSeconds)));
  }
  if (publicError.code === "group_grants_must_be_revoked_first") {
    return sendJSON(response, 409, { error: publicError.code,
      safeCount: error.safeCount === "1001+" ? "1001+" : null,
      ...(Number.isSafeInteger(error.remainingGrantCount)&&error.remainingGrantCount>=0?{remainingGrantCount:error.remainingGrantCount}:{}) });
  }
  if(publicError.code==='publication_limit')return sendJSON(response,413,{error:publicError.code,
    counts:Object.fromEntries(Object.entries(error.counts??{}).filter(([k,n])=>['vaults','resources','parts','wrappers','memberships','grants','evaluationCells'].includes(k)&&Number.isSafeInteger(n)&&n>=0))});
  return sendError(response, publicError.status, publicError.code);
}

async function logout(response, session) {
  // Never clear a cookie that might already belong to a newer login.
  await store.revokeSession(session.session_id);
  return empty(response, 204);
}

function bearerToken(request) {
  const value = request.headers.authorization ?? "";
  return value.startsWith("Bearer ") ? value.slice(7) : null;
}

function cookieToken(request) {
  const value = request.headers.cookie ?? "";
  for (const part of value.split(";")) {
    const separator = part.indexOf("=");
    if (separator < 0 || part.slice(0, separator).trim() !== browserSessionCookie) continue;
    const token = part.slice(separator + 1).trim();
    return token.length >= 32 && token.length <= 256 ? token : null;
  }
  return null;
}

function sessionCookie(value, maximumAge, forceSecure) {
  const secure = forceSecure || new URL(config.publicOrigin).protocol === "https:" ? "; Secure" : "";
  return `${browserSessionCookie}=${value}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${maximumAge}${secure}`;
}

function setBrowserSessionCookie(response, token, forceSecure) {
  response.setHeader("Set-Cookie", sessionCookie(token, config.sessionTTLDays * 86_400, forceSecure));
}

function isBrowserRequest(request) {
  const headers = request.headers;
  // Node's fetch also sends Sec-Fetch-Mode. That header alone does not identify a browser.
  return headers.origin !== undefined || headers["sec-fetch-site"] !== undefined
    || headers["sec-fetch-dest"] !== undefined;
}

function hasTrustedOrigin(request) {
  const origin = Array.isArray(request.headers.origin) ? request.headers.origin[0] : request.headers.origin;
  return origin === config.publicOrigin;
}

function idempotencyKey(request) {
  const value = request.headers["idempotency-key"];
  return Array.isArray(value) ? value[0] : value;
}

async function readJSON(request, maximumBytes = maxBodyBytes) {
  const contentType = request.headers["content-type"] ?? "";
  const mediaType = contentType.split(";", 1)[0].trim().toLowerCase();
  if (mediaType !== "application/json" && !/^application\/[a-z0-9.+-]+\+json$/.test(mediaType)) {
    throw new Error("invalid_content_type");
  }
  const chunks = [];
  let total = 0;
  for await (const chunk of request) {
    total += chunk.length;
    if (total > maximumBytes) throw new Error("request_too_large");
    chunks.push(chunk);
  }
  try { return JSON.parse(Buffer.concat(chunks).toString("utf8")); }
  catch { throw new Error("invalid_json"); }
}

async function serveStatic(pathname, response, head) {
  const relative = ["/", "/login"].includes(pathname) || /^\/app(?:\/[^/]+)?$/u.test(pathname)
    ? "index.html"
    : pathname.slice(1);
  if (!/^[a-zA-Z0-9._/-]+$/.test(relative) || relative.includes("..")) return sendError(response, 404, "not_found");
  try {
    const data = await readFile(join(publicDirectory, relative));
    const types = { ".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".svg": "image/svg+xml" };
    response.writeHead(200, {
      "Content-Type": types[extname(relative)] ?? "application/octet-stream",
      "Cache-Control": [".html", ".js", ".css"].includes(extname(relative)) ? "no-store" : "public, max-age=3600",
      "Content-Security-Policy": "default-src 'self'; style-src 'self'; script-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
    });
    response.end(head ? undefined : data);
  } catch { sendError(response, 404, "not_found"); }
}

function sendJSON(response, status, value) {
  response.writeHead(status, { "Content-Type": "application/json; charset=utf-8" });
  response.end(JSON.stringify(value));
}

function sendError(response, status, code) { sendJSON(response, status, { error: code }); }
function empty(response, status) { response.writeHead(status); response.end(); }

async function start() {
  const evidence = await checkDeployment();
  if (teamAcceptance) {
    if (!isolatedTeamWindowOpen(teamAcceptance, evidence)) throw Error('isolated_team_history_unavailable');
    await verifyIsolatedTeamAccounts(teamAcceptance, (sql) => store.pool.query(sql));
  }
  if (config.allowRegistration) {
    try {
      await mailer.verifyConnection();
    } catch {
      console.error(JSON.stringify({ level: "error", message: "SMTP preflight failed" }));
      await store.close();
      process.exit(1);
    }
  }
  await checkDeployment();
  server.listen(config.port, config.host, () => {
    console.log(JSON.stringify({ level: "info", message: "Selective Remote Cloud listening", host: config.host, port: config.port }));
  });
  scheduleOutboxPump();
}

let outboxPumpRunning = false;
let outboxTimer = null;

try { await start(); }
catch {
  console.error(JSON.stringify({ level: "error", message: "Deployment compatibility preflight failed" }));
  await configuredFence.close();
  await store.close();
  process.exit(1);
}

outboxTimer = mailer ? setInterval(scheduleOutboxPump, 5_000) : null;
outboxTimer?.unref();

function scheduleOutboxPump() {
  if (!mailer || outboxPumpRunning) return;
  outboxPumpRunning = true;
  checkDeployment().then(() => service.queueTeamInvitationOutboxDispatch())
    .catch(() => console.error(JSON.stringify({ level: "error", message: "Team outbox dispatch failed" })))
    .finally(() => { outboxPumpRunning = false; });
}

async function shutdown(signal) {
  console.log(JSON.stringify({ level: "info", message: "Shutting down", signal }));
  if (outboxTimer) clearInterval(outboxTimer);
  server.close(async () => {
    await service.waitForBackgroundTasks();
    await configuredFence.close();
    await store.close();
    process.exit(0);
  });
  setTimeout(() => process.exit(1), 10_000).unref();
}
process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));
