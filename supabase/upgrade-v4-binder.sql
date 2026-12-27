-- Upgrade PocketDex Family v3 to v4. Run once BEFORE deploying the v4 app.
-- Fresh installations: this upgrade is already included at the end of schema.sql.
-- Keeps all existing users, invitations, and checkmarks. Existing cards are unplaced.
begin;
alter table pocketdex_private.members
  add column binder_rows integer not null default 3 check (binder_rows between 1 and 6),
  add column binder_columns integer not null default 3 check (binder_columns between 1 and 6),
  add column binder_pages integer not null default 120 check (binder_pages between 1 and 2000),
  add column binder_configured boolean not null default false;
alter table pocketdex_private.cards
  add column page_no integer,
  add column slot_no integer,
  add constraint pd_position_pair check ((page_no is null and slot_no is null) or (page_no is not null and slot_no is not null and page_no between 1 and 2000 and slot_no between 1 and 36)),
  add constraint pd_unique_pocket unique (member_id,page_no,slot_no);
-- Idempotent operation IDs prevent retrying already-committed offline moves.
create table pocketdex_private.applied_operations (
  actor uuid not null references auth.users(id) on delete cascade,
  op_id uuid not null,
  primary key(actor,op_id)
);
alter table pocketdex_private.applied_operations enable row level security;
revoke all on pocketdex_private.applied_operations from public,anon,authenticated;

create function pocketdex_private.parse_layout(l jsonb) returns integer[]
language plpgsql set search_path='' as $$
declare r integer; c integer; p integer;
begin
  if jsonb_typeof(l) is distinct from 'object' or jsonb_typeof(l->'rows') is distinct from 'number' or jsonb_typeof(l->'columns') is distinct from 'number' or jsonb_typeof(l->'pages') is distinct from 'number' or (l->>'rows') !~ '^[0-9]+$' or (l->>'columns') !~ '^[0-9]+$' or (l->>'pages') !~ '^[0-9]+$' then
    raise exception 'Invalid binder layout' using errcode='22023';
  end if;
  r:=(l->>'rows')::integer; c:=(l->>'columns')::integer; p:=(l->>'pages')::integer;
  if r not between 1 and 6 or c not between 1 and 6 or p not between 1 and 2000 then
    raise exception 'Binder must have 1-6 rows/columns and 1-2000 page sides' using errcode='22023';
  end if;
  return array[r,c,p];
end $$;
revoke all on function pocketdex_private.parse_layout(jsonb) from public,anon,authenticated;

create or replace function public.pd_snapshot() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor text; result jsonb;
begin
  actor:=pocketdex_private.require_member();
  select jsonb_build_object('binder_version',1,'me',auth.uid(),'role',actor,'profiles',coalesce(jsonb_agg(
    jsonb_build_object('id',m.id,'name',m.name,'role',m.role,
      'binder',jsonb_build_object('rows',m.binder_rows,'columns',m.binder_columns,'pages',m.binder_pages,'configured',m.binder_configured),
      'owned',coalesce((select jsonb_agg(c.dex order by c.dex) from pocketdex_private.cards c where c.member_id=m.id),'[]'::jsonb),
      'locations',coalesce((select jsonb_object_agg(c.dex::text,jsonb_build_object('page',c.page_no,'slot',c.slot_no)) from pocketdex_private.cards c where c.member_id=m.id and c.page_no is not null),'{}'::jsonb))
    order by m.created_at,m.id),'[]'::jsonb)) into result
  from pocketdex_private.members m where m.active;
  return result;
end $$;

