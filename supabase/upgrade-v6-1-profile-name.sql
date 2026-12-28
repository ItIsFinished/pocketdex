-- PocketDex 6.1: run after the 6.0 multi-binder migration. Safe to run again.
-- No data/schema exposure changes. A caller can only change their own display name.
begin;
create or replace function public.pd_rename_profile(new_name text) returns text
language plpgsql security definer set search_path='' as $$
declare title text;
begin
  perform pocketdex_private.require_member();
  if new_name is null or new_name ~ '[[:cntrl:]]' then
    raise exception 'Enter a profile name of 1 to 32 characters, without control characters' using errcode='22023';
  end if;
  title:=regexp_replace(new_name,'^[[:space:]]+|[[:space:]]+$','','g');
  if char_length(title) not between 1 and 32 then
    raise exception 'Enter a profile name of 1 to 32 characters' using errcode='22023';
  end if;
  update pocketdex_private.members set name=title where id=auth.uid() and active;
  if not found then raise exception 'Family access denied' using errcode='42501'; end if;
  return title;
end $$;
revoke all on function public.pd_rename_profile(text) from public,anon,authenticated;
grant execute on function public.pd_rename_profile(text) to authenticated;
notify pgrst, 'reload schema';
commit;
