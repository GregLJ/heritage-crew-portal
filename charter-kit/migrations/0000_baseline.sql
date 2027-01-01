--
-- PostgreSQL database dump
--

\restrict zInfOvDbTptRbm5LGcDj6PfHMoTmkzDorVsc1d7FviGKlWMzIqbKfQWf4TvALix

-- Dumped from database version 17.12
-- Dumped by pg_dump version 17.12

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: calculate_event_cost(uuid, uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.calculate_event_cost(p_member_id uuid, p_event_id uuid, p_is_couple boolean DEFAULT false) RETURNS TABLE(member_name text, roadname text, patch_status character varying, pricing_tier character varying, cost numeric, is_free boolean, reason text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_member RECORD;
    v_event RECORD;
    v_tier_name VARCHAR;
    v_price NUMERIC(10,2);
    v_patch_name VARCHAR;
BEGIN
    SELECT m.*, ps.name AS patch_name
    INTO v_member
    FROM members m
    LEFT JOIN patch_status ps ON m.current_patch_status_id = ps.id
    WHERE m.id = p_member_id;

    IF NOT FOUND THEN
        RETURN QUERY SELECT 'Unknown'::TEXT, ''::TEXT, ''::VARCHAR,
            'Guest'::VARCHAR, 0::NUMERIC, true, 'Member not found'::TEXT;
        RETURN;
    END IF;

    v_patch_name := v_member.patch_name;

    CASE v_patch_name
        WHEN 'Retired' THEN v_tier_name := 'Retired Member';
        WHEN 'Full Patch' THEN v_tier_name := 'Full Member';
        WHEN 'Prospect' THEN v_tier_name := 'Prospect';
        ELSE v_tier_name := 'Guest';
    END CASE;

    IF p_is_couple AND v_patch_name <> 'Retired' THEN
        v_tier_name := 'Couple (Member)';
    END IF;

    SELECT * INTO v_event FROM events WHERE id = p_event_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT
            (v_member.first_name || ' ' || v_member.last_name)::TEXT,
            COALESCE(v_member.roadname, '')::TEXT,
            v_patch_name, v_tier_name, 0::NUMERIC, true, 'Event not found'::TEXT;
        RETURN;
    END IF;

    SELECT COALESCE(ep.price, 0) INTO v_price
    FROM event_pricing ep
    JOIN pricing_tiers pt ON ep.pricing_tier_id = pt.id
    WHERE ep.event_id = p_event_id AND pt.name = v_tier_name;

    IF v_patch_name = 'Retired' THEN
        v_price := 0;
    END IF;

    RETURN QUERY SELECT
        (v_member.first_name || ' ' || v_member.last_name)::TEXT,
        COALESCE(v_member.roadname, '')::TEXT,
        v_patch_name, v_tier_name, v_price, (v_price = 0),
        CASE WHEN v_patch_name = 'Retired' THEN 'Retired member — no charge'
             WHEN v_price = 0 THEN 'Free event'
             ELSE 'Standard pricing' END;
END;
$$;


--
-- Name: check_earned_patch_eligibility(uuid, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_earned_patch_eligibility(p_member_id uuid, p_patch_type_name character varying) RETURNS TABLE(is_eligible boolean, already_earned boolean, date_earned date, days_as_full_patch integer, years_as_full_patch numeric, days_required integer, days_remaining integer, eligible_date date)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_member RECORD;
    v_patch_type RECORD;
    v_existing RECORD;
    v_days_as_patch INTEGER;
BEGIN
    SELECT * INTO v_member FROM members WHERE id = p_member_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false, false, NULL::DATE, 0, 0, 0, 0, NULL::DATE;
        RETURN;
    END IF;

    SELECT * INTO v_patch_type FROM earned_patch_types WHERE name = p_patch_type_name;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false, false, NULL::DATE, 0, 0, 0, 0, NULL::DATE;
        RETURN;
    END IF;

    SELECT * INTO v_existing
    FROM member_earned_patches
    WHERE member_id = p_member_id AND earned_patch_type_id = v_patch_type.id;

    IF FOUND THEN
        v_days_as_patch := CASE WHEN v_member.full_patch_date IS NOT NULL
                                THEN CURRENT_DATE - v_member.full_patch_date ELSE 0 END;
        RETURN QUERY SELECT false, true, v_existing.date_earned,
            v_days_as_patch, ROUND(v_days_as_patch / 365.0, 2),
            v_patch_type.minimum_days, 0, NULL::DATE;
        RETURN;
    END IF;

    IF v_member.full_patch_date IS NULL THEN
        RETURN QUERY SELECT false, false, NULL::DATE, 0, 0,
            v_patch_type.minimum_days, v_patch_type.minimum_days, NULL::DATE;
        RETURN;
    END IF;

    v_days_as_patch := CURRENT_DATE - v_member.full_patch_date;

    RETURN QUERY SELECT
        (v_days_as_patch >= v_patch_type.minimum_days),
        false, NULL::DATE, v_days_as_patch,
        ROUND(v_days_as_patch / 365.0, 2),
        v_patch_type.minimum_days,
        GREATEST(v_patch_type.minimum_days - v_days_as_patch, 0),
        (v_member.full_patch_date + v_patch_type.minimum_days)::DATE;
END;
$$;


--
-- Name: check_patch_eligibility(uuid, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_patch_eligibility(p_member_id uuid, p_target_level character varying) RETURNS TABLE(is_eligible boolean, days_at_current_level integer, days_remaining integer, eligible_date date)
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: check_retirement_eligibility(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_retirement_eligibility(p_member_id uuid) RETURNS TABLE(is_eligible_for_tenured boolean, is_eligible_for_medical boolean, days_as_full_patch integer, years_as_full_patch numeric, days_remaining_for_tenured integer, tenured_eligible_date date, is_currently_retired boolean, current_retired_date date, current_retirement_type character varying, has_come_out_of_retirement boolean, came_out_of_retirement_date date)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_member RECORD;
    v_days_required INTEGER := 3650;
    v_days_as_patch INTEGER;
    v_retired_status_id INTEGER;
BEGIN
    SELECT id INTO v_retired_status_id FROM patch_status WHERE name = 'Retired';
    SELECT * INTO v_member FROM members WHERE id = p_member_id;

    IF NOT FOUND THEN
        RETURN QUERY SELECT false, false, 0, 0, 0, NULL::DATE,
            false, NULL::DATE, NULL::VARCHAR, false, NULL::DATE;
        RETURN;
    END IF;

    IF v_member.full_patch_date IS NOT NULL THEN
        v_days_as_patch := CURRENT_DATE - v_member.full_patch_date;
    ELSE
        v_days_as_patch := 0;
    END IF;

    RETURN QUERY SELECT
        (v_member.full_patch_date IS NOT NULL AND v_days_as_patch >= v_days_required),
        true,
        v_days_as_patch,
        CASE WHEN v_member.full_patch_date IS NOT NULL
             THEN ROUND(v_days_as_patch / 365.0, 2) ELSE 0 END,
        CASE WHEN v_member.full_patch_date IS NOT NULL
             THEN GREATEST(v_days_required - v_days_as_patch, 0)
             ELSE v_days_required END,
        CASE WHEN v_member.full_patch_date IS NOT NULL
             THEN (v_member.full_patch_date + v_days_required)::DATE
             ELSE NULL::DATE END,
        (v_member.current_patch_status_id = v_retired_status_id),
        v_member.retired_date,
        v_member.retirement_type,
        (v_member.came_out_of_retirement_date IS NOT NULL),
        v_member.came_out_of_retirement_date;
END;
$$;


--
-- Name: no_overlapping_officer_terms(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.no_overlapping_officer_terms() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NEW.end_date IS NULL THEN
        IF EXISTS (
            SELECT 1 FROM officer_positions op
            WHERE op.position_type_id = NEW.position_type_id
              AND op.id <> NEW.id
              AND op.end_date IS NULL
        ) THEN
            RAISE EXCEPTION 'Position already has an active holder — end the current term before assigning a new one';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;


--
-- Name: onboarding_new_member(character varying, character varying, character varying, character varying, date, date, character varying, character varying, date, date, date, date, date, character varying, date, boolean, character varying, character varying, character varying, character varying, character varying, character varying, character varying, character varying, character varying, character varying, boolean, character varying, character varying, character varying, character varying, text, integer, character varying, character varying, character varying, character varying, character varying, text, character varying, date, date, boolean, text, date, text, boolean, text, date, boolean, numeric, date, character varying, character varying, boolean, date, date, text, boolean, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.onboarding_new_member(p_first_name character varying, p_last_name character varying, p_roadname character varying DEFAULT NULL::character varying, p_email character varying DEFAULT NULL::character varying, p_date_of_birth date DEFAULT NULL::date, p_date_joined date DEFAULT CURRENT_DATE, p_google_user_id character varying DEFAULT NULL::character varying, p_patch_status character varying DEFAULT 'Supporter'::character varying, p_supporter_date date DEFAULT NULL::date, p_hangaround_date date DEFAULT NULL::date, p_prospect_date date DEFAULT NULL::date, p_full_patch_date date DEFAULT NULL::date, p_retired_date date DEFAULT NULL::date, p_retirement_type character varying DEFAULT NULL::character varying, p_came_out_of_retirement date DEFAULT NULL::date, p_dues_exempt boolean DEFAULT false, p_dues_exemption_reason character varying DEFAULT NULL::character varying, p_address_label character varying DEFAULT 'Home'::character varying, p_address_street_1 character varying DEFAULT NULL::character varying, p_address_street_2 character varying DEFAULT NULL::character varying, p_address_city character varying DEFAULT NULL::character varying, p_address_state character varying DEFAULT NULL::character varying, p_address_postal character varying DEFAULT NULL::character varying, p_address_country character varying DEFAULT 'USA'::character varying, p_phone_label character varying DEFAULT 'Mobile'::character varying, p_phone_number character varying DEFAULT NULL::character varying, p_phone_can_text boolean DEFAULT true, p_emergency_name character varying DEFAULT NULL::character varying, p_emergency_rel character varying DEFAULT NULL::character varying, p_emergency_phone character varying DEFAULT NULL::character varying, p_emergency_email character varying DEFAULT NULL::character varying, p_emergency_notes text DEFAULT NULL::text, p_vehicle_year integer DEFAULT NULL::integer, p_vehicle_make character varying DEFAULT NULL::character varying, p_vehicle_model character varying DEFAULT NULL::character varying, p_vehicle_color character varying DEFAULT NULL::character varying, p_vehicle_plate character varying DEFAULT NULL::character varying, p_vehicle_vin character varying DEFAULT NULL::character varying, p_vehicle_notes text DEFAULT NULL::text, p_officer_title character varying DEFAULT NULL::character varying, p_officer_start_date date DEFAULT NULL::date, p_officer_end_date date DEFAULT NULL::date, p_officer_is_acting boolean DEFAULT false, p_officer_acting_reason text DEFAULT NULL::text, p_officer_acting_end_date date DEFAULT NULL::date, p_officer_notes text DEFAULT NULL::text, p_officer_vote_override boolean DEFAULT false, p_officer_vote_override_reason text DEFAULT NULL::text, p_officer_vote_override_date date DEFAULT NULL::date, p_dues_paying boolean DEFAULT false, p_dues_amount numeric DEFAULT NULL::numeric, p_dues_last_payment_date date DEFAULT NULL::date, p_dues_payment_method character varying DEFAULT NULL::character varying, p_dues_reference_number character varying DEFAULT NULL::character varying, p_dues_is_paid_in_full boolean DEFAULT true, p_disciple_bar_date date DEFAULT NULL::date, p_dffd_date date DEFAULT NULL::date, p_notes text DEFAULT NULL::text, p_notes_confidential boolean DEFAULT false, p_recorded_by uuid DEFAULT NULL::uuid) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_member_id        UUID;
    v_patch_status_id  INTEGER;
    v_officer_type_id  INTEGER;
    v_dues_period_id   UUID;
    v_recorded_by      UUID;
    v_results          JSONB := '{}'::JSONB;
    v_patch_rows       INTEGER := 0;
BEGIN
    v_recorded_by := COALESCE(p_recorded_by, NULL);

    -- ═══ 1. CREATE MEMBER ═══
    SELECT id INTO v_patch_status_id
    FROM patch_status WHERE name = p_patch_status;

    IF v_patch_status_id IS NULL THEN
        RETURN json_build_object('success', false, 'error',
            'Unknown patch status: ' || p_patch_status ||
            '. Valid options: Supporter, Hangaround, Prospect, Full Patch, Retired');
    END IF;

    INSERT INTO members (
        first_name, last_name, roadname, email, date_of_birth,
        date_joined, current_patch_status_id, is_active,
        google_user_id,
        supporter_date, hangaround_date, prospect_date, full_patch_date,
        retired_date, retirement_type, came_out_of_retirement_date,
        dues_exempt, dues_exemption_reason, notes
    ) VALUES (
        p_first_name, p_last_name, p_roadname, p_email, p_date_of_birth,
        p_date_joined, v_patch_status_id, true,
        p_google_user_id,
        p_supporter_date, p_hangaround_date, p_prospect_date, p_full_patch_date,
        p_retired_date, p_retirement_type, p_came_out_of_retirement,
        p_dues_exempt, p_dues_exemption_reason, NULL
    )
    RETURNING id INTO v_member_id;

    v_results := v_results || jsonb_build_object('member_id', v_member_id);

    -- ═══ 2. PATCH HISTORY (auto-chained) ═══
    IF p_supporter_date IS NOT NULL THEN
        INSERT INTO member_patch_history (member_id, patch_status_id, effective_date, end_date, notes)
        VALUES (v_member_id, (SELECT id FROM patch_status WHERE name = 'Supporter'),
                p_supporter_date, COALESCE(p_hangaround_date, p_prospect_date, p_full_patch_date, p_retired_date),
                'Joined as Supporter');
        v_patch_rows := v_patch_rows + 1;
    END IF;

    IF p_hangaround_date IS NOT NULL THEN
        INSERT INTO member_patch_history (member_id, patch_status_id, effective_date, end_date, notes)
        VALUES (v_member_id, (SELECT id FROM patch_status WHERE name = 'Hangaround'),
                p_hangaround_date, COALESCE(p_prospect_date, p_full_patch_date, p_retired_date),
                'Voted to Hangaround');
        v_patch_rows := v_patch_rows + 1;
    END IF;

    IF p_prospect_date IS NOT NULL THEN
        INSERT INTO member_patch_history (member_id, patch_status_id, effective_date, end_date, notes)
        VALUES (v_member_id, (SELECT id FROM patch_status WHERE name = 'Prospect'),
                p_prospect_date, COALESCE(p_full_patch_date, p_retired_date),
                'Voted to Prospect');
        v_patch_rows := v_patch_rows + 1;
    END IF;

    IF p_full_patch_date IS NOT NULL THEN
        INSERT INTO member_patch_history (member_id, patch_status_id, effective_date, end_date, notes)
        VALUES (v_member_id, (SELECT id FROM patch_status WHERE name = 'Full Patch'),
                p_full_patch_date, p_retired_date, 'Patched in');
        v_patch_rows := v_patch_rows + 1;
    END IF;

    IF p_retired_date IS NOT NULL THEN
        INSERT INTO member_patch_history (member_id, patch_status_id, effective_date, end_date, notes)
        VALUES (v_member_id, (SELECT id FROM patch_status WHERE name = 'Retired'),
                p_retired_date, NULL, 'Retired (' || COALESCE(p_retirement_type, 'Unknown') || ')');
        v_patch_rows := v_patch_rows + 1;
    END IF;

    v_results := v_results || jsonb_build_object('patch_history_rows', v_patch_rows);

    -- ═══ 3. ADDRESS ═══
    IF p_address_street_1 IS NOT NULL AND p_address_city IS NOT NULL AND p_address_state IS NOT NULL THEN
        INSERT INTO member_addresses (member_id, label, street_1, street_2, city, state, postal_code, country, is_primary)
        VALUES (v_member_id, p_address_label, p_address_street_1, p_address_street_2,
                p_address_city, p_address_state, p_address_postal, p_address_country, true);
        v_results := v_results || jsonb_build_object('address_added', true);
    END IF;

    -- ═══ 4. PHONE ═══
    IF p_phone_number IS NOT NULL THEN
        INSERT INTO member_phone_numbers (member_id, label, phone_number, is_primary, can_receive_texts)
        VALUES (v_member_id, p_phone_label, p_phone_number, true, p_phone_can_text);
        v_results := v_results || jsonb_build_object('phone_added', true);
    END IF;

    -- ═══ 5. EMERGENCY CONTACT ═══
    IF p_emergency_name IS NOT NULL AND p_emergency_phone IS NOT NULL THEN
        INSERT INTO member_emergency_contacts (member_id, contact_name, relationship, phone_number, email, notes, is_primary)
        VALUES (v_member_id, p_emergency_name, p_emergency_rel, p_emergency_phone, p_emergency_email, p_emergency_notes, true);
        v_results := v_results || jsonb_build_object('emergency_contact_added', true);
    END IF;

    -- ═══ 6. VEHICLE ═══
    IF p_vehicle_make IS NOT NULL AND p_vehicle_model IS NOT NULL THEN
        INSERT INTO member_vehicles (member_id, year, make, model, color, plate_number, vin, is_primary, notes)
        VALUES (v_member_id, p_vehicle_year, p_vehicle_make, p_vehicle_model, p_vehicle_color, p_vehicle_plate, p_vehicle_vin, true, p_vehicle_notes);
        v_results := v_results || jsonb_build_object('vehicle_added', true);
    END IF;

    -- ═══ 7. OFFICER POSITION ═══
    IF p_officer_title IS NOT NULL THEN
        SELECT id INTO v_officer_type_id
        FROM officer_position_types WHERE title = p_officer_title;

        IF v_officer_type_id IS NULL THEN
            v_results := v_results || jsonb_build_object('officer_error',
                'Unknown position: ' || p_officer_title ||
                '. Valid options: President, Vice President, Sergeant at Arms, Road Captain, Prayer Sergeant, Secretary, Treasurer');
        ELSE
            INSERT INTO officer_positions (
                member_id, position_type_id, start_date, end_date,
                is_acting, acting_reason, acting_end_date,
                vote_override_approved, vote_override_reason, vote_override_date,
                vote_override_recorded_by, notes
            ) VALUES (
                v_member_id, v_officer_type_id,
                COALESCE(p_officer_start_date, CURRENT_DATE), p_officer_end_date,
                p_officer_is_acting, p_officer_acting_reason, p_officer_acting_end_date,
                p_officer_vote_override, p_officer_vote_override_reason, p_officer_vote_override_date,
                v_recorded_by, p_officer_notes
            );
            v_results := v_results || jsonb_build_object('officer_assigned', p_officer_title);
        END IF;
    END IF;

    -- ═══ 8. DUES PAYMENT ═══
    IF p_dues_paying AND p_dues_amount IS NOT NULL AND p_dues_last_payment_date IS NOT NULL THEN
        -- Find or create the dues period for the payment month
        SELECT id INTO v_dues_period_id
        FROM dues_periods
        WHERE start_date <= p_dues_last_payment_date
          AND end_date >= p_dues_last_payment_date
        LIMIT 1;

        IF v_dues_period_id IS NULL THEN
            INSERT INTO dues_periods (label, start_date, end_date, amount, is_active)
            VALUES (
                TO_CHAR(p_dues_last_payment_date, 'Month YYYY') || ' Dues',
                DATE_TRUNC('month', p_dues_last_payment_date)::DATE,
                (DATE_TRUNC('month', p_dues_last_payment_date) + INTERVAL '1 month' - INTERVAL '1 day')::DATE,
                p_dues_amount, true
            )
            RETURNING id INTO v_dues_period_id;
        END IF;

        INSERT INTO dues_payments (member_id, dues_period_id, amount_paid, payment_date,
            payment_method, reference_number, is_paid_in_full, recorded_by, notes)
        VALUES (v_member_id, v_dues_period_id, p_dues_amount, p_dues_last_payment_date,
            p_dues_payment_method, p_dues_reference_number, p_dues_is_paid_in_full, v_recorded_by, NULL);
        v_results := v_results || jsonb_build_object('dues_payment_added', true);
    END IF;

    -- ═══ 9. EARNED PATCHES ═══
    IF p_disciple_bar_date IS NOT NULL THEN
        INSERT INTO member_earned_patches (member_id, earned_patch_type_id, date_earned, awarded_by)
        VALUES (v_member_id, (SELECT id FROM earned_patch_types WHERE name = 'Disciple Bar'),
                p_disciple_bar_date, v_recorded_by)
        ON CONFLICT (member_id, earned_patch_type_id) DO NOTHING;
        v_results := v_results || jsonb_build_object('disciple_bar_added', true);
    END IF;

    IF p_dffd_date IS NOT NULL THEN
        INSERT INTO member_earned_patches (member_id, earned_patch_type_id, date_earned, awarded_by)
        VALUES (v_member_id, (SELECT id FROM earned_patch_types WHERE name = 'DFFD'),
                p_dffd_date, v_recorded_by)
        ON CONFLICT (member_id, earned_patch_type_id) DO NOTHING;
        v_results := v_results || jsonb_build_object('dffd_added', true);
    END IF;

    -- ═══ 10. NOTES ═══
    IF p_notes IS NOT NULL THEN
        INSERT INTO member_notes (member_id, note_type, note_text, is_confidential, created_by)
        VALUES (v_member_id, 'General', p_notes, p_notes_confidential, v_recorded_by);
        v_results := v_results || jsonb_build_object('note_added', true);
    END IF;

    -- ═══ RETURN SUMMARY ═══
    RETURN json_build_object(
        'success', true,
        'member_id', v_member_id,
        'member_name', p_first_name || ' ' || p_last_name,
        'details', v_results
    );
END;
$$;


--
-- Name: sync_attendance_from_sheet(uuid, date, text, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_attendance_from_sheet(p_member_id uuid, p_event_date date, p_event_label text, p_status_name character varying) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_event_id        UUID;
    v_status_id       INTEGER;
    v_existing_id     UUID;
    v_event_type_id   INTEGER;
    v_attendance_id   UUID;
BEGIN
    SELECT id INTO v_status_id FROM attendance_status WHERE name = p_status_name;
    IF v_status_id IS NULL THEN
        RETURN json_build_object('success', false, 'error', 'Unknown status: ' || p_status_name);
    END IF;

    SELECT id INTO v_event_id FROM events WHERE start_datetime::DATE = p_event_date LIMIT 1;

    IF v_event_id IS NULL THEN
        v_event_type_id := (
            SELECT id FROM event_types
            WHERE CASE
                WHEN p_event_label ILIKE '%weekly%' OR p_event_label ILIKE '%meeting%' THEN name = 'Weekly Meeting'
                WHEN p_event_label ILIKE '%run%' THEN name = 'Run'
                WHEN p_event_label ILIKE '%crew%' THEN name = 'Crew Meet'
                WHEN p_event_label ILIKE '%charity%' THEN name = 'Charity Event'
                WHEN p_event_label ILIKE '%party%' OR p_event_label ILIKE '%social%' THEN name = 'Party / Social'
                ELSE name = 'Other'
            END LIMIT 1
        );
        IF v_event_type_id IS NULL THEN
            v_event_type_id := (SELECT id FROM event_types WHERE name = 'Other');
        END IF;

        INSERT INTO events (event_type_id, title, start_datetime, meeting_week)
        VALUES (v_event_type_id, p_event_label, p_event_date::TIMESTAMPTZ, p_event_date)
        RETURNING id INTO v_event_id;
    END IF;

    SELECT id INTO v_existing_id FROM attendance_records WHERE member_id = p_member_id AND event_id = v_event_id;

    IF v_existing_id IS NOT NULL THEN
        UPDATE attendance_records SET attendance_status_id = v_status_id, updated_at = now() WHERE id = v_existing_id;
        v_attendance_id := v_existing_id;
    ELSE
        INSERT INTO attendance_records (event_id, member_id, attendance_status_id)
        VALUES (v_event_id, p_member_id, v_status_id)
        RETURNING id INTO v_attendance_id;
    END IF;

    RETURN json_build_object('success', true, 'attendance_id', v_attendance_id, 'event_id', v_event_id, 'action', CASE WHEN v_existing_id IS NOT NULL THEN 'updated' ELSE 'inserted' END);
END;
$$;


--
-- Name: sync_event_from_calendar(character varying, timestamp with time zone, timestamp with time zone, text, text, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_event_from_calendar(p_title character varying, p_start_datetime timestamp with time zone, p_end_datetime timestamp with time zone, p_location text, p_description text, p_event_type_name character varying) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_event_id        UUID;
    v_event_type_id   INTEGER;
BEGIN
    SELECT id INTO v_event_type_id FROM event_types WHERE name = p_event_type_name;
    IF v_event_type_id IS NULL THEN
        v_event_type_id := (SELECT id FROM event_types WHERE name = 'Other');
    END IF;

    SELECT id INTO v_event_id FROM events WHERE title = p_title AND start_datetime = p_start_datetime LIMIT 1;

    IF v_event_id IS NOT NULL THEN
        UPDATE events SET end_datetime = p_end_datetime, location_name = p_location, description = p_description, updated_at = now() WHERE id = v_event_id;
    ELSE
        INSERT INTO events (event_type_id, title, description, start_datetime, end_datetime, location_name, meeting_week)
        VALUES (v_event_type_id, p_title, p_description, p_start_datetime, p_end_datetime, p_location, p_start_datetime::DATE)
        RETURNING id INTO v_event_id;
    END IF;

    RETURN json_build_object('success', true, 'event_id', v_event_id);
END;
$$;


--
-- Name: update_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: attendance_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.attendance_records (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    event_id uuid NOT NULL,
    member_id uuid NOT NULL,
    attendance_status_id integer NOT NULL,
    arrival_time timestamp with time zone,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: attendance_status; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.attendance_status (
    id integer NOT NULL,
    name character varying(30) NOT NULL,
    counts_as_present boolean DEFAULT true,
    sort_order integer DEFAULT 999
);


--
-- Name: attendance_status_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.attendance_status_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: attendance_status_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.attendance_status_id_seq OWNED BY public.attendance_status.id;


--
-- Name: dues_payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dues_payments (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    dues_period_id uuid NOT NULL,
    amount_paid numeric(10,2) NOT NULL,
    payment_date date DEFAULT CURRENT_DATE NOT NULL,
    payment_method character varying(50),
    reference_number character varying(100),
    is_paid_in_full boolean DEFAULT true,
    recorded_by uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: dues_periods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dues_periods (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    label character varying(50) NOT NULL,
    start_date date NOT NULL,
    end_date date NOT NULL,
    amount numeric(10,2) NOT NULL,
    is_active boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: earned_patch_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.earned_patch_types (
    id integer NOT NULL,
    name character varying(50) NOT NULL,
    description text,
    requires_full_patch boolean DEFAULT true,
    minimum_days integer NOT NULL,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: earned_patch_types_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.earned_patch_types_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: earned_patch_types_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.earned_patch_types_id_seq OWNED BY public.earned_patch_types.id;


--
-- Name: event_pricing; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.event_pricing (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    event_id uuid NOT NULL,
    pricing_tier_id integer NOT NULL,
    price numeric(10,2) DEFAULT 0 NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: event_rsvps; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.event_rsvps (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    event_id uuid NOT NULL,
    member_id uuid NOT NULL,
    rsvp_status character varying(20) DEFAULT 'Maybe'::character varying NOT NULL,
    plus_guests integer DEFAULT 0,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT chk_rsvp_status CHECK (((rsvp_status)::text = ANY ((ARRAY['Yes'::character varying, 'No'::character varying, 'Maybe'::character varying])::text[])))
);


--
-- Name: event_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.event_types (
    id integer NOT NULL,
    name character varying(50) NOT NULL,
    is_recurring boolean DEFAULT false,
    description text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: event_types_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.event_types_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: event_types_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.event_types_id_seq OWNED BY public.event_types.id;


--
-- Name: events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.events (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    event_type_id integer NOT NULL,
    title character varying(255) NOT NULL,
    description text,
    start_datetime timestamp with time zone NOT NULL,
    end_datetime timestamp with time zone,
    location_name character varying(255),
    location_address text,
    is_multi_day boolean DEFAULT false,
    meeting_week date,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT chk_event_dates CHECK (((end_datetime IS NULL) OR (end_datetime >= start_datetime)))
);


--
-- Name: meeting_minutes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.meeting_minutes (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    event_id uuid NOT NULL,
    doc_url text NOT NULL,
    doc_title character varying(255),
    minutes_date date NOT NULL,
    recorded_by uuid,
    is_approved boolean DEFAULT false,
    approved_date date,
    approved_by uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: member_addresses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_addresses (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    label character varying(50) DEFAULT 'Home'::character varying,
    street_1 character varying(255) NOT NULL,
    street_2 character varying(255),
    city character varying(100) NOT NULL,
    state character varying(50) NOT NULL,
    postal_code character varying(20),
    country character varying(50) DEFAULT 'USA'::character varying,
    is_primary boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: member_earned_patches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_earned_patches (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    earned_patch_type_id integer NOT NULL,
    date_earned date NOT NULL,
    awarded_by uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: member_emergency_contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_emergency_contacts (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    contact_name character varying(150) NOT NULL,
    relationship character varying(100),
    phone_number character varying(30) NOT NULL,
    email extensions.citext,
    notes text,
    is_primary boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: member_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_notes (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    note_type character varying(50) DEFAULT 'General'::character varying,
    note_text text NOT NULL,
    is_confidential boolean DEFAULT false,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: member_patch_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_patch_history (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    patch_status_id integer NOT NULL,
    effective_date date NOT NULL,
    end_date date,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    CONSTRAINT chk_patch_dates CHECK (((end_date IS NULL) OR (end_date >= effective_date)))
);


--
-- Name: member_phone_numbers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_phone_numbers (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    label character varying(50) DEFAULT 'Mobile'::character varying,
    phone_number character varying(30) NOT NULL,
    is_primary boolean DEFAULT false,
    can_receive_texts boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: member_vehicles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_vehicles (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    year integer,
    make character varying(50),
    model character varying(50),
    color character varying(50),
    plate_number character varying(20),
    vin character varying(50),
    is_primary boolean DEFAULT true,
    notes text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.members (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    first_name character varying(100) NOT NULL,
    last_name character varying(100) NOT NULL,
    roadname character varying(100),
    email extensions.citext,
    date_of_birth date,
    date_joined date DEFAULT CURRENT_DATE NOT NULL,
    current_patch_status_id integer,
    is_active boolean DEFAULT true,
    google_user_id character varying(255),
    supporter_date date,
    hangaround_date date,
    prospect_date date,
    full_patch_date date,
    retired_date date,
    retirement_type character varying(20),
    came_out_of_retirement_date date,
    dues_exempt boolean DEFAULT false,
    dues_exemption_reason character varying(100),
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT chk_name_not_empty CHECK ((((first_name)::text <> ''::text) AND ((last_name)::text <> ''::text)))
);


--
-- Name: officer_position_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.officer_position_types (
    id integer NOT NULL,
    title character varying(100) NOT NULL,
    sort_order integer DEFAULT 999,
    can_be_acting boolean DEFAULT false,
    acting_min_patch_rank integer,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: officer_position_types_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.officer_position_types_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: officer_position_types_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.officer_position_types_id_seq OWNED BY public.officer_position_types.id;


--
-- Name: officer_positions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.officer_positions (
    id uuid DEFAULT extensions.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    position_type_id integer NOT NULL,
    start_date date NOT NULL,
    end_date date,
    is_acting boolean DEFAULT false,
    acting_reason text,
    acting_end_date date,
    vote_override_approved boolean DEFAULT false,
    vote_override_reason text,
    vote_override_date date,
    vote_override_recorded_by uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    CONSTRAINT acting_end_date_requires_acting CHECK (((is_acting = true) OR (acting_end_date IS NULL)))
);


--
-- Name: patch_status; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.patch_status (
    id integer NOT NULL,
    name character varying(50) NOT NULL,
    rank_order integer NOT NULL,
    is_active boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: patch_status_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.patch_status_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: patch_status_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.patch_status_id_seq OWNED BY public.patch_status.id;


--
-- Name: pricing_tiers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pricing_tiers (
    id integer NOT NULL,
    name character varying(50) NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: pricing_tiers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.pricing_tiers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: pricing_tiers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.pricing_tiers_id_seq OWNED BY public.pricing_tiers.id;


--
-- Name: v_current_officers; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_current_officers WITH (security_invoker='on') AS
 SELECT opt.title AS "position",
    m.first_name,
    m.last_name,
    m.roadname,
    ps.name AS patch_status,
    op.is_acting,
        CASE
            WHEN (op.is_acting = true) THEN 'Acting'::text
            ELSE 'Full'::text
        END AS role_type,
    op.acting_reason,
    op.start_date,
    op.end_date,
    op.notes
   FROM (((public.officer_positions op
     JOIN public.officer_position_types opt ON ((op.position_type_id = opt.id)))
     JOIN public.members m ON ((op.member_id = m.id)))
     LEFT JOIN public.patch_status ps ON ((m.current_patch_status_id = ps.id)))
  WHERE (op.end_date IS NULL)
  ORDER BY opt.sort_order;


--
-- Name: v_earned_patch_eligibility; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_earned_patch_eligibility WITH (security_invoker='on') AS
 SELECT m.id,
    m.first_name,
    m.last_name,
    m.roadname,
    ps.name AS current_patch_status,
    m.full_patch_date,
    (CURRENT_DATE - m.full_patch_date) AS days_as_full_patch,
    round((((CURRENT_DATE - m.full_patch_date))::numeric / 365.0), 2) AS years_as_full_patch,
    (EXISTS ( SELECT 1
           FROM (public.member_earned_patches mep
             JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
          WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'Disciple Bar'::text)))) AS has_disciple_bar,
    ( SELECT mep.date_earned
           FROM (public.member_earned_patches mep
             JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
          WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'Disciple Bar'::text))) AS disciple_bar_date,
        CASE
            WHEN (m.full_patch_date IS NULL) THEN false
            WHEN (EXISTS ( SELECT 1
               FROM (public.member_earned_patches mep
                 JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
              WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'Disciple Bar'::text)))) THEN false
            WHEN ((CURRENT_DATE - m.full_patch_date) >= 365) THEN true
            ELSE false
        END AS eligible_for_disciple_bar,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
               FROM (public.member_earned_patches mep
                 JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
              WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'Disciple Bar'::text)))))) THEN GREATEST((365 - (CURRENT_DATE - m.full_patch_date)), 0)
            ELSE 0
        END AS days_until_disciple_bar,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
               FROM (public.member_earned_patches mep
                 JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
              WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'Disciple Bar'::text)))))) THEN (m.full_patch_date + 365)
            ELSE NULL::date
        END AS disciple_bar_eligible_on,
    (EXISTS ( SELECT 1
           FROM (public.member_earned_patches mep
             JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
          WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'DFFD'::text)))) AS has_dffd,
    ( SELECT mep.date_earned
           FROM (public.member_earned_patches mep
             JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
          WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'DFFD'::text))) AS dffd_date,
        CASE
            WHEN (m.full_patch_date IS NULL) THEN false
            WHEN (EXISTS ( SELECT 1
               FROM (public.member_earned_patches mep
                 JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
              WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'DFFD'::text)))) THEN false
            WHEN ((CURRENT_DATE - m.full_patch_date) >= 730) THEN true
            ELSE false
        END AS eligible_for_dffd,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
               FROM (public.member_earned_patches mep
                 JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
              WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'DFFD'::text)))))) THEN GREATEST((730 - (CURRENT_DATE - m.full_patch_date)), 0)
            ELSE 0
        END AS days_until_dffd,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
               FROM (public.member_earned_patches mep
                 JOIN public.earned_patch_types ept ON ((mep.earned_patch_type_id = ept.id)))
              WHERE ((mep.member_id = m.id) AND ((ept.name)::text = 'DFFD'::text)))))) THEN (m.full_patch_date + 730)
            ELSE NULL::date
        END AS dffd_eligible_on
   FROM (public.members m
     LEFT JOIN public.patch_status ps ON ((m.current_patch_status_id = ps.id)))
  WHERE ((m.is_active = true) AND (m.full_patch_date IS NOT NULL))
  ORDER BY m.full_patch_date DESC;


