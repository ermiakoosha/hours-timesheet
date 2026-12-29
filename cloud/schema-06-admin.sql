-- Hours — migration 06: an owner, admins, and instant sync.
--
-- Run after 05. Safe to run again. One transaction: all of it or none of it.
--
-- The admin page is only a page. Every power it has is one of the functions
-- below, and each checks who is calling, here, where a visitor cannot edit it.
-- None of them returns anybody's hours, notes or pay.

begin;

alter table public.members add column if not exists role text not null default 'member';
alter table public.members add column if not exists blocked boolean not null default false;
alter table public.members drop constraint if exists members_role_check;
alter table public.members add constraint members_role_check check (role in ('member', 'admin', 'owner'));
create unique index if not exists members_one_owner on public.members (role) where role = 'owner';

-- The owner is the account that holds this address today, by account id. Someone
-- registering the address later gains nothing. No account, no migration.
do $$
declare v uuid;
begin
  if not exists (select 1 from public.members where role = 'owner') then
    select id into v from auth.users
     where lower(email) = 'owner@example.com' and email_confirmed_at is not null;
    if v is null then raise exception 'No confirmed account for the owner address. Nothing was changed.'; end if;
    insert into public.members (user_id, role) values (v, 'owner')
    on conflict (user_id) do update set role = 'owner', blocked = false;
  end if;
end;
$$;

-- Someone switched off reads as "not a member" to both apps and every policy.
create or replace function public.is_member()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members where user_id = auth.uid() and not blocked);
$$;

drop policy if exists own_membership on public.members;
create policy own_membership on public.members
  for select using (auth.uid() = user_id and not blocked);

-- As before, except that a code cannot let a switched-off person back in.
create or replace function public.redeem_invite(p_code text)
returns boolean language plpgsql security definer set search_path = public as $$
declare c public.invite_codes%rowtype; m public.members%rowtype;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into m from public.members where user_id = auth.uid();
  if found then return not m.blocked; end if;

  select * into c from public.invite_codes
   where lower(code) = lower(btrim(coalesce(p_code, ''))) and active
     and (max_uses is null or uses < max_uses)
   for update;
  if not found then return false; end if;

  insert into public.members (user_id, via_code) values (auth.uid(), c.code)
  on conflict (user_id) do nothing;
  update public.invite_codes set uses = uses + 1 where code = c.code;
  return true;
end;
$$;

-- 'owner', 'admin', 'member', or null.
create or replace function public.my_role()
returns text language sql stable security definer set search_path = public as $$
  select role from public.members where user_id = auth.uid() and not blocked;
$$;

-- What admins did, so it can be looked back on. No policy: only functions read it.
create table if not exists public.admin_log (
  id     bigint generated always as identity primary key,
  at     timestamptz not null default now(),
  actor  text not null,
  action text not null
);
alter table public.admin_log enable row level security;
revoke all on public.admin_log from anon, authenticated;

create or replace function public.admin_overview()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if coalesce(public.my_role(), '') not in ('owner', 'admin') then
    raise exception 'admins only' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'people', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', u.id, 'email', u.email,
        'name', coalesce((select r.data->>'yourName' from public.records r
                           where r.user_id = u.id and r.kind = 'person' and r.id = 'me'), ''),
        'role', m.role, 'access', m.user_id is not null and not m.blocked,
        'joined', coalesce(m.joined_at, u.created_at), 'code', m.via_code,
        'seen', greatest(u.last_sign_in_at, (select max(r.updated_at) from public.records r where r.user_id = u.id)))
        order by u.created_at), '[]'::jsonb)
      from auth.users u left join public.members m on m.user_id = u.id),
    'codes', (select coalesce(jsonb_agg(jsonb_build_object('code', code, 'label', label,
        'active', active, 'uses', uses, 'max', max_uses) order by active desc, created_at desc), '[]'::jsonb)
      from public.invite_codes),
    'log', (select coalesce(jsonb_agg(to_jsonb(l) order by l.id desc), '[]'::jsonb)
      from (select id, at, actor, action from public.admin_log order by id desc limit 30) l));
