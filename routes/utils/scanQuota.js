const FREE_DAILY_SCAN_LIMIT = 5;

const buildQuota = (used) => {
  if (!Number.isInteger(used) || used < 0 || used > FREE_DAILY_SCAN_LIMIT) {
    throw new Error('Invalid scan quota response');
  }
  return {
    plan: 'free',
    limit: FREE_DAILY_SCAN_LIMIT,
    used,
    remaining: FREE_DAILY_SCAN_LIMIT - used,
    resetsDaily: true,
  };
};

const runQuotaAction = async (supabase, userId, action, reservationId = null) => {
  const { data, error } = await supabase.rpc('alviva_scan_quota', {
    p_user_id: userId,
    p_action: action,
    p_reservation_id: reservationId,
  });
  if (error) throw error;
  if (!data || typeof data.accepted !== 'boolean') {
    throw new Error('Invalid scan quota response');
  }
  return data;
};

const getDailyScanUsage = async (supabase, userId) => {
  const result = await runQuotaAction(supabase, userId, 'status');
  if (!result.accepted) throw new Error('Unable to load scan quota');
  return buildQuota(result.used);
};

const reserveDailyScan = async (supabase, userId, reservationId) => {
  const result = await runQuotaAction(supabase, userId, 'reserve', reservationId);
  return { accepted: result.accepted, quota: buildQuota(result.used) };
};

const completeDailyScan = async (supabase, userId, reservationId) => {
  const result = await runQuotaAction(supabase, userId, 'complete', reservationId);
  if (!result.accepted) throw new Error('Scan reservation expired or unavailable');
  return buildQuota(result.used);
};

const releaseDailyScan = async (supabase, userId, reservationId) => {
  await runQuotaAction(supabase, userId, 'release', reservationId);
};

module.exports = {
  FREE_DAILY_SCAN_LIMIT,
  getDailyScanUsage,
  reserveDailyScan,
  completeDailyScan,
  releaseDailyScan,
};
