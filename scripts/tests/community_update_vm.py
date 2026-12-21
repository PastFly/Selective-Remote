#!/usr/bin/env python3
"""Verify a packaged Community update on a disposable macOS guest.

Hosted CI stops at an independently verified pending handoff if consent is required.
Use --operator-guest from a fresh ARM Virtualization.framework guest's console
to test the real macOS confirmation. Use a disposable guest copy or snapshot.
The fixture uses a temporary mock Keychain and a loopback TLS root. Reset the guest snapshot after the run.
"""

import argparse
import base64
import fcntl
import hashlib
import json
import os
import plistlib
import pwd
import re
import secrets
import select
import shutil
import signal
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from contextlib import contextmanager
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

BUNDLE_ID = "local.selectiveremote"
INSTALL_PATH = Path("/Applications/Selective Remote.app")
RECOVERY_SHORTCUT_NAME = "Selective Remote Update.command"
EXECUTABLE = "Contents/MacOS/SelectiveRemote"
UPDATE_HELPER = "Contents/Helpers/SelectiveRemoteCommunityUpdate"
PROFILE_KEY = "SelectiveRemote.connectionProfiles.v2"
CURRENT_PROFILE_KEY = "SelectiveRemote.native032.connectionProfiles.v2"
VAULT_SERVICE = "local.selectiveremote.credentials.unified.v2"
MIGRATION_SERVICE = VAULT_SERVICE + "-migration"
VAULT_ACCOUNT = "credential-vault"
CLOUD_ENDPOINT_KEY = "SelectiveRemote.cloud.endpoint.v1"
CLOUD_DEVICE_KEY = "SelectiveRemote.cloud.device-id.v1"
CLOUD_REVISION_KEY = "SelectiveRemote.cloud.personal-vault-sync-revision.v1"
CLOUD_SENTINEL = "TEST-ONLY-UPDATED-PERSONAL-VAULT"
CLOUD_REPLACEMENT_SENTINEL = "TEST-ONLY-AFTER-COMMUNITY-UPDATE"
ROOT = Path(__file__).resolve().parents[2]
REPORT_PATH = None
OPERATOR_TIMEOUT = 300


def run(*arguments, timeout=90, **kwargs):
    return subprocess.run(arguments, check=True, timeout=timeout, **kwargs)


def emit(**event):
    line = json.dumps(event, sort_keys=True)
    print(line, flush=True)
    if REPORT_PATH is not None:
        with REPORT_PATH.open("a", encoding="utf-8") as file:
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


def executable_processes(executable):
    result = subprocess.run(
        ["/usr/bin/pgrep", "-x", executable.name], capture_output=True, text=True, check=False
    )
    canonical = str(executable)
    processes = set()
    for process in result.stdout.split():
        if not process.isdecimal():
            continue
        path = subprocess.run(
            ["/bin/ps", "-p", process, "-o", "comm="], capture_output=True, text=True, check=False
        ).stdout.strip()
        if path in (canonical, "/System/Volumes/Data" + canonical):
            processes.add(int(process))
    return processes


def exact_processes(app):
    return executable_processes(app / EXECUTABLE)


def replacement_processes(app):
    executable = app / EXECUTABLE
    result = subprocess.run(
        ["/usr/bin/pgrep", "-u", str(os.getuid()), "-x", executable.name],
        capture_output=True, text=True, check=False,
    )
    if result.returncode not in (0, 1):
        raise RuntimeError("the replacement process could not be inspected")
    processes = {}
    for value in result.stdout.split():
        pid = int(value)
        path = Path(read("/bin/ps", "-p", value, "-o", "comm="))
        bundle = path.parents[2]
        if path != bundle / EXECUTABLE or bundle.name != app.name:
            raise RuntimeError("another copy of the fixture app is running")
        if bundle not in (app, Path("/System/Volumes/Data" + str(app))) and "AppTranslocation" not in bundle.parts:
            raise RuntimeError("the launched bundle has an unexpected location")
        processes[pid] = bundle
    return processes


def process_exited(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def wait_until(function, description, timeout=20, interval=0.05):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = function()
        if result:
            return result
        time.sleep(interval)
    raise RuntimeError(description)


def stop_app(app):
    active = exact_processes(app)
    for pid in active:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    wait_until(lambda: not exact_processes(app), "fixture app did not exit")


def enable_updates(download_directory, channel):
    download_directory.mkdir()
    run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.autoDownloadDirectory.v1",
        "-string", download_directory)
    run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.channel.v1", "-string", channel)
    for preference in ("autoCheck.v1", "autoDownload.v1"):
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
def fixture_keychain(root, operator_guest=False):
    security = "/usr/bin/security"
    if not operator_guest:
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
        complete = []
        if not operator_guest:
            complete = [
                cleanup("restore_default_keychain", security, "default-keychain", "-d", "user", "-s", previous_default),
                cleanup("restore_keychain_search", security, "list-keychains", "-d", "user", "-s", *previous_search),
            ]
        complete.append(cleanup("delete_fixture_keychain", security, "delete-keychain", path))
        if operator_guest:
            emit(event="operator_guest_snapshot_reset_required")
        if not all(complete):
            raise RuntimeError("fixture Keychain cleanup did not complete")


