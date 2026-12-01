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
import shutil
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
REPLACEMENT_SENTINEL = "TEST-ONLY-REPLACEMENT-PERSONAL-VAULT"
TRIAL_PREFIX = ".selective-remote-community-update."
MANUAL_POLICY_EVENT = "macOS policy requires manual Community installation"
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


def enable_updates(download_directory):
    download_directory.mkdir()
    run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.autoDownloadDirectory.v1",
        "-string", download_directory)
    for preference in ("autoCheck.v1", "autoDownload.v1", "community.autoInstall.v1"):
        run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update." + preference, "-bool", "true")
    run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.settings.selected-tab.v1", "-string", "updates")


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
          const [modulePath, recordID, title, replacementTitle] = process.argv.slice(1);
          const {generateVaultKey, wrapVaultKey, encryptVaultPayload} = await import(pathToFileURL(modulePath));
          const vaultKey = await generateVaultKey();
          const wrappedKey = await wrapVaultKey(vaultKey, randomUUID() + randomUUID());
          const address = "192.0.2.118";
          const id = randomUUID();
          const updatedAt = new Date().toISOString();
          const initial = {records: [], schemaVersion: 1, tombstones: []};
          const actor = randomUUID();
          function versioned(title, version) {
            return {...initial, records: [{
              id: recordID, type: "host", version: {[actor]: version}, modifiedAt: updatedAt,
              data: {address, title, connectionType: "ssh"}
            }]};
          }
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
            material, baseline: await frame(initial, 1), updated: await frame(versioned(title, 1), 2),
            replacement: await frame(versioned(replacementTitle, 2), 3)
          }));
        """, ROOT / "cloud/public/vault-crypto.js", self.record_id, CLOUD_SENTINEL, REPLACEMENT_SENTINEL,
            capture_output=True, timeout=30).stdout)
        self.active = False
        self.current_revision = 1
        self.reads = {1: 0, 2: 0, 3: 0}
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
            self.current_revision += 1

    def close(self):
        with self.lock:
            self.active = False

    def evidence(self):
        with self.lock:
            return {
                "baseline_authenticated_read": self.reads[1] > 0,
                "updated_authenticated_read": self.reads[2] > 0,
                "replacement_authenticated_read": self.reads[3] > 0,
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
            history = {
                "/v1/vault/revisions/1": "baseline",
                "/v1/vault/revisions/2": "updated",
            }
            if path != "/v1/vault" and path not in history:
                return 404, {}
            if not secrets.compare_digest(authorization or "", "Bearer " + self.token):
                return 401, {}
            if path in history:
                self.history_reads += 1
                return 200, self.data[history[path]]
            self.reads[self.current_revision] += 1
            return 200, self.data[("baseline", "updated", "replacement")[self.current_revision - 1]]

    def applied(self, revision=2, title=CLOUD_SENTINEL):
        values = preferences()
        profiles = json.loads(values.get(CURRENT_PROFILE_KEY, b"[]"))
        return values.get(CLOUD_REVISION_KEY) == revision and any(
            profile.get("id", "").lower() == self.record_id and profile.get("friendlyName") == title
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
    run("/usr/bin/sudo", "-n", "/usr/bin/security", "add-trusted-cert", "-d", "-r", "trustRoot", "-p", "ssl",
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
        trust_removed = cleanup("remove_fixture_tls_trust", "/usr/bin/sudo", "-n", "/usr/bin/security",
                                "remove-trusted-cert", "-d", ca)
        certificate_removed = cleanup("remove_fixture_tls_certificate", "/usr/bin/sudo", "-n", "/usr/bin/security",
                                      "delete-certificate", "-Z", ca_identity, system_keychain)
        if not certificate_removed:
            raise RuntimeError("fixture TLS certificate cleanup did not complete")
        if not trust_removed:
            # The unique certificate and its temporary private key are removed.
            # GitHub destroys this runner, including its remaining trust settings.
            emit(event="fixture_tls_trust_cleanup_deferred_to_runner_teardown", certificate_removed=True)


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


def update_log_entries():
    return run(
        "/usr/bin/log", "show", "--last", "3m", "--predicate",
        'subsystem == "local.selectiveremote" AND category == "CommunityUpdate"',
        "--style", "compact", capture_output=True, text=True, timeout=20,
    ).stdout.splitlines()


def mounted_download(package):
    output = run("/usr/bin/hdiutil", "info", "-plist", capture_output=True, timeout=15).stdout
    for image in plistlib.loads(output).get("images", []):
        image_path = image.get("image-path")
        if image_path and Path(image_path).resolve() == package.resolve():
            return next((Path(entity["mount-point"]) for entity in image.get("system-entities", [])
                         if "mount-point" in entity), None)
    return None


def press_open_dmg(parent, app, package, previous_build, candidate_version):
    gui = parent / "gui"
    shutil.copytree(ROOT / "scripts/tests/community-update-ui", gui)
    try:
        result = subprocess.run([gui / "run.sh", "test", app, package, str(previous_build), candidate_version],
                                capture_output=True, timeout=240, check=False)
        if result.returncode == 0:
            volume = wait_until(lambda: mounted_download(package),
                                "Open DMG did not mount the downloaded image", timeout=20)
            emit(event="manual_open_dmg", outcome="opened_by_app_button")
            return volume
        blocker = {
            67: "desktop_accessibility_not_authorized",
            68: "open_dmg_control_unavailable",
            69: "xcuitest_could_not_attach_to_running_app",
            70: "gui_action_not_verified",
            71: "xcuitest_build_failed",
        }.get(result.returncode, "xcuitest_probe_failed")
    except (subprocess.TimeoutExpired, RuntimeError) as error:
        blocker = public_error(error)
    emit(event="manual_open_dmg", outcome="unverified", reason=blocker)
    return mounted_download(package)


def verify_stock_replacement(helper, app, package, download_url, target_build, volume, cloud):
    parent = app.parent
    replacement = parent / "replacement" / app.name
    replacement.parent.mkdir()
    if volume is None:
        with mounted(package, parent / "replacement-mount") as source:
            run("/usr/bin/ditto", source, replacement)
    else:
        try:
            run("/usr/bin/ditto", volume / app.name, replacement)
        finally:
            run("/usr/bin/hdiutil", "detach", volume, stdout=subprocess.DEVNULL, timeout=30)
    if int(app_info(replacement)["CFBundleVersion"]) != target_build:
        raise RuntimeError("copied replacement build does not match the verified DMG")
    run(helper, replacement, download_url, capture_output=True, timeout=15)
    run("/usr/bin/xattr", "-p", "com.apple.quarantine", replacement, stdout=subprocess.DEVNULL)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", replacement)

    stop_app(app)
    backup = parent / "previous-build"
    app.rename(backup)
    try:
        replacement.rename(app)
        policy = subprocess.run(["/usr/sbin/spctl", "--assess", "--type", "execute", app],
                                capture_output=True, check=False, timeout=30)
        cloud.advance()
        try:
            launch = subprocess.run(["/usr/bin/open", "-n", app], capture_output=True, check=False, timeout=20)
            launch_status = launch.returncode
        except subprocess.TimeoutExpired:
            launch_status = None
        try:
            wait_until(lambda: exact_processes(app), "replacement did not start at the installed path",
                       timeout=15)
        except RuntimeError:
            emit(event="stock_replacement_launch", outcome="installed_path_launch_not_observed",
                 build=target_build, launchservices_exit=launch_status, gatekeeper_assessment_exit=policy.returncode,
                 keychain_exercised=False)
            return
        emit(event="stock_replacement_launch", outcome="started", build=target_build,
             launchservices_exit=launch_status, gatekeeper_assessment_exit=policy.returncode)
        try:
            wait_until(lambda: exact_processes(app) and cloud.applied(3, REPLACEMENT_SENTINEL),
                       "replacement did not apply Personal Vault r3", timeout=40)
        except RuntimeError:
            emit(event="replacement_keychain_vault", outcome="unverified", build=target_build,
                 authenticated_read=cloud.evidence()["replacement_authenticated_read"])
            return
        evidence = cloud.evidence()
        if not evidence["replacement_authenticated_read"] or evidence["unexpected_cloud_mutations"]:
            raise RuntimeError("replacement did not preserve the synthetic Vault session")
        emit(event="replacement_keychain_vault", outcome="existing_session_read_and_applied",
             build=target_build, revision=3, authenticated_read=True)
    finally:
        stop_app(app)
        if app.exists():
            app.rename(replacement)
        backup.rename(app)


def verify_manual_fallback(root, assets, served, baseline, candidate, manifest, previous_build, target_build,
                           keychain, origin, cloud, helper):
    parent = root / "manual-fallback"
    parent.mkdir()
    app = parent / "Selective Remote.app"
    manifest_path = assets / "manifest.json"
    download_directory = parent / "downloads"
    downloaded_package = download_directory / candidate.name
    expected_package = json.loads(base64.b64decode(json.loads(manifest)["payload"]))
    assert expected_package["build"] == target_build
    with mounted(baseline, parent / "baseline-mount") as source:
        run("/usr/bin/ditto", source, app)
    original_executable = hashlib.sha256((app / EXECUTABLE).read_bytes()).hexdigest()

    try:
        cloud.seed(app, keychain, origin)
        run("/usr/bin/open", "-n", app)
        wait_until(lambda: exact_processes(app), "baseline app did not launch")
        old_profiles = json.loads(wait_until(
            lambda: preferences().get(CURRENT_PROFILE_KEY), "baseline profile did not migrate"
        ))
        wait_until(lambda: preferences().get(CLOUD_REVISION_KEY) == 1
                   and cloud.evidence()["baseline_authenticated_read"],
                   "baseline did not read the original Personal Vault over TLS", timeout=35)
        emit(scenario="manual_fallback", event="baseline_cloud_access_verified", revision=1)
        stop_app(app)

        enable_updates(download_directory)
        manifest_path.write_text(manifest)
        served_start = len(served)
        run("/usr/bin/open", "-n", app)
        previous_pid = next(iter(wait_until(
            lambda: exact_processes(app), "the previous app did not relaunch"
        )))

        def unchanged_app():
            processes = exact_processes(app)
            if set(processes) != {previous_pid} or int(app_info(app)["CFBundleVersion"]) != previous_build:
                raise RuntimeError("the running app changed despite the expected pre-handoff refusal")
            if "--selective-remote-community-update-restored" in processes[previous_pid]:
                raise RuntimeError("a restored app is not evidence of a pre-handoff refusal")
            for staging in parent.glob(TRIAL_PREFIX + "*"):
                if any((staging / name).exists() for name in ("ticket.json", "install.sh", "previous.app")):
                    raise RuntimeError("an automatic replacement trial began")
            return True

        def check_download():
            unchanged_app()
            return downloaded_package.is_file() and not downloaded_package.is_symlink()

        wait_until(check_download, "the Community DMG was not downloaded", timeout=75)

        def refusal_logged():
            unchanged_app()
            refusal = any(
                f"[{previous_pid}:" in line and MANUAL_POLICY_EVENT in line for line in update_log_entries()
            )
            return refusal and expected_package["sha256"] in preferences().get(
                "SelectiveRemote.update.manualCommunityUpdateDigests.v1", []
            )

        wait_until(refusal_logged, "macOS policy refusal was not reported by the running app", timeout=40)
        manifest_path.unlink(missing_ok=True)
        cloud.advance()
        wait_until(lambda: unchanged_app() and cloud.applied(),
                   "the unchanged app did not apply the encrypted Personal Vault r2", timeout=40)
        unchanged_app()
        if any(parent.glob(TRIAL_PREFIX + "*")):
            raise RuntimeError("the staging directory was not removed after policy refusal")

        actual_digest = hashlib.sha256(downloaded_package.read_bytes()).hexdigest()
        downloaded_and_verified = (
            downloaded_package.stat().st_size == expected_package["byteCount"]
            and actual_digest == expected_package["sha256"]
            and any(path == "/" + candidate.name and code == 200 for path, code in served[served_start:])
        )
        if not downloaded_and_verified:
            raise RuntimeError("the retained DMG did not match the signed manifest")
        if hashlib.sha256((app / EXECUTABLE).read_bytes()).hexdigest() != original_executable:
            raise RuntimeError("the previous app executable changed")
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)

        current_profiles = json.loads(preferences().get(CURRENT_PROFILE_KEY, b"null"))
        evidence = cloud.evidence()
        if not (all(profile in (current_profiles or []) for profile in old_profiles)
                and evidence["baseline_authenticated_read"] and evidence["updated_authenticated_read"]
                and evidence["unexpected_cloud_mutations"] == 0):
            raise RuntimeError("the previous app did not preserve and update the synthetic Vault")
        emit(scenario="manual_fallback", outcome="manual_install_required", previous_build=previous_build,
             candidate_build=target_build, policy_message_from_previous_pid=True, same_pid=True,
             original_executable_preserved=True, verified_dmg_retained=downloaded_and_verified,
             automatic_trial_started=False, cloud_revision_applied=2, cloud_applying_build=previous_build,
             profiles_preserved=True, **evidence)
        volume = press_open_dmg(parent, app, downloaded_package, previous_build, expected_package["version"])
        verify_stock_replacement(helper, app, downloaded_package, expected_package["downloadURL"],
                                 target_build, volume, cloud)
    finally:
        stop_app(app)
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
    stock_policy = (gatekeeper.stdout + gatekeeper.stderr).strip()
    emit(event="runner_started", architecture=architecture, macos=read("/usr/bin/sw_vers", "-productVersion"),
         stock_gatekeeper=stock_policy)
    if gatekeeper.returncode != 0 or stock_policy != "assessments enabled":
        raise RuntimeError("the manual fallback requires enabled stock Gatekeeper assessments")
    with tempfile.TemporaryDirectory(prefix="community-update-vm.", dir=os.environ["RUNNER_TEMP"]) as directory:
        root = Path(directory)
        assets = root / "assets"
        assets.mkdir()
        key = root / "update-test-private.pem"
        public_key = generate_update_key(key)
        cloud = PersonalVaultFixture()
        helper = root / "community-update-quarantine"
        run("xcrun", "swiftc", ROOT / "scripts/tests/community_update_quarantine.swift", "-o", helper)
        emit(event="fixture_setup_started")
        with https_fixture(root, assets, cloud) as (origin, served):
            emit(event="fixture_setup_passed")
            baseline, candidate, old_build, next_version, next_build, minimum_macos, assessment = build_packages(
                root, assets, origin, public_key
            )
            if assessment != 3:
                raise RuntimeError("the Community candidate did not reproduce stock Gatekeeper rejection")
            manifest = signed_manifest(candidate, key, public_key, origin, next_version, next_build, minimum_macos)
            case_keychain_directory = root / "manual-keychain"
            case_keychain_directory.mkdir()
            try:
                with fixture_keychain(case_keychain_directory) as keychain:
                    verify_manual_fallback(
                        root, assets, served, baseline, candidate, manifest, old_build, next_build,
                        keychain, origin, cloud, helper
                    )
            except Exception:
                try:
                    emit(scenario="manual_fallback", event="community_update_log", entries=update_log_entries()[-15:])
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
                    emit(scenario="manual_fallback", event="community_update_log_unavailable", reason=public_error(error))
                raise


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
