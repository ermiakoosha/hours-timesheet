-- Hours — migration 05: one table that syncs everything.
--
-- Run once in the Supabase SQL editor. Safe to run again. It is a single
-- transaction: if any line fails, nothing at all changes. It only ADDS; the old
-- tables are left exactly as they are.
--
-- Why it replaces four tables with one:
--   * The old tables had no idea what an employer was, so a second job could
--     not sync at all.
--   * Clocking out has to stop the clock AND write the day. As two requests, a
--     dropped connection between them loses the shift. As two rows in one
--     table it is one request, and it either all happens or none of it does.
--   * `rev` only ever goes up, so "give me everything after rev N" can never
--     miss a change. Timestamps cannot promise that.

begin;

create sequence if not exists public.records_rev_seq;

create table if not exists public.records (
  user_id    uuid        not null references auth.users on delete cascade,
  kind       text        not null check (kind in ('person', 'job', 'day', 'clock', 'period')),
  id         text        not null check (char_length(id) between 1 and 80),
  data       jsonb       not null default '{}'::jsonb check (pg_column_size(data) < 32768),
  deleted_at timestamptz,
  updated_at timestamptz not null default now(),
  rev        bigint      not null,
  primary key (user_id, kind, id)
);

create unique index if not exists records_rev_idx on public.records (user_id, rev);

-- Carry over what the old tables hold. The old single employer becomes a job
-- whose id is the account's own id; the apps recognise that and fold it into
-- the job you already have, rather than showing it twice.
-- The old running clock is NOT carried over: it is stale by definition.
insert into public.records (user_id, kind, id, data, updated_at, rev)
select s.user_id, 'person', 'me',
       jsonb_build_object('yourName', s.your_name, 'menuBarStat', s.menu_bar_stat),
       s.updated_at, nextval('public.records_rev_seq')
  from public.settings s
on conflict do nothing;

insert into public.records (user_id, kind, id, data, updated_at, rev)
select s.user_id, 'job', upper(s.user_id::text),
       jsonb_build_object('name', 'My job', 'payType', s.pay_type, 'rate', s.rate,
         'currencyCode', s.currency_code, 'periodAnchor', to_char(s.period_anchor, 'YYYY-MM-DD'),
         'cycle', 'fortnight', 'extras', s.extras, 'bossEmail', s.boss_email,
         'colorIndex', 0, 'archived', false, 'sortIndex', 0),
       s.updated_at, nextval('public.records_rev_seq')
  from public.settings s
 where (s.rate > 0 or exists (select 1 from public.days d where d.user_id = s.user_id))
   -- Once an app has synced real jobs, a second run must not bring this back.
   and not exists (select 1 from public.records r where r.user_id = s.user_id and r.kind = 'job')
on conflict do nothing;

insert into public.records (user_id, kind, id, data, deleted_at, updated_at, rev)
select d.user_id, 'day', upper(d.user_id::text) || '/' || to_char(d.day, 'YYYY-MM-DD'),
       jsonb_build_object('jobID', upper(d.user_id::text), 'date', to_char(d.day, 'YYYY-MM-DD'),
         'start', d.started_at, 'end', d.ended_at, 'worked', d.worked_minutes_override,
         'extras', d.extras, 'note', d.note),
       d.deleted_at, d.updated_at, nextval('public.records_rev_seq')
  from public.days d
 where exists (select 1 from public.records r
                where r.user_id = d.user_id and r.kind = 'job' and r.id = upper(d.user_id::text))
on conflict do nothing;

-- The database numbers and stamps every write; a client cannot choose either.
-- The lock makes one account's writes queue up, so numbers become visible in
-- the order they were handed out and a reader can never skip one.
create or replace function public.stamp_record()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(new.user_id::text, 0));
  new.rev := nextval('public.records_rev_seq');
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists stamp_records on public.records;
create trigger stamp_records before insert or update on public.records
  for each row execute function public.stamp_record();

alter table public.records enable row level security;
drop policy if exists own_rows on public.records;
create policy own_rows on public.records
  for all to authenticated
  using (auth.uid() = user_id and public.is_member())
  with check (auth.uid() = user_id and public.is_member());

revoke all on public.records from anon;
grant select, insert, update, delete on public.records to authenticated;

commit;

-- Tell the API about the new table straight away.
notify pgrst, 'reload schema';

-- What you should see: one line per kind, and no error.
select kind, count(*) from public.records group by kind order by kind;
