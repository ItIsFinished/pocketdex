-- PocketDex 7.1: permanent binder deletion. Apply after v7.0.
-- Deploy the updated client on all family devices before deleting an original binder.
-- The last binder is protected; no account or authentication row is deleted.
begin;
create table if not exists pocketdex_private.deleted_binders (
 id uuid primary key,
 deleted_at timestamptz not null default now()
);
alter table pocketdex_private.deleted_binders enable row level security;
revoke all on pocketdex_private.deleted_binders from public,anon,authenticated;
-- A delayed retry of an earlier create request must never recreate a deleted ID.
create or replace function pocketdex_private.reject_deleted_binder_id() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from pocketdex_private.deleted_binders d where d.id=new.id) then
  raise exception 'This binder ID was permanently deleted. Create a new binder instead.' using errcode='22023';
 end if;
 return new;
end $$;
revoke all on function pocketdex_private.reject_deleted_binder_id() from public,anon,authenticated;
drop trigger if exists pd_reject_deleted_binder_id on pocketdex_private.binders;
create trigger pd_reject_deleted_binder_id before insert on pocketdex_private.binders
 for each row execute function pocketdex_private.reject_deleted_binder_id();
-- Versioned endpoint: older clients do not understand accounts without a binder
-- whose UUID equals their account UUID. New clients use owner_id instead.
create or replace function public.pd_snapshot_v71() returns jsonb
language sql security definer set search_path='' as $$
 select public.pd_snapshot_v7() || jsonb_build_object('delete_binder_version',1);
$$;
create or replace function public.pd_delete_binder(target_id uuid,confirm_name text) returns void
language plpgsql security definer set search_path='' as $$
declare actor text; target_owner uuid; current_name text; b pocketdex_private.binders%rowtype;
begin
 actor:=pocketdex_private.require_member();
 if target_id is null or confirm_name is null then
  raise exception 'Binder ID and exact name are required' using errcode='22023';
 end if;
 select owner_id into target_owner from pocketdex_private.binders where id=target_id;
 if not found then raise exception 'Binder unavailable. Refresh your binder list.' using errcode='22023'; end if;
 -- Same lock order as card editing and binder creation. Recheck after acquiring locks.
 perform m.id from pocketdex_private.members m where m.id=auth.uid() or m.id=target_owner order by m.id for update;
 actor:=pocketdex_private.require_member();
 select x.* into b from pocketdex_private.binders x join pocketdex_private.members m on m.id=x.owner_id where x.id=target_id and m.active for update of x;
 if not found then raise exception 'Binder unavailable. Refresh your binder list.' using errcode='22023'; end if;
 if b.owner_id<>auth.uid() and actor<>'master' then
  raise exception 'Read-only collection' using errcode='42501';
 end if;
 select coalesce(b.binder_name,case when b.id=b.owner_id then m.name||' · Binder' else 'Binder '||left(b.id::text,6) end)
  into current_name from pocketdex_private.members m where m.id=b.owner_id;
 -- Byte-exact comparison: no trimming, case folding, or Unicode normalization.
 if convert_to(confirm_name,'UTF8') is distinct from convert_to(current_name,'UTF8') then
  raise exception 'Binder name does not match exactly. Refresh if it was renamed.' using errcode='22023';
 end if;
 if (select count(*) from pocketdex_private.binders x where x.owner_id=b.owner_id)<=1 then
  raise exception 'The last binder cannot be deleted. Create another binder first.' using errcode='22023';
 end if;
 insert into pocketdex_private.deleted_binders(id) values(b.id);
 -- Existing foreign keys cascade species cards and copies; TCG data is on this row.
 delete from pocketdex_private.binders where id=b.id;
end $$;
revoke all on function public.pd_snapshot_v71(),public.pd_delete_binder(uuid,text) from public,anon,authenticated;
grant execute on function public.pd_snapshot_v71(),public.pd_delete_binder(uuid,text) to authenticated;
commit;
