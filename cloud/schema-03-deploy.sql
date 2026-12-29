-- Hours — migration 03: let one deploy-only account publish the website.
--
-- Uploading needs a policy on storage.objects. A policy that let *any* signed-in
-- member write would mean any member of staff could overwrite the site, so this
-- is scoped to a single address that exists only to publish. Once the upload is
-- done that account is deleted, and this policy then matches nobody.
--
-- Reading stays public and unchanged — that is what makes the site a site.

drop policy if exists site_deploy_write on storage.objects;
create policy site_deploy_write on storage.objects
  for all
  to authenticated
  using      (bucket_id = 'site' and auth.jwt() ->> 'email' = 'deploy@hours.local')
  with check (bucket_id = 'site' and auth.jwt() ->> 'email' = 'deploy@hours.local');