--
-- Name: v_event_attendance; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_event_attendance WITH (security_invoker='true') AS
 SELECT e.id AS event_id,
    e.title,
    (e.start_datetime)::date AS event_date,
    (date_trunc('month'::text, e.start_datetime))::date AS event_month,
    et.name AS event_type,
    count(ar.id) AS records,
    count(ar.id) FILTER (WHERE ast.counts_as_present) AS present,
    count(ar.id) FILTER (WHERE ((ast.name)::text = 'Excused'::text)) AS excused,
    count(ar.id) FILTER (WHERE ((ast.name)::text = 'Absent'::text)) AS absent,
    round(((100.0 * (count(ar.id) FILTER (WHERE ast.counts_as_present))::numeric) / (NULLIF(count(ar.id), 0))::numeric), 1) AS present_pct
   FROM (((public.events e
     JOIN public.event_types et ON ((et.id = e.event_type_id)))
     LEFT JOIN public.attendance_records ar ON ((ar.event_id = e.id)))
     LEFT JOIN public.attendance_status ast ON ((ast.id = ar.attendance_status_id)))
  GROUP BY e.id, e.title, e.start_datetime, et.name;


--
-- Name: v_full_patch_tenure; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_full_patch_tenure WITH (security_invoker='on') AS
 SELECT id,
    first_name,
    last_name,
    roadname,
    full_patch_date,
    retired_date,
    (CURRENT_DATE - full_patch_date) AS days_as_full_patch,
    round((((CURRENT_DATE - full_patch_date))::numeric / 365.0), 2) AS years_as_full_patch,
    GREATEST((3650 - (CURRENT_DATE - full_patch_date)), 0) AS days_until_retirement_eligible,
    (full_patch_date + 3650) AS retirement_eligible_on,
        CASE
            WHEN (retired_date IS NOT NULL) THEN 'Retired'::text
            WHEN ((CURRENT_DATE - full_patch_date) >= 3650) THEN 'Eligible for Retirement'::text
            WHEN ((CURRENT_DATE - full_patch_date) >= 3285) THEN 'Within 1 Year of Eligibility'::text
            ELSE 'In Progress'::text
        END AS retirement_status
   FROM public.members m
  WHERE ((full_patch_date IS NOT NULL) AND (is_active = true))
  ORDER BY (CURRENT_DATE - full_patch_date) DESC;


