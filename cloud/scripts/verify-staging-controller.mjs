import {createHash} from 'node:crypto';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {readFile,writeFile,lstat,realpath,mkdtemp,mkdir,rm} from 'node:fs/promises';
import {dirname,join,resolve,isAbsolute} from 'node:path';
import {fileURLToPath} from 'node:url';
import {stagingRegistrationEmails} from '../src/staging-registration.mjs';
import {loadFenceAnchorConfig} from '../src/fence-anchor-config.mjs';

const execute=promisify(execFile);
export const controllerRoot='/opt/selective-remote-controller';
export const controllerState='/var/lib/selective-remote-controller';
export const publicationFenceOverlayDigest='170dd70074fb4735fc15b17d1609101cb283961fb2b1bdbe1d83a16c7b8d9576';
const nodeImage='node@sha256:1b2479dd35a99687d6638f5976fd235e26c5b37e8122f786fcd5fe231d63de5b';
const cloudReadinessProbe = `
  try {
    const response = await fetch('http://127.0.0.1:8080/readyz', {
      redirect: 'error',
      signal: AbortSignal.timeout(10000),
    });
    if (response.status !== 200 || (await response.json()).status !== 'ready') {
      process.exitCode = 1;
    }
  } catch {
    process.exitCode = 1;
  }
  if (process.exitCode) console.error('deployment_cloud_not_ready');
`;
const digest=value=>createHash('sha256').update(value).digest('hex');
const validHash=value=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);
const contains=(parent,path)=>path===parent||path.startsWith(parent+'/');
function fail(code){throw Error(code);}

export function validateFenceDirectory(stat){
  if(!stat?.isDirectory()||stat.isSymbolicLink()||stat.uid!==0||!Number.isSafeInteger(stat.gid)||stat.gid<1
    ||(stat.mode&0o5777)!==0o770)fail('deployment_fence_permissions');
  return stat.gid;
}

