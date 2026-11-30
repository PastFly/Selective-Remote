#!/usr/bin/env python3
"""Exercise packaged Community updates only in a disposable hosted macOS VM."""

from contextlib import contextmanager
import base64
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import secrets
import signal
import ssl
import subprocess
import tempfile
import threading
import time
import uuid


BUNDLE_ID = "local.selectiveremote"
EXECUTABLE = "Contents/MacOS/SelectiveRemote"
PROFILE_KEY = "SelectiveRemote.connectionProfiles.v2"
CURRENT_PROFILE_KEY = "SelectiveRemote.native032.connectionProfiles.v2"
VAULT_SERVICE = "local.selectiveremote.credentials.unified.v2"
MIGRATION_SERVICE = VAULT_SERVICE + "-migration"
VAULT_ACCOUNT = "credential-vault"
CLOUD_ENDPOINT_KEY = "SelectiveRemote.cloud.endpoint.v1"
CLOUD_DEVICE_KEY = "SelectiveRemote.cloud.device-id.v1"
CLOUD_REVISION_KEY = "SelectiveRemote.cloud.personal-vault-sync-revision.v1"
CLOUD_SENTINEL = "TEST-ONLY-UPDATED-PERSONAL-VAULT"
TRIAL_PREFIX = ".selective-remote-community-update."
ROOT = Path(__file__).resolve().parents[2]


def run(*arguments, timeout=90, **kwargs):
    return subprocess.run(arguments, check=True, timeout=timeout, **kwargs)


def emit(**event):
    line = json.dumps(event, sort_keys=True)
    print(line, flush=True)
    report = Path(os.environ["RUNNER_TEMP"]) / "community-update-report.jsonl"
    with report.open("a", encoding="utf-8") as file:
        file.write(line + "\n")


def read(*arguments):
    return run(*arguments, capture_output=True, text=True, timeout=30).stdout.strip()


def cleanup(stage, *arguments):
    try:
        run(*arguments, capture_output=True, timeout=15)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        emit(event="fixture_cleanup_blocked", stage=stage, reason=public_error(error))
        return False
    return True


def preferences():
    data = run("/usr/bin/defaults", "export", BUNDLE_ID, "-", capture_output=True).stdout
    return plistlib.loads(data)


def app_info(app):
    return plistlib.loads((app / "Contents/Info.plist").read_bytes())


def exact_processes(app):
    executable = str(app / EXECUTABLE)
    result = subprocess.run(
        ["/usr/bin/pgrep", "-x", "SelectiveRemote"], capture_output=True, text=True, check=False
    )
    processes = {}
    for process in result.stdout.split():
        if not process.isdecimal():
            continue
        path = subprocess.run(
            ["/bin/ps", "-p", process, "-o", "comm="], capture_output=True, text=True, check=False
        ).stdout.strip()
        if path in (executable, "/System/Volumes/Data" + executable):
            command = subprocess.run(
                ["/bin/ps", "-p", process, "-o", "command="], capture_output=True, text=True, check=False
            ).stdout
            processes[int(process)] = command
    return processes


def wait_until(function, description, timeout=20):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = function()
        if result:
            return result
        time.sleep(0.05)
    raise RuntimeError(description)


def stop_app(app):
    active = exact_processes(app)
    for pid in active:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    wait_until(lambda: not exact_processes(app), "fixture app did not exit")


def seed_profile():
    values = [{
        "id": str(uuid.uuid4()), "friendlyName": "TEST-ONLY-COMMUNITY-UPDATE",
        "host": "192.0.2.117", "username": "fixture",
    }]
    run("/usr/bin/defaults", "write", BUNDLE_ID, PROFILE_KEY, "-data", json.dumps(values).encode().hex())
    run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.autoCheck.v1", "-bool", "false")


def enable_updates(download_directory):
    download_directory.mkdir()
    run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.autoDownloadDirectory.v1",
        "-string", download_directory)
    for preference in ("autoCheck.v1", "autoDownload.v1", "community.autoInstall.v1"):
        run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update." + preference, "-bool", "true")


