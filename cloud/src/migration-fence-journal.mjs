import {createHash} from 'node:crypto';

export const FENCE_MAX_BYTES = 4 * 1024 * 1024;
export const productionPilotOpened = 'V1_PRODUCTION_PERSONAL_PILOT_OPENED';
export const productionPilotClosed = 'V1_PRODUCTION_PERSONAL_PILOT_CLOSED';
export const productionAdmissionEnabled = 'V1_PRODUCTION_PERSONAL_ADMISSION_ENABLED';
export const productionAdmissionDisabled = 'V1_PRODUCTION_PERSONAL_ADMISSION_DISABLED';
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/u;
const hash=/^[a-f0-9]{64}$/u;
const isUUID=v=>typeof v==='string'&&uuid.test(v);
const isHash=v=>typeof v==='string'&&hash.test(v);
const emptyV1CiphertextHash=createHash('sha256').update('selective-remote/v1-ciphertext/v1\0').update(Buffer.from([0])).digest('hex');
const invalid=()=>{throw Error('invalid_deployment_fence');};
const conflict=()=>{throw Error('deployment_fence_conflict');};
const object=v=>v!==null&&typeof v==='object'&&!Array.isArray(v);
const keys=(v,names)=>object(v)&&Object.keys(v).sort().join(',')===[...names].sort().join(',');
const compare=(a,b)=>a<b?-1:a>b?1:0;
const compareVault=(a,b)=>compare(a.teamID,b.teamID)||compare(a.vaultID,b.vaultID);
const scope=v=>v.teamID+':'+v.vaultID;
const canonical=v=>Array.isArray(v)?'['+v.map(canonical).join(',')+']':object(v)?'{'+Object.keys(v).sort().map(k=>JSON.stringify(k)+':'+canonical(v[k])).join(',')+'}':JSON.stringify(v);
const same=(a,b)=>canonical(a)===canonical(b);

function tuple(value,modern){
 const fields=modern?['teamID','vaultID','generationID','sequence','headerHash','manifestHash']:['teamID','vaultID','attemptID','manifestHash'];
 if(!keys(value,fields)||!isUUID(value.teamID)||!isUUID(value.vaultID)||!isHash(value.manifestHash))invalid();
 if(modern){
  if(!isUUID(value.generationID)||!Number.isSafeInteger(value.sequence)||value.sequence<1||!isHash(value.headerHash))invalid();
  return {teamID:value.teamID,vaultID:value.vaultID,generationID:value.generationID,sequence:value.sequence,headerHash:value.headerHash,manifestHash:value.manifestHash};
 }
 if(!isUUID(value.attemptID))invalid();
 return {teamID:value.teamID,vaultID:value.vaultID,attemptID:value.attemptID,manifestHash:value.manifestHash};
}
function v1Tuple(value){
 if(!keys(value,['vaultKind','ownerID','vaultID','revision','ciphertextHash','envelopeHash'])||!['PERSONAL','TEAM'].includes(value.vaultKind)
  ||!isUUID(value.ownerID)||!isUUID(value.vaultID)||!Number.isSafeInteger(value.revision)||value.revision<0||!isHash(value.ciphertextHash)||!isHash(value.envelopeHash))invalid();
 return {vaultKind:value.vaultKind,ownerID:value.ownerID,vaultID:value.vaultID,revision:value.revision,ciphertextHash:value.ciphertextHash,envelopeHash:value.envelopeHash};
}
const accountDeletionType='V1_ACCOUNT_DELETION_PENDING_INTENT';

