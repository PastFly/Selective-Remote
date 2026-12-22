"""Run on the unpacked Test DMG on a clean, exact checkout of either QA source."""
from pathlib import Path
import base64, os, platform, subprocess, sys, tempfile
root=Path.cwd()
sys.path.insert(0,str(root/'scripts/tests'))
import community_dmg_metadata as metadata
from community_release_candidate import update_configuration, UPDATE_METADATA
from community_update_vm import mounted, run
from community_install_smoke import verified_image
refs={'c7dd3387dc630f7676aa2f50adb77b6eefea4710':('0.32.17',223),'d6fd7d0a15c64df0e4f0d36519c4d96f634d8823':('0.32.18',224)}
import re
origin=os.environ['QA_ORIGIN']
if not re.fullmatch(r'https://[a-z0-9.-]+:41749',origin):
    raise ValueError('Expected the isolated HTTPS origin on port 41749')
def identity(ref,version,build,env):
    if refs.get(ref)!=(version,build):raise ValueError('Unexpected source or identity')
    if env['SELECTIVEREMOTE_TEST_DMG']!='1' or env['SELECTIVEREMOTE_RELEASE_MODE']!='community':raise ValueError('Expected Test DMG')
    values={k:env[k] for k in UPDATE_METADATA}
    key=base64.b64decode(values['SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY'],validate=True)
    if len(key)!=32 or not any(key):raise ValueError('Expected QA public key')
    if values['SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH']!='1':raise ValueError('Wrong epoch')
    for suffix,path in [('UPDATE_FEED_URL','stable.json'),('PRERELEASE_UPDATE_FEED_URL','prerelease.json')]:
        if values['SELECTIVEREMOTE_COMMUNITY_'+suffix]!=origin+'/'+path:raise ValueError('Wrong QA feed')
    return values

def main():
    ref=subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()
    v,n=metadata.TEST_VERSION,metadata.TEST_BUILD
    expected=identity(ref,v,n,os.environ)
    if os.environ['EXPECTED_REF']!=ref or platform.machine()!='arm64':raise ValueError('Wrong matrix checkout or arch')
    if sys.argv[1:]==['--preflight']:return
    if sys.argv[1:]:raise ValueError('Unknown arguments')
    package=root/f'dist/SelectiveRemote-{v}-{n}-test-arm64.dmg'
    digest=metadata.verify_receipt(package,ref)
    verified_image(package,digest)
    with tempfile.TemporaryDirectory() as td,mounted(package,Path(td)/'mounted') as app:
        metadata.verify_candidate_bundle(app)
        if update_configuration(app)!=expected:raise ValueError('Packaged feed or key mismatch')
        run('/usr/bin/codesign','--verify','--strict','--deep',app)
    print(f'verified QA {ref} {v} {n} {digest}')

if __name__=='__main__':main()