--
-- Name: v_member_attendance_monthly; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_member_attendance_monthly WITH (security_invoker='true') AS
 WITH tracked AS (
         SELECT (date_trunc('month'::text, e_1.start_datetime))::date AS event_month,
            count(DISTINCT e_1.id) AS events_tracked
           FROM (public.attendance_records ar_1
             JOIN public.events e_1 ON ((e_1.id = ar_1.event_id)))
          GROUP BY ((date_trunc('month'::text, e_1.start_datetime))::date)
        )
 SELECT m.id AS member_id,
    m.first_name,
    m.last_name,
    m.roadname,
    ps.name AS patch_status,
    t.event_month,
    t.events_tracked,
    count(ar.id) FILTER (WHERE ast.counts_as_present) AS attended,
    count(ar.id) FILTER (WHERE ((ast.name)::text = 'Excused'::text)) AS excused,
    count(ar.id) FILTER (WHERE ((ast.name)::text = 'Absent'::text)) AS absent,
    (t.events_tracked - count(ar.id)) AS unrecorded,
    round(((100.0 * (count(ar.id) FILTER (WHERE ast.counts_as_present))::numeric) / (NULLIF(t.events_tracked, 0))::numeric), 1) AS attendance_pct
   FROM (((((public.members m
     CROSS JOIN tracked t)
     LEFT JOIN public.events e ON (((date_trunc('month'::text, e.start_datetime))::date = t.event_month)))
     LEFT JOIN public.attendance_records ar ON (((ar.member_id = m.id) AND (ar.event_id = e.id))))
     LEFT JOIN public.attendance_status ast ON ((ast.id = ar.attendance_status_id)))
     LEFT JOIN public.patch_status ps ON ((ps.id = m.current_patch_status_id)))
  WHERE (m.is_active = true)
  GROUP BY m.id, m.first_name, m.last_name, m.roadname, ps.name, t.event_month, t.events_tracked;


