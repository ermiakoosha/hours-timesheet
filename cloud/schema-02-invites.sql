-- Hours — migration 02: invite-only access.
--
-- Signing in and being allowed in are deliberately separate. Anyone can create
-- an account with Supabase auth; only someone who has redeemed a valid invite
-- code becomes a member, and only members can read or write any data.
--
-- Checking the code in the browser would be theatre — a page can be edited by
-- whoever is looking at it. So membership is enforced in the database, in the
-- same policies that enforce user isolation.
--
-- Re-runnable, like schema.sql.

-- ---------------------------------------------------------------------------
-- Who is allowed in.
-- ---------------------------------------------------------------------------
create table if not exists public.members (
  user_id   uuid primary key references auth.users on delete cascade,
  joined_at timestamptz not null default now(),
  via_code  text
);

alter table public.members enable row level security;
drop policy if exists own_membership on public.members;
create policy own_membership on public.members
  for select using (auth.uid() = user_id);
-- No insert/update/delete policy on purpose: membership is granted only by
-- redeem_invite() below, never by a client writing its own row.

-- ---------------------------------------------------------------------------
-- The codes themselves.
--
-- RLS is on with NO policy at all, which means the API cannot read this table
-- under any circumstances. If codes were readable, one member could list every
-- code and hand them out. Only the SECURITY DEFINER function sees them.
-- ---------------------------------------------------------------------------
create table if not exists public.invite_codes (
  code       text primary key,
  label      text        not null default '',
  active     boolean     not null default true,
  max_uses   integer,                      -- null = unlimited
  uses       integer     not null default 0,
  created_at timestamptz not null default now()
);

alter table public.invite_codes enable row level security;

-- ---------------------------------------------------------------------------
-- Redeeming a code. Returns true if the caller is now a member.
--
-- Deliberately returns a plain boolean and never says *why* a code failed —
-- "wrong code" and "code exhausted" look identical from outside, so the
-- endpoint cannot be used to probe which codes exist.
-- ---------------------------------------------------------------------------
create or replace function public.redeem_invite(p_code text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare c public.invite_codes%rowtype;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;

  -- Already a member: nothing to do, and no code is consumed.
  if exists (select 1 from public.members where user_id = auth.uid()) then
    return true;
  end if;

  select * into c
    from public.invite_codes
   where lower(code) = lower(btrim(coalesce(p_code, '')))
     and active
     and (max_uses is null or uses < max_uses)
   for update;

  if not found then
    return false;
  end if;

  insert into public.members (user_id, via_code)
  values (auth.uid(), c.code)
  on conflict (user_id) do nothing;

  update public.invite_codes set uses = uses + 1 where code = c.code;
  return true;
end;
$$;

revoke all on function public.redeem_invite(text) from public;
grant execute on function public.redeem_invite(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Membership test used by every data policy.
-- ---------------------------------------------------------------------------
create or replace function public.is_member()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.members where user_id = auth.uid());
$$;

grant execute on function public.is_member() to authenticated;

-- ---------------------------------------------------------------------------
-- Tighten the data policies: your own rows AND you are a member.
--
-- Someone who signs up without a code can authenticate, and then finds every
-- table empty and every write refused.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['settings', 'days', 'periods', 'active_clock'] loop
    execute format('drop policy if exists own_rows on public.%1$s', t);
    execute format(
      'create policy own_rows on public.%1$s
         for all
         using (auth.uid() = user_id and public.is_member())
         with check (auth.uid() = user_id and public.is_member())', t);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- The first code. Long and random, because a short one is guessable and this
-- is the only thing standing between the internet and a sign-up.
-- ---------------------------------------------------------------------------
insert into public.invite_codes (code, label, max_uses)
values ('HR-EXAMPLE1234', 'First staff code', 25)
on conflict (code) do nothing;

-- ---------------------------------------------------------------------------
-- A public bucket to serve the app itself from, so no second host is needed.
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('site', 'site', true)
on conflict (id) do nothing;