const sourcePin = /^[a-f0-9]{40}$/;
const imagePin = /^sha256:[a-f0-9]{64}$/;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
function activeRelease(settings) {
  const pair = settings.productionReleasePair;
  if (pair === undefined) return null;
  const valid = value => value && Object.keys(value).sort().join(',') === 'imageDigest,sourceSHA' &&
    typeof value.sourceSHA === 'string' && sourcePin.test(value.sourceSHA) &&
    typeof value.imageDigest === 'string' && imagePin.test(value.imageDigest);
  if (settings.registrationMode !== 'production-v1' || settings.anchorProtocol !== 1 ||
      !pair || Object.keys(pair).sort().join(',') !== 'forward,rollback' ||
      !valid(pair.rollback) || !valid(pair.forward) || pair.rollback.sourceSHA === pair.forward.sourceSHA ||
      pair.rollback.imageDigest === pair.forward.imageDigest) fail('deployment_production_pair');
  for (const role of ['forward', 'rollback']) {
    if (pair[role].sourceSHA === settings.sourceSHA && pair[role].imageDigest === settings.imageDigest) return role;
  }
  fail('deployment_production_pair');
}
const peerRole = role => role === 'forward' ? 'rollback' : 'forward';
export function validateControllerSettings(s){
  if(!s||s.version!==1||s.teamSafetyStopVersion!==1||!/^[a-f0-9]{40}$/.test(s.sourceSHA)||!/^sha256:[a-f0-9]{64}$/.test(s.imageDigest)
    ||(Object.hasOwn(s,'registrationMode')&&s.registrationMode!=='production-v1')
    ||!validHash(s.controllerDigest)||!validHash(s.envDigest)||s.cloudDirectory!=='/opt/selective-remote/cloud'
    ||s.envPath!==s.cloudDirectory+'/.env'||s.network!=='cloud_private'
    ||s.fencePath!==controllerState+'/publication/journal'||!isAbsolute(s.backupDirectory??'')
    ||!Array.isArray(s.composeFiles)||!s.composeFiles.length||s.composeFiles.length>10
    ||new Set(s.composeFiles.map(f=>f.path)).size!==s.composeFiles.length
    ||s.composeFiles.some(f=>!isAbsolute(f.path??'')||!validHash(f.sha256))
    ||s.composeFiles.filter(f=>f.sha256===publicationFenceOverlayDigest).length!==1
    ||!s.storage||['POSTGRES_DATA_MOUNT_ROOT','POSTGRES_DATA_HOST_PATH','POSTGRES_DATA_EXPECTED_SOURCE','POSTGRES_DATA_EXPECTED_FSTYPE','POSTGRES_DATA_UID','POSTGRES_DATA_GID'].some(k=>typeof s.storage[k]!=='string'||!s.storage[k]))fail('invalid_deployment_settings');
  if((s.anchorProtocol!==undefined||s.anchorDeploymentID!==undefined)
    &&(s.anchorProtocol!==1||typeof s.anchorDeploymentID!=='string'||!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/u.test(s.anchorDeploymentID)))fail('invalid_deployment_settings');
  for(const path of [s.cloudDirectory,s.backupDirectory,s.storage.POSTGRES_DATA_MOUNT_ROOT,s.storage.POSTGRES_DATA_HOST_PATH]){
    if(!isAbsolute(path)||resolve(path)!==path||contains(path,controllerRoot)||contains(controllerRoot,path)
      ||contains(path,controllerState)||contains(controllerState,path))fail('deployment_fence_not_independent');
  }
  const role = activeRelease(s);
  if (Object.hasOwn(s,'productionBootstrapDigest') && (!role || !validHash(s.productionBootstrapDigest)))
    fail('deployment_production_baseline_unavailable');
  return s;
}
export function validateCandidateIdentity(settings,image){
  if(image?.Id!==settings.imageDigest||image.Config?.Labels?.['org.opencontainers.image.revision']!==settings.sourceSHA)
    fail('deployment_candidate_digest');
}
export function validateCandidateCapabilities(candidate,settings={}){
  const expected={version:1,fenceVersion:2,readerProjectionVersion:1,wholePublicationVersion:1};
  const count=candidate&&Object.keys(candidate).length;
  const baseFields=[...Object.keys(expected),'maxSchemaVersion','v1WriterProtocol','emptyVaultCreationVersion','v1AnchorProtocol','wrapperEnvelopeVersion'];
  const fieldList=Object.keys(candidate??{}).sort().join(',');
  const safeShape=fieldList===[...baseFields,'teamSafetyStopVersion'].sort().join(',')&&candidate.teamSafetyStopVersion===1;
  const teamFields = [...baseFields, 'teamSafetyStopVersion', 'v1TeamAuthorizationProtocol'];
  const registrationField = 'v1TeamAuthorizationRegistrationVersion';
  const productionTeam = 'v1ProductionTeamVersion', productionPilot = 'v1ProductionPersonalPilotVersion';
  const admissionReader = 'v1ProductionPersonalAdmissionVersion', standingWriter = 'v1ProductionPersonalWritesVersion';
  const productionFields = [...teamFields, registrationField, productionTeam];
  const productionShape = candidate?.[registrationField] === 1 && candidate?.[productionTeam] === 1 &&
    [[], [productionPilot], [admissionReader], [admissionReader, productionPilot, standingWriter]].some(extra =>
      fieldList === [...productionFields, ...extra].sort().join(',') && extra.every(key => candidate[key] === 1));
  const role = activeRelease(settings);
  if (role && (!productionShape || (role === 'forward') !== (candidate[productionPilot] === 1)))
    fail('deployment_code_floor');
  const hasTeamFields = productionShape || fieldList === [...teamFields].sort().join(',') ||
    (fieldList === [...teamFields, registrationField].sort().join(',') && candidate[registrationField] === 1);
  const teamShape = hasTeamFields && candidate.teamSafetyStopVersion === 1 &&
    candidate.v1TeamAuthorizationProtocol === 2 && candidate.maxSchemaVersion === 23;
  const validExtended=(count===9||safeShape||teamShape)&&candidate.v1WriterProtocol===1&&candidate.emptyVaultCreationVersion===1&&candidate.v1AnchorProtocol===1&&candidate.wrapperEnvelopeVersion===1;
  if(!candidate||!(count===5||(count===6&&candidate.v1WriterProtocol===1)||(count===7&&candidate.v1WriterProtocol===1&&candidate.emptyVaultCreationVersion===1)||(count===8&&candidate.v1WriterProtocol===1&&candidate.emptyVaultCreationVersion===1&&((candidate.v1AnchorProtocol===1)!==(candidate.wrapperEnvelopeVersion===1)))||validExtended)
    ||![22,23].includes(candidate.maxSchemaVersion)
    ||(settings.anchorProtocol===1&&candidate.v1AnchorProtocol!==1)
    ||(settings.teamSafetyStopVersion===1&&candidate.teamSafetyStopVersion!==1)
    ||Object.entries(expected).some(([k,v])=>candidate[k]!==v))fail('deployment_code_floor');
}
function safeBind(bind){
  return bind!==null&&typeof bind==='object'&&!Array.isArray(bind)
    &&Object.keys(bind).every(key=>key==='create_host_path')
    &&(!Object.hasOwn(bind,'create_host_path')||bind.create_host_path===false);
}
function environmentMap(values){
  if(!Array.isArray(values))fail('deployment_environment_mismatch');
  const result=Object.create(null);
  for(const entry of values){
    if(typeof entry!=='string'||/[\r\n\0]/.test(entry))fail('deployment_environment_mismatch');
    const index=entry.indexOf('='),key=entry.slice(0,index);
    if(index<1||!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key)||Object.hasOwn(result,key))fail('deployment_environment_mismatch');
    result[key]=entry.slice(index+1);
  }
  return result;
}
function effectiveEnvironment(cloud,{imageEnvironment,dockerEnvironment}={},settings={}){
  const base=environmentMap(imageEnvironment),expected=environmentMap(dockerEnvironment),actual={...base};
  if(!cloud.environment||Array.isArray(cloud.environment)||typeof cloud.environment!=='object')fail('deployment_environment_mismatch');
  for(const [key,value] of Object.entries(cloud.environment)){
    if(!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key)||!['string','boolean','number'].includes(typeof value)||/[\r\n\0]/.test(String(value)))fail('deployment_environment_mismatch');
    actual[key]=String(value);
  }
  const overrides={PUBLICATION_FENCE_PATH:'/publication-fence/journal',ALLOW_REGISTRATION:'false',UV_THREADPOOL_SIZE:'1',NODE_OPTIONS:'--max-old-space-size=96'};
  for(const key of new Set([...Object.keys(expected),...Object.keys(actual)]))
    if(actual[key]!==expected[key]&&!(Object.hasOwn(overrides,key)&&actual[key]===overrides[key]))fail('deployment_environment_mismatch');
  if(settings.anchorProtocol!==undefined||settings.anchorDeploymentID!==undefined){
    if(settings.anchorProtocol!==1||typeof settings.anchorDeploymentID!=='string')fail('deployment_anchor_configuration');
    let anchor;try{anchor=loadFenceAnchorConfig(actual,actual.DATABASE_URL);}catch{fail('deployment_anchor_configuration');}
    if(!anchor||anchor.deploymentID!==settings.anchorDeploymentID)fail('deployment_anchor_configuration');
  }else if(Object.keys(actual).some(k=>k.startsWith('PUBLICATION_FENCE_ANCHOR_')))fail('deployment_anchor_configuration');
  if(Object.hasOwn(settings,'registrationMode')){
    if(settings.registrationMode!=='production-v1'||actual.NODE_ENV!=='production'||actual.PUBLICATION_ENVIRONMENT!=='production'
      ||actual.PUBLICATION_READER_ENABLED!=='false'||actual.WHOLE_PUBLICATION_ENABLED!=='false'
      ||(actual.PUBLICATION_ALLOWED_VAULT_IDS??'')!==''||Object.hasOwn(actual,'STAGING_REGISTRATION_EMAIL_ALLOWLIST')
      ||!['true','false'].includes(actual.ALLOW_REGISTRATION)
      ||(actual.ALLOW_REGISTRATION==='true'&&expected.ALLOW_REGISTRATION!=='true'))fail('deployment_registration_scope');
  } else if(actual.ALLOW_REGISTRATION!=='false'){
    if(actual.ALLOW_REGISTRATION!=='true'||expected.ALLOW_REGISTRATION!=='true')fail('deployment_registration_scope');
    try{if(!stagingRegistrationEmails(actual.STAGING_REGISTRATION_EMAIL_ALLOWLIST,actual.PUBLICATION_ENVIRONMENT))fail('deployment_registration_scope');}
    catch{fail('deployment_registration_scope');}
  }
  const role = activeRelease(settings);
  const team = 'CLOUD_PRODUCTION_TEAM_ENABLED', personal = 'CLOUD_PRODUCTION_PERSONAL_PILOT_ENABLED';
  const standing = 'CLOUD_PRODUCTION_PERSONAL_WRITES_ENABLED';
  if (role) {
    let origin;
    try { origin = new URL(actual.CLOUD_PUBLIC_ORIGIN); } catch { fail('deployment_production_scope'); }
    if (origin.protocol !== 'https:' || origin.username || origin.password || origin.pathname !== '/' || origin.search || origin.hash ||
        actual.ALLOW_REGISTRATION !== 'true' || actual[team] !== 'true' ||
        [personal, standing].some(key => ![undefined, 'false', ...(role === 'forward' ? ['true'] : [])].includes(actual[key])) ||
        [team, personal, standing].some(key => base[key] === 'true')) fail('deployment_production_scope');
  } else if ([team, personal, standing].some(key => actual[key] !== undefined && actual[key] !== 'false')) {
    fail('deployment_production_scope');
  }
  return actual;
}
export function validateControllerProject(network,containers){
  if(network?.Name!=='cloud_private'||network.Labels?.['com.docker.compose.project']!=='cloud'
    ||network.Labels?.['com.docker.compose.network']!=='private'||!Array.isArray(containers))fail('deployment_project_mismatch');
  const seen=new Set();
  for(const container of containers){
    const labels=container.Config?.Labels??{},service=labels['com.docker.compose.service'],managed=labels['com.docker.compose.project']==='cloud';
    const attached=Object.hasOwn(container.NetworkSettings?.Networks??{},'cloud_private');
    const published=Object.values(container.NetworkSettings?.Ports??{}).flatMap(value=>value??[]);
    const publicListener=published.some(binding=>['80','443'].includes(binding.HostPort));
    if((attached||managed||publicListener)&&(!container.State?.Running||!managed||!['cloud','caddy','postgres'].includes(service)||!attached))fail('deployment_project_mismatch');
    if(managed){if(seen.has(service)||publicListener&&service!=='caddy')fail('deployment_project_mismatch');seen.add(service);}
  }
  if(!seen.has('postgres'))fail('deployment_project_mismatch');
}
export function validateControllerCompose(model,settings,environment){
  if(model?.name!=='cloud')fail('deployment_project_mismatch');
  const envFiles=environment?.envFiles;
  if(!Array.isArray(envFiles)||envFiles.length!==1)fail('deployment_environment_mismatch');
  const input=envFiles[0];
  if(typeof input==='string'?input!==settings.envPath:
    !input||input.path!==settings.envPath||Object.keys(input).some(key=>!['path','required'].includes(key))||input.required===false)fail('deployment_environment_mismatch');
  const services=model?.services??{},cloud=services.cloud,postgres=services.postgres;
  if(!cloud||!postgres||!services.caddy||Object.keys(services).sort().join(',')!=='caddy,cloud,postgres'
    ||cloud.image!==settings.imageDigest||cloud.build!=null||cloud.command!=null||cloud.entrypoint!=null
    ||cloud.pull_policy!=='never'||cloud.environment?.PUBLICATION_FENCE_PATH!=='/publication-fence/journal')fail('deployment_compose_mismatch');
  if([cloud,postgres].some(s=>(s.ports??[]).length)||[cloud,postgres,services.caddy].some(s=>s.restart!=='on-failure:3'))fail('deployment_compose_mismatch');
  const mounts=cloud.volumes??[];
  if(mounts.length!==1||mounts[0].type!=='bind'||mounts[0].source!==dirname(settings.fencePath)
    ||mounts[0].target!=='/publication-fence'||mounts[0].read_only===true||!safeBind(mounts[0].bind))
    fail('deployment_fence_mount');
  // The independent history may never enter a DB volume/backup or another service.
  for(const service of [postgres,services.caddy])for(const m of service.volumes??[])
    if(m.source&&contains(controllerState,resolve(m.source)))fail('deployment_fence_mount');
  const pg=(postgres.volumes??[]).filter(m=>m.target==='/var/lib/postgresql/data');
  if(pg.length!==1||pg[0].type!=='bind'||pg[0].source!==settings.storage.POSTGRES_DATA_HOST_PATH||!safeBind(pg[0].bind))
    fail('deployment_storage_mount');
  const privateNetwork=model.networks?.private;
  if(privateNetwork?.name!==settings.network||Object.values(services).some(s=>!s.networks||Object.keys(s.networks).join(',')!=='private'))
    fail('deployment_network_mismatch');
  if(cloud.privileged||cloud.network_mode||cloud.pid||cloud.devices?.length||cloud.volumes_from?.length)fail('deployment_compose_mismatch');
  return effectiveEnvironment(cloud,environment,settings);
}