--
-- Name: v_member_eligibility; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_member_eligibility WITH (security_invoker='on') AS
 SELECT m.id,
    m.first_name,
    m.last_name,
    m.roadname,
    ps.name AS current_patch_status,
    m.supporter_date,
    m.hangaround_date,
    m.prospect_date,
    m.full_patch_date,
    m.retired_date,
    m.date_joined,
    m.is_active,
    m.dues_exempt,
    m.dues_exemption_reason,
    m.retirement_type,
    m.came_out_of_retirement_date,
        CASE
            WHEN (m.supporter_date IS NOT NULL) THEN (CURRENT_DATE - m.supporter_date)
            ELSE NULL::integer
        END AS days_as_supporter,
        CASE
            WHEN (m.hangaround_date IS NOT NULL) THEN (CURRENT_DATE - m.hangaround_date)
            ELSE NULL::integer
        END AS days_as_hangaround,
        CASE
            WHEN (m.prospect_date IS NOT NULL) THEN (CURRENT_DATE - m.prospect_date)
            ELSE NULL::integer
        END AS days_as_prospect,
        CASE
            WHEN (m.full_patch_date IS NOT NULL) THEN (CURRENT_DATE - m.full_patch_date)
            ELSE NULL::integer
        END AS days_as_full_patch,
        CASE
            WHEN (m.full_patch_date IS NOT NULL) THEN round((((CURRENT_DATE - m.full_patch_date))::numeric / 365.0), 2)
            ELSE NULL::numeric
        END AS years_as_full_patch,
        CASE
            WHEN ((m.supporter_date IS NOT NULL) AND ((CURRENT_DATE - m.supporter_date) >= 30) AND (m.hangaround_date IS NULL)) THEN true
            ELSE false
        END AS eligible_for_hangaround,
        CASE
            WHEN ((m.hangaround_date IS NOT NULL) AND ((CURRENT_DATE - m.hangaround_date) >= 30) AND (m.prospect_date IS NULL)) THEN true
            ELSE false
        END AS eligible_for_prospect,
        CASE
            WHEN ((m.prospect_date IS NOT NULL) AND ((CURRENT_DATE - m.prospect_date) >= 300) AND (m.full_patch_date IS NULL)) THEN true
            ELSE false
        END AS eligible_for_full_patch,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND ((CURRENT_DATE - m.full_patch_date) >= 3650) AND (m.retired_date IS NULL)) THEN true
            ELSE false
        END AS eligible_for_retirement,
        CASE
            WHEN ((m.supporter_date IS NOT NULL) AND (m.hangaround_date IS NULL)) THEN GREATEST((30 - (CURRENT_DATE - m.supporter_date)), 0)
            ELSE 0
        END AS days_until_hangaround_eligible,
        CASE
            WHEN ((m.hangaround_date IS NOT NULL) AND (m.prospect_date IS NULL)) THEN GREATEST((30 - (CURRENT_DATE - m.hangaround_date)), 0)
            ELSE 0
        END AS days_until_prospect_eligible,
        CASE
            WHEN ((m.prospect_date IS NOT NULL) AND (m.full_patch_date IS NULL)) THEN GREATEST((300 - (CURRENT_DATE - m.prospect_date)), 0)
            ELSE 0
        END AS days_until_full_patch_eligible,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND (m.retired_date IS NULL)) THEN GREATEST((3650 - (CURRENT_DATE - m.full_patch_date)), 0)
            ELSE 0
        END AS days_until_retirement_eligible,
        CASE
            WHEN ((m.supporter_date IS NOT NULL) AND (m.hangaround_date IS NULL)) THEN (m.supporter_date + 30)
            ELSE NULL::date
        END AS hangaround_eligible_on,
        CASE
            WHEN ((m.hangaround_date IS NOT NULL) AND (m.prospect_date IS NULL)) THEN (m.hangaround_date + 30)
            ELSE NULL::date
        END AS prospect_eligible_on,
        CASE
            WHEN ((m.prospect_date IS NOT NULL) AND (m.full_patch_date IS NULL)) THEN (m.prospect_date + 300)
            ELSE NULL::date
        END AS full_patch_eligible_on,
        CASE
            WHEN ((m.full_patch_date IS NOT NULL) AND (m.retired_date IS NULL)) THEN (m.full_patch_date + 3650)
            ELSE NULL::date
        END AS retirement_eligible_on,
        CASE
            WHEN (m.is_active = false) THEN false
            WHEN ((ps.name)::text = 'Retired'::text) THEN false
            WHEN ((ps.name)::text = 'Full Patch'::text) THEN true
            ELSE false
        END AS has_vote,
        CASE
            WHEN ((ps.name)::text = 'Retired'::text) THEN 'Retired Member'::text
            WHEN ((ps.name)::text = 'Full Patch'::text) THEN 'Full Member'::text
            WHEN ((ps.name)::text = 'Prospect'::text) THEN 'Prospect'::text
            ELSE 'Guest'::text
        END AS pricing_tier
   FROM (public.members m
     LEFT JOIN public.patch_status ps ON ((m.current_patch_status_id = ps.id)))
  WHERE (m.is_active = true)
  ORDER BY ps.rank_order, m.last_name;