end;
$$;

-- Internal: who is calling, refusing anyone who is not an admin.
create or replace function public.admin_caller()
returns text language plpgsql stable security definer set search_path = public as $$
begin
  if coalesce(public.my_role(), '') not in ('owner', 'admin') then
    raise exception 'admins only' using errcode = '42501';
  end if;
  return (select email from auth.users where id = auth.uid());
end;
$$;

create or replace function public.admin_set_access(p_user uuid, p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
declare who text := public.admin_caller(); target text; r text;
begin
  select email into target from auth.users where id = p_user;
  if target is null or p_on is null then raise exception 'no such person'; end if;
  select role into r from public.members where user_id = p_user for update;
  if p_user = auth.uid() or r = 'owner' or (r = 'admin' and public.my_role() <> 'owner') then
    raise exception 'You cannot change this person.' using errcode = '42501';
  end if;
  if p_on then
    insert into public.members (user_id, via_code) values (p_user, 'admin')
    on conflict (user_id) do update set blocked = false;
  else
    -- Off is off: the role goes too, so switching back on never restores an admin.
    insert into public.members (user_id, blocked) values (p_user, true)
    on conflict (user_id) do update set blocked = true, role = 'member';
  end if;
  insert into public.admin_log (actor, action)
  values (who, case when p_on then 'Gave access to ' else 'Removed access for ' end || target);
end;
$$;

create or replace function public.admin_set_role(p_user uuid, p_role text)
returns void language plpgsql security definer set search_path = public as $$
declare who text := public.admin_caller(); target text;
begin
  if public.my_role() <> 'owner' then raise exception 'owner only' using errcode = '42501'; end if;
  if p_role is null or p_role not in ('member', 'admin') or p_user = auth.uid() then raise exception 'not allowed'; end if;
  update public.members set role = p_role where user_id = p_user and not blocked and role <> 'owner';
  if not found then raise exception 'That person does not have access.'; end if;
  select email into target from auth.users where id = p_user;
  insert into public.admin_log (actor, action)
  values (who, case when p_role = 'admin' then 'Made admin: ' else 'No longer admin: ' end || target);
end;
$$;

create or replace function public.admin_add_code(p_label text, p_max integer)
returns text language plpgsql security definer set search_path = public as $$
declare who text := public.admin_caller();
        c text := 'HR-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
begin
  if p_max is null or p_max < 1 or p_max > 1000 then raise exception 'Choose between 1 and 1000 uses.'; end if;
  insert into public.invite_codes (code, label, max_uses) values (c, left(btrim(coalesce(p_label, '')), 80), p_max);
  insert into public.admin_log (actor, action) values (who, 'Made invite code ' || c);
  return c;
end;
$$;

create or replace function public.admin_set_code(p_code text, p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
declare who text := public.admin_caller();
begin
  update public.invite_codes set active = p_on where code = p_code;
  if not found then raise exception 'no such code'; end if;
  insert into public.admin_log (actor, action)
  values (who, case when p_on then 'Turned on code ' else 'Turned off code ' end || p_code);
end;
$$;

-- Signed-in people may call these; the functions decide who gets an answer.
do $$
declare f text;
begin
  foreach f in array array['is_member()', 'redeem_invite(text)', 'my_role()', 'admin_overview()', 'admin_caller()',
      'admin_set_access(uuid, boolean)', 'admin_set_role(uuid, text)', 'admin_add_code(text, integer)', 'admin_set_code(text, boolean)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end;
$$;

-- Instant sync: Supabase tells a person's other devices when their rows change.
-- The same row-level rules apply, so nobody hears about anybody else's.
do $$
begin
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'records') then
    alter publication supabase_realtime add table public.records;
  end if;
end;
$$;

commit;

notify pgrst, 'reload schema';

-- What you should see: exactly one line, the owner.
select u.email, m.role from public.members m join auth.users u on u.id = m.user_id where m.role = 'owner';