@contextmanager
def mounted(package, directory):
    directory.mkdir()
    run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", directory, package,
        stdout=subprocess.DEVNULL)
    try:
        yield directory / "Selective Remote.app"
    finally:
        run("/usr/bin/hdiutil", "detach", directory, stdout=subprocess.DEVNULL)


@contextmanager
def fixture_keychain(root):
    security = "/usr/bin/security"
    previous_default = read(security, "default-keychain", "-d", "user").strip('"')
    previous_search = [path.strip().strip('"') for path in read(security, "list-keychains", "-d", "user").splitlines()]
    password = secrets.token_urlsafe(24)
    path = root / "fixture.keychain-db"
    run(security, "create-keychain", "-p", password, path, capture_output=True)
    try:
        run(security, "unlock-keychain", "-p", password, path, capture_output=True)
        run(security, "set-keychain-settings", "-lut", "1800", path, capture_output=True)
        run(security, "list-keychains", "-d", "user", "-s", path, capture_output=True)
        run(security, "default-keychain", "-d", "user", "-s", path, capture_output=True)
        emit(event="fixture_keychain_ready")
        yield path
    finally:
        complete = [
            cleanup("restore_default_keychain", security, "default-keychain", "-d", "user", "-s", previous_default),
            cleanup("restore_keychain_search", security, "list-keychains", "-d", "user", "-s", *previous_search),
            cleanup("delete_fixture_keychain", security, "delete-keychain", path),
        ]
        if not all(complete):
            raise RuntimeError("fixture Keychain cleanup did not complete")


def write_vault_fixture(app, keychain, fixture):
    for service, value in [(VAULT_SERVICE, fixture), (MIGRATION_SERVICE, "committed")]:
        stage = "vault_data" if service == VAULT_SERVICE else "vault_commit_marker"
        emit(scenario="cloud", event="fixture_keychain_seed_started", stage=stage)
        run("/usr/bin/security", "add-generic-password", "-a", VAULT_ACCOUNT, "-s", service,
            "-w", value, "-T", app / EXECUTABLE, keychain, capture_output=True, timeout=20)
        emit(scenario="cloud", event="fixture_keychain_seed_completed", stage=stage)


