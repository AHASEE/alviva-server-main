-- Apply this migration in the intended Supabase project BEFORE deploying the new backend.
-- The UTC-day counter includes both completed scans and short-lived reservations.
BEGIN;

CREATE TABLE IF NOT EXISTS public.alviva_scan_quota_daily (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  quota_day date NOT NULL,
  used integer NOT NULL DEFAULT 0 CHECK (used BETWEEN 0 AND 5),
  PRIMARY KEY (user_id, quota_day)
);

CREATE TABLE IF NOT EXISTS public.alviva_scan_quota_reservations (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  quota_day date NOT NULL,
  expires_at timestamptz NOT NULL,
  FOREIGN KEY (user_id, quota_day)
    REFERENCES public.alviva_scan_quota_daily(user_id, quota_day) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS alviva_scan_quota_reservations_user_day_expiry
  ON public.alviva_scan_quota_reservations (user_id, quota_day, expires_at);

ALTER TABLE public.alviva_scan_quota_daily ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.alviva_scan_quota_reservations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.alviva_scan_quota_daily, public.alviva_scan_quota_reservations
  FROM PUBLIC, anon, authenticated;

-- Preserve valid pre-migration usage for the cutover UTC day. A legacy user's
-- local date may be one day ahead of UTC. Do not rewrite auth metadata.
WITH legacy AS (
  SELECT id, (timezone('UTC', statement_timestamp()))::date AS quota_day,
    raw_app_meta_data->>'alviva_daily_scan_date' AS old_date,
    raw_app_meta_data->>'alviva_daily_scan_used' AS old_used
  FROM auth.users
)
INSERT INTO public.alviva_scan_quota_daily(user_id, quota_day, used)
SELECT id, quota_day,
  CASE WHEN old_used ~ '^[0-9]{1,3}$' THEN LEAST(old_used::integer, 5) ELSE 0 END
FROM legacy
WHERE old_date IN (quota_day::text, (quota_day + 1)::text)
ON CONFLICT (user_id, quota_day) DO NOTHING;

CREATE OR REPLACE FUNCTION public.alviva_scan_quota(
  p_user_id uuid, p_action text, p_reservation_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_day date := (pg_catalog.timezone('UTC', pg_catalog.clock_timestamp()))::date;
  v_used integer;
  v_expired integer;
  v_accepted boolean := false;
  v_affected integer;
BEGIN
  IF p_action IS NULL OR p_action NOT IN ('status', 'reserve', 'complete', 'release') OR p_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid quota request';
  END IF;
  IF p_action <> 'status' AND p_reservation_id IS NULL THEN
    RAISE EXCEPTION 'Reservation ID is required';
  END IF;

  IF p_action IN ('status', 'reserve') THEN
    INSERT INTO public.alviva_scan_quota_daily(user_id, quota_day)
      VALUES (p_user_id, v_day) ON CONFLICT (user_id, quota_day) DO NOTHING;
  ELSE
    -- Finish the reservation on its original date, even across UTC midnight.
    SELECT quota_day INTO v_day
    FROM public.alviva_scan_quota_reservations
    WHERE id = p_reservation_id AND user_id = p_user_id;
    IF NOT FOUND THEN
      RETURN pg_catalog.jsonb_build_object('accepted', false, 'used', NULL);
    END IF;
  END IF;

  -- Serializes quota decisions for this user/day in PostgreSQL across instances.
  SELECT used INTO STRICT v_used FROM public.alviva_scan_quota_daily
    WHERE user_id = p_user_id AND quota_day = v_day FOR UPDATE;

  -- Recover slots from crashed workers. A late result may not complete an expired slot.
  DELETE FROM public.alviva_scan_quota_reservations
    WHERE user_id = p_user_id AND quota_day = v_day
      AND expires_at <= pg_catalog.clock_timestamp();
  GET DIAGNOSTICS v_expired = ROW_COUNT;
  IF v_expired > 0 THEN
    v_used := GREATEST(v_used - v_expired, 0);
    UPDATE public.alviva_scan_quota_daily SET used = v_used
      WHERE user_id = p_user_id AND quota_day = v_day;
  END IF;

  IF p_action = 'status' THEN
    v_accepted := true;
  ELSIF p_action = 'reserve' THEN
    IF v_used < 5 THEN
      INSERT INTO public.alviva_scan_quota_reservations(id, user_id, quota_day, expires_at)
        VALUES (p_reservation_id, p_user_id, v_day, pg_catalog.clock_timestamp() + interval '2 minutes')
        ON CONFLICT (id) DO NOTHING;
      GET DIAGNOSTICS v_affected = ROW_COUNT;
      IF v_affected = 1 THEN
        v_used := v_used + 1;
        UPDATE public.alviva_scan_quota_daily SET used = v_used
          WHERE user_id = p_user_id AND quota_day = v_day;
        v_accepted := true;
      END IF;
    END IF;
  ELSE
    DELETE FROM public.alviva_scan_quota_reservations
      WHERE id = p_reservation_id AND user_id = p_user_id AND quota_day = v_day;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected = 1 THEN
      v_accepted := true;
      IF p_action = 'release' THEN
        v_used := GREATEST(v_used - 1, 0);
        UPDATE public.alviva_scan_quota_daily SET used = v_used
          WHERE user_id = p_user_id AND quota_day = v_day;
      END IF;
    END IF;
  END IF;

  RETURN pg_catalog.jsonb_build_object('accepted', v_accepted, 'used', v_used, 'quotaDay', v_day);
END;
$$;

-- No direct mobile/anonymous RPC access. The authenticated backend determines user_id.
REVOKE ALL ON FUNCTION public.alviva_scan_quota(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.alviva_scan_quota(uuid, text, uuid) TO service_role;
NOTIFY pgrst, 'reload schema';
COMMIT;