--
-- Name: v_officer_eligibility_advisory; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_officer_eligibility_advisory WITH (security_invoker='on') AS
 SELECT opt.title AS "position",
    m.first_name,
    m.last_name,
    m.roadname,
    ps.name AS patch_status,
    op.is_acting,
        CASE
            WHEN (op.is_acting = true) THEN 'Acting'::text
            ELSE 'Full'::text
        END AS role_type,
    op.start_date,
    op.end_date,
    op.acting_reason,
    op.notes,
    op.vote_override_approved,
    op.vote_override_reason,
    op.vote_override_date,
        CASE
            WHEN ((op.is_acting = true) AND (opt.can_be_acting = true) AND (ps.rank_order <= opt.acting_min_patch_rank)) THEN true
            ELSE false
        END AS meets_normal_bylaw_rules,
        CASE
            WHEN ((op.is_acting = true) AND (opt.can_be_acting = false)) THEN true
            WHEN ((op.is_acting = true) AND (ps.rank_order > opt.acting_min_patch_rank)) THEN true
            WHEN ((op.is_acting = false) AND ((ps.name)::text <> 'Full Patch'::text)) THEN true
            WHEN ((op.is_acting = false) AND ((ps.name)::text = 'Full Patch'::text) AND (m.full_patch_date IS NOT NULL) AND ((CURRENT_DATE - m.full_patch_date) < 365) AND ((opt.title)::text = ANY ((ARRAY['President'::character varying, 'Vice President'::character varying, 'Sergeant at Arms'::character varying])::text[]))) THEN true
            ELSE false
        END AS is_exception_to_bylaws,
        CASE
            WHEN ((op.is_acting = true) AND (opt.can_be_acting = true) AND (ps.rank_order <= opt.acting_min_patch_rank)) THEN 'Normal — within bylaws'::text
            WHEN ((op.is_acting = true) AND (ps.rank_order > opt.acting_min_patch_rank) AND (op.vote_override_approved = true)) THEN 'Club-voted exception — below normal acting patch minimum'::text
            WHEN ((op.is_acting = true) AND (opt.can_be_acting = false) AND (op.vote_override_approved = true)) THEN 'Club-voted exception — acting in a position that normally does not allow acting'::text
            WHEN ((op.is_acting = false) AND ((ps.name)::text <> 'Full Patch'::text) AND (op.vote_override_approved = true)) THEN 'Club-voted exception — non-Full-Patch in full officer role'::text
            WHEN ((op.is_acting = false) AND ((ps.name)::text = 'Full Patch'::text) AND (m.full_patch_date IS NOT NULL) AND ((CURRENT_DATE - m.full_patch_date) < 365) AND ((opt.title)::text = ANY ((ARRAY['President'::character varying, 'Vice President'::character varying, 'Sergeant at Arms'::character varying])::text[])) AND (op.vote_override_approved = true)) THEN 'Club-voted exception — probationary Full Patch in restricted role'::text
            WHEN ((op.is_acting = true) AND (ps.rank_order > opt.acting_min_patch_rank) AND (op.vote_override_approved = false)) THEN 'UNFLAGGED — below normal acting patch minimum, no vote recorded'::text
            WHEN ((op.is_acting = true) AND (opt.can_be_acting = false) AND (op.vote_override_approved = false)) THEN 'UNFLAGGED — acting in a position that normally does not allow acting, no vote recorded'::text
            WHEN ((op.is_acting = false) AND ((ps.name)::text <> 'Full Patch'::text) AND (op.vote_override_approved = false)) THEN 'UNFLAGGED — non-Full-Patch in full officer role, no vote recorded'::text
            WHEN ((op.is_acting = false) AND ((ps.name)::text = 'Full Patch'::text) AND (m.full_patch_date IS NOT NULL) AND ((CURRENT_DATE - m.full_patch_date) < 365) AND ((opt.title)::text = ANY ((ARRAY['President'::character varying, 'Vice President'::character varying, 'Sergeant at Arms'::character varying])::text[])) AND (op.vote_override_approved = false)) THEN 'UNFLAGGED — probationary Full Patch in restricted role, no vote recorded'::text
            ELSE 'Normal — within bylaws'::text
        END AS assignment_status,
        CASE
            WHEN ((op.is_acting = true) AND (ps.rank_order > opt.acting_min_patch_rank)) THEN ((((('Member is '::text || (ps.name)::text) || ' — normally requires rank '::text) || opt.acting_min_patch_rank) || ' or higher to act as '::text) || (opt.title)::text)
            WHEN ((op.is_acting = true) AND (opt.can_be_acting = false)) THEN ((opt.title)::text || ' normally does not allow acting holders'::text)
            WHEN ((op.is_acting = false) AND ((ps.name)::text <> 'Full Patch'::text)) THEN (((('Full '::text || (opt.title)::text) || ' normally requires Full Patch (member is '::text) || (ps.name)::text) || ')'::text)
            WHEN ((op.is_acting = false) AND ((ps.name)::text = 'Full Patch'::text) AND (m.full_patch_date IS NOT NULL) AND ((CURRENT_DATE - m.full_patch_date) < 365) AND ((opt.title)::text = ANY ((ARRAY['President'::character varying, 'Vice President'::character varying, 'Sergeant at Arms'::character varying])::text[]))) THEN ((((opt.title)::text || ' normally requires Disciple Bar (member is probationary Full Patch, '::text) || (CURRENT_DATE - m.full_patch_date)) || ' days in)'::text)
            ELSE NULL::text
        END AS exception_explanation
   FROM (((public.officer_positions op
     JOIN public.officer_position_types opt ON ((op.position_type_id = opt.id)))
     JOIN public.members m ON ((op.member_id = m.id)))
     LEFT JOIN public.patch_status ps ON ((m.current_patch_status_id = ps.id)))
  ORDER BY opt.sort_order;


