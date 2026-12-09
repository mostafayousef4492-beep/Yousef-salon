-- 01_extensions_types.sql  (generated from prod catalog; schema-only)
-- On Supabase these extensions are normally pre-enabled in schema "extensions".
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_stat_statements WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
CREATE EXTENSION IF NOT EXISTS supabase_vault WITH SCHEMA vault;

DO $$ BEGIN CREATE TYPE public.appt_status AS ENUM ('upcoming', 'checked_in', 'in_service', 'done', 'cancelled', 'no_show'); EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE public.user_role AS ENUM ('owner', 'cashier', 'barber', 'customer', 'assistant', 'manager'); EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Standalone / serial-style sequences (bigint, start 1, inc 1, cache 1) referenced by column defaults.
-- Identity-column sequences (62) are created by the identity columns in 02_tables.sql.
DO $$
DECLARE s text;
BEGIN
  FOREACH s IN ARRAY ARRAY[
    'assistant_actions_id_seq','audit_log_id_seq','bundles_id_seq','challenge_defs_id_seq','challenge_levels_id_seq',
    'challenge_spins_id_seq','companies_id_seq','customer_feedback_id_seq','fixed_reminder_runs_id_seq','fixed_reminders_id_seq',
    'gift_cards_id_seq','gift_redeem_log_id_seq','kiosk_devices_id_seq','kiosk_fails_id_seq','material_movements_id_seq',
    'materials_id_seq','member_accounts_id_seq','member_ledger_id_seq','member_plans_id_seq','pay_claims_id_seq',
    'pay_proof_tries_id_seq','product_reserves_id_seq','setaside_items_id_seq','setaside_log_id_seq','social_follow_claims_id_seq',
    'staff_absences_id_seq','staff_ch_defs_id_seq','staff_ch_log_id_seq','staff_points_ledger_id_seq','staff_redeems_id_seq',
    'staff_rewards_id_seq','staff_violations_id_seq','staff_wheel_slices_id_seq','tryon_log_id_seq','wheel_slices_id_seq','wheel_spins_id_seq'
  ] LOOP
    EXECUTE format('CREATE SEQUENCE IF NOT EXISTS public.%I AS bigint START WITH 1 INCREMENT BY 1 CACHE 1', s);
  END LOOP;
END $$;
CREATE SEQUENCE IF NOT EXISTS public.loyalty_svc_seq AS bigint START WITH 1000000 INCREMENT BY 1 CACHE 1;