export async function readControllerComposeEnvironment(docker,compose,settings,environment){
  // Compose 2.40 can drop env_file even with --no-env-resolution; inspect the raw model.
  const unresolved=JSON.parse((await docker([...compose,'config','--no-env-resolution','--no-interpolate','--format','json'])).stdout);
  if(['postgres','caddy'].some(service=>unresolved.services?.[service]?.env_file?.length))fail('deployment_environment_mismatch');
  const model=JSON.parse((await docker([...compose,'config','--format','json'])).stdout);
  return validateControllerCompose(model,settings,{...environment,envFiles:unresolved.services?.cloud?.env_file});
}

// Production uses this exact orchestration. Tests substitute command transport,
// then run the retained compatibility checker against a real disposable DB.
export async function verifyControllerFixture({candidate,runCommand,report=()=>{},maintenance=false,authorizationUpgrade=false,verifyProductionPair=false,pilotOperation=null,admissionOperation=null,personalRecoveryID=null,bootstrap=null}){
  const step=async(stage,extra={})=>{report({stage});return runCommand({stage,candidate,...extra});};
  const role = activeRelease(candidate);
  if ((verifyProductionPair || pilotOperation || admissionOperation || personalRecoveryID !== null || bootstrap) && !role ||
      bootstrap && (!['inspect','apply'].includes(bootstrap) || bootstrap === 'apply' && !validHash(candidate.productionBootstrapDigest)) ||
      (pilotOperation?.[0] === 'open' || admissionOperation?.[0] === 'enable') && role !== 'forward' || role && (maintenance || authorizationUpgrade))
    fail('deployment_production_scope');
  if (personalRecoveryID !== null && !uuid.test(personalRecoveryID)) fail('invalid_deployment_arguments');
  await step('attest');
  const metadata=await step('candidate-metadata');
  validateCandidateCapabilities(metadata,candidate);
  if (role) {
    const peer = candidate.productionReleasePair[peerRole(role)];
    const peerMetadata = await step('peer-metadata');
    validateCandidateCapabilities(peerMetadata, { ...candidate, ...peer });
    const reader = 'v1ProductionPersonalAdmissionVersion';
    if (metadata[reader] !== peerMetadata[reader] || (admissionOperation || personalRecoveryID !== null) && metadata[reader] !== 1)
      fail('deployment_code_floor');
  }
  if(authorizationUpgrade&&(!candidate.anchorProtocol||candidate.registrationMode||metadata.v1TeamAuthorizationProtocol!==2))
    fail('deployment_code_floor');
  await step('storage', {metadata});
  await step('assert-project');
  const check = async mode => {
    if (role) await step('check', {mode, peer:true, requireClosedPilot:pilotOperation?.[0] !== 'close'});
    await step('check', {metadata, mode, ...(role ? {requireClosedPilot:pilotOperation?.[0] !== 'close'} : {})});
  };
  if (personalRecoveryID !== null) {
    // Normal compatibility refuses pending history. Recover under closed
    // ingress and use the normal check only after exact readback confirms it.
    await step('verify-recovery-target');
    await step('close-traffic');
    await step('assert-closed');
    await step('verify-recovery-target', {requireStoppedRecovery:true});
    await step('attest');
    await step('recover-personal-write', {personalRecoveryID});
    await check('traffic');
    const result = {personalWriteRecovered:true, trafficOpened:false};
    report({stage:'complete', ...result});
    return result;
  }
  if (bootstrap) {
    if (bootstrap === 'inspect') {
      const evidence = await step('inspect-baseline');
      report({stage:'complete',...evidence});
      return evidence;
    }
    await step('check-baseline');
    await step('close-traffic');
    await step('assert-closed');
    await step('attest');
    await step('apply-baseline');
    await check('traffic');
    const result = {baselineVerified:true, trafficOpened:false};
    report({stage:'complete',...result});
    return result;
  }
  if (verifyProductionPair || pilotOperation || admissionOperation) {
    await check('traffic');
    if (pilotOperation) {
      if (pilotOperation[0] === 'open') await step('verify-running-forward');
      await step('production-pilot', {pilotOperation});
      if (pilotOperation[0] === 'close') {
        await step('check', {metadata, mode:'traffic', requireClosedPilot:true});
      }
    }
    if (admissionOperation) {
      if (admissionOperation[0] === 'enable') await step('verify-running-forward', {standing:true});
      await step('production-personal-admission', {admissionOperation});
      if (admissionOperation[0] === 'disable') await check('traffic');
    }
    const result = admissionOperation ? {admissionOperation:admissionOperation[0]}
      : pilotOperation ? {pilotOperation:pilotOperation[0]} : {productionPairVerified:true};
    report({stage:'complete', ...result});
    return result;
  }
  // Ordinary startup denies a restored old schema without even stopping the
  // current deployment. Explicit initial maintenance closes traffic FIRST.
  if(!maintenance&&!authorizationUpgrade)await check('traffic');
  await step('close-traffic');
  await step('assert-closed');
  if(authorizationUpgrade){
    await step('check-authorization-upgrade');
    await step('migrate');
    await step('upgrade-authorization');
    await step('check',{metadata,mode:'traffic'});
    report({stage:'complete',trafficOpened:false});
    return {compatible:true,trafficOpened:false};
  }
  await check('maintenance-upgrade');
  await step('migrate');
  await check('traffic');
  await step('attest');
  try {
    await step('start-cloud');
    await step('verify-cloud-ready');
    await step('open-traffic');
  } catch (error) {
    try {
      await step('close-traffic');
      await step('assert-closed');
    } catch {
      fail('deployment_traffic_closure_unconfirmed');
    }
    throw error;
  }
  report({stage:'complete',trafficOpened:true});
  return {compatible:true,trafficOpened:true};
}