--
-- Name: attendance_status id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_status ALTER COLUMN id SET DEFAULT nextval('public.attendance_status_id_seq'::regclass);


--
-- Name: earned_patch_types id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.earned_patch_types ALTER COLUMN id SET DEFAULT nextval('public.earned_patch_types_id_seq'::regclass);


--
-- Name: event_types id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_types ALTER COLUMN id SET DEFAULT nextval('public.event_types_id_seq'::regclass);


--
-- Name: officer_position_types id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_position_types ALTER COLUMN id SET DEFAULT nextval('public.officer_position_types_id_seq'::regclass);


--
-- Name: patch_status id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.patch_status ALTER COLUMN id SET DEFAULT nextval('public.patch_status_id_seq'::regclass);


--
-- Name: pricing_tiers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pricing_tiers ALTER COLUMN id SET DEFAULT nextval('public.pricing_tiers_id_seq'::regclass);


--
-- Name: attendance_records attendance_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_records
    ADD CONSTRAINT attendance_records_pkey PRIMARY KEY (id);


--
-- Name: attendance_status attendance_status_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_status
    ADD CONSTRAINT attendance_status_name_key UNIQUE (name);


--
-- Name: attendance_status attendance_status_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_status
    ADD CONSTRAINT attendance_status_pkey PRIMARY KEY (id);