// Normalized copies make ordering deterministic and prevent caller mutation across awaits.
// Old flat records are supported as evidence, never silently treated as a commit.
export function validateFenceEvent(value){
 if(keys(value,['teamID','vaultID','attemptID','manifestHash','schemaFloor'])){
  if(![19,20].includes(value.schemaFloor))invalid();
  const {schemaFloor,...v}=value;return {...tuple(v,false),schemaFloor};
 }
 if(!object(value)||value.version!==2)invalid();
 if(value.type==='V1_WRITER_FLOOR'){
  if(!keys(value,['version','type','writerProtocol'])||value.writerProtocol!==1)invalid();
  return {version:2,type:value.type,writerProtocol:value.writerProtocol};
 }
 if(value.type==='V1_TEAM_AUTHORIZATION_BASELINE'){
  if(!keys(value,['version','type','authorizationProtocol','digest'])||
    ![1,2].includes(value.authorizationProtocol)||!isHash(value.digest))invalid();
  return {version:2,type:value.type,authorizationProtocol:value.authorizationProtocol,digest:value.digest};
 }
 if(value.type==='V1_TEAM_AUTHORIZATION_FORMAT_UPGRADED'){
  if(!keys(value,['version','type','previousDigest','nextDigest'])||
    !isHash(value.previousDigest)||!isHash(value.nextDigest)||value.previousDigest===value.nextDigest)invalid();
  return {version:2,type:value.type,previousDigest:value.previousDigest,nextDigest:value.nextDigest};
 }
 if(value.type==='V1_TEAM_AUTHORIZATION_PENDING'){
  const fields=['version','type','intentID','previousDigest','nextDigest'];
  const paired=Object.hasOwn(value,'vaultIntentID')||Object.hasOwn(value,'vaultIntentDigest');
  if(!keys(value,paired?[...fields,'vaultIntentID','vaultIntentDigest']:fields)||!isUUID(value.intentID)||
    !isHash(value.previousDigest)||!isHash(value.nextDigest)||value.previousDigest===value.nextDigest||
    (paired&&(!isUUID(value.vaultIntentID)||value.vaultIntentID===value.intentID||!isHash(value.vaultIntentDigest))))invalid();
  return {version:2,type:value.type,intentID:value.intentID,previousDigest:value.previousDigest,nextDigest:value.nextDigest,
   ...(paired?{vaultIntentID:value.vaultIntentID,vaultIntentDigest:value.vaultIntentDigest}:{})};
 }
 if(value.type==='V1_TEAM_AUTHORIZATION_CONFIRMED'||value.type==='V1_TEAM_AUTHORIZATION_ABORTED'){
  if(!keys(value,['version','type','intentID','intentDigest'])||!isUUID(value.intentID)||!isHash(value.intentDigest))invalid();
  return {version:2,type:value.type,intentID:value.intentID,intentDigest:value.intentDigest};
 }
 if(value.type==='V1_PERSONAL_PILOT_OPENED'||value.type===productionPilotOpened){
  if(!keys(value,['version','type','pilotID','ownerID','vaultID','issuedAt','expiresAt'])||
   ![value.pilotID,value.ownerID,value.vaultID].every(isUUID)||
   ![value.issuedAt,value.expiresAt].every(Number.isSafeInteger)||value.issuedAt<=0||
   value.expiresAt<=value.issuedAt||value.expiresAt-value.issuedAt>60*60*1000)invalid();
  return {version:2,type:value.type,pilotID:value.pilotID,ownerID:value.ownerID,vaultID:value.vaultID,
   issuedAt:value.issuedAt,expiresAt:value.expiresAt};
 }
 if(value.type==='V1_PERSONAL_PILOT_CLOSED'||value.type===productionPilotClosed){
  if(!keys(value,['version','type','pilotID'])||!isUUID(value.pilotID))invalid();
  return {version:2,type:value.type,pilotID:value.pilotID};
 }
 if(value.type===productionAdmissionEnabled||value.type===productionAdmissionDisabled){
  if(!keys(value,['version','type','admissionID'])||!isUUID(value.admissionID))invalid();
  return {version:2,type:value.type,admissionID:value.admissionID};
 }
 const revocationField={V1_SESSION_REVOKED:'sessionID',V1_DEVICE_REVOKED:'deviceID',V1_ACCOUNT_REVOKED:'userID'}[value.type];
 if(typeof revocationField==='string'){
  if(!keys(value,['version','type',revocationField])||!isUUID(value[revocationField]))invalid();
  return {version:2,type:value.type,[revocationField]:value[revocationField]};
 }
 if(value.type==='V1_PASSWORD_RESET_ISSUED'){
  if(!keys(value,['version','type','userID','resetID'])||!isUUID(value.userID)||!isUUID(value.resetID))invalid();
  return {version:2,type:value.type,userID:value.userID,resetID:value.resetID};
 }
 if(value.type==='V1_PASSWORD_RESET_COMPLETED'){
  if(!keys(value,['version','type','userID','resetID','identityID','sessionIDs'])||
   ![value.userID,value.resetID,value.identityID].every(isUUID)||
   !Array.isArray(value.sessionIDs)||value.sessionIDs.length>20000||!value.sessionIDs.every(isUUID)||
   new Set(value.sessionIDs).size!==value.sessionIDs.length)invalid();
  return {version:2,type:value.type,userID:value.userID,resetID:value.resetID,
   identityID:value.identityID,sessionIDs:[...value.sessionIDs].sort(compare)};
 }
 if(value.type==='V1_BASELINE'){
  if(!keys(value,['version','type','baselineID','vaults'])||!isUUID(value.baselineID)
   ||!Array.isArray(value.vaults)||value.vaults.length>20000)invalid();
  const vaults=value.vaults.map(v1Tuple).sort((a,b)=>compare(a.vaultKind,b.vaultKind)||compare(a.vaultID,b.vaultID));
  if(new Set(vaults.map(v=>v.vaultKind+':'+v.vaultID)).size!==vaults.length)invalid();
  return {version:2,type:value.type,baselineID:value.baselineID,vaults};
 }
 if(value.type==='V1_PENDING_INTENT'){
  const fields=['version','type','intentID','operationID','vaultKind','ownerID','vaultID','baseRevision','revision','ciphertextHash','envelopeHash'];
  const pilot=Object.hasOwn(value,'pilotID'),admission=Object.hasOwn(value,'admissionID');
  if(pilot&&admission||!keys(value,[...fields,...(pilot?['pilotID']:admission?['admissionID']:[])])
   ||((pilot||admission)&&(!isUUID(pilot?value.pilotID:value.admissionID)||value.vaultKind!=='PERSONAL'||value.baseRevision<0))
   ||!isUUID(value.intentID)||!isUUID(value.operationID)||!['PERSONAL','TEAM'].includes(value.vaultKind)
   ||!isUUID(value.ownerID)||!isUUID(value.vaultID)||!Number.isSafeInteger(value.baseRevision)||value.baseRevision< -1
   ||!Number.isSafeInteger(value.revision)||value.revision!==value.baseRevision+1||!isHash(value.ciphertextHash)||!isHash(value.envelopeHash)
   ||(value.baseRevision===-1&&value.ciphertextHash!==emptyV1CiphertextHash))invalid();
  return {version:2,type:value.type,intentID:value.intentID,operationID:value.operationID,vaultKind:value.vaultKind,
   ownerID:value.ownerID,vaultID:value.vaultID,baseRevision:value.baseRevision,revision:value.revision,ciphertextHash:value.ciphertextHash,envelopeHash:value.envelopeHash,
   ...(pilot?{pilotID:value.pilotID}:admission?{admissionID:value.admissionID}:{})};
 }
 if(value.type==='V1_WRAPPER_BATCH_PENDING_INTENT'||value.type===accountDeletionType){
  const deletion=value.type===accountDeletionType;
  const fields=deletion?['userID','vault','authorizationIntentID','previousDigest','nextDigest']:['operationID'];
  if(!keys(value,['version','type','intentID','changes',...fields])||!isUUID(value.intentID)
    ||!(deletion?isUUID(value.userID):isUUID(value.operationID))
    ||!Array.isArray(value.changes)||(!deletion&&!value.changes.length)||value.changes.length>20000)invalid();
  const vault=deletion&&value.vault!==null?v1Tuple(value.vault):null;
  if(vault&&(vault.vaultKind!=='PERSONAL'||vault.ownerID!==value.userID))invalid();
  if(deletion&&(!isUUID(value.authorizationIntentID)||value.authorizationIntentID===value.intentID
    ||!isHash(value.previousDigest)||!isHash(value.nextDigest)||value.previousDigest===value.nextDigest))invalid();
  const changes=value.changes.map(change=>{
   if(!keys(change,['vaultKind','ownerID','vaultID','revision','ciphertextHash','beforeEnvelopeHash','envelopeHash'])
     ||change.vaultKind!=='TEAM'||!isUUID(change.ownerID)||!isUUID(change.vaultID)
     ||!Number.isSafeInteger(change.revision)||change.revision<(deletion?0:1)||!isHash(change.ciphertextHash)
     ||!isHash(change.beforeEnvelopeHash)||!isHash(change.envelopeHash)||change.beforeEnvelopeHash===change.envelopeHash)invalid();
   return {vaultKind:'TEAM',ownerID:change.ownerID,vaultID:change.vaultID,revision:change.revision,
    ciphertextHash:change.ciphertextHash,beforeEnvelopeHash:change.beforeEnvelopeHash,envelopeHash:change.envelopeHash};
  }).sort((a,b)=>compare(a.vaultID,b.vaultID));
  if(new Set(changes.map(change=>change.vaultID)).size!==changes.length||
    (!deletion&&new Set(changes.map(change=>change.ownerID)).size!==1))invalid();
  return {version:2,type:value.type,intentID:value.intentID,
   ...(deletion?{userID:value.userID,vault,authorizationIntentID:value.authorizationIntentID,
    previousDigest:value.previousDigest,nextDigest:value.nextDigest}:{operationID:value.operationID}),changes};
 }
 if(['V1_CONFIRMED_COMMIT','V1_PROVEN_ABORT'].includes(value.type)){
  if(!keys(value,['version','type','intentID','intentDigest'])||!isUUID(value.intentID)||!isHash(value.intentDigest))invalid();
  return {version:2,type:value.type,intentID:value.intentID,intentDigest:value.intentDigest};
 }
 if(value.type==='PENDING_INTENT'){
  if(!keys(value,['version','type','intentID','operationID','kind','schemaFloor','vaults'])||!isUUID(value.intentID)||!isUUID(value.operationID))invalid();
  if(!((value.kind==='MIGRATION'&&[19,20].includes(value.schemaFloor))||(value.kind==='PUBLICATION'&&value.schemaFloor===22)))invalid();
  if(!Array.isArray(value.vaults)||!value.vaults.length||value.vaults.length>10||(value.kind==='MIGRATION'&&value.vaults.length!==1))invalid();
  const vaults=value.vaults.map(v=>tuple(v,value.schemaFloor!==19)).sort(compareVault);
  if(new Set(vaults.map(v=>v.vaultID)).size!==vaults.length||new Set(vaults.map(v=>v.teamID)).size!==1)invalid();
  return {version:2,type:value.type,intentID:value.intentID,operationID:value.operationID,kind:value.kind,schemaFloor:value.schemaFloor,vaults};
 }
 if(!['CONFIRMED_COMMIT','PROVEN_ABORT'].includes(value.type)||!keys(value,['version','type','intentID','intentDigest'])||
  !(isUUID(value.intentID)||(typeof value.intentID==='string'&&/^legacy:[a-f0-9]{64}$/u.test(value.intentID)))||!isHash(value.intentDigest))invalid();
 return {version:2,type:value.type,intentID:value.intentID,intentDigest:value.intentDigest};
}