async function protectedPath(path,{directory=false}={}){
  if(!isAbsolute(path)||await realpath(path)!==path)fail('deployment_controller_permissions');
  for(let current=path;;current=dirname(current)){
    const stat=await lstat(current);
    if(stat.isSymbolicLink()||stat.uid!==0||(stat.mode&0o022)!==0
      ||(current===path&&(directory?!stat.isDirectory():!stat.isFile())))fail('deployment_controller_permissions');
    if(current==='/')break;
  }
}
async function pinnedFile(path,hash){await protectedPath(path);if(digest(await readFile(path))!==hash)fail('deployment_candidate_digest');}
async function invoke(file,args,options={}){
  try{return await execute(file,args,{encoding:'utf8',timeout:120000,maxBuffer:4*1024*1024,...options});}
  catch(error){
    const diagnostic=error.stderr?.trim();
    fail(/^[a-z_]+$/.test(diagnostic??'')?diagnostic:'deployment_controller_command_failed');
  }
}
const authorizationUpgradeCleanupError='deployment_authorization_upgrade_cleanup';

export async function runAuthorizationUpgradeContainer(docker,args){
  // A timed-out Docker client does not terminate a running container.
  const created=await docker(['create',...args]);
  const id=created.stdout.trim();
  if(!/^[a-f0-9]{64}$/.test(id))fail('deployment_controller_command_failed');
  try{
    return await docker(['start','--attach',id]);
  }finally{
    try{await docker(['rm','--force',id]);}
    catch{fail(authorizationUpgradeCleanupError);}
  }
}