--
-- Name: dues_payments dues_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dues_payments
    ADD CONSTRAINT dues_payments_pkey PRIMARY KEY (id);


--
-- Name: dues_periods dues_periods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dues_periods
    ADD CONSTRAINT dues_periods_pkey PRIMARY KEY (id);


--
-- Name: earned_patch_types earned_patch_types_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.earned_patch_types
    ADD CONSTRAINT earned_patch_types_name_key UNIQUE (name);


--
-- Name: earned_patch_types earned_patch_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.earned_patch_types
    ADD CONSTRAINT earned_patch_types_pkey PRIMARY KEY (id);


--
-- Name: event_pricing event_pricing_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_pricing
    ADD CONSTRAINT event_pricing_pkey PRIMARY KEY (id);


--
-- Name: event_rsvps event_rsvps_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_rsvps
    ADD CONSTRAINT event_rsvps_pkey PRIMARY KEY (id);


--
-- Name: event_types event_types_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_types
    ADD CONSTRAINT event_types_name_key UNIQUE (name);


--
-- Name: event_types event_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_types
    ADD CONSTRAINT event_types_pkey PRIMARY KEY (id);


--
-- Name: events events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (id);


--
-- Name: meeting_minutes meeting_minutes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_minutes
    ADD CONSTRAINT meeting_minutes_pkey PRIMARY KEY (id);


--
-- Name: member_addresses member_addresses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_addresses
    ADD CONSTRAINT member_addresses_pkey PRIMARY KEY (id);


--
-- Name: member_earned_patches member_earned_patches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_earned_patches
    ADD CONSTRAINT member_earned_patches_pkey PRIMARY KEY (id);


--
-- Name: member_emergency_contacts member_emergency_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_emergency_contacts
    ADD CONSTRAINT member_emergency_contacts_pkey PRIMARY KEY (id);


--
-- Name: member_notes member_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_notes
    ADD CONSTRAINT member_notes_pkey PRIMARY KEY (id);


--
-- Name: member_patch_history member_patch_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_patch_history
    ADD CONSTRAINT member_patch_history_pkey PRIMARY KEY (id);


--
-- Name: member_phone_numbers member_phone_numbers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_phone_numbers
    ADD CONSTRAINT member_phone_numbers_pkey PRIMARY KEY (id);


--
-- Name: member_vehicles member_vehicles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_vehicles
    ADD CONSTRAINT member_vehicles_pkey PRIMARY KEY (id);


--
-- Name: members members_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.members
    ADD CONSTRAINT members_email_key UNIQUE (email);


--
-- Name: members members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.members
    ADD CONSTRAINT members_pkey PRIMARY KEY (id);


--
-- Name: officer_position_types officer_position_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_position_types
    ADD CONSTRAINT officer_position_types_pkey PRIMARY KEY (id);


--
-- Name: officer_position_types officer_position_types_title_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_position_types
    ADD CONSTRAINT officer_position_types_title_key UNIQUE (title);


--
-- Name: officer_positions officer_positions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_positions
    ADD CONSTRAINT officer_positions_pkey PRIMARY KEY (id);


--
-- Name: patch_status patch_status_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.patch_status
    ADD CONSTRAINT patch_status_name_key UNIQUE (name);


--
-- Name: patch_status patch_status_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.patch_status
    ADD CONSTRAINT patch_status_pkey PRIMARY KEY (id);


--
-- Name: pricing_tiers pricing_tiers_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pricing_tiers
    ADD CONSTRAINT pricing_tiers_name_key UNIQUE (name);


--
-- Name: pricing_tiers pricing_tiers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pricing_tiers
    ADD CONSTRAINT pricing_tiers_pkey PRIMARY KEY (id);


--
-- Name: event_pricing uniq_event_tier; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_pricing
    ADD CONSTRAINT uniq_event_tier UNIQUE (event_id, pricing_tier_id);


--
-- Name: member_earned_patches uniq_member_earned_patch; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_earned_patches
    ADD CONSTRAINT uniq_member_earned_patch UNIQUE (member_id, earned_patch_type_id);


--
-- Name: attendance_records uniq_member_per_event; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_records
    ADD CONSTRAINT uniq_member_per_event UNIQUE (event_id, member_id);


--
-- Name: event_rsvps uniq_rsvp_per_member_event; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_rsvps
    ADD CONSTRAINT uniq_rsvp_per_member_event UNIQUE (event_id, member_id);


--
-- Name: idx_addresses_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_addresses_member ON public.member_addresses USING btree (member_id);


--
-- Name: idx_attendance_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_attendance_event ON public.attendance_records USING btree (event_id);


--
-- Name: idx_attendance_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_attendance_member ON public.attendance_records USING btree (member_id);


--
-- Name: idx_attendance_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_attendance_status ON public.attendance_records USING btree (attendance_status_id);


--
-- Name: idx_dues_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dues_member ON public.dues_payments USING btree (member_id);


--
-- Name: idx_dues_period; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dues_period ON public.dues_payments USING btree (dues_period_id);


--
-- Name: idx_earned_patches_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_earned_patches_member ON public.member_earned_patches USING btree (member_id);


--
-- Name: idx_earned_patches_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_earned_patches_type ON public.member_earned_patches USING btree (earned_patch_type_id);


--
-- Name: idx_emergency_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emergency_member ON public.member_emergency_contacts USING btree (member_id);


--
-- Name: idx_event_pricing_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_event_pricing_event ON public.event_pricing USING btree (event_id);


--
-- Name: idx_events_meeting; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_events_meeting ON public.events USING btree (meeting_week);


--
-- Name: idx_events_start; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_events_start ON public.events USING btree (start_datetime);


--
-- Name: idx_events_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_events_type ON public.events USING btree (event_type_id);


--
-- Name: idx_members_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_active ON public.members USING btree (is_active);


--
-- Name: idx_members_last_name; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_last_name ON public.members USING btree (last_name);


--
-- Name: idx_members_patch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_patch ON public.members USING btree (current_patch_status_id);


--
-- Name: idx_minutes_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_minutes_event ON public.meeting_minutes USING btree (event_id);


--
-- Name: idx_notes_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notes_member ON public.member_notes USING btree (member_id);


--
-- Name: idx_officers_current; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_officers_current ON public.officer_positions USING btree (end_date) WHERE (end_date IS NULL);


--
-- Name: idx_officers_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_officers_member ON public.officer_positions USING btree (member_id);


--
-- Name: idx_one_primary_address; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_one_primary_address ON public.member_addresses USING btree (member_id) WHERE (is_primary = true);