def write_vault_fixture(app, replacement, keychain, fixture):
    for service, value in [(VAULT_SERVICE, fixture), (MIGRATION_SERVICE, "committed")]:
        stage = "vault_data" if service == VAULT_SERVICE else "vault_commit_marker"
        emit(scenario="cloud", event="fixture_keychain_seed_started", stage=stage)
        run("/usr/bin/security", "add-generic-password", "-a", VAULT_ACCOUNT, "-s", service,
            "-w", value, "-T", app / EXECUTABLE, "-T", replacement / EXECUTABLE,
            keychain, capture_output=True, timeout=20)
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
          const updated = {...initial, records: [{
            id: recordID, type: "host", version: {[actor]: 1}, modifiedAt: updatedAt,
            data: {address, title, connectionType: "ssh"}
          }]};
          const updatedRecord = updated.records[0];
          const replacement = {...updated, records: [{
            ...updatedRecord, version: {[actor]: 2}, data: {...updatedRecord.data, title: replacementTitle}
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
            material, baseline: await frame(initial, 1), updated: await frame(updated, 2),
            replacement: await frame(replacement, 3)
          }));
        """, ROOT / "cloud/public/vault-crypto.js", self.record_id, CLOUD_SENTINEL, CLOUD_REPLACEMENT_SENTINEL,
            capture_output=True, timeout=30).stdout)
        self.active = False
        self.current_revision = 1
        self.reads = {1: 0, 2: 0, 3: 0}
        self.history_reads = 0
        self.unexpected_mutations = 0

    def seed(self, app, replacement, keychain, origin):
        def json_b64(value):
            return base64.b64encode(json.dumps(value).encode()).decode("ascii")

        envelope = {
            "sessionToken": self.token,
            "personalVaultKeyMaterials": {self.device_id: json_b64(self.data["material"])},
        }
        # Limit the disposable Keychain ACL to these two exact fixture executables.
        fixture = {"\u001eprotected-data\u001fcloud-secure-envelope.v1\u001f" + origin: json_b64(envelope)}
        write_vault_fixture(app, replacement, keychain, json.dumps(fixture))
        for name, value in [(CLOUD_ENDPOINT_KEY, origin), (CLOUD_DEVICE_KEY, self.device_id)]:
            run("/usr/bin/defaults", "write", BUNDLE_ID, name, "-string", value)
        for name in (PROFILE_KEY, CURRENT_PROFILE_KEY):
            run("/usr/bin/defaults", "write", BUNDLE_ID, name, "-data", b"[]".hex())
        run("/usr/bin/defaults", "write", BUNDLE_ID, "SelectiveRemote.update.autoCheck.v1", "-bool", "false")
        with self.lock:
            self.active = True

    def publish_update(self):
        with self.lock:
            self.current_revision = 2

    def publish_replacement_update(self):
        with self.lock:
            if self.current_revision != 2:
                raise RuntimeError("expected revision 2 before publishing the replacement Vault revision")
            self.current_revision = 3

    def close(self):
        with self.lock:
            self.active = False

    def authenticated_current_reads(self):
        with self.lock:
            return self.reads[self.current_revision]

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
            current = path == "/v1/vault"
            revision = self.current_revision if current else {
                "/v1/vault/revisions/1": 1,
                "/v1/vault/revisions/2": 2,
                "/v1/vault/revisions/3": 3,
            }.get(path)
            if revision is None or revision > self.current_revision:
                return 404, {}
            if not secrets.compare_digest(authorization or "", "Bearer " + self.token):
                return 401, {}
            if current:
                self.reads[revision] += 1
            else:
                self.history_reads += 1
            return 200, self.data[("baseline", "updated", "replacement")[revision - 1]]

    def applied(self, revision=2):
        title = {2: CLOUD_SENTINEL, 3: CLOUD_REPLACEMENT_SENTINEL}[revision]
        values = preferences()
        profiles = json.loads(values.get(CURRENT_PROFILE_KEY, b"[]"))
        return values.get(CLOUD_REVISION_KEY) == revision and any(
            profile.get("id", "").lower() == self.record_id and profile.get("friendlyName") == title
            for profile in profiles
        )


def verify_post_install_vault(cloud, same_replacement):
    if not same_replacement() or not cloud.applied():
        raise RuntimeError("the verified replacement did not retain the applied Vault revision")
    # Revision 3 is unavailable until the previous process has exited and the replacement is verified.
    cloud.publish_replacement_update()
    wait_until(lambda: same_replacement() and cloud.authenticated_current_reads() > 0 and cloud.applied(3),
               "the verified replacement did not authenticate and apply Vault revision 3", timeout=90, interval=0.25)
    if cloud.evidence()["unexpected_cloud_mutations"] != 0:
        raise RuntimeError("the replacement unexpectedly wrote to the synthetic Cloud")


class FixtureHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, directory, served, cloud, download_hold, **kwargs):
        self.served = served
        self.cloud = cloud
        self.download_hold = download_hold
        super().__init__(*args, directory=directory, **kwargs)

    def do_GET(self):
        if self.path.startswith("/v1/"):
            self.serve_cloud("GET")
        else:
            super().do_GET()

    def copyfile(self, source, outputfile):
        if self.download_hold and self.path.endswith(".dmg"):
            started, release = self.download_hold
            outputfile.write(source.read(65_536))
            started.set()
            if not release.wait(timeout=55):
                return
        super().copyfile(source, outputfile)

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
def https_fixture(root, assets, cloud, hold_package_download=False):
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
    download_hold = (threading.Event(), threading.Event()) if hold_package_download else None
    try:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(leaf, leaf_key)
        def handler(*args, **kwargs):
            return FixtureHandler(*args, directory=assets, served=served, cloud=cloud,
                                  download_hold=download_hold, **kwargs)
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
                yield origin, served, download_hold
            finally:
                if download_hold:
                    download_hold[1].set()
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


def build_packages(root, assets, origin, private_key, public_key):
    environment = os.environ.copy()
    environment.update({
        "SELECTIVEREMOTE_RELEASE_MODE": "community",
        "SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY": public_key,
        "SELECTIVEREMOTE_COMMUNITY_UPDATE_FEED_URL": origin + "/stable.json",
        "SELECTIVEREMOTE_COMMUNITY_PRERELEASE_UPDATE_FEED_URL": origin + "/prerelease.json",
        "SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH": "1",
    })
    emit(event="package_build_started")
    run("./scripts/build_app.sh", cwd=ROOT, env=environment, timeout=2100)
    emit(event="baseline_package_built")
    first = ROOT / "dist/Selective Remote.app"
    info = app_info(first)
    version = info["CFBundleShortVersionString"]
    build = int(info["CFBundleVersion"])
    baseline = ROOT / f"dist/SelectiveRemote-{version}-arm64.dmg"
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", first)
    major, minor, patch = map(int, version.split("."))
    candidates = {}
    for channel, offset, suffix in (("stable", 1, ""), ("prerelease", 2, "-beta.1")):
        number = f"{major}.{minor}.{patch + offset}"
        release_version = number + suffix
        candidate = package_candidate(root, assets, first, channel, number, release_version, build + offset)
        manifest_path = assets / f"{channel}.json"
        manifest_path.write_text(read(
            "node", ROOT / "scripts/sign_community_update.mjs", "--key", private_key,
            "--expected-public-key", public_key, "--dmg", candidate, "--channel", channel,
            "--bundle-id", BUNDLE_ID, "--version", number, "--release-version", release_version,
            "--build", str(build + offset), "--minimum-macos", info["LSMinimumSystemVersion"],
            "--storage-epoch", "1", "--download-url", origin + "/" + candidate.name,
        ))
        candidates[channel] = candidate
    emit(event="packages_verified", baseline_build=build, channels=list(candidates))
    return baseline, build, candidates


def package_candidate(root, assets, first, channel, version, release_version, build):
    staged = root / channel
    staged.mkdir()
    second = staged / first.name
    run("/usr/bin/ditto", first, second)
    info = app_info(second)
    info["CFBundleShortVersionString"] = version
    info["CFBundleVersion"] = str(build)
    info["SelectiveRemoteReleaseVersion"] = release_version
    (second / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    run("/usr/bin/codesign", "--force", "--sign", "-", "--preserve-metadata=entitlements,flags,identifier", second)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", second)
    if hashlib.sha256((second / EXECUTABLE).read_bytes()).digest() == hashlib.sha256(
        (first / EXECUTABLE).read_bytes()
    ).digest():
        raise RuntimeError("candidate did not receive a distinct ad-hoc signature")
    candidate = assets / f"SelectiveRemote-{release_version}-arm64.dmg"
    run("/usr/bin/hdiutil", "create", "-quiet", "-format", "UDZO", "-srcfolder", staged,
        "-volname", "Selective Remote Community Fixture", candidate)
    run("/usr/bin/hdiutil", "verify", candidate, stdout=subprocess.DEVNULL)
    return candidate


def mounted_update_images(package):
    output = run("/usr/bin/hdiutil", "info", "-plist", capture_output=True, timeout=15).stdout
    mountpoints = set()
    for image in plistlib.loads(output).get("images", []):
        image_path = image.get("image-path")
        if not image_path:
            continue
        path = Path(image_path).resolve()
        if path == package.resolve() or (
            path.name == "Update.dmg" and path.parent.name.startswith("selective-remote-community-")
        ):
            mountpoints.update(
                Path(entity["mount-point"]) for entity in image.get("system-entities", [])
                if "mount-point" in entity
            )
    return mountpoints


def cdhash(app):
    result = run("/usr/bin/codesign", "-d", "--verbose=4", app, capture_output=True, text=True)
    matches = re.findall(r"^CDHash=([a-f0-9]{40})$", result.stderr, flags=re.MULTILINE)
    if len(matches) != 1:
        raise RuntimeError("fixture code directory identity was unavailable")
    return matches[0]


def verify_bundle_identity(app, expected_cdhash, expected_build):
    if app.is_symlink() or not app.is_dir() or int(app_info(app)["CFBundleVersion"]) != expected_build:
        raise RuntimeError("the application bundle did not match the expected installed build")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R", f'=cdhash H"{expected_cdhash}"', app)


def install_work_entries(app):
    return set(app.parent.glob(".selective-remote-update.*"))


def installed_file_identity(app):
    info = app.lstat()
    if not stat.S_ISDIR(info.st_mode):
        raise RuntimeError("the installed fixture is not a regular application directory")
    return info.st_dev, info.st_ino


@contextmanager
def require_idle_storage_lease():
    lock = Path.home() / "Library/Application Support/Selective Remote/CredentialLocks/native-app.lock"
    descriptor = os.open(lock, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
            raise RuntimeError("fixture storage lease identity was invalid")
        try:
            fcntl.flock(descriptor, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("a running application owns the storage writer lease") from error
        yield
    finally:
        os.close(descriptor)


def verify_pending_handoff(app, entries, previous_cdhash, previous_build, previous_pid, expected_identity):
    if len(entries) != 1:
        raise RuntimeError("expected exactly one pending update transaction")
    work = next(iter(entries))
    work_info = work.lstat()
    if not stat.S_ISDIR(work_info.st_mode) or work_info.st_uid != os.getuid() or work_info.st_mode & 0o077:
        raise RuntimeError("pending update directory was not private")
    if installed_file_identity(app) != expected_identity:
        raise RuntimeError("the candidate changed before pending handoff verification")
    expected = work / "Expected"
    expected_info = expected.lstat()
    if (
        not stat.S_ISREG(expected_info.st_mode) or expected_info.st_uid != os.getuid()
        or expected_info.st_mode & 0o077 or expected_info.st_nlink != 1 or expected_info.st_size > 64
    ):
        raise RuntimeError("the pending transaction did not identify the installed candidate")
    shortcut = app.with_name(RECOVERY_SHORTCUT_NAME)
    resume = work / "Resume.command"
    shortcut_info = shortcut.lstat()
    if (not stat.S_ISLNK(shortcut_info.st_mode) or shortcut_info.st_uid != os.getuid()
            or os.readlink(shortcut) != str(resume)):
        raise RuntimeError("the recovery shortcut did not name this pending update's command")
    resume_info = resume.lstat()
    if (not stat.S_ISREG(resume_info.st_mode) or resume_info.st_uid != os.getuid()
            or stat.S_IMODE(resume_info.st_mode) != 0o700 or resume_info.st_nlink != 1):
        raise RuntimeError("the pending recovery command was not an owner-only executable")
    previous = work / "Previous.app"
    verify_bundle_identity(previous, previous_cdhash, previous_build)
    helper = work / "UpdateHandoff"
    if helper.is_symlink() or not helper.is_file():
        raise RuntimeError("the pending transaction has no recovery helper")
    run("/usr/bin/codesign", "--verify", "--strict", helper)
    if cdhash(helper) != cdhash(previous / UPDATE_HELPER):
        raise RuntimeError("the pending transaction recovery helper identity is invalid")
    if expected.read_text(encoding="ascii").strip() != read(helper, "identity", app):
        raise RuntimeError("the pending receipt does not identify the installed fixture")
    wait_until(lambda: executable_processes(helper), "the verified recovery helper is unavailable", timeout=15)
    with require_idle_storage_lease():
        if not process_exited(previous_pid) or any(os.path.lexists(work / name) for name in ("Initializing", "Started")):
            raise RuntimeError("the pending state did not preserve an idle storage handoff")


@contextmanager
def observe_startup_backup(app, prior_work):
    """Watch for the original bundle still in recovery when the Started receipt appears."""
    previous_identity = installed_file_identity(app)
    observed = set()
    stop = threading.Event()

    def watch():
        while not stop.is_set():
            for work in install_work_entries(app) - prior_work:
                try:
                    marker = (work / "Started").lstat()
                    if (stat.S_ISREG(marker.st_mode) and marker.st_uid == os.getuid()
                            and stat.S_IMODE(marker.st_mode) == 0o600 and marker.st_nlink == 1
                            and installed_file_identity(work / "Previous.app") == previous_identity):
                        observed.add(installed_file_identity(app))
                        return
                except (OSError, RuntimeError):
                    # The installer can publish or retire the transaction between observations.
                    continue
            stop.wait(0.025)

    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    try:
        yield observed
    finally:
        stop.set()
        watcher.join()


def press_install(gui, fixture_arguments):
    result = subprocess.run(
        [gui / "run.sh", "test", *fixture_arguments],
        capture_output=True, timeout=240, check=False
    )
    if result.returncode == 0:
        receipt = result.stdout.strip()
        ready = re.fullmatch(rb"INSTALL_UI_CANDIDATE_WINDOW_READY pid=([1-9][0-9]*)", receipt)
        if ready:
            return "relaunched", int(ready.group(1))
        if receipt == b"INSTALL_UI_CANDIDATE_NOT_READY":
            return "handoff_pending", None
    blocker = {
        67: "desktop_accessibility_not_authorized",
        68: "sidebar_install_control_unavailable",
        69: "xcuitest_could_not_attach_to_running_app",
        70: "replacement_not_installed_after_previous_exit",
        71: "xcuitest_build_failed",
        72: "unexpected_modal_update_window",
    }.get(result.returncode, "xcuitest_probe_failed")
    raise RuntimeError(f"Community install acceptance failed: {blocker}")


def operator_install(app, previous_pid, candidate_build):
    print(
        "In the guest, click Install in the Selective Remote sidebar. "
        "Wait for the fixture to verify the installed update before confirming any macOS prompt.",
        flush=True,
    )

    def transferred():
        if not process_exited(previous_pid) or app.is_symlink():
            return False
        try:
            return int(app_info(app)["CFBundleVersion"]) == candidate_build
        except FileNotFoundError:
            return False

    wait_until(transferred, "the operator did not reach a transferred update in the guest",
               timeout=OPERATOR_TIMEOUT, interval=0.5)
    return "handoff_pending", None


def wait_for_operator_confirmation():
    print(
        "The installed update and its backup were verified. If macOS offers to open this exact fixture, "
        "confirm in its native prompt or in System Settings → Privacy & Security → Open Anyway. "
        "For a damage or malware alert, leave the update blocked. "
        "After the new Selective Remote window opens, type OPENED here and press Return.",
        flush=True,
    )
    if not select.select([sys.stdin], [], [], OPERATOR_TIMEOUT)[0] or sys.stdin.readline().strip().casefold() != "opened":
        raise RuntimeError("the operator did not report opening the verified fixture")


def emit_install_observation(app, package, previous_pid, previous_build, candidate_build):
    installed_build = None
    assessment_code = None
    quarantined = False
    if (app / "Contents/Info.plist").is_file():
        installed_build = int(app_info(app)["CFBundleVersion"])
        try:
            assessment_code = subprocess.run(
                ["/usr/sbin/spctl", "--assess", "--type", "execute", app],
                capture_output=True, timeout=8, check=False
            ).returncode
        except subprocess.TimeoutExpired:
            pass
        quarantined = subprocess.run(
            ["/usr/bin/xattr", "-p", "com.apple.quarantine", app],
            capture_output=True, timeout=8, check=False
        ).returncode == 0
    running = exact_processes(app)
    emit(event="install_incomplete", candidate_at_destination=installed_build == candidate_build,
         previous_build_at_destination=installed_build == previous_build,
         previous_pid_running=not process_exited(previous_pid), running_at_destination=len(running),
         candidate_quarantined=installed_build == candidate_build and quarantined,
         executable_assessment_exit_code=assessment_code, original_dmg_retained=package.is_file())


def verify_channel(root, assets, served, baseline, candidates, previous_build, keychain, origin, cloud, channel,
                   download_hold=None, operator_guest=False):
    parent = root / "installed"
    parent.mkdir()
    app = INSTALL_PATH
    shortcut = app.with_name(RECOVERY_SHORTCUT_NAME)
    if os.path.lexists(app) or os.path.lexists(shortcut):
        raise RuntimeError("the fixture app or recovery shortcut path is already occupied")
    prior_work = install_work_entries(app)
    candidate = candidates[channel]
    envelope = json.loads((assets / f"{channel}.json").read_text())
    manifest = json.loads(base64.b64decode(envelope["payload"], validate=True))
    candidate_version = manifest.get("releaseVersion")
    if candidate_version is None:
        candidate_version = manifest["version"]
    download_directory = parent / "downloads"
    downloaded_package = download_directory / candidate.name
    with mounted(baseline, parent / "baseline-mount") as app_on_image:
        run("/usr/bin/ditto", app_on_image, app)
    original_executable = hashlib.sha256((app / EXECUTABLE).read_bytes()).hexdigest()
    previous_cdhash = cdhash(app)
    preserve_for_vm_teardown = False
    verified_replacement = None

    try:
        with mounted(candidate, parent / "candidate-keychain-mount") as replacement:
            run("/usr/bin/codesign", "--verify", "--deep", "--strict", replacement)
            candidate_cdhash = cdhash(replacement)
            cloud.seed(app, replacement, keychain, origin)
        run("/usr/bin/open", "-n", app)
        wait_until(lambda: exact_processes(app), "baseline app did not launch")
        old_profiles = json.loads(wait_until(
            lambda: preferences().get(CURRENT_PROFILE_KEY), "baseline profile did not migrate"
        ))
        wait_until(lambda: preferences().get(CLOUD_REVISION_KEY) == 1
                   and cloud.evidence()["baseline_authenticated_read"],
                   "baseline did not read the original Personal Vault over TLS", timeout=35)
        emit(event="baseline_cloud_access_verified", channel=channel, revision=1)
        stop_app(app)

        enable_updates(download_directory, channel)
        language, theme = ("russian", "dark") if channel == "stable" else ("english", "light")
        settings = {"SelectiveRemote.applicationLanguage.v1": language,
                    "SelectiveRemote.appearance.theme.v1": theme}
        for key, value in settings.items():
            run("/usr/bin/defaults", "write", BUNDLE_ID, key, "-string", value)
        gui = parent / "gui"
        fixture_arguments = [app, candidate, str(previous_build), str(manifest["build"]), candidate_version, language]
        if download_hold:
            shutil.copytree(ROOT / "scripts/tests/community-update-ui", gui)
            run(gui / "run.sh", "build-for-testing", *fixture_arguments, capture_output=True, timeout=120)
        served_start = len(served)
        run("/usr/bin/open", "-n", app)
        previous_pid = next(iter(wait_until(
            lambda: exact_processes(app), "the previous app did not relaunch"
        )))

        def unchanged_app():
            if exact_processes(app) != {previous_pid} or int(app_info(app)["CFBundleVersion"]) != previous_build:
                raise RuntimeError("the running app or installed build changed before the user clicked Install")
            return True

        if download_hold:
            try:
                started, release = download_hold
                if not started.wait(timeout=45):
                    raise RuntimeError("the guest did not request an update image")
                observation = run(gui / "run.sh", "observe-download", *fixture_arguments,
                                  capture_output=True, timeout=45)
                if observation.stdout.strip() != b"SIDEBAR_DOWNLOAD_WITHOUT_MODAL" or downloaded_package.exists():
                    raise RuntimeError("the sidebar was not verified during a partial download")
                emit(event="sidebar_download_observed", channel=channel, compact_indicator=True, update_modal=False)
            finally:
                release.set()

        wait_until(lambda: unchanged_app() and downloaded_package.is_file() and not downloaded_package.is_symlink(),
                   "the expected Community DMG was not downloaded", timeout=75)
        requests = served[served_start:]
        expected_feeds = {"/stable.json"}
        if channel == "prerelease":
            expected_feeds.add("/prerelease.json")
        seen_feeds = {route for route, status in requests if route in {"/stable.json", "/prerelease.json"} and status == 200}
        seen_images = {route for route, status in requests if route.endswith(".dmg") and status == 200}
        if seen_feeds != expected_feeds or seen_images != {"/" + candidate.name}:
            raise RuntimeError("the update client did not isolate the selected Community channel")
        if (downloaded_package.stat().st_size != manifest["byteCount"]
                or hashlib.sha256(downloaded_package.read_bytes()).hexdigest() != manifest["sha256"]):
            raise RuntimeError("the downloaded DMG did not match the signed manifest")
        run("/usr/bin/xattr", "-p", "com.apple.quarantine", downloaded_package, capture_output=True)
        emit(event="channel_download", channel=channel, signed_feeds=sorted(seen_feeds),
             version=candidate_version, build=manifest["build"], dmg_sha256=manifest["sha256"],
             verified_dmg_retained=True,
             quarantine_preserved=True)

        cloud.publish_update()
        wait_until(lambda: unchanged_app() and cloud.applied(),
                   "the unchanged app did not apply the encrypted Personal Vault r2", timeout=40)
        unchanged_app()
        if hashlib.sha256((app / EXECUTABLE).read_bytes()).hexdigest() != original_executable:
            raise RuntimeError("the previous app executable changed")
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)

        current_profiles = json.loads(preferences().get(CURRENT_PROFILE_KEY, b"null"))
        evidence = cloud.evidence()
        if not (all(profile in (current_profiles or []) for profile in old_profiles)
                and evidence["baseline_authenticated_read"] and evidence["updated_authenticated_read"]
                and evidence["unexpected_cloud_mutations"] == 0):
            raise RuntimeError("the previous app did not preserve and update the synthetic Vault")
        emit(event="vault_continuity", channel=channel, cloud_revision_applied=2,
             cloud_applying_build=previous_build, same_pid=True, profiles_preserved=True, **evidence)
        if install_work_entries(app) != prior_work or os.path.lexists(shortcut):
            raise RuntimeError("a fixture update transaction or recovery shortcut appeared before Install")
        if mounted_update_images(downloaded_package):
            raise RuntimeError("a fixture update image was mounted before Install")
        try:
            if operator_guest:
                outcome, window_pid = operator_install(app, previous_pid, manifest["build"])
            else:
                with observe_startup_backup(app, prior_work) as startup_with_backup:
                    outcome, window_pid = press_install(gui, fixture_arguments)
        except RuntimeError:
            emit_install_observation(app, downloaded_package, previous_pid, previous_build, manifest["build"])
            raise
        preserve_for_vm_teardown = outcome == "handoff_pending"
        if (not downloaded_package.is_file() or hashlib.sha256(downloaded_package.read_bytes()).hexdigest()
                != manifest["sha256"]):
            raise RuntimeError("installation did not retain the verified Community image")
        run("/usr/bin/xattr", "-p", "com.apple.quarantine", downloaded_package, capture_output=True)
        if json.loads(preferences().get(CURRENT_PROFILE_KEY, b"null")) != current_profiles:
            raise RuntimeError("installation changed the fixture profile collection")
        if not process_exited(previous_pid):
            raise RuntimeError("the previous application still runs")
        installed_identity = installed_file_identity(app)
        backup_observed_at_startup = not operator_guest and installed_identity in startup_with_backup
        verify_bundle_identity(app, candidate_cdhash, manifest["build"])
        run("/usr/bin/xattr", "-p", "com.apple.quarantine", app, capture_output=True)
        if mounted_update_images(downloaded_package):
            raise RuntimeError("the downloaded or private staged update image is still mounted")
        if outcome == "handoff_pending":
            verify_pending_handoff(
                app, install_work_entries(app) - prior_work, previous_cdhash, previous_build, previous_pid,
                installed_identity
            )
            if cloud.evidence()["unexpected_cloud_mutations"] != 0:
                raise RuntimeError("the pending update wrote to the fixture Cloud")
            emit(event="community_install", channel=channel, outcome="verified_safe_pending_handoff",
                 version=candidate_version, language=language, configured_theme=theme,
                 previous_pid_exited=True, verified_dmg_retained=True, quarantine_preserved=True,
                 previous_bundle_retained=True, profiles_preserved=True, storage_writer_absent=True,
                 verified_recovery_helper_running=True, verified_recovery_shortcut_retained=True)
            if not operator_guest:
                return
            wait_for_operator_confirmation()
            require_stock_gatekeeper()
        wait_until(lambda: install_work_entries(app) <= prior_work and not os.path.lexists(shortcut),
                   "the backup and recovery shortcut were not retired after the verified replacement opened its window")
        running = replacement_processes(app)
        if len(running) != 1 or previous_pid in running or (window_pid is not None and set(running) != {window_pid}):
            raise RuntimeError("the process with the verified replacement window is not the sole running application")
        pid, running_bundle = next(iter(running.items()))
        verify_bundle_identity(running_bundle, candidate_cdhash, manifest["build"])
        verified_replacement = (pid, running_bundle)
        if installed_file_identity(app) != installed_identity:
            raise RuntimeError("the installed candidate changed before startup confirmation")
        verify_bundle_identity(app, candidate_cdhash, manifest["build"])
        def same_replacement():
            return replacement_processes(app) == running

        verify_post_install_vault(cloud, same_replacement)
        if installed_file_identity(app) != installed_identity or not same_replacement():
            raise RuntimeError("the verified replacement changed during its Vault check")
        verify_bundle_identity(app, candidate_cdhash, manifest["build"])
        verify_bundle_identity(running_bundle, candidate_cdhash, manifest["build"])
        if install_work_entries(app) != prior_work or os.path.lexists(shortcut) or not process_exited(previous_pid):
            raise RuntimeError("the replacement did not leave a clean installation")
        if (not downloaded_package.is_file() or hashlib.sha256(downloaded_package.read_bytes()).hexdigest()
                != manifest["sha256"]):
            raise RuntimeError("the verified Community image changed during replacement startup")
        updated_preferences = preferences()
        updated_profiles = json.loads(updated_preferences[CURRENT_PROFILE_KEY])
        # Only the synthetic Vault host is expected to change when r3 is applied.
        unchanged_profiles = [p for p in current_profiles if p.get("id", "").lower() != cloud.record_id]
        if (not all(profile in updated_profiles for profile in unchanged_profiles)
                or any(updated_preferences.get(key) != value for key, value in settings.items())):
            raise RuntimeError("the replacement did not preserve fixture profiles and settings")
        with baseline.open("rb") as image:
            baseline_sha256 = hashlib.file_digest(image, "sha256").hexdigest()
        preserve_for_vm_teardown = False
        emit(event="community_install", channel=channel, outcome="verified_replacement_relaunched",
             version=candidate_version, language=language, configured_theme=theme,
             previous_pid_exited=True, quarantine_preserved=True, profiles_preserved=True,
             window_ready=True, previous_backup_retired=True, recovery_shortcut_retired=True,
             launch_location="app_translocation" if "AppTranslocation" in running_bundle.parts else "installed",
             previous_build=previous_build, previous_pid=previous_pid, replacement_build=manifest["build"],
             replacement_pid=pid, replacement_cdhash=candidate_cdhash, dmg_sha256=manifest["sha256"],
             baseline_dmg_sha256=baseline_sha256,
             replacement_authenticated_read=True, replacement_vault_revision=3,
             vault_r3_published_after_replacement=True, settings_preserved=True,
             automatic_launch=not operator_guest and outcome == "relaunched" and window_pid == pid,
             backup_observed_at_startup=backup_observed_at_startup,
             operator_reported_macos_confirmation=operator_guest)
    finally:
        if verified_replacement:
            pid, bundle = verified_replacement
            if pid in executable_processes(bundle / EXECUTABLE):
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                wait_until(lambda: process_exited(pid), "the verified test replacement did not exit")
        if preserve_for_vm_teardown or (operator_guest and install_work_entries(app) - prior_work):
            # Gatekeeper may still be waiting on the disposable guest. Let the VM tear down the
            # recorded pending transaction instead of racing its process or deleting its backup.
            emit(event="pending_install_cleanup_deferred_to_runner_teardown", channel=channel)
        else:
            stop_app(app)
            if app.is_dir() and not app.is_symlink():
                shutil.rmtree(app)
            for volume in mounted_update_images(downloaded_package):
                cleanup("detach_opened_dmg", "/usr/bin/hdiutil", "detach", volume)
        cloud.close()
        cleanup("clear_fixture_preferences", "/usr/bin/defaults", "delete", BUNDLE_ID)


def require_stock_gatekeeper():
    gatekeeper = subprocess.run(["/usr/sbin/spctl", "--status"], capture_output=True, text=True, check=False)
    status = (gatekeeper.stdout + gatekeeper.stderr).strip()
    if gatekeeper.returncode != 0 or status != "assessments enabled":
        raise RuntimeError("Community acceptance requires enabled stock Gatekeeper assessments")
    return status


def require_clean_operator_guest():
    try:
        hardware_model = read("/usr/sbin/sysctl", "-n", "hw.model")
        running_on_vmm = read("/usr/sbin/sysctl", "-n", "kern.hv_vmm_present")
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        raise RuntimeError("unable to verify a disposable macOS guest") from error
    if not re.fullmatch(r"VirtualMac\d+,\d+", hardware_model) or running_on_vmm != "1":
        raise RuntimeError("the operator fixture requires an ARM Virtualization.framework guest")
    uid = os.getuid()
    if uid == 0 or Path("/dev/console").stat().st_uid != uid or not sys.stdin.isatty() or not sys.stdout.isatty():
        raise RuntimeError("run the operator fixture in the disposable guest's logged-in desktop terminal")
    home = Path(pwd.getpwuid(uid).pw_dir).resolve()
    if Path.home().resolve() != home:
        raise RuntimeError("the fixture requires the logged-in guest's own home directory")
    protected_paths = (
        INSTALL_PATH, INSTALL_PATH.with_name(RECOVERY_SHORTCUT_NAME), home / "Applications/Selective Remote.app",
        home / "Library/Application Support/Selective Remote",
        home / "Library/Application Support/SelectiveRemote",
        home / "Library/Containers" / BUNDLE_ID, home / "Library/Preferences" / f"{BUNDLE_ID}.plist",
    )
    domains = (name.strip() for name in read("/usr/bin/defaults", "domains").split(","))
    existing_preferences = any(name == BUNDLE_ID or name.startswith(BUNDLE_ID + ".") for name in domains)
    running = subprocess.run(
        ["/usr/bin/pgrep", "-u", str(uid), "-x", "SelectiveRemote"], capture_output=True, check=False
    )
    if running.returncode not in (0, 1):
        raise RuntimeError("could not verify that no prior Selective Remote process is running")
    if (running.returncode == 0 or existing_preferences or install_work_entries(INSTALL_PATH)
            or any(os.path.lexists(path) for path in protected_paths)):
        raise RuntimeError("the operator fixture requires a fresh guest without Selective Remote state")
    return hardware_model


def main():
    global REPORT_PATH
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", required=True, choices=("stable", "prerelease"))
    parser.add_argument("--operator-guest", action="store_true",
                        help="wait for a human in a fresh disposable macOS guest's desktop terminal")
    args = parser.parse_args()
    hosted = os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
    if hosted == args.operator_guest:
        parser.error("use a disposable GitHub-hosted runner or explicitly opt in from a fresh operator guest")
    os.umask(0o077)
    architecture = read("/usr/bin/uname", "-m")
    if architecture != "arm64":
        raise RuntimeError("expected an arm64 macOS guest")
    if args.operator_guest:
        hardware_model = require_clean_operator_guest()
        temp_parent = Path("/private/tmp")
        mode = "operator_guest"
        with tempfile.NamedTemporaryFile(prefix="community-update-report.", suffix=".jsonl",
                                         dir=temp_parent, delete=False) as report:
            REPORT_PATH = Path(report.name)
        print(f"Acceptance receipts: {REPORT_PATH}", flush=True)
    else:
        hardware_model = None
        temp_parent = Path(os.environ["RUNNER_TEMP"])
        REPORT_PATH = temp_parent / "community-update-report.jsonl"
        mode = "hosted_ci"
    stock_policy = require_stock_gatekeeper()
    source_sha = read("/usr/bin/git", "-C", ROOT, "rev-parse", "HEAD")
    tracked_changes = read("/usr/bin/git", "-C", ROOT, "status", "--porcelain", "--untracked-files=no")
    emit(event="runner_started", channel=args.channel, architecture=architecture, mode=mode,
         macos=read("/usr/bin/sw_vers", "-productVersion"), stock_gatekeeper=stock_policy, hardware_model=hardware_model,
         source_sha=source_sha, tracked_worktree_changes=bool(tracked_changes))
    with tempfile.TemporaryDirectory(prefix="community-update-vm.", dir=temp_parent) as directory:
        root = Path(directory)
        assets = root / "assets"
        assets.mkdir()
        key = root / "update-test-private.pem"
        public_key = generate_update_key(key)
        cloud = PersonalVaultFixture()
        emit(event="fixture_setup_started")
        with https_fixture(root, assets, cloud, hold_package_download=hosted) as (origin, served, download_hold):
            emit(event="fixture_setup_passed")
            if not args.operator_guest:
                baseline, old_build, candidates = build_packages(root, assets, origin, key, public_key)
            case_keychain_directory = root / "manual-keychain"
            case_keychain_directory.mkdir()
            with fixture_keychain(case_keychain_directory, operator_guest=args.operator_guest) as keychain:
                if args.operator_guest:
                    baseline, old_build, candidates = build_packages(root, assets, origin, key, public_key)
                verify_channel(root, assets, served, baseline, candidates, old_build, keychain, origin, cloud,
                               args.channel, download_hold=download_hold, operator_guest=args.operator_guest)
    emit(event="runner_completed", channel=args.channel)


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
        emit(outcome="blocked", reason=public_error(error))
        raise SystemExit(public_error(error)) from None
