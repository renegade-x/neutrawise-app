-- Fix challenge qualification and early failure.
--
-- Problems found by replaying day-by-day scenarios through audit_my_challenges:
--   1. Cycle to Work Week could never complete: the qualifier renamed the
--      logged mode 'bicycle' to 'cycling' before matching, while the live
--      catalog accepts 'bicycle'.
--   2. Meat-Free Day passed even when beef/chicken/fish was logged: the
--      catalog stores "excluded_groups" but the qualifier only read
--      "excluded_values" (and 'meat' never substring-matched a category).
--   3. Plant-Based Week and Vegan Challenge could never complete: the catalog
--      stores "accepted_groups": ["plant"], the qualifier only read
--      "accepted_values" and had no "plant" group.
--   4. No-car challenges passed on days with no transport logged at all
--      (logging only a meal earned "No Car Day").
--   5. A challenge that could no longer be completed (e.g. a broken
--      consecutive run with too few days left) stayed in progress, holding an
--      active slot until its window ended.
--
-- Both the "*_values" and "*_groups" keys are accepted, so the client's local
-- catalog ('cycling') and the live catalog ('bicycle') both work.

CREATE OR REPLACE FUNCTION public._challenge_day_qualifies(
  p_strategy text, p_criteria jsonb, p_transport jsonb, p_food jsonb,
  p_energy jsonb, p_energy_confirmed boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  -- Transport modes are compared in one canonical form: 'cycling' -> 'bicycle'.
  v_accept_modes text[] := ARRAY(
    SELECT CASE lower(btrim(v)) WHEN 'cycling' THEN 'bicycle' ELSE lower(btrim(v)) END
    FROM jsonb_array_elements_text(COALESCE(p_criteria->'accepted_values', '[]'::jsonb)) v);
  v_tag text := lower(COALESCE(p_criteria->>'tag', ''));
  -- Food groups expand to the exact category keys the app records.
  v_meat text[] := ARRAY['beef', 'lamb_mutton', 'poultry_chicken', 'pork'];
  v_fish text[] := ARRAY['fish_wild', 'shrimp_farmed'];
  v_plant text[] := ARRAY['vegetables_avg', 'fruit_avg', 'legumes_dried', 'tofu',
    'rice_white', 'pasta', 'wheat_bread', 'potatoes', 'nuts_mixed', 'coffee_brewed'];
  v_excluded text[];
  v_accepted text[];
  v_count int;
  v_match boolean;
  v_sum numeric;
  v_cat text;
  v_raw text;
BEGIN
  IF jsonb_array_length(COALESCE(p_transport, '[]'::jsonb)) = 0
     AND jsonb_array_length(COALESCE(p_food, '[]'::jsonb)) = 0
     AND NOT COALESCE(p_energy_confirmed, false) THEN
    RETURN false;
  END IF;

  CASE p_strategy
    WHEN 'APP_BEHAVIOR' THEN RETURN true;

    WHEN 'LOG_FIELD_ZERO' THEN
      IF COALESCE(p_criteria->>'field', '') <> 'car_km' THEN RETURN false; END IF;
      -- A car-free day needs at least one logged trip; skipping transport
      -- entirely is not evidence of a car-free day.
      IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(p_transport, '[]'::jsonb)) x
          WHERE COALESCE(x->>'distance_km', x->>'distanceKm')::numeric > 0) THEN
        RETURN false;
      END IF;
      SELECT COALESCE(SUM(COALESCE(x->>'distance_km', x->>'distanceKm')::numeric), 0) INTO v_sum
        FROM jsonb_array_elements(COALESCE(p_transport, '[]'::jsonb)) x
       WHERE lower(COALESCE(x->>'mode', '')) IN ('car', 'petrol_car', 'diesel_car', 'driving',
         'ev', 'motorcycle', 'taxi', 'rideshare');
      RETURN COALESCE(v_sum, 0) = 0;

    WHEN 'TRANSPORT_ANY_MATCH' THEN
      SELECT count(*) > 0 INTO v_match FROM jsonb_array_elements(COALESCE(p_transport, '[]'::jsonb)) x
       WHERE (CASE lower(COALESCE(x->>'mode', '')) WHEN 'cycling' THEN 'bicycle'
              ELSE lower(COALESCE(x->>'mode', '')) END) = ANY(v_accept_modes)
         AND COALESCE(x->>'distance_km', x->>'distanceKm')::numeric > 0;
      RETURN COALESCE(v_match, false);

    WHEN 'TRANSPORT_ALL_MATCH' THEN
      SELECT count(*), COALESCE(bool_and(
        (CASE lower(COALESCE(x->>'mode', '')) WHEN 'cycling' THEN 'bicycle'
         ELSE lower(COALESCE(x->>'mode', '')) END) = ANY(v_accept_modes)
        AND COALESCE(x->>'distance_km', x->>'distanceKm')::numeric > 0), false)
        INTO v_count, v_match FROM jsonb_array_elements(COALESCE(p_transport, '[]'::jsonb)) x;
      RETURN v_count > 0 AND v_match;

    WHEN 'FOOD_NONE_MATCH' THEN
      v_excluded := ARRAY[]::text[];
      FOR v_raw IN
        SELECT lower(btrim(v)) FROM jsonb_array_elements_text(
          COALESCE(p_criteria->'excluded_values', '[]'::jsonb)
          || COALESCE(p_criteria->'excluded_groups', '[]'::jsonb)) v
      LOOP
        v_excluded := v_excluded || CASE v_raw
          WHEN 'meat' THEN v_meat
          WHEN 'fish' THEN v_fish
          WHEN 'seafood' THEN v_fish
          ELSE ARRAY[replace(v_raw, ' ', '_')] END;
      END LOOP;
      IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(p_food, '[]'::jsonb)) x
          WHERE COALESCE((x->>'grams')::numeric, 0) > 0) THEN RETURN false; END IF;
      FOR v_cat IN SELECT lower(btrim(COALESCE(x->>'category', '')))
          FROM jsonb_array_elements(COALESCE(p_food, '[]'::jsonb)) x
          WHERE COALESCE((x->>'grams')::numeric, 0) > 0 LOOP
        IF v_cat = ANY(v_excluded)
           OR EXISTS (SELECT 1 FROM unnest(v_excluded) e
                      WHERE replace(v_cat, '_', ' ') LIKE '%' || replace(e, '_', ' ') || '%') THEN
          RETURN false;
        END IF;
      END LOOP;
      RETURN true;

    WHEN 'FOOD_ALL_MATCH' THEN
      v_accepted := ARRAY[]::text[];
      FOR v_raw IN
        SELECT lower(btrim(v)) FROM jsonb_array_elements_text(
          COALESCE(p_criteria->'accepted_values', '[]'::jsonb)
          || COALESCE(p_criteria->'accepted_groups', '[]'::jsonb)) v
      LOOP
        v_accepted := v_accepted || CASE v_raw
          WHEN 'plant' THEN v_plant
          WHEN 'vegetables' THEN ARRAY['vegetables_avg', 'potatoes']
          WHEN 'legumes' THEN ARRAY['legumes_dried']
          WHEN 'fruit' THEN ARRAY['fruit_avg']
          WHEN 'grains' THEN ARRAY['rice_white', 'pasta', 'wheat_bread']
          WHEN 'nuts' THEN ARRAY['nuts_mixed']
          ELSE ARRAY[v_raw] END;
      END LOOP;
      IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(p_food, '[]'::jsonb)) x
          WHERE COALESCE((x->>'grams')::numeric, 0) > 0) THEN RETURN false; END IF;
      FOR v_cat IN SELECT lower(btrim(COALESCE(x->>'category', '')))
          FROM jsonb_array_elements(COALESCE(p_food, '[]'::jsonb)) x
          WHERE COALESCE((x->>'grams')::numeric, 0) > 0 LOOP
        IF NOT (v_cat = ANY(v_accepted)) THEN RETURN false; END IF;
      END LOOP;
      RETURN true;

    WHEN 'LOG_TAG_PRESENT' THEN
      IF NOT COALESCE(p_energy_confirmed, false) THEN RETURN false; END IF;
      RETURN EXISTS (SELECT 1 FROM jsonb_array_elements_text(COALESCE(p_energy, '[]'::jsonb)) x
        WHERE lower(x) = v_tag OR (v_tag = 'cold_shower' AND lower(x) = 'cold_showers')
          OR (v_tag = 'cold_showers' AND lower(x) = 'cold_shower'));

    WHEN 'LOG_TAG_ABSENT' THEN
      IF NOT COALESCE(p_energy_confirmed, false) THEN RETURN false; END IF;
      RETURN NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text(COALESCE(p_energy, '[]'::jsonb)) x
        WHERE lower(x) = v_tag OR (v_tag = 'ac' AND lower(x) = 'ac_used'));

    ELSE RETURN false;
  END CASE;
