-- 07_cron_and_misc.sql: pg_cron jobs, realtime publication, storage (comments)
-- Requires pg_cron (Supabase: enable the extension first). Jobs are scheduled idempotently by name.
DO $$
DECLARE j record;
BEGIN
  IF to_regnamespace('cron') IS NULL THEN
    RAISE NOTICE 'pg_cron not installed - skipping cron jobs';
    RETURN;
  END IF;
  FOR j IN SELECT * FROM (VALUES
    ('p13-target-sweep',   '*/30 * * * *', 'select public.p13_sweep()'),
    ('p11-no-show-sweep',  '* * * * *',    'select public.run_no_show_sweep()'),
    ('p21-auto-checkout',  '*/5 * * * *',  'select public.p21_auto_checkout()'),
    ('fixed-reminders',    '*/5 * * * *',  'select public.fixed_reminder_run_due()'),
    ('day-report-push',    '10 * * * *',   'select public.day_report_push()'),
    ('autopilot-nudge',    '*/15 * * * *', 'select public.autopilot_nudge()'),
    ('next-visit-run',     '20 * * * *',   'select public.next_visit_run()'),
    ('member-notice',      '20 * * * *',   'select public.member_notice_run()'),
    ('autopilot-scan',     '*/15 * * * *', 'select public.autopilot_scan()'),
    ('autopilot-manager',  '*/5 * * * *',  'select public.autopilot_manager_run()'),
    ('autopilot-plus',     '*/15 * * * *', 'select public.autopilot_scan_plus()')
  ) AS v(name, sched, cmd) LOOP
    PERFORM cron.unschedule(j.name) WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = j.name);
    PERFORM cron.schedule(j.name, j.sched, j.cmd);
  END LOOP;
END $$;

-- Realtime publication membership (prod: supabase_realtime FOR TABLE customer_notifications, team_announcements)
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.customer_notifications; EXCEPTION WHEN duplicate_object THEN NULL; END;
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.team_announcements;     EXCEPTION WHEN duplicate_object THEN NULL; END;
  ELSE
    RAISE NOTICE 'publication supabase_realtime not found - skipping';
  END IF;
END $$;

-- Storage (comments only; create via Supabase dashboard/API):
--   bucket "pay-proofs": public=false, no size limit, no mime restriction
--   storage.objects policy "pay_proofs_staff_read": FOR SELECT TO authenticated
--     USING ((bucket_id = 'pay-proofs') AND (is_mgr() OR can_use_pos()))
-- Edge functions, Auth settings, secrets (vault / bot_secrets / push_config rows) are NOT part of this schema script.
