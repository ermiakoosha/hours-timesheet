-- Hours — database schema for Supabase (Postgres).
--
-- Run this once in the Supabase SQL editor. It is written to be re-runnable:
-- every statement is guarded, so running it twice is harmless.
--
-- Design notes that matter, because they are hard to change later:
--
-- 1. One row per day, not one JSON blob per user. The Mac app currently keeps
--    everything in a single file; that cannot sync. Two devices editing
--    different days would each write the whole document and the last one to
--    save would silently drop the other's day. Per-day rows make that
--    impossible: conflicts can only happen on the same day on two devices at
--    once, and last-write-wins is then the right answer.
--
-- 2. `day` is a DATE, not a timestamp. The Mac app stores local midnight as an
--    instant, which means the same shift can land on a different calendar day
--    once a machine changes timezone. A timesheet day is a calendar date and
--    nothing else.
--
-- 3. Money is NUMERIC, never float. 0.1 + 0.2 must not be 0.30000000000000004
--    when it is somebody's pay.
--
-- 4. Deletes are tombstones (`deleted_at`), not row removal. A hard delete on
--    one device cannot propagate to another — the other device just never
--    hears about it and pushes the row back.

-- ---------------------------------------------------------------------------
-- Settings: one row per user.
-- ---------------------------------------------------------------------------
create table if not exists public.settings (
  user_id        uuid primary key references auth.users on delete cascade,
  pay_type       text        not null default 'hourly'
                   check (pay_type in ('hourly', 'daily', 'monthly')),
  rate           numeric(12,4) not null default 0 check (rate >= 0),
  currency_code  text        not null default 'CAD' check (char_length(currency_code) = 3),
  period_anchor  date        not null default current_date,
  your_name      text        not null default '',
  boss_email     text        not null default '',
  menu_bar_stat  text        not null default 'session',
  -- [{id, name, defaultAmount, onByDefault}]
  extras         jsonb       not null default '[]'::jsonb,
  updated_at     timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Days: one row per user per calendar day.
-- ---------------------------------------------------------------------------
create table if not exists public.days (
  user_id                 uuid not null references auth.users on delete cascade,
  day                     date not null,
  started_at              timestamptz,
  ended_at                timestamptz,
  -- Set only when the paid hours differ from ended_at - started_at, e.g. a
  -- break, or hours typed in by hand.
  worked_minutes_override integer check (worked_minutes_override >= 0),
  -- [{id, definitionID, name, amount}] — the amount is copied in, never
  -- referenced, so editing an extra's default never rewrites a sent period.
  extras                  jsonb       not null default '[]'::jsonb,
  note                    text        not null default '',
  updated_at              timestamptz not null default now(),
  deleted_at              timestamptz,
  primary key (user_id, day)
);

create index if not exists days_sync_idx on public.days (user_id, updated_at);

-- ---------------------------------------------------------------------------
-- Periods: export and sent bookkeeping, one row per fortnight touched.
-- ---------------------------------------------------------------------------
create table if not exists public.periods (
  user_id          uuid not null references auth.users on delete cascade,
  start_date       date not null,
  sent_at          timestamptz,
  last_exported_at timestamptz,
  updated_at       timestamptz not null default now(),
  primary key (user_id, start_date)
);

-- ---------------------------------------------------------------------------
-- The clock currently running, if any. At most one per user.
--
-- Clocking in on two devices at once resolves last-write-wins, which is the
-- honest answer: a person is in one place, and the later action is the one
-- they meant.
-- ---------------------------------------------------------------------------
create table if not exists public.active_clock (
  user_id              uuid primary key references auth.users on delete cascade,
  started_at           timestamptz not null,
  banked_pause_seconds integer     not null default 0 check (banked_pause_seconds >= 0),
  paused_since         timestamptz,
  updated_at           timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- updated_at is maintained by the database, not the client.
--
-- Sync correctness depends on it, and a client with a wrong clock — or a
-- client that simply forgets — would otherwise poison ordering for every
-- device on the account.
-- ---------------------------------------------------------------------------
create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array['settings', 'days', 'periods', 'active_clock'] loop
    execute format('drop trigger if exists touch_%1$s on public.%1$s', t);
    execute format(
      'create trigger touch_%1$s before insert or update on public.%1$s
       for each row execute function public.touch_updated_at()', t);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Row level security. This is the only thing standing between one user's pay
-- and another's, so it is enabled on every table with no exceptions.
-- ---------------------------------------------------------------------------
alter table public.settings     enable row level security;
alter table public.days         enable row level security;
alter table public.periods      enable row level security;
alter table public.active_clock enable row level security;

do $$
declare t text;
begin
  foreach t in array array['settings', 'days', 'periods', 'active_clock'] loop
    execute format('drop policy if exists own_rows on public.%1$s', t);
    execute format(
      'create policy own_rows on public.%1$s
         for all
         using (auth.uid() = user_id)
         with check (auth.uid() = user_id)', t);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Give every new account a settings row, so a fresh sign-in has somewhere to
-- write before the client has done anything.
-- ---------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.settings (user_id, period_anchor)
  values (new.id, current_date)
  on conflict (user_id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- Account deletion. Public sign-up means people must be able to leave and
-- take their data with them — so this exists from day one rather than being
-- retrofitted after somebody asks for it.
--
-- The cascades above remove every row when the auth user is deleted; this
-- lets a signed-in user trigger that on themselves.
-- ---------------------------------------------------------------------------
create or replace function public.delete_own_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  delete from auth.users where id = auth.uid();
end;
$$;

revoke all on function public.delete_own_account() from public;
grant execute on function public.delete_own_account() to authenticated;
