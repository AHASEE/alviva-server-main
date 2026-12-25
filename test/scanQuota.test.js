const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  getDailyScanUsage,
  reserveDailyScan,
  completeDailyScan,
  releaseDailyScan,
} = require('../routes/utils/scanQuota');

const fakeClient = (responses) => ({
  calls: [],
  async rpc(name, params) {
    this.calls.push({ name, params });
    return responses.shift();
  },
});

test('quota actions use authenticated user and a reservation, not client timezone', async () => {
  const client = fakeClient([
    { data: { accepted: true, used: 1 } },
    { data: { accepted: true, used: 2 } },
    { data: { accepted: true, used: 2 } },
    { data: { accepted: false, used: null } },
  ]);
  assert.equal((await getDailyScanUsage(client, 'user-a', 'Pacific/Kiritimati')).remaining, 4);
  assert.equal((await reserveDailyScan(client, 'user-a', 'reservation-a')).accepted, true);
  assert.equal((await completeDailyScan(client, 'user-a', 'reservation-a')).used, 2);
  await releaseDailyScan(client, 'user-a', 'reservation-a');
  assert.deepEqual(client.calls.map((call) => call.params.p_action), ['status', 'reserve', 'complete', 'release']);
  assert.ok(client.calls.every(({ name, params }) => name === 'alviva_scan_quota' && params.p_user_id === 'user-a' && !('timezone' in params)));
});

test('quota exhausted returns five used and zero remaining', async () => {
  const client = fakeClient([{ data: { accepted: false, used: 5 } }]);
  assert.deepEqual(await reserveDailyScan(client, 'user-a', 'reservation-a'), {
    accepted: false, quota: { plan: 'free', limit: 5, used: 5, remaining: 0, resetsDaily: true },
  });
});

test('invalid RPC results, unavailable database and expired reservations fail closed', async () => {
  await assert.rejects(reserveDailyScan(fakeClient([{ error: new Error('RPC unavailable') }]), 'user-a', 'r'));
  await assert.rejects(reserveDailyScan(fakeClient([{ data: { accepted: true, used: 6 } }]), 'user-a', 'r'));
  await assert.rejects(completeDailyScan(fakeClient([{ data: { accepted: false, used: null } }]), 'user-a', 'r'));
});
