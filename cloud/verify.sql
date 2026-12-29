-- Hours — confirms the schema landed. Safe: reads only, changes nothing.
-- Every row should say "ok".
with t(name) as (values ('settings'), ('days'), ('periods'), ('active_clock'))
select 'table ' || t.name as check,
       case
         when c.oid is null then 'MISSING'
         -- A policy on a table with RLS off protects nothing at all.
         when not c.relrowsecurity then 'RLS IS OFF - NOT SAFE'
         when (select count(*) from pg_policies p
                where p.schemaname = 'public' and p.tablename = t.name) = 0 then 'no access policy'
         when not exists (select 1 from pg_trigger g
                           where g.tgrelid = c.oid and not g.tgisinternal
                             and g.tgname = 'touch_' || t.name) then 'no updated_at trigger'
         else 'ok'
       end as result
  from t
  left join pg_class c
    on c.relname = t.name
   and c.relnamespace = 'public'::regnamespace
   and c.relkind = 'r'
union all
select 'new accounts get settings',
       case when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname = 'public' and p.proname = 'handle_new_user')
            then 'ok' else 'MISSING' end
union all
select 'people can delete their account',
       case when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname = 'public' and p.proname = 'delete_own_account')
            then 'ok' else 'MISSING' end
union all
select 'sign-up trigger attached',
       case when exists (select 1 from pg_trigger
                          where tgname = 'on_auth_user_created' and not tgisinternal)
            then 'ok' else 'MISSING' end
 order by 1;