class PersonalVaultFixture:
    """Minimal loopback wire fixture for the packaged native Vault reader."""

    def __init__(self):
        self.lock = threading.Lock()
        self.device_id = str(uuid.uuid4())
        self.token = secrets.token_urlsafe(32)
        self.record_id = str(uuid.uuid4())
        self.data = json.loads(run("node", "--input-type=module", "-e", """
          import {createHash, randomUUID} from "node:crypto";
          import {pathToFileURL} from "node:url";
          const [modulePath, recordID, title] = process.argv.slice(1);
          const {generateVaultKey, wrapVaultKey, encryptVaultPayload} = await import(pathToFileURL(modulePath));
          const vaultKey = await generateVaultKey();
          const wrappedKey = await wrapVaultKey(vaultKey, randomUUID() + randomUUID());
          const address = "192.0.2.118";
          const id = randomUUID();
          const updatedAt = new Date().toISOString();
          const initial = {records: [], schemaVersion: 1, tombstones: []};
          const changed = {...initial, records: [{
            id: recordID, type: "host", version: {[randomUUID()]: 1}, modifiedAt: updatedAt,
            data: {address, title, connectionType: "ssh"}
          }]};
          async function frame(payload, revision) {
            const {baseRevision, ...wire} = await encryptVaultPayload({
              vaultKey, payload, baseRevision: revision - 1, wrappedKey
            });
            return {...wire, id, revision, updatedAt};
          }
          const material = {
            vaultID: id, vaultKey: Buffer.from(await crypto.subtle.exportKey("raw", vaultKey)).toString("base64"),
            wrappedKey, revision: 1, includesCredentials: false, requiresInitialDownload: false,
            documentHash: createHash("sha256").update(JSON.stringify(initial)).digest("base64")
          };
          process.stdout.write(JSON.stringify({
            material, baseline: await frame(initial, 1), updated: await frame(changed, 2)
          }));
        """, ROOT / "cloud/public/vault-crypto.js", self.record_id, CLOUD_SENTINEL,
            capture_output=True, timeout=30).stdout)
        self.active = False
        self.current_revision = 1
        self.reads = {1: 0, 2: 0}
        self.history_reads = 0
        self.unexpected_mutations = 0

    def seed(self, app, keychain, origin):
        def json_b64(value):
            return base64.b64encode(json.dumps(value).encode()).decode("ascii")

        envelope = {
            "sessionToken": self.token,
            "personalVaultKeyMaterials": {self.device_id: json_b64(self.data["material"])},
        }
        # Only the installed baseline executable is on the item's trusted application list.
        fixture = {"\u001eprotected-data\u001fcloud-secure-envelope.v1\u001f" + origin: json_b64(envelope)}
        write_vault_fixture(app, keychain, json.dumps(fixture))
        for name, value in [(CLOUD_ENDPOINT_KEY, origin), (CLOUD_DEVICE_KEY, self.device_id)]:
            run("/usr/bin/defaults", "write", BUNDLE_ID, name, "-string", value)
        for name in (PROFILE_KEY, CURRENT_PROFILE_KEY):
            run("/usr/bin/defaults", "write", BUNDLE_ID, name, "-data", b"[]".hex())
        run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.autoCheck.v1", "-bool", "false")
        with self.lock:
            self.active = True

    def advance(self):
        with self.lock:
            self.current_revision = 2

    def close(self):
        with self.lock:
            self.active = False

    def evidence(self):
        with self.lock:
            return {
                "baseline_authenticated_read": self.reads[1] > 0,
                "updated_authenticated_read": self.reads[2] > 0,
                "authenticated_history_read": self.history_reads > 0,
                "unexpected_cloud_mutations": self.unexpected_mutations,
            }

    def response(self, method, path, authorization):
        with self.lock:
            if not self.active:
                return 404, {}
            if method != "GET":
                if path in {"/v1/vault", "/v1/auth/login"}:
                    self.unexpected_mutations += 1
                return 405, {}
            if path == "/v1/meta":
                return 200, {"apiVersion": 1, "vaultSchemaVersion": 1, "registrationEnabled": False}
            if path not in {"/v1/vault", "/v1/vault/revisions/1"}:
                return 404, {}
            if not secrets.compare_digest(authorization or "", "Bearer " + self.token):
                return 401, {}
            if path == "/v1/vault/revisions/1":
                self.history_reads += 1
                return 200, self.data["baseline"]
            self.reads[self.current_revision] += 1
            return 200, self.data["baseline" if self.current_revision == 1 else "updated"]

    def applied(self):
        values = preferences()
        profiles = json.loads(values.get(CURRENT_PROFILE_KEY, b"[]"))
        return values.get(CLOUD_REVISION_KEY) == 2 and any(
            profile.get("id", "").lower() == self.record_id and profile.get("friendlyName") == CLOUD_SENTINEL
            for profile in profiles
        )


class FixtureHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, directory, served, cloud, **kwargs):
        self.served = served
        self.cloud = cloud
        super().__init__(*args, directory=directory, **kwargs)

    def do_GET(self):
        if self.path.startswith("/v1/"):
            self.serve_cloud("GET")
        else:
            super().do_GET()

    def do_POST(self):
        self.serve_cloud("POST")

    def do_PUT(self):
        self.serve_cloud("PUT")

    def serve_cloud(self, method):
        status, value = self.cloud.response(method, self.path, self.headers.get("Authorization"))
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_request(self, code="-", size="-"):
        self.served.append((self.path, code))

    def list_directory(self, path):
        self.send_error(404)


class FixtureHTTPServer(ThreadingHTTPServer):
    def __init__(self, address, handler, tls_context):
        self.tls_context = tls_context
        super().__init__(address, handler)

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(5)
        try:
            return self.tls_context.wrap_socket(connection, server_side=True), address
        except OSError:
            connection.close()
            raise