export function fenceIntentDigest(value){
 const event=validateFenceEvent(value);
 if(event.type==='V1_TEAM_AUTHORIZATION_PENDING'){
  return createHash('sha256').update('selective-remote/v1-team-authorization-intent/v1\0').update(canonical(event)).digest('hex');
 }
 if(event.type===accountDeletionType){
  return createHash('sha256').update('selective-remote/v1-account-deletion-intent/v1\0').update(canonical(event)).digest('hex');
 }
 if(event.version===2&&!['PENDING_INTENT','V1_PENDING_INTENT','V1_WRAPPER_BATCH_PENDING_INTENT'].includes(event.type))invalid();
 const domain=event.type==='V1_WRAPPER_BATCH_PENDING_INTENT'?'selective-remote/v1-wrapper-batch-fence-intent/v1\0':event.type==='V1_PENDING_INTENT'?'selective-remote/v1-writer-fence-intent/v1\0':event.version===2?'selective-remote/deployment-fence-intent/v2\0':'selective-remote/deployment-fence-intent/legacy-v1\0';
 return createHash('sha256').update(domain).update(canonical(event)).digest('hex');
}

export function reduceFenceEvents(events){
 if(!Array.isArray(events))invalid();
 const intents=new Map(),outcomes=new Map(),committed=new Map(),pending=new Map(),generations=new Map(),vaultTeams=new Map();
 const v1Intents=new Map(),v1Outcomes=new Map(),v1Committed=new Map(),v1Pending=new Map(),v1Owners=new Map(),v1Operations=new Map();
 const revokedSessionIDs=new Set(),revokedDeviceIDs=new Set(),revokedAccountIDs=new Set();
 const passwordResetIDs=new Map(),passwordIdentityIDs=new Map();
 const pilotIDs=new Set(),admissionIDs=new Set();
 const teamAuthorizationIntents=new Map(),teamAuthorizationOutcomes=new Map();
 let writerFloor=0,v1Baseline=null,personalWritePilot=null;
 let productionPersonalPilotHistory=false,productionPersonalAdmission=null;
 let teamAuthorizationBaseline=null,teamAuthorizationDigest=null,teamAuthorizationPending=null;
 let teamAuthorizationProtocol=0,teamAuthorizationUpgrade=null;
 for(const raw of events){
  const event=validateFenceEvent(raw);
  if(event.type==='V1_WRITER_FLOOR'){if(pending.size||v1Pending.size)conflict();writerFloor=Math.max(writerFloor,event.writerProtocol);continue;}
  if(event.type==='V1_TEAM_AUTHORIZATION_BASELINE'){
   if(teamAuthorizationBaseline){if(!same(teamAuthorizationBaseline,event))conflict();continue;}
   if(writerFloor!==1||!v1Baseline||pending.size||v1Pending.size||personalWritePilot)conflict();
   teamAuthorizationBaseline=event;
   teamAuthorizationProtocol=event.authorizationProtocol;
   teamAuthorizationDigest=event.digest;
   continue;
  }
  if(event.type==='V1_TEAM_AUTHORIZATION_FORMAT_UPGRADED'){
   if(teamAuthorizationUpgrade){if(!same(teamAuthorizationUpgrade,event))conflict();continue;}
   if(teamAuthorizationProtocol!==1||teamAuthorizationPending||personalWritePilot||
     pending.size||v1Pending.size||committed.size||event.previousDigest!==teamAuthorizationDigest)conflict();
   teamAuthorizationUpgrade=event;
   teamAuthorizationProtocol=2;
   teamAuthorizationDigest=event.nextDigest;
   continue;
  }
  if(event.type==='V1_TEAM_AUTHORIZATION_PENDING'){
   const intent={...event,intentDigest:fenceIntentDigest(event)},prior=teamAuthorizationIntents.get(event.intentID);
   if(prior){if(!same(prior,intent))conflict();continue;}
   if(!teamAuthorizationBaseline||teamAuthorizationPending||pending.size||event.previousDigest!==teamAuthorizationDigest)conflict();
   if(event.vaultIntentID&&v1Pending.get(event.vaultIntentID)?.intentDigest!==event.vaultIntentDigest)conflict();
   teamAuthorizationIntents.set(event.intentID,intent);
   teamAuthorizationPending=intent;
   continue;
  }
  if(event.type==='V1_TEAM_AUTHORIZATION_CONFIRMED'||event.type==='V1_TEAM_AUTHORIZATION_ABORTED'){
   const prior=teamAuthorizationOutcomes.get(event.intentID);
   if(prior){if(!same(prior,event))conflict();continue;}
   if(teamAuthorizationPending?.intentID!==event.intentID||
     teamAuthorizationPending.intentDigest!==event.intentDigest)conflict();
   if(teamAuthorizationPending.vaultIntentID){
    const resolution=v1Outcomes.get(teamAuthorizationPending.vaultIntentID);
    const expected=event.type==='V1_TEAM_AUTHORIZATION_CONFIRMED'?'V1_CONFIRMED_COMMIT':'V1_PROVEN_ABORT';
    if(resolution?.type!==expected||resolution.intentDigest!==teamAuthorizationPending.vaultIntentDigest)conflict();
   }
   if(event.type==='V1_TEAM_AUTHORIZATION_CONFIRMED')teamAuthorizationDigest=teamAuthorizationPending.nextDigest;
   teamAuthorizationOutcomes.set(event.intentID,event);
   teamAuthorizationPending=null;
   continue;
  }
  if(event.type==='V1_PERSONAL_PILOT_OPENED'||event.type===productionPilotOpened){
   const vault=v1Committed.get('PERSONAL:'+event.vaultID);
   if(writerFloor!==1||!v1Baseline||pending.size||v1Pending.size||teamAuthorizationPending||personalWritePilot||productionPersonalAdmission||pilotIDs.has(event.pilotID)||
    vault?.ownerID!==event.ownerID||revokedAccountIDs.has(event.ownerID))conflict();
   if(event.type===productionPilotOpened){
    if(teamAuthorizationProtocol!==2||committed.size)conflict();
    productionPersonalPilotHistory=true;
   }else if(productionPersonalPilotHistory||admissionIDs.size)conflict();
   pilotIDs.add(event.pilotID);
   personalWritePilot=event;
   continue;
  }
  if(event.type==='V1_PERSONAL_PILOT_CLOSED'||event.type===productionPilotClosed){
   if(personalWritePilot?.pilotID!==event.pilotID||
    (event.type===productionPilotClosed)!==(personalWritePilot.type===productionPilotOpened)||
    [...v1Pending.values()].some(intent=>intent.pilotID===event.pilotID))conflict();
   personalWritePilot=null;
   continue;
  }
  if(event.type===productionAdmissionEnabled){
   if(writerFloor!==1||!v1Baseline||teamAuthorizationProtocol!==2||committed.size||pending.size||v1Pending.size||
     teamAuthorizationPending||personalWritePilot||productionPersonalAdmission||admissionIDs.has(event.admissionID))conflict();
   admissionIDs.add(event.admissionID);
   productionPersonalAdmission=event;
   continue;
  }
  if(event.type===productionAdmissionDisabled){
   if(productionPersonalAdmission?.admissionID!==event.admissionID||
     [...v1Pending.values()].some(intent=>intent.admissionID===event.admissionID))conflict();
   productionPersonalAdmission=null;
   continue;
  }
  if(event.type==='V1_SESSION_REVOKED'){
   if(writerFloor!==1||!v1Baseline)conflict();
   revokedSessionIDs.add(event.sessionID);continue;
  }
  if(event.type==='V1_DEVICE_REVOKED'||event.type==='V1_ACCOUNT_REVOKED'){
   if(writerFloor!==1||!v1Baseline)conflict();
   if(event.type==='V1_DEVICE_REVOKED')revokedDeviceIDs.add(event.deviceID);
   else { revokedAccountIDs.add(event.userID);passwordResetIDs.delete(event.userID); }
   continue;
  }
  if(event.type==='V1_PASSWORD_RESET_ISSUED'||event.type==='V1_PASSWORD_RESET_COMPLETED'){
   if(writerFloor!==1||!v1Baseline||revokedAccountIDs.has(event.userID)||
     [...v1Pending.values()].some(item=>item.type===accountDeletionType&&item.userID===event.userID))conflict();
   if(event.type==='V1_PASSWORD_RESET_ISSUED')passwordResetIDs.set(event.userID,event.resetID);
   else {
    if(passwordResetIDs.get(event.userID)!==event.resetID)conflict();
    passwordResetIDs.delete(event.userID);passwordIdentityIDs.set(event.userID,event.identityID);
    for(const sessionID of event.sessionIDs)revokedSessionIDs.add(sessionID);
   }
   continue;
  }
  if(event.type==='V1_BASELINE'){
   if((writerFloor!==0&&!v1Baseline)||v1Intents.size||pending.size||v1Pending.size)conflict();
   if(v1Baseline){if(!same(v1Baseline,event))conflict();continue;}
   v1Baseline=event;
   for(const item of event.vaults){const key=item.vaultKind+':'+item.vaultID;v1Owners.set(key,item.ownerID);v1Committed.set(key,item);}
   continue;
  }
  if(event.type==='V1_PENDING_INTENT'){
   if(writerFloor!==1||!v1Baseline||pending.size)conflict();
   const digest=fenceIntentDigest(event),old=v1Intents.get(event.intentID);
   const intent={...event,intentDigest:digest},key=event.vaultKind+':'+event.vaultID;
   if(old){if(!same(old,intent))conflict();continue;}
   if([...v1Pending.values()].some(item=>item.type===accountDeletionType))conflict();
   if(event.vaultKind==='PERSONAL'&&revokedAccountIDs.has(event.ownerID))conflict();
   // Registration still creates empty Vaults. All later Personal revisions need a production permit.
   if((productionPersonalPilotHistory||admissionIDs.size)&&event.vaultKind==='PERSONAL'&&event.baseRevision>=0&&
     !event.admissionID&&(!event.pilotID||personalWritePilot?.type!==productionPilotOpened))conflict();
   if(event.admissionID&&productionPersonalAdmission?.admissionID!==event.admissionID)conflict();
   if(event.pilotID&&(personalWritePilot?.pilotID!==event.pilotID||personalWritePilot.ownerID!==event.ownerID||
     personalWritePilot.vaultID!==event.vaultID||revokedAccountIDs.has(event.ownerID)))conflict();
   if(v1Operations.has(event.operationID))conflict();
   if(v1Owners.has(key)&&v1Owners.get(key)!==event.ownerID)conflict();
   if([...v1Pending.values()].some(p=>p.type==='V1_WRAPPER_BATCH_PENDING_INTENT'?p.changes.some(change=>change.vaultKind===event.vaultKind&&change.vaultID===event.vaultID):p.vaultKind===event.vaultKind&&p.vaultID===event.vaultID))conflict();
   const previous=v1Committed.get(key);
   if(event.baseRevision === -1 ? Boolean(previous) : event.baseRevision!==(previous?.revision??0))conflict();
   v1Owners.set(key,event.ownerID);v1Operations.set(event.operationID,event.intentID);v1Intents.set(event.intentID,intent);v1Pending.set(event.intentID,intent);continue;
  }
  if(event.type==='V1_WRAPPER_BATCH_PENDING_INTENT'||event.type===accountDeletionType){
   if(writerFloor!==1||!v1Baseline||pending.size)conflict();
   const intent={...event,intentDigest:fenceIntentDigest(event)},old=v1Intents.get(event.intentID);
   if(old){if(!same(old,intent))conflict();continue;}
   const deletion=event.type===accountDeletionType;
   if(deletion){
    if(teamAuthorizationProtocol!==2||teamAuthorizationPending||v1Pending.size||
      personalWritePilot?.type==='V1_PERSONAL_PILOT_OPENED'||event.previousDigest!==teamAuthorizationDigest||teamAuthorizationIntents.has(event.authorizationIntentID))conflict();
    const previous=[...v1Committed.values()].find(item=>item.vaultKind==='PERSONAL'&&item.ownerID===event.userID);
    if(!same(previous??null,event.vault))conflict();
   }else{
    if(v1Operations.has(event.operationID)||[...v1Pending.values()].some(item=>item.type===accountDeletionType))conflict();
   }
   for(const change of event.changes){
    const key=change.vaultKind+':'+change.vaultID,previous=v1Committed.get(key);
    if(!previous||previous.ownerID!==change.ownerID||previous.revision!==change.revision
      ||previous.ciphertextHash!==change.ciphertextHash||previous.envelopeHash!==change.beforeEnvelopeHash)conflict();
    if([...v1Pending.values()].some(p=>p.type==='V1_WRAPPER_BATCH_PENDING_INTENT'?p.changes.some(item=>item.vaultKind===change.vaultKind&&item.vaultID===change.vaultID):p.vaultKind===change.vaultKind&&p.vaultID===change.vaultID))conflict();
   }
   if(deletion){
    // A single authenticated event fences both projections before COMMIT.
    const authorization={
     version:2,type:'V1_TEAM_AUTHORIZATION_PENDING',intentID:event.authorizationIntentID,
     previousDigest:event.previousDigest,nextDigest:event.nextDigest,
     vaultIntentID:event.intentID,vaultIntentDigest:intent.intentDigest,
    };
    teamAuthorizationPending={...authorization,intentDigest:fenceIntentDigest(authorization)};
    teamAuthorizationIntents.set(authorization.intentID,teamAuthorizationPending);
   }else v1Operations.set(event.operationID,event.intentID);
   v1Intents.set(event.intentID,intent);v1Pending.set(event.intentID,intent);continue;
  }
  if(event.type==='V1_CONFIRMED_COMMIT'||event.type==='V1_PROVEN_ABORT'){
   const intent=v1Intents.get(event.intentID);if(!intent||intent.intentDigest!==event.intentDigest)conflict();
   const old=v1Outcomes.get(event.intentID);if(old){if(!same(old,event))conflict();continue;}
   const confirmed=event.type==='V1_CONFIRMED_COMMIT';
   if(intent.type===accountDeletionType){
    if(teamAuthorizationPending?.intentID!==intent.authorizationIntentID)conflict();
    const authorization=teamAuthorizationPending;
    teamAuthorizationOutcomes.set(authorization.intentID,{
     version:2,type:confirmed?'V1_TEAM_AUTHORIZATION_CONFIRMED':'V1_TEAM_AUTHORIZATION_ABORTED',
     intentID:authorization.intentID,intentDigest:authorization.intentDigest,
    });
    teamAuthorizationPending=null;
    if(confirmed){
     teamAuthorizationDigest=authorization.nextDigest;
     revokedAccountIDs.add(intent.userID);
     passwordResetIDs.delete(intent.userID);
     if(intent.vault)v1Committed.delete('PERSONAL:'+intent.vault.vaultID);
    }
   }
   if(confirmed){
    const changes=intent.changes??[intent];
    for(const item of changes)v1Committed.set(item.vaultKind+':'+item.vaultID,
     {vaultKind:item.vaultKind,ownerID:item.ownerID,vaultID:item.vaultID,revision:item.revision,ciphertextHash:item.ciphertextHash,envelopeHash:item.envelopeHash});
   }
   v1Pending.delete(event.intentID);v1Outcomes.set(event.intentID,event);continue;
  }
  if(!event.version||event.type==='PENDING_INTENT'){
   if(v1Pending.size||productionPersonalAdmission)conflict();
   const intentDigest=fenceIntentDigest(event);
   const intent=event.version===2?{...event,intentDigest}:{version:1,type:'PENDING_INTENT',legacy:true,intentID:'legacy:'+intentDigest,
    operationID:event.attemptID,kind:'MIGRATION',schemaFloor:event.schemaFloor,
    vaults:[{teamID:event.teamID,vaultID:event.vaultID,attemptID:event.attemptID,manifestHash:event.manifestHash}],intentDigest};
   const old=intents.get(intent.intentID);
   if(old){if(!same(old,intent))conflict();continue;}
   for(const v of intent.vaults){
    if(vaultTeams.has(v.vaultID)&&vaultTeams.get(v.vaultID)!==v.teamID)conflict();vaultTeams.set(v.vaultID,v.teamID);
    if([...pending.values()].some(p=>p.vaults.some(w=>scope(w)===scope(v))))conflict();
    const previous=committed.get(scope(v));
    if(previous){
     if(previous.sequence!==undefined){
      if(v.sequence===undefined||v.sequence<previous.sequence)conflict();
      if(v.sequence===previous.sequence&&['generationID','headerHash','manifestHash'].some(k=>v[k]!==previous[k]))conflict();
     }else if(v.sequence===undefined){if(v.attemptID!==previous.attemptID||v.manifestHash!==previous.manifestHash)conflict();}
     else if(v.sequence===1&&v.generationID!==previous.attemptID)conflict();
     if(intent.schemaFloor<previous.schemaFloor)conflict();
    }
    const generationID=v.generationID??v.attemptID,known=generations.get(generationID);
    if(known){
     if(['teamID','vaultID','manifestHash'].some(k=>known[k]!==v[k]))conflict();
     if(known.sequence!==undefined&&(known.sequence!==v.sequence||known.headerHash!==v.headerHash))conflict();
    }
    if(!known||v.sequence!==undefined)generations.set(generationID,v);
   }
   intents.set(intent.intentID,intent);pending.set(intent.intentID,intent);
  }else{
   const intent=intents.get(event.intentID);if(!intent||intent.intentDigest!==event.intentDigest)conflict();
   const old=outcomes.get(event.intentID);if(old){if(!same(old,event))conflict();continue;}
   if(intent.legacy&&event.type==='PROVEN_ABORT')conflict();
   if(event.type==='CONFIRMED_COMMIT')for(const v of intent.vaults)committed.set(scope(v),{...v,schemaFloor:intent.schemaFloor});
   pending.delete(event.intentID);outcomes.set(event.intentID,event);
  }
 }
 const finalCommitted=[...committed.values()].sort(compareVault),finalPending=[...pending.values()].sort((a,b)=>compare(a.intentID,b.intentID));
 // Authentication is denied until the deletion is confirmed or proven aborted.
 const deniedAccounts=new Set(revokedAccountIDs);
 for(const intent of v1Pending.values())if(intent.type===accountDeletionType)deniedAccounts.add(intent.userID);
 return {...(writerFloor?{writerFloor}:{}),
  ...(teamAuthorizationBaseline?{
    v1TeamAuthorization:{protocol:teamAuthorizationProtocol,digest:teamAuthorizationDigest,pending:teamAuthorizationPending},
    v1TeamAuthorizationOutcomes:[...teamAuthorizationOutcomes.values()],
  }:{}),
  ...(personalWritePilot?{personalWritePilot}:{}),
  ...(productionPersonalPilotHistory?{productionPersonalPilotHistory:true}:{}),
  ...(admissionIDs.size?{productionPersonalAdmissionVersion:1}:{}),
  ...(productionPersonalAdmission?{productionPersonalAdmission}:{}),
  ...(revokedSessionIDs.size?{revokedSessionIDs:[...revokedSessionIDs].sort(compare)}:{}),
  ...(revokedDeviceIDs.size?{revokedDeviceIDs:[...revokedDeviceIDs].sort(compare)}:{}),
  ...(deniedAccounts.size?{revokedAccountIDs:[...deniedAccounts].sort(compare)}:{}),
  ...(passwordResetIDs.size?{passwordResetIDs:Object.fromEntries(passwordResetIDs)}:{}),
  ...(passwordIdentityIDs.size?{passwordIdentityIDs:Object.fromEntries(passwordIdentityIDs)}:{}),
  ...([...v1Intents.values()].some(item=>item.baseRevision===-1)?{emptyVaultCreationVersion:1}:{}),
  ...([...v1Intents.values()].some(item=>item.type==='V1_WRAPPER_BATCH_PENDING_INTENT')?{wrapperEnvelopeVersion:1}:{}),
  ...(v1Baseline?{v1BaselineID:v1Baseline.baselineID,v1Pending:[...v1Pending.values()],v1Committed:[...v1Committed.values()],v1Outcomes:[...v1Outcomes.values()]}:{}),
  schemaFloor:Math.max(teamAuthorizationProtocol===2?23:19,
    ...finalCommitted.map(v=>v.schemaFloor),...finalPending.map(p=>p.schemaFloor)),committed:finalCommitted,
  pending:finalPending,outcomes:[...outcomes.values()].sort((a,b)=>compare(a.intentID,b.intentID))};
}
