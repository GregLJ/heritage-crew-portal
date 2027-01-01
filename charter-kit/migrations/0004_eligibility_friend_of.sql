-- 0004_eligibility_friend_of.sql
-- Adds an explicit 'Friend of' branch to check_patch_eligibility. NOT yet applied.
-- The function is keyed on the TARGET status and nobody advances to 'Friend of',
-- so the branch returns what the ELSE already returned. Nothing else is changed.

begin;

create or replace function public.check_patch_eligibility(p_member_id uuid, p_target_level character varying)
 returns table(is_eligible boolean, days_at_current_level integer, days_remaining integer, eligible_date date)
 language plpgsql
as $function$
DECLARE
    v_member RECORD;
    v_days_required INTEGER;
    v_reference_date DATE;
    v_days_at_level INTEGER;
BEGIN
    SELECT * INTO v_member FROM members WHERE id = p_member_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false, 0, 0, NULL::DATE;
        RETURN;
    END IF;

    CASE p_target_level
        WHEN 'Friend of' THEN
            RETURN QUERY SELECT false, 0, 0, NULL::DATE;
            RETURN;
        WHEN 'Hangaround' THEN
            v_days_required := 30;
            v_reference_date := v_member.supporter_date;
        WHEN 'Prospect' THEN
            v_days_required := 30;
            v_reference_date := v_member.hangaround_date;
        WHEN 'Full Patch' THEN
            v_days_required := 300;
            v_reference_date := v_member.prospect_date;
        ELSE
            RETURN QUERY SELECT false, 0, 0, NULL::DATE;
            RETURN;
    END CASE;

    IF v_reference_date IS NULL THEN
        RETURN QUERY SELECT false, 0, v_days_required, NULL::DATE;
        RETURN;
    END IF;

    v_days_at_level := CURRENT_DATE - v_reference_date;

    RETURN QUERY SELECT
        (v_days_at_level >= v_days_required),
        v_days_at_level,
        GREATEST(v_days_required - v_days_at_level, 0),
        (v_reference_date + v_days_required)::DATE;
END;
$function$;

commit;

-- Verification: expect true.
select pg_get_functiondef('public.check_patch_eligibility(uuid, character varying)'::regprocedure)
  like '%WHEN ''Friend of'' THEN%' as friend_of_branch_present;