@contextmanager
def https_fixture(root, assets, cloud):
    ca = root / "transport-ca.pem"
    leaf = root / "transport-leaf.pem"
    leaf_key = root / "transport-leaf.key"
    request = root / "transport-leaf.csr"
    ca_config = root / "transport-ca.cnf"
    ca_config.write_text(
        "[req]\nprompt=no\ndistinguished_name=subject\nx509_extensions=root_extensions\n"
        "[subject]\nCN=Selective Remote Disposable VM TLS CA\n"
        "[root_extensions]\nbasicConstraints=critical,CA:TRUE,pathlen:0\n"
        "keyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n"
    )
    extensions = root / "transport-leaf.cnf"
    extensions.write_text(
        "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n"
    )
    openssl = "/usr/bin/openssl"
    run(openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "2",
        "-config", ca_config, "-keyout", root / "transport-ca.key",
        "-out", ca, capture_output=True)
    run(openssl, "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=127.0.0.1",
        "-keyout", leaf_key, "-out", request, capture_output=True)
    run(openssl, "x509", "-req", "-sha256", "-days", "2", "-in", request, "-CA", ca,
        "-CAkey", root / "transport-ca.key", "-CAcreateserial", "-extfile", extensions,
        "-out", leaf, capture_output=True)
    run(openssl, "verify", "-purpose", "sslserver", "-CAfile", ca, leaf, capture_output=True)
    ca_der = run(openssl, "x509", "-in", ca, "-outform", "der", capture_output=True).stdout
    ca_identity = hashlib.sha1(ca_der).hexdigest()
    system_keychain = "/Library/Keychains/System.keychain"
    run("/usr/bin/sudo", "-n", "/usr/bin/security", "add-trusted-cert", "-d", "-r", "trustRoot",
        "-k", system_keychain, ca, capture_output=True)
    served = []
    try:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(leaf, leaf_key)
        def handler(*args, **kwargs):
            return FixtureHandler(*args, directory=assets, served=served, cloud=cloud, **kwargs)
        with FixtureHTTPServer(("127.0.0.1", 0), handler, context) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            origin = f"https://127.0.0.1:{server.server_port}"
            check = assets / "transport-check"
            check.write_text("fixture")
            try:
                if read("/usr/bin/curl", "--silent", "--show-error", "--fail", "--noproxy", "127.0.0.1",
                        origin + "/transport-check") != "fixture":
                    raise RuntimeError("guest HTTPS fixture failed normal TLS verification")
                emit(event="fixture_tls_verified")
                yield origin, served
            finally:
                server.shutdown()
                worker.join(timeout=5)
    finally:
        if not cleanup("remove_fixture_tls_trust", "/usr/bin/sudo", "-n", "/usr/bin/security",
                       "delete-certificate", "-Z", ca_identity, "-t", system_keychain):
            raise RuntimeError("fixture TLS trust cleanup did not complete")


def generate_update_key(private_file):
    return read("node", "-e", """
      const fs = require('node:fs'), c = require('node:crypto');
      const {privateKey, publicKey} = c.generateKeyPairSync('ed25519');
      fs.writeFileSync(process.argv[1], privateKey.export({format:'pem',type:'pkcs8'}),{mode:0o600,flag:'wx'});
      process.stdout.write(publicKey.export({format:'der',type:'spki'}).subarray(-32).toString('base64'));
      """, private_file)