create or replace function public.pd_set_cards(changes jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare actor text; item jsonb; target uuid; num integer; yes boolean; operation uuid; dims integer[]; pg integer; sl integer; m pocketdex_private.members%rowtype; pos jsonb;
begin
  actor:=pocketdex_private.require_member();
  if changes is null or jsonb_typeof(changes) is distinct from 'array' then raise exception 'Invalid changes'; end if;
  if jsonb_array_length(changes)>300 then raise exception 'Too many changes'; end if;
  -- Lock target member rows in consistent order. Layout updates and placement writes
  -- are serialized per binder, including from different authorized phones.
  perform m0.id from pocketdex_private.members m0
    where m0.id in (select (x.value->>'member_id')::uuid from jsonb_array_elements(changes) x)
    order by m0.id for update;
  for item in select value from jsonb_array_elements(changes) loop
    if jsonb_typeof(item->'member_id') is distinct from 'string' then raise exception 'Invalid member'; end if;
    target:=(item->>'member_id')::uuid;
    if target<>auth.uid() and actor<>'master' then raise exception 'Read-only collection' using errcode='42501'; end if;
    select * into m from pocketdex_private.members where id=target and active;
    if not found then raise exception 'Profile not available' using errcode='42501'; end if;
    if item ? 'op_id' then
      if jsonb_typeof(item->'op_id') is distinct from 'string' then raise exception 'Invalid operation ID'; end if;
      operation:=(item->>'op_id')::uuid;
      insert into pocketdex_private.applied_operations(actor,op_id) values(auth.uid(),operation) on conflict do nothing;
      if not found then continue; end if;
    end if;
    if item->>'kind'='layout' then
      dims:=pocketdex_private.parse_layout(item->'binder');
      if (dims[1]<>m.binder_rows or dims[2]<>m.binder_columns) and exists(select 1 from pocketdex_private.cards where member_id=target and page_no is not null) then
        raise exception 'Unassign placed cards before changing rows or columns' using errcode='22023';
      end if;
      if exists(select 1 from pocketdex_private.cards where member_id=target and page_no>dims[3]) then
        raise exception 'Cannot remove pages that contain cards' using errcode='22023';
      end if;
      update pocketdex_private.members set binder_rows=dims[1],binder_columns=dims[2],binder_pages=dims[3],binder_configured=true where id=target;
      continue;
    end if;
    if coalesce(item->>'kind','card')<>'card' or jsonb_typeof(item->'dex') is distinct from 'number' or (item->>'dex') !~ '^[0-9]+$' or jsonb_typeof(item->'owned') is distinct from 'boolean' then raise exception 'Invalid card change'; end if;
    num:=(item->>'dex')::integer; yes:=(item->>'owned')::boolean;
    if num not between 1 and 1025 then raise exception 'Invalid Dex number'; end if;
    if not yes then delete from pocketdex_private.cards where member_id=target and dex=num; continue; end if;
    if not (item ? 'position') then
      -- Legacy checkmark-only operations must not erase an existing location.
      insert into pocketdex_private.cards(member_id,dex) values(target,num) on conflict do nothing;
      continue;
    end if;
    pos:=item->'position'; pg:=null; sl:=null;
    if pos <> 'null'::jsonb then
      if not m.binder_configured then raise exception 'Configure the binder first' using errcode='22023'; end if;
      if jsonb_typeof(pos) is distinct from 'object' or jsonb_typeof(pos->'page') is distinct from 'number' or jsonb_typeof(pos->'slot') is distinct from 'number' or (pos->>'page') !~ '^[0-9]+$' or (pos->>'slot') !~ '^[0-9]+$' then raise exception 'Invalid binder position'; end if;
      pg:=(pos->>'page')::integer; sl:=(pos->>'slot')::integer;
      if pg not between 1 and m.binder_pages or sl not between 1 and m.binder_rows*m.binder_columns then raise exception 'Position outside binder' using errcode='22023'; end if;
      if exists(select 1 from pocketdex_private.cards where member_id=target and page_no=pg and slot_no=sl and dex<>num) then
        raise exception 'Pocket already occupied; choose a different slot' using errcode='23505';
      end if;
    end if;
    insert into pocketdex_private.cards(member_id,dex,page_no,slot_no) values(target,num,pg,sl)
      on conflict(member_id,dex) do update set page_no=excluded.page_no,slot_no=excluded.slot_no;
  end loop;
end $$;

-- Signup stores layout in the private member row, never trusts a client-supplied role.
create or replace function pocketdex_private.enroll_invited_user() returns trigger
language plpgsql security definer set search_path='' as $$
declare code text; display_name text; claimed bytea; dims integer[]; configured boolean;
begin
  code:=new.raw_user_meta_data->>'pd_invite'; display_name:=btrim(new.raw_user_meta_data->>'pd_name');
  if new.email is null or code is null or code !~ '^[0-9a-f]{64}$' or display_name is null or length(display_name) not between 1 and 32 then
    raise exception 'A valid family invitation is required' using errcode='42501';
  end if;
  configured:=coalesce(new.raw_user_meta_data ? 'pd_binder',false);
  dims:=case when configured then pocketdex_private.parse_layout(new.raw_user_meta_data->'pd_binder') else array[3,3,120] end;
  delete from pocketdex_private.invites i where i.digest=sha256(convert_to(code,'UTF8')) and i.email=lower(new.email) and i.expires_at>now()
    and exists(select 1 from pocketdex_private.members m where m.id=i.created_by and m.active and m.role='master') returning digest into claimed;
  if claimed is null then raise exception 'Invitation invalid, expired, or already used' using errcode='42501'; end if;
  insert into pocketdex_private.members(id,name,role,binder_rows,binder_columns,binder_pages,binder_configured) values(new.id,display_name,'member',dims[1],dims[2],dims[3],configured);
  update auth.users set raw_user_meta_data=raw_user_meta_data-'pd_invite'-'pd_binder' where id=new.id;
  return new;
end $$;
revoke all on function public.pd_snapshot() from public,anon,authenticated;
revoke all on function public.pd_set_cards(jsonb) from public,anon,authenticated;
revoke all on function pocketdex_private.enroll_invited_user() from public,anon,authenticated;
grant execute on function public.pd_snapshot(),public.pd_set_cards(jsonb) to authenticated;
commit;
