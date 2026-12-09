# Yousef-salon schema scripts (schema `public`, schema-only)

Generated from the production catalog (project `vjesigpmaddlhupbymoy`, Postgres 17) using read-only catalog queries only. No table data was read (except the key names of `app_settings`). Purpose: build an empty copy for a new salon's own Supabase project.

## Run order
Run in a fresh Supabase project (SQL editor or `psql`), in this order, all idempotent / re-runnable:

| file | content |
|---|---|
| 01_extensions_types.sql | extensions (uuid-ossp, pgcrypto, pg_stat_statements, pg_net, pg_cron, supabase_vault), enums `appt_status`, `user_role`, 37 standalone sequences |
| 02_tables.sql | 146 tables (identity/serial/generated cols), sequence ownership, PK/UNIQUE/CHECK, then 126 FKs last |
| 03_indexes.sql | 54 non-constraint indexes (the other 201 come from PK/UNIQUE constraints) |
| 04_functions.sql | 616 functions (`check_function_bodies=off`, CREATE OR REPLACE) |
| 05_views_triggers.sql | 132 triggers (DROP IF EXISTS + CREATE). Prod has 0 views / 0 matviews |
| 06_rls_grants.sql | ENABLE RLS (146 tables), 193 policies, REVOKE/GRANT per table/sequence/function, column grants on `profiles`, default privileges |
| 07_cron_and_misc.sql | 11 pg_cron jobs, realtime publication (customer_notifications, team_announcements), storage bucket as comments |

Example: `for f in 0*.sql; do psql "$DB_URL" -v ON_ERROR_STOP=0 -f $f; done`

## Object counts (prod vs local PG16 validation DB)
tables 146/146, functions 616/616, indexes 255/255, policies 193/193, triggers 132/132, constraints 513/513, sequences 99/99, enums 2/2. Second full re-run produced no errors.

## Known local-only differences / notes
- Local PG16 lacks `pg_net`, `pg_cron`, `supabase_vault`: the 3 `CREATE EXTENSION` errors in 01 are expected locally; 07 skips cron/publication when absent. On Supabase enable them first.
- Local validation used stub roles (anon, authenticated, service_role) and stub `auth` schema (`auth.uid()`, `auth.jwt()`, `auth.role()`, `auth.users`).
- PG17-only `MAINTAIN` privilege in prod ACLs was dropped for PG15/16 portability.
- `push_send()` calls `net.http_post` (needs pg_net). Several functions reference `auth.users`.
- Edge functions, Auth settings, secrets, storage objects are out of scope.

## Prod-specific items to parameterize
Function bodies (04_functions.sql) were grepped for the project ref, `sb_publishable`, `eyJ`, `sb_secret`, http(s) URLs, supabase.co, UUID literals and phone numbers: **none found**. No secret values appear in any file (nothing was replaced with `<REDACTED>`).

Found:
1. Synthetic customer login email domain `@c.abu-yousef-salon.com` hardcoded in two functions (line ~4034 and ~12837, `auth.users` lookup by `p_phone||'@c.abu-yousef-salon.com'`). Must match whatever domain the new app/edge function uses to create customer auth users.
2. Default reminder message with salon name: `'أهلاً {name} 👋 بنفكرك بميعادك في صالون أبو يوسف ✂️ {day}'` (04_functions.sql ~line 5267, fixed-reminder runner).
3. Timezone `Africa/Cairo` hardcoded in 14 function lines and the default of `companies.starts_on` (02_tables.sql). Also `app_settings.timezone` exists as a key.
4. Arabic defaults: `services.category DEFAULT 'قصات'`, `materials.unit DEFAULT 'قطعة'` (Arabic UI strings throughout exception messages).
5. Secrets read at runtime from tables (not stored in code): `bot_secrets` (key `wa_bot_key`, used by WhatsApp bot RPCs) and `push_config` (keys `fn_url`, `secret`, used by `push_send` to call the push edge function). Must be populated per project.
6. Invoice numbering: `invoices.no` identity starts at 1001; `loyalty_svc_seq` starts at 1000000.
7. Storage: bucket `pay-proofs` (private) with policy `pay_proofs_staff_read` on `storage.objects` (comment in 07).
8. pg_cron jobs call public functions only (no URLs/keys).
9. Table/function names `_func_backup_optmat`, `service_category_backup`, `service_menu_backup` are one-off backup tables; can be dropped from a new-salon build.