export async function runControllerTrafficStage(stage, { docker, compose, inspectProject }) {
  if (stage === 'close-traffic') {
    return docker([...compose, 'stop', 'cloud', 'caddy']);
  }
  if (stage === 'assert-closed') {
    const { stdout } = await docker([...compose, 'ps', '--status', 'running', '--services']);
    const running = stdout.trim().split(/\s+/);
    if (running.includes('cloud') || running.includes('caddy')) fail('deployment_traffic_not_closed');
    return inspectProject();
  }
  if (stage === 'start-cloud' || stage === 'open-traffic') {
    const service = stage === 'start-cloud' ? 'cloud' : 'caddy';
    return docker([...compose, 'up', '--wait', '--wait-timeout', '90', '--no-build', '--pull', 'never', '--no-deps', service]);
  }
  if (stage === 'verify-cloud-ready') {
    return docker([...compose, 'exec', '-T', 'cloud', 'node', '--input-type=module', '--eval', cloudReadinessProbe]);
  }
  fail('invalid_deployment_stage');
}

export async function runController({maintenance=false, verifyInstallation=false, authorizationUpgrade=false, verifyProductionPair=false, pilotOperation=null, admissionOperation=null, personalRecoveryID=null, bootstrap=null}={}){
  if ([maintenance,verifyInstallation,authorizationUpgrade,verifyProductionPair,pilotOperation,admissionOperation,personalRecoveryID,bootstrap].filter(Boolean).length>1) fail('invalid_deployment_arguments');
  if(process.getuid?.()!==0||resolve(dirname(fileURLToPath(import.meta.url)),'..')!==controllerRoot)fail('deployment_controller_owner');
  await protectedPath(join(controllerRoot,'settings.json'));
  const settings=validateControllerSettings(JSON.parse(await readFile(join(controllerRoot,'settings.json'),'utf8')));
  await protectedPath(controllerState,{directory:true});
  await protectedPath(settings.backupDirectory,{directory:true});
  const fenceDirectory=dirname(settings.fencePath);
  if(await realpath(fenceDirectory)!==fenceDirectory)fail('deployment_fence_mount');
  const fenceGroup=validateFenceDirectory(await lstat(fenceDirectory));
  const lock=join(controllerState,'controller.lock');
  try{await mkdir(lock,{mode:0o700});}catch{fail('deployment_controller_locked');}
  let temp,retainLock=false;
  try{
    const env={PATH:'/usr/bin:/bin',...settings.storage,PUBLICATION_IMAGE_DIGEST:settings.imageDigest,PUBLICATION_FENCE_DIRECTORY:dirname(settings.fencePath)};
    const compose=['compose','--project-name','cloud','--project-directory',settings.cloudDirectory,'--env-file',settings.envPath,...settings.composeFiles.flatMap(f=>['-f',f.path])];
    const docker=(args,options={})=>invoke('/usr/bin/docker',args,{env,...options});
    const role = activeRelease(settings);
    const peerPin = role ? settings.productionReleasePair[peerRole(role)] : null;
    let imageEnvironment,dockerEnvironment,effective;
    const inspectPin = async pin => {
      const image = JSON.parse((await docker(['image','inspect','--format','{{json .}}',pin.imageDigest])).stdout);
      validateCandidateIdentity(pin,image);
      return image;
    };
    const attest=async()=>{
      await protectedPath(join(controllerRoot,'bundle.sha256'));
      if(digest(await readFile(join(controllerRoot,'bundle.sha256')))!==settings.controllerDigest)fail('deployment_controller_digest');
      await invoke('/usr/bin/sha256sum',['--strict','--status','-c','bundle.sha256'],{cwd:controllerRoot,env});
      await pinnedFile(settings.envPath,settings.envDigest);
      for(const f of settings.composeFiles)await pinnedFile(f.path,f.sha256);
      imageEnvironment=(await inspectPin(settings)).Config?.Env;
      if (peerPin) await inspectPin(peerPin);
    };
    if (verifyInstallation) {
      await attest();
      const { sourceSHA, imageDigest, controllerDigest } = settings;
      const result = { installationVerified: true, sourceSHA, imageDigest, controllerDigest };
      process.stdout.write(JSON.stringify(result) + '\n');
      return result;
    }
    temp=await mkdtemp(join(controllerState,'candidate-'));
    const inspectProject=async()=>{
      const network=JSON.parse((await docker(['network','inspect','--format','{{json .}}',settings.network])).stdout);
      const ids=(await docker(['ps','--quiet','--no-trunc'])).stdout.trim().split(/\s+/).filter(Boolean);
      if(ids.some(id=>!/^[a-f0-9]{64}$/.test(id)))fail('deployment_project_mismatch');
      const containers=ids.length?JSON.parse((await docker(['inspect',...ids])).stdout):[];
      validateControllerProject(network,containers);
    };
    return await verifyControllerFixture({candidate:settings,maintenance,authorizationUpgrade,verifyProductionPair,pilotOperation,admissionOperation,personalRecoveryID,bootstrap,report:event=>process.stdout.write(JSON.stringify(event)+'\n'),
      runCommand:async({stage,mode,metadata,peer=false,requireClosedPilot=false,standing=false,requireStoppedRecovery=false})=>{
      if(stage==='attest')return attest();
      if(stage==='candidate-metadata' || stage==='peer-metadata'){
        const isPeer = stage === 'peer-metadata';
        const manifest = join(temp, isPeer ? 'peer.json' : 'candidate.json');
        const pin = isPeer ? peerPin : settings;
        const id=(await docker(['create','--pull=never','--network','none',...(isPeer ? [] : ['--env-file',settings.envPath]),'--entrypoint','/bin/true',pin.imageDigest])).stdout.trim();
        if(!/^[a-f0-9]{64}$/.test(id))fail('deployment_candidate_metadata');
        try{
          if (!isPeer) dockerEnvironment=JSON.parse((await docker(['inspect','--format','{{json .Config.Env}}',id])).stdout);
          await docker(['cp',id+':/app/deployment-compatibility.json',manifest]);
        }
        finally{await docker(['rm',id]);}
        const bytes=await readFile(manifest);if(bytes.length>4096)fail('deployment_candidate_metadata');
        return JSON.parse(bytes);
      }
      if(stage==='storage'){
        await invoke('/bin/bash',[join(controllerRoot,'scripts/validate-postgres-storage.sh'),'--check'],{env});
        await invoke(process.execPath,[join(controllerRoot,'scripts/validate-postgres-bind-source.mjs'),...settings.composeFiles.map(f=>f.path)],{env});
        effective=await readControllerComposeEnvironment(docker,compose,settings,{imageEnvironment,dockerEnvironment});
        if (effective.CLOUD_PRODUCTION_PERSONAL_WRITES_ENABLED === 'true' && metadata.v1ProductionPersonalWritesVersion !== 1)
          fail('deployment_production_scope');
        await writeFile(join(temp,'effective.env'),Object.entries(effective).map(([key,value])=>key+'='+value).join('\n')+'\n',{mode:0o600,flag:'wx'});return;
      }
      if(stage==='assert-project')return inspectProject();
      if (stage === 'verify-running-forward') {
        const id = (await docker([...compose,'ps','--quiet','cloud'])).stdout.trim();
        if (!/^[a-f0-9]{12,64}$/.test(id)) fail('deployment_candidate_digest');
        const [running] = JSON.parse((await docker(['inspect',id])).stdout);
        if (!running?.State?.Running || running.Image !== settings.imageDigest) fail('deployment_candidate_digest');
        const values = environmentMap(running.Config?.Env);
        const expectedFlag = standing ? 'CLOUD_PRODUCTION_PERSONAL_WRITES_ENABLED' : 'CLOUD_PRODUCTION_PERSONAL_PILOT_ENABLED';
        if (effective[expectedFlag] !== 'true' ||
            Object.keys({...effective,...values}).some(k => values[k] !== effective[k])) fail('deployment_environment_mismatch');
        return runControllerTrafficStage('verify-cloud-ready', {docker, compose, inspectProject});
      }
      if (stage === 'verify-recovery-target') {
        const id = (await docker([...compose,'ps','--all','--quiet','cloud'])).stdout.trim();
        if (!/^[a-f0-9]{12,64}$/.test(id)) fail('deployment_candidate_digest');
        const [target] = JSON.parse((await docker(['inspect',id])).stdout);
        if (target?.Image !== settings.imageDigest || typeof target?.State?.Running !== 'boolean' ||
            target.Config?.Labels?.['com.docker.compose.project'] !== 'cloud' ||
            target.Config?.Labels?.['com.docker.compose.service'] !== 'cloud') fail('deployment_candidate_digest');
        if (requireStoppedRecovery && target.State.Running) fail('deployment_traffic_not_closed');
        const values = environmentMap(target.Config.Env);
        if (Object.keys({...effective,...values}).some(key => values[key] !== effective[key])) fail('deployment_environment_mismatch');
        return;
      }
      if(['check','check-authorization-upgrade','upgrade-authorization','production-pilot','production-personal-admission','recover-personal-write','inspect-baseline','check-baseline','apply-baseline'].includes(stage)){
        // A fresh process reads the independently retained checker + journal.
        // Candidate code is never used to decide whether it is safe to start.
        const writable = ['upgrade-authorization','production-pilot','production-personal-admission','recover-personal-write','apply-baseline'].includes(stage);
        const journalMode=writable?'':',readonly';
        const command=stage==='check'
          ? ['check-deployment-compatibility.mjs','--candidate','/candidate.json',...(mode==='maintenance-upgrade'?['--maintenance-upgrade']:[]),...(requireClosedPilot?['--require-closed-pilot']:[])]
          : stage.endsWith('-baseline') ? ['bootstrap-production-fence.mjs',stage.split('-')[0],...(stage === 'inspect-baseline'?[]:[settings.productionBootstrapDigest])]
          : stage==='production-pilot' ? ['production-personal-vault-pilot.mjs',...pilotOperation]
          : stage==='production-personal-admission' ? ['production-personal-vault-writes.mjs',...admissionOperation]
          : stage==='recover-personal-write' ? ['production-personal-vault-recovery.mjs',personalRecoveryID]
          : ['staging-upgrade-team-authorization.mjs',...(stage==='check-authorization-upgrade'?['--preflight']:[])];
        const [script,...args]=command;
        const checkerArgs=['--pull=never','--network',settings.network,'--read-only','--cap-drop','ALL','--group-add',String(fenceGroup),'--security-opt','no-new-privileges',
          '--env-file',join(temp,'effective.env'),
          '--mount',`type=bind,src=${controllerRoot},dst=/controller,readonly`,
          '--mount',`type=bind,src=${dirname(settings.fencePath)},dst=/publication-fence${journalMode}`,
          '--mount',`type=bind,src=${join(temp,peer?'peer.json':'candidate.json')},dst=/candidate.json,readonly`,
          nodeImage,'node',`/controller/scripts/${script}`,...args];
        const result = writable
          ? await runAuthorizationUpgradeContainer(docker,checkerArgs)
          : await docker(['run','--rm',...checkerArgs]);
        if (stage === 'recover-personal-write') {
          const receipt = JSON.parse(result.stdout);
          if (Object.keys(receipt ?? {}).sort().join(',') !== 'intentID,status' || receipt.status !== 'confirmed' ||
              receipt.intentID !== personalRecoveryID) fail('deployment_personal_recovery_receipt');
        }
        if (stage === 'inspect-baseline') {
          const {schemaVersion,baselineDigest} = JSON.parse(result.stdout);
          if (![22,23].includes(schemaVersion) || !validHash(baselineDigest)) fail('deployment_production_baseline_unavailable');
          return {schemaVersion,baselineDigest};
        }
        return;
      }
      if(stage==='migrate')return docker(['run','--rm','--pull=never','--network',settings.network,'--read-only','--cap-drop','ALL','--security-opt','no-new-privileges',
        '--env-file',join(temp,'effective.env'),'--entrypoint','node',settings.imageDigest,'scripts/migrate.mjs']);
      return runControllerTrafficStage(stage, { docker, compose, inspectProject });
    }});
  }catch(error){
    retainLock=error.message===authorizationUpgradeCleanupError;
    throw error;
  }finally{
    if(!retainLock){
      if(temp)await rm(temp,{recursive:true,force:true});
      await rm(lock,{recursive:true});
    }
  }
}
if(process.argv[1]&&resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  try{
    const args=process.argv.slice(2);
    const [mode] = args;
    let pilotOperation = null, admissionOperation = null, personalRecoveryID = null;
    if (mode === '--production-personal-pilot') {
      const [, action, ...values] = args;
      if (!(action === 'close' && values.length === 1 && uuid.test(values[0]) ||
            action === 'open' && values.length === 4 && values.slice(0,3).every(v => uuid.test(v)) && /^(?:[1-9]|[1-5][0-9]|60)$/.test(values[3])))
        fail('invalid_deployment_arguments');
      pilotOperation = args.slice(1);
    } else if (mode === '--production-personal-writes') {
      if (args.length !== 3 || !['enable','disable'].includes(args[1]) || !uuid.test(args[2]))
        fail('invalid_deployment_arguments');
      admissionOperation = args.slice(1);
    } else if (mode === '--recover-production-personal-write') {
      if (args.length !== 2 || !uuid.test(args[1])) fail('invalid_deployment_arguments');
      personalRecoveryID = args[1];
    } else if (args.length > 1 || mode !== undefined && !['--maintenance-upgrade', '--verify-installation', '--upgrade-team-authorization','--verify-production-pair','--inspect-production-baseline','--bootstrap-production-pair'].includes(mode))
      fail('invalid_deployment_arguments');
    await runController({ maintenance: mode === '--maintenance-upgrade', verifyInstallation: mode === '--verify-installation',
      authorizationUpgrade: mode === '--upgrade-team-authorization', verifyProductionPair: mode === '--verify-production-pair', pilotOperation, admissionOperation, personalRecoveryID,
      bootstrap: mode === '--inspect-production-baseline' ? 'inspect' : mode === '--bootstrap-production-pair' ? 'apply' : null });
  }catch(error){process.stderr.write(/^[a-z_]+$/.test(error?.message??'')?error.message+'\n':'deployment_controller_failed\n');process.exitCode=1;}
}