END $function$;

REVOKE ALL ON FUNCTION public._challenge_day_qualifies(text, jsonb, jsonb, jsonb, jsonb, boolean)
  FROM PUBLIC, anon, authenticated;

-- audit_my_challenges: unchanged except that a challenge is failed as soon as
-- the days left in its window can no longer reach the required count
-- (see "Early failure" below).
CREATE OR REPLACE FUNCTION public.audit_my_challenges()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  u public.users%ROWTYPE;
  r record;
  l public.daily_logs%ROWTYPE;
  v_local_today date;
  v_start date;
  v_end date;
  v_last_audited date;
  v_day date;
  v_passed int;
  v_run int;
  v_required int;
  v_days_left int;
  v_qualified boolean;
  v_completed boolean;
  v_failed boolean;
  v_completion_num int;
  v_completion_id bigint;
  v_xp int;
  v_cooldown int;
  v_completed_rows jsonb := '[]'::jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated' USING ERRCODE = '28000'; END IF;
  SELECT * INTO u FROM public.users WHERE id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'profile not found' USING ERRCODE = 'P0002'; END IF;
  v_local_today := ((now() AT TIME ZONE 'UTC') + make_interval(mins => COALESCE(u.utc_offset_minutes, 0)))::date;

  FOR r IN
    SELECT uc.id, uc.challenge_id, uc.started_at, uc.status, c.name, c.category,
      c.difficulty, c.duration_days, c.required_days, c.consecutive, c.strategy,
      c.completion_criteria, c.xp_reward
    FROM public.user_challenges uc JOIN public.challenges c ON c.id = uc.challenge_id
    WHERE uc.user_id = v_uid AND uc.status = 'in_progress' AND uc.completed_at IS NULL
    ORDER BY uc.started_at FOR UPDATE OF uc
  LOOP
    v_start := ((r.started_at AT TIME ZONE 'UTC') + make_interval(mins => COALESCE(u.utc_offset_minutes, 0)))::date;
    v_end := v_start + GREATEST(COALESCE(r.duration_days, 1), 1) - 1;
    v_last_audited := LEAST(v_local_today - 1, v_end);
    v_required := GREATEST(COALESCE(r.required_days, 1), 1);
    v_passed := 0;
    v_run := 0;
    v_completed := false;
    v_failed := false;

    IF v_last_audited >= v_start THEN
      FOR v_day IN SELECT d::date FROM generate_series(
        v_start::timestamp, v_last_audited::timestamp, interval '1 day') AS d LOOP
        SELECT * INTO l FROM public.daily_logs WHERE user_id = v_uid AND date = v_day;
        v_qualified := FOUND AND EXISTS (SELECT 1 FROM public.xp_ledger x
          WHERE x.user_id = v_uid AND x.source = 'daily_log' AND x.source_key = v_day::text
            AND x.amount > 0 AND x.server_verified)
          AND public._challenge_day_qualifies(
          r.strategy, COALESCE(r.completion_criteria, '{}'::jsonb),
          COALESCE(l.transport_entries, '[]'::jsonb), COALESCE(l.food_entries, '[]'::jsonb),
          COALESCE(l.energy_deviations, '[]'::jsonb), COALESCE(l.energy_confirmed, false));
        INSERT INTO public.challenge_daily_progress(user_id, challenge_id, date, qualified)
          VALUES (v_uid, r.challenge_id, v_day, v_qualified)
          ON CONFLICT (user_id, challenge_id, date) DO UPDATE SET qualified = EXCLUDED.qualified;
        IF v_qualified THEN v_passed := v_passed + 1; v_run := v_run + 1;
        ELSIF COALESCE(r.consecutive, false) THEN v_run := 0;
        END IF;
        IF (CASE WHEN COALESCE(r.consecutive, false) THEN v_run ELSE v_passed END) >= v_required THEN
          v_completed := true; EXIT;
        END IF;
      END LOOP;
    END IF;

    -- Today's qualification is recorded for UI feedback, then finalized after
    -- the local day closes so a same-day edit cannot retain a false completion.
    IF v_local_today <= v_end THEN
      SELECT * INTO l FROM public.daily_logs WHERE user_id = v_uid AND date = v_local_today;
      v_qualified := FOUND AND EXISTS (SELECT 1 FROM public.xp_ledger x
        WHERE x.user_id = v_uid AND x.source = 'daily_log' AND x.source_key = v_local_today::text
          AND x.amount > 0 AND x.server_verified)
        AND public._challenge_day_qualifies(
        r.strategy, COALESCE(r.completion_criteria, '{}'::jsonb),
        COALESCE(l.transport_entries, '[]'::jsonb), COALESCE(l.food_entries, '[]'::jsonb),
        COALESCE(l.energy_deviations, '[]'::jsonb), COALESCE(l.energy_confirmed, false));
      INSERT INTO public.challenge_daily_progress(user_id, challenge_id, date, qualified)
        VALUES (v_uid, r.challenge_id, v_local_today, v_qualified)
        ON CONFLICT (user_id, challenge_id, date) DO UPDATE SET qualified = EXCLUDED.qualified;
    END IF;

    IF NOT v_completed AND v_local_today > v_end THEN v_failed := true; END IF;

    -- Early failure: the days not yet settled (today through the window end)
    -- can no longer lift the count to the requirement. For consecutive
    -- challenges only the current run can grow.
    IF NOT v_completed AND NOT v_failed THEN
      v_days_left := v_end - GREATEST(v_last_audited, v_start - 1);
      IF (CASE WHEN COALESCE(r.consecutive, false) THEN v_run ELSE v_passed END)
           + v_days_left < v_required THEN
        v_failed := true;
      END IF;
    END IF;

    IF v_completed THEN
      SELECT count(*) + 1 INTO v_completion_num FROM public.challenge_completions
        WHERE user_id = v_uid AND challenge_id = r.challenge_id AND server_verified;
      v_xp := round(COALESCE(r.xp_reward, 100) * GREATEST(.50, 1 - .10 * (v_completion_num - 1)))::int;
      v_cooldown := CASE lower(r.difficulty)
        WHEN 'hard' THEN 90 WHEN 'medium' THEN 30
        WHEN 'easy' THEN CASE WHEN r.duration_days = 1 THEN 7 ELSE 14 END ELSE 7 END;
      UPDATE public.user_challenges SET status = 'completed', completed_at = now(),
        days_passed = v_required, progress_percent = 100,
        completion_number = v_completion_num, xp_earned = v_xp,
        cooldown_ends_at = now() + make_interval(days => v_cooldown),
        last_audited_date = v_last_audited
        WHERE id = r.id;
      INSERT INTO public.challenge_completions(user_id, challenge_id, completed_at, xp_awarded, completion_num, server_verified)
        VALUES (v_uid, r.challenge_id, now(), v_xp, v_completion_num, true)
        RETURNING id INTO v_completion_id;
      PERFORM public._apply_xp(v_uid, 'challenge', r.challenge_id || ':server:' || v_completion_id::text, v_xp, false);
      UPDATE public.xp_ledger SET server_verified = true
        WHERE user_id = v_uid AND source = 'challenge'
          AND source_key = r.challenge_id || ':server:' || v_completion_id::text;
      v_completed_rows := v_completed_rows || jsonb_build_array(jsonb_build_object(
        'challenge_id', r.challenge_id, 'name', r.name, 'xp_earned', v_xp));
    ELSE
      UPDATE public.user_challenges SET
        status = CASE WHEN v_failed THEN 'failed' ELSE status END,
        days_passed = CASE WHEN COALESCE(r.consecutive, false) THEN v_run ELSE v_passed END,
        progress_percent = LEAST(100, round(100.0 * (CASE WHEN COALESCE(r.consecutive, false) THEN v_run ELSE v_passed END)
          / v_required)::int),
        last_audited_date = v_last_audited
        WHERE id = r.id;
    END IF;
  END LOOP;
  PERFORM public.refresh_my_badges();
  RETURN v_completed_rows;
END $function$;

REVOKE ALL ON FUNCTION public.audit_my_challenges() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.audit_my_challenges() TO authenticated;