def build_packages(root, assets, origin, public_key):
    environment = os.environ.copy()
    environment.update({
        "SELECTIVEREMOTE_RELEASE_MODE": "community",
        "SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY": public_key,
        "SELECTIVEREMOTE_COMMUNITY_UPDATE_FEED_URL": origin + "/manifest.json",
        "SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH": "1",
    })
    emit(event="package_build_started")
    run("./scripts/build_app.sh", cwd=ROOT, env=environment, timeout=2100)
    emit(event="baseline_package_built")
    first = ROOT / "dist/Selective Remote.app"
    info = app_info(first)
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    baseline = ROOT / f"dist/SelectiveRemote-{version}-arm64.dmg"
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", first)
    major, minor, patch = map(int, version.split("."))
    next_version = f"{major}.{minor}.{patch + 1}"
    next_build = int(build) + 1
    staged = root / "candidate"
    staged.mkdir()
    second = staged / first.name
    run("/usr/bin/ditto", first, second)
    info["CFBundleShortVersionString"] = next_version
    info["CFBundleVersion"] = str(next_build)
    if "SelectiveRemoteReleaseVersion" in info:
        info["SelectiveRemoteReleaseVersion"] = next_version
    (second / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    run("/usr/bin/codesign", "--force", "--sign", "-", "--preserve-metadata=entitlements,flags,identifier", second)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", second)
    if hashlib.sha256((second / EXECUTABLE).read_bytes()).digest() == hashlib.sha256(
        (first / EXECUTABLE).read_bytes()
    ).digest():
        raise RuntimeError("candidate did not receive a distinct ad-hoc signature")
    candidate = assets / f"SelectiveRemote-{next_version}-arm64.dmg"
    run("/usr/bin/hdiutil", "create", "-quiet", "-format", "UDZO", "-srcfolder", staged,
        "-volname", "Selective Remote Community Fixture", candidate)
    run("/usr/bin/hdiutil", "verify", candidate, stdout=subprocess.DEVNULL)
    assessment = subprocess.run(["/usr/sbin/spctl", "--assess", "--type", "execute", second],
                                capture_output=True, check=False, timeout=30)
    emit(event="packages_verified", baseline_build=int(build), candidate_version=next_version,
         candidate_build=next_build, signature="ad-hoc", storage_epoch=1,
         stock_candidate_assessment_exit=assessment.returncode)
    return baseline, candidate, int(build), next_version, next_build, info["LSMinimumSystemVersion"], assessment.returncode


def signed_manifest(candidate, private_key, public_key, origin, version, build, minimum_macos):
    return read(
        "node", ROOT / "scripts/sign_community_update.mjs", "--key", private_key,
        "--expected-public-key", public_key, "--dmg", candidate, "--channel", "stable",
        "--bundle-id", BUNDLE_ID, "--version", version, "--build", str(build),
        "--minimum-macos", minimum_macos, "--storage-epoch", "1", "--download-url", origin + "/" + candidate.name,
    )


def catch_receipt(parent, app, target_build, observed, mode):
    files = {
        "candidate.app": "candidate_staged",
        "ticket.json": "ticket_written",
        "install.sh": "helper_written",
        "previous.app": "backup_present",
        "failed.app": "failed_candidate_present",
    }
    for trial in parent.glob(TRIAL_PREFIX + "*"):
        observed.add("transaction")
        observed.update(stage for name, stage in files.items() if (trial / name).exists())
        for name in ("started", "ready", "accepted", "finalized", "settled"):
            file = trial / name
            if file.is_file():
                observed.add(name)
        if mode != "rollback" or "injected" in observed or (trial / "accepted").exists():
            continue
        try:
            ticket = json.loads((trial / "ticket.json").read_text())
            pid = int((trial / "started").read_text())
            if int(ticket["build"]) == target_build and ticket["bundlePath"] == str(app):
                if pid in exact_processes(app) and int(app_info(app)["CFBundleVersion"]) == target_build:
                    os.kill(pid, signal.SIGTERM)
                    observed.add("injected")
                    emit(scenario=mode, event="candidate_interrupted_before_rollback", candidate_build=target_build)
        except (FileNotFoundError, ProcessLookupError, ValueError):
            continue


def app_state(app, old_process):
    try:
        current_build = int(app_info(app)["CFBundleVersion"])
    except FileNotFoundError:
        current_build = None
    processes = exact_processes(app)
    return {
        "destination_build": current_build,
        "app_process_alive": bool(processes),
        "previous_process_alive": old_process in processes,
        "restored_process_seen": any(
            "--selective-remote-community-update-restored" in command for command in processes.values()
        ),
    }


def collect_update_logs(mode):
    try:
        entries = run(
            "/usr/bin/log", "show", "--last", "3m", "--predicate",
            'subsystem == "local.selectiveremote" AND category == "CommunityUpdate"',
            "--style", "compact", capture_output=True, text=True, timeout=20,
        ).stdout.splitlines()[-15:]
        emit(scenario=mode, event="community_update_log", entries=entries)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        emit(scenario=mode, event="community_update_log_unavailable", reason=public_error(error))


def scenario(root, assets, served, baseline, manifest, previous_build, target_build, assessment, keychain,
             mode, origin, cloud):
    emit(scenario=mode, event="scenario_started")
    parent = root / mode
    parent.mkdir()
    app = parent / "Selective Remote.app"
    manifest_path = assets / "manifest.json"
    manifest_path.unlink(missing_ok=True)
    with mounted(baseline, parent / "baseline-mount") as source:
        run("/usr/bin/ditto", source, app)
    try:
        if mode == "cloud":
            cloud.seed(app, keychain, origin)
        else:
            seed_profile()
        run("/usr/bin/open", "-n", app)
        wait_until(lambda: exact_processes(app), "baseline app did not launch")
        old_profiles = json.loads(wait_until(
            lambda: preferences().get(CURRENT_PROFILE_KEY), "baseline profile did not migrate"
        ))
        if mode == "cloud":
            wait_until(lambda: preferences().get(CLOUD_REVISION_KEY) == 1
                       and cloud.evidence()["baseline_authenticated_read"],
                       "baseline did not read the original Personal Vault over TLS", timeout=35)
            emit(scenario=mode, event="baseline_cloud_access_verified", revision=1)
        stop_app(app)
        enable_updates(parent / "downloads")
        manifest_path.write_text(manifest)
        served_start = len(served)
        run("/usr/bin/open", "-n", app)
        old_process = next(iter(wait_until(lambda: exact_processes(app), "the previous app did not relaunch")))
        observed = set()
        emit(scenario=mode, event="old_app_opened_for_upgrade", state=app_state(app, old_process))

        def settled():
            before = observed.copy()
            catch_receipt(parent, app, target_build, observed, mode)
            state = app_state(app, old_process)
            current_build = state["destination_build"]
            if current_build == target_build and "replacement_installed" not in observed:
                observed.add("replacement_installed")
                if mode == "cloud":
                    # The downloaded candidate is already in place. Never offer it again to a restored app.
                    manifest_path.unlink(missing_ok=True)
            if observed != before:
                emit(scenario=mode, event="trial_progress", trial_events=sorted(observed), state=state)
            if not state["app_process_alive"] or any(parent.glob(TRIAL_PREFIX + "*")):
                return None
            if current_build == target_build and "replacement_installed" in observed:
                return "installed"
            if current_build == previous_build and state["restored_process_seen"]:
                return "rolled_back"
            return None

        try:
            outcome = wait_until(settled, "application did not settle into an installed or restored state", timeout=110)
        except RuntimeError:
            emit(scenario=mode, event="trial_timeout", trial_events=sorted(observed),
                 package_requested=any(path.endswith(".dmg") and code == 200 for path, code in served[served_start:]),
                 stock_candidate_assessment_exit=assessment, state=app_state(app, old_process))
            raise
        package_requested = any(path.endswith(".dmg") and code == 200 for path, code in served[served_start:])
        previous_process_exited = old_process not in exact_processes(app)
        cloud_applied = False
        cloud_applying_build = None
        if mode == "cloud":
            manifest_path.unlink(missing_ok=True)
            cloud.advance()
            expected_build = target_build if outcome == "installed" else previous_build

            def applied_by_expected_app():
                processes = exact_processes(app)
                if old_process in processes or not processes:
                    return False
                if outcome == "rolled_back" and not any(
                    "--selective-remote-community-update-restored" in command for command in processes.values()
                ):
                    return False
                return int(app_info(app)["CFBundleVersion"]) == expected_build and cloud.applied()

            try:
                cloud_applied = wait_until(applied_by_expected_app, "expected app did not apply Personal Vault r2",
                                          timeout=40)
                cloud_applying_build = expected_build
            except RuntimeError:
                pass
        current_profiles = json.loads(preferences().get(CURRENT_PROFILE_KEY, b"null"))
        receipt = {
            "scenario": mode, "outcome": outcome, "package_requested": package_requested,
            "trial_events": sorted(observed),
            "profiles_preserved": (all(profile in (current_profiles or []) for profile in old_profiles)
                                   if mode == "cloud" else current_profiles == old_profiles),
            "cloud_session_exercised": cloud_applied, "previous_process_exited": previous_process_exited,
            "state": app_state(app, old_process),
        }
        if mode == "cloud":
            receipt.update(cloud.evidence())
            receipt["cloud_fixture"] = "authenticated-loopback-wire"
            receipt["cloud_revision_applied"] = 2 if cloud_applied else None
            receipt["cloud_applying_build"] = cloud_applying_build
            receipt["cloud_applied_by"] = (
                ("updated-build" if outcome == "installed" else "restored-old-build") if cloud_applied else None
            )
        if outcome == "rolled_back" and "started" not in observed and assessment != 0:
            receipt["reason"] = "Stock Gatekeeper rejected its assessment and the candidate never reported startup."
            receipt["next_evidence"] = "Verify a supported launch under enabled macOS policy before claiming upgrade success."
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        emit(**receipt)
        common_passed = package_requested and previous_process_exited and receipt["profiles_preserved"]
        if mode == "rollback":
            return outcome == "rolled_back" and "injected" in observed and common_passed
        if mode == "cloud":
            common_passed = common_passed and cloud_applied and receipt["updated_authenticated_read"] \
                and receipt["authenticated_history_read"] and receipt["unexpected_cloud_mutations"] == 0
        return outcome == "installed" and {"started", "ready"}.issubset(observed) and common_passed
    finally:
        stop_app(app)
        if mode == "cloud":
            cloud.close()
        cleanup("clear_fixture_preferences", "/usr/bin/defaults", "delete", BUNDLE_ID)


def main():
    if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("This harness runs only in a disposable GitHub-hosted runner.")
    os.umask(0o077)
    architecture = read("/usr/bin/uname", "-m")
    if architecture != "arm64":
        raise RuntimeError("expected the hosted arm64 macOS VM")
    gatekeeper = subprocess.run(["/usr/sbin/spctl", "--status"], capture_output=True, text=True, check=False)
    emit(event="runner_started", architecture=architecture, macos=read("/usr/bin/sw_vers", "-productVersion"),
         stock_gatekeeper=(gatekeeper.stdout + gatekeeper.stderr).strip())
    with tempfile.TemporaryDirectory(prefix="community-update-vm.", dir=os.environ["RUNNER_TEMP"]) as directory:
        root = Path(directory)
        assets = root / "assets"
        assets.mkdir()
        key = root / "update-test-private.pem"
        public_key = generate_update_key(key)
        cloud = PersonalVaultFixture()
        emit(event="fixture_setup_started")
        with https_fixture(root, assets, cloud) as (origin, served):
            emit(event="fixture_setup_passed")
            baseline, candidate, old_build, next_version, next_build, minimum_macos, assessment = build_packages(
                root, assets, origin, public_key
            )
            manifest = signed_manifest(candidate, key, public_key, origin, next_version, next_build, minimum_macos)
            checks = []
            for mode in ("cloud", "success", "rollback"):
                case_keychain_directory = root / (mode + "-keychain")
                case_keychain_directory.mkdir()
                passed = False
                try:
                    # Build tests must not leave credentials in the Keychain
                    # used by the production app in this acceptance case.
                    with fixture_keychain(case_keychain_directory) as keychain:
                        passed = scenario(
                            root, assets, served, baseline, manifest, old_build, next_build, assessment, keychain,
                            mode, origin, cloud
                        )
                except Exception as error:
                    emit(scenario=mode, outcome="blocked", reason=public_error(error))
                    passed = False
                if not passed:
                    collect_update_logs(mode)
                checks.append(passed)
            if not all(checks):
                raise SystemExit("Community updater acceptance did not pass on the stock macOS policy.")


def public_error(error):
    if isinstance(error, subprocess.CalledProcessError):
        return f"{Path(error.cmd[0]).name} exited with status {error.returncode}"
    if isinstance(error, subprocess.TimeoutExpired):
        return f"{Path(error.cmd[0]).name} timed out"
    if isinstance(error, RuntimeError):
        return str(error)
    return type(error).__name__


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        if os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted":
            emit(outcome="blocked", reason=public_error(error))
        raise SystemExit(public_error(error)) from None