## Per-salon CONFIG / seed tables (names + columns; no data)
- `app_settings(key text PK, value jsonb)` - 96 keys in prod: address, assistant_analytics_enabled, assistant_enabled, assistant_limit_customer, assistant_manager_enabled, attendance_radius_m, auto_checkout_enabled, birthday_enabled, birthday_points, booking_open, booking_require_checkin, cancel_before_hours, chairs, challenge_on, close_hour, currency, daily_salary_adjustment_enabled, days_ahead, default_commission, disc_affects_commission, disc_affects_points, disc_cashier_max_pct, disc_fixed_options, disc_global_max_pct, disc_manager_max_pct, disc_options, disc_stack_coupon, duration_learning_enabled, duration_learning_min_samples, feedback_mode, ff_loyalty, hide_barber_selection, incentive_pct, incentive_weeks, instapay_address, late_deduct_enabled, late_grace_min, late_rate_per_min, late_wage_on_checkin, leaderboard_show_amounts_to_barbers, leaderboard_weights, low_stock_default, max_active_bookings_per_customer, max_active_per_customer, max_daily_bookings, max_discount_pct, max_queue_per_period, near_turn_notifications, near_turn_threshold, no_show_after_minutes, open_hour, outside_fee, pay_card_enabled, pay_wallet_enabled, phone, points_per_currency, queue_show_names, referral_enabled, referral_max_per_customer, referral_min_total, referral_points, reminder_days, review_bonus, salon_lat, salon_lng, salon_name, shop_stock_seeded, show_estimated_wait, show_people_ahead, show_queue_number, slot_minutes, smart_assignment_enabled, smart_assignment_require_checkin, social_facebook, social_follow_points, social_instagram, social_tiktok, staff_wheel_day_max, staff_wheel_on, svc_deducts_stock, tier_gold, tier_silver, tier_vip, timezone, tryon_daily_global, tryon_enabled, urgent_enabled, urgent_multiplier, visit_bonus_every, visit_bonus_points, vodafone_cash_number, week_start_dow, weekly_off, welcome_bonus, wheel_month_prizes, wheel_on. Per-salon identity values to change: salon_name, phone, address, salon_lat, salon_lng, social_*, instapay_address, vodafone_cash_number, currency, timezone, open_hour/close_hour, chairs, weekly_off.
- `role_perms(role user_role, perms jsonb, updated_at, updated_by)` - permission matrix per role.
- `rule_defs(key, grp, label, hint, kind, min, max, def jsonb, danger, kw, sort)` - catalog of configurable rules (seed required for the rules UI).
- `autopilot_policy(id=1, ... ~55 feature flags/thresholds)`, `hr_policy(id=1, incentive_pct, avg_weeks, grace_min, tiers jsonb, week_dow, ...)`, `setaside_cfg(id=1, commission, assistants)` - single-row policy tables (need one default row each).
- `services(name, price, duration_min, active, category, description, group_name, option_label, redeemable, redeem_points, comm_pct)`, `bundles` / `bundle_items` / `bundle_slots`.
- `expense_categories(name, active)`, `setaside_items(name, monthly, active, sort)`, `suppliers`.
- Loyalty/gamification: `loyalty_rewards(name, cost, kind, value, service_id, active)`, `wheel_slices(label, reward_id, weight, active, sort)`, `staff_wheel_slices(label, kind, value, weight, active, sort)`, `challenge_defs(title, kind, rarity, points, weight, active, sort)`, `challenge_levels(name, min_points, sort)`, `staff_rewards(label, cost, active)`, `staff_ch_defs(title, role, active, sort, staff_id, days)`, `member_plans(name, price, bonus, weekly_visits, penalty_pct, valid_days, active, sort)`.
- Inventory master data: `products`, `materials`, `service_materials`, `cafe_products`.
- Per-staff config (created per user): `profiles` (owner bootstrap row linked to `auth.users`), `staff_shifts`, `staff_pay_profile`, `staff_pins`, `late_rule`, `staff_incentive_cfg`, `staff_absence_cfg`.
- Secrets/devices (populate per project, never copy): `bot_secrets(k, v)`, `push_config(key, value)`, `kiosk_devices`, `kiosk_tokens`, `export_tokens`.
