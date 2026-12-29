-- Hours, migration 04: a separate invite code for automated checks, so tests
-- never use up a staff code. Set your own value before running.

insert into public.invite_codes (code, label, max_uses)
values ('HR-REPLACE-ME', 'Automated checks — not for staff', null)
on conflict (code) do update
   set active = true, max_uses = null;

-- Report the state so it is visible rather than assumed.
select code, label, uses, max_uses, active from public.invite_codes order by code;