--
-- Name: idx_one_primary_emergency; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_one_primary_emergency ON public.member_emergency_contacts USING btree (member_id) WHERE (is_primary = true);


--
-- Name: idx_one_primary_phone; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_one_primary_phone ON public.member_phone_numbers USING btree (member_id) WHERE (is_primary = true);


--
-- Name: idx_patch_history_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_patch_history_member ON public.member_patch_history USING btree (member_id);


--
-- Name: idx_phones_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_phones_member ON public.member_phone_numbers USING btree (member_id);


--
-- Name: idx_rsvp_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_rsvp_event ON public.event_rsvps USING btree (event_id);


--
-- Name: idx_rsvp_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_rsvp_member ON public.event_rsvps USING btree (member_id);


--
-- Name: idx_vehicles_member; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_vehicles_member ON public.member_vehicles USING btree (member_id);


--
-- Name: member_addresses trg_addresses_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_addresses_updated BEFORE UPDATE ON public.member_addresses FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: attendance_records trg_attendance_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_attendance_updated BEFORE UPDATE ON public.attendance_records FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: member_emergency_contacts trg_emergency_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_emergency_updated BEFORE UPDATE ON public.member_emergency_contacts FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: events trg_events_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_events_updated BEFORE UPDATE ON public.events FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: members trg_members_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_members_updated BEFORE UPDATE ON public.members FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: meeting_minutes trg_minutes_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_minutes_updated BEFORE UPDATE ON public.meeting_minutes FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: officer_positions trg_no_overlapping_officers; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_no_overlapping_officers BEFORE INSERT OR UPDATE ON public.officer_positions FOR EACH ROW EXECUTE FUNCTION public.no_overlapping_officer_terms();


--
-- Name: event_rsvps trg_rsvp_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_rsvp_updated BEFORE UPDATE ON public.event_rsvps FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: attendance_records attendance_records_attendance_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_records
    ADD CONSTRAINT attendance_records_attendance_status_id_fkey FOREIGN KEY (attendance_status_id) REFERENCES public.attendance_status(id);


--
-- Name: attendance_records attendance_records_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_records
    ADD CONSTRAINT attendance_records_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE CASCADE;


--
-- Name: attendance_records attendance_records_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_records
    ADD CONSTRAINT attendance_records_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: attendance_records attendance_records_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance_records
    ADD CONSTRAINT attendance_records_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.members(id);


--
-- Name: dues_payments dues_payments_dues_period_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dues_payments
    ADD CONSTRAINT dues_payments_dues_period_id_fkey FOREIGN KEY (dues_period_id) REFERENCES public.dues_periods(id);


--
-- Name: dues_payments dues_payments_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dues_payments
    ADD CONSTRAINT dues_payments_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: dues_payments dues_payments_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dues_payments
    ADD CONSTRAINT dues_payments_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.members(id);


--
-- Name: event_pricing event_pricing_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_pricing
    ADD CONSTRAINT event_pricing_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE CASCADE;


--
-- Name: event_pricing event_pricing_pricing_tier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_pricing
    ADD CONSTRAINT event_pricing_pricing_tier_id_fkey FOREIGN KEY (pricing_tier_id) REFERENCES public.pricing_tiers(id);


--
-- Name: event_rsvps event_rsvps_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_rsvps
    ADD CONSTRAINT event_rsvps_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE CASCADE;


--
-- Name: event_rsvps event_rsvps_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.event_rsvps
    ADD CONSTRAINT event_rsvps_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: events events_event_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_event_type_id_fkey FOREIGN KEY (event_type_id) REFERENCES public.event_types(id);


--
-- Name: meeting_minutes meeting_minutes_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_minutes
    ADD CONSTRAINT meeting_minutes_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.members(id);


--
-- Name: meeting_minutes meeting_minutes_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_minutes
    ADD CONSTRAINT meeting_minutes_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE CASCADE;


--
-- Name: meeting_minutes meeting_minutes_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_minutes
    ADD CONSTRAINT meeting_minutes_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.members(id);


--
-- Name: member_addresses member_addresses_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_addresses
    ADD CONSTRAINT member_addresses_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: member_earned_patches member_earned_patches_awarded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_earned_patches
    ADD CONSTRAINT member_earned_patches_awarded_by_fkey FOREIGN KEY (awarded_by) REFERENCES public.members(id);


--
-- Name: member_earned_patches member_earned_patches_earned_patch_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_earned_patches
    ADD CONSTRAINT member_earned_patches_earned_patch_type_id_fkey FOREIGN KEY (earned_patch_type_id) REFERENCES public.earned_patch_types(id);


--
-- Name: member_earned_patches member_earned_patches_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_earned_patches
    ADD CONSTRAINT member_earned_patches_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: member_emergency_contacts member_emergency_contacts_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_emergency_contacts
    ADD CONSTRAINT member_emergency_contacts_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: member_notes member_notes_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_notes
    ADD CONSTRAINT member_notes_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.members(id);


--
-- Name: member_notes member_notes_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_notes
    ADD CONSTRAINT member_notes_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: member_patch_history member_patch_history_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_patch_history
    ADD CONSTRAINT member_patch_history_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: member_patch_history member_patch_history_patch_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_patch_history
    ADD CONSTRAINT member_patch_history_patch_status_id_fkey FOREIGN KEY (patch_status_id) REFERENCES public.patch_status(id);


--
-- Name: member_phone_numbers member_phone_numbers_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_phone_numbers
    ADD CONSTRAINT member_phone_numbers_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: member_vehicles member_vehicles_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_vehicles
    ADD CONSTRAINT member_vehicles_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: members members_current_patch_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.members
    ADD CONSTRAINT members_current_patch_status_id_fkey FOREIGN KEY (current_patch_status_id) REFERENCES public.patch_status(id);


--
-- Name: officer_positions officer_positions_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_positions
    ADD CONSTRAINT officer_positions_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(id) ON DELETE CASCADE;


--
-- Name: officer_positions officer_positions_position_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_positions
    ADD CONSTRAINT officer_positions_position_type_id_fkey FOREIGN KEY (position_type_id) REFERENCES public.officer_position_types(id);


--
-- Name: officer_positions officer_positions_vote_override_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.officer_positions
    ADD CONSTRAINT officer_positions_vote_override_recorded_by_fkey FOREIGN KEY (vote_override_recorded_by) REFERENCES public.members(id);


--
-- Name: attendance_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.attendance_records ENABLE ROW LEVEL SECURITY;

--
-- Name: attendance_status; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.attendance_status ENABLE ROW LEVEL SECURITY;

--
-- Name: dues_payments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.dues_payments ENABLE ROW LEVEL SECURITY;

--
-- Name: dues_periods; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.dues_periods ENABLE ROW LEVEL SECURITY;

--
-- Name: earned_patch_types; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.earned_patch_types ENABLE ROW LEVEL SECURITY;

--
-- Name: event_pricing; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.event_pricing ENABLE ROW LEVEL SECURITY;

--
-- Name: event_rsvps; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.event_rsvps ENABLE ROW LEVEL SECURITY;

--
-- Name: event_types; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.event_types ENABLE ROW LEVEL SECURITY;

--
-- Name: events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;

--
-- Name: meeting_minutes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.meeting_minutes ENABLE ROW LEVEL SECURITY;

--
-- Name: member_addresses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_addresses ENABLE ROW LEVEL SECURITY;

--
-- Name: member_earned_patches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_earned_patches ENABLE ROW LEVEL SECURITY;

--
-- Name: member_emergency_contacts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_emergency_contacts ENABLE ROW LEVEL SECURITY;

--
-- Name: member_notes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_notes ENABLE ROW LEVEL SECURITY;

--
-- Name: member_patch_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_patch_history ENABLE ROW LEVEL SECURITY;

--
-- Name: member_phone_numbers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_phone_numbers ENABLE ROW LEVEL SECURITY;

--
-- Name: member_vehicles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.member_vehicles ENABLE ROW LEVEL SECURITY;

--
-- Name: members; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.members ENABLE ROW LEVEL SECURITY;

--
-- Name: officer_position_types; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.officer_position_types ENABLE ROW LEVEL SECURITY;

--
-- Name: officer_positions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.officer_positions ENABLE ROW LEVEL SECURITY;

--
-- Name: patch_status; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.patch_status ENABLE ROW LEVEL SECURITY;

--
-- Name: pricing_tiers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pricing_tiers ENABLE ROW LEVEL SECURITY;

--
-- PostgreSQL database dump complete
--

\unrestrict zInfOvDbTptRbm5LGcDj6PfHMoTmkzDorVsc1d7FviGKlWMzIqbKfQWf4TvALix

