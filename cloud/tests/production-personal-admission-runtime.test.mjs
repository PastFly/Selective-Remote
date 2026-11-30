import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import * as fence from '../src/v1-write-fence.mjs';

test('standing Personal runtime admission requires the explicit flag, active journal state and both capabilities', () => {
  const admission = { version: 2, type: 'V1_PRODUCTION_PERSONAL_ADMISSION_ENABLED', admissionID: randomUUID() };
  const config = { productionTeamEnabled: true, productionPersonalWritesEnabled: true };
  const evidence = { writerFloor: 1, productionTeamEnabled: true, teamAuthorizationProtocol: 2,
    productionPersonalAdmission: admission };
  const capabilities = { v1ProductionTeamVersion: 1, v1ProductionPersonalAdmissionVersion: 1,
    v1ProductionPersonalWritesVersion: 1 };
  const active = (overrides = {}) => fence.currentProductionPersonalAdmission(
    { ...config, ...overrides.config }, { ...evidence, ...overrides.evidence }, { ...capabilities, ...overrides.capabilities });

  assert.deepEqual(active(), admission);
  assert.equal(active({ config: { productionPersonalWritesEnabled: false } }), null);
  assert.equal(active({ config: { productionTeamEnabled: false } }), null);
  assert.equal(active({ evidence: { productionTeamEnabled: false } }), null);
  assert.equal(active({ evidence: { teamAuthorizationProtocol: 1 } }), null);
  assert.equal(active({ evidence: { writerFloor: 0 } }), null);
  assert.equal(active({ evidence: { productionPersonalAdmission: undefined } }), null);
  assert.equal(active({ evidence: { productionPersonalAdmission: { ...admission, admissionID: undefined } } }), null);
  assert.equal(active({ evidence: { productionPersonalAdmission: { ...admission, type: 'V1_PRODUCTION_PERSONAL_ADMISSION_DISABLED' } } }), null);
  assert.equal(active({ evidence: { personalWritePilot: { pilotID: randomUUID() } } }), null);
  assert.equal(active({ capabilities: { v1ProductionPersonalAdmissionVersion: undefined } }), null);
  assert.equal(active({ capabilities: { v1ProductionPersonalWritesVersion: undefined } }), null);
});
