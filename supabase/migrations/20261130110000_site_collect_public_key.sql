-- Let the synk.cc collector save visits with the public key, so the Vercel
-- function needs no secret. site_collect only inserts or updates analytics
-- rows and can't read anything back.

begin;

grant execute on function public.site_collect(jsonb) to anon;

commit;
