-- Run once in a NEW dedicated Supabase project, AFTER creating the master Auth user.
-- Then run bootstrap-master.sql. Do not expose the private schema in Data API settings.
begin;
create schema pocketdex_private;
revoke all on schema pocketdex_private from public, anon, authenticated;
create table pocketdex_private.members (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 32),
  role text not null default 'member' check (role in ('master','member')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index pocketdex_single_master on pocketdex_private.members(role) where role='master';
create table pocketdex_private.cards (
  member_id uuid not null references pocketdex_private.members(id) on delete cascade,
  dex integer not null check(dex between 1 and 1025),
  primary key(member_id,dex)
);
create table pocketdex_private.invites (
  digest bytea primary key,
  email text not null unique,
  expires_at timestamptz not null,
  created_by uuid not null references pocketdex_private.members(id) on delete cascade
);
alter table pocketdex_private.members enable row level security;
alter table pocketdex_private.cards enable row level security;
alter table pocketdex_private.invites enable row level security;
revoke all on all tables in schema pocketdex_private from public, anon, authenticated;
-- Only the functions below can access these tables; all verify the calling JWT.
create function pocketdex_private.require_member() returns text
language plpgsql security definer set search_path='' as $$
declare actor text;
begin
  select role into actor from pocketdex_private.members where id=auth.uid() and active;
  if actor is null then raise exception 'Family access denied' using errcode='42501'; end if;
  return actor;
end $$;
revoke all on function pocketdex_private.require_member() from public,anon,authenticated;

create function public.pd_snapshot() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor text; result jsonb;
begin
  actor:=pocketdex_private.require_member();
  select jsonb_build_object('me',auth.uid(),'role',actor,'profiles',coalesce(jsonb_agg(
    jsonb_build_object('id',m.id,'name',m.name,'role',m.role,'owned',coalesce((select jsonb_agg(c.dex order by c.dex) from pocketdex_private.cards c where c.member_id=m.id),'[]'::jsonb))
    order by m.created_at,m.id),'[]'::jsonb)) into result
  from pocketdex_private.members m where m.active;
  return result;
end $$;

create function public.pd_set_cards(changes jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare actor text; item jsonb; target uuid; num integer; yes boolean;
begin
  actor:=pocketdex_private.require_member();
  if changes is null or jsonb_typeof(changes)<>'array' then raise exception 'Invalid changes'; end if;
  if jsonb_array_length(changes)>300 then raise exception 'Too many changes'; end if;
  for item in select value from jsonb_array_elements(changes) loop
    if jsonb_typeof(item->'member_id') is distinct from 'string' or jsonb_typeof(item->'dex') is distinct from 'number' or jsonb_typeof(item->'owned') is distinct from 'boolean' then raise exception 'Invalid card change'; end if;
    target:=(item->>'member_id')::uuid; num:=(item->>'dex')::integer; yes:=(item->>'owned')::boolean;
    if num not between 1 and 1025 then raise exception 'Invalid Dex number'; end if;
    if target<>auth.uid() and actor<>'master' then raise exception 'Read-only collection' using errcode='42501'; end if;
    if not exists(select 1 from pocketdex_private.members where id=target and active) then raise exception 'Profile not available' using errcode='42501'; end if;
    if yes then insert into pocketdex_private.cards values(target,num) on conflict do nothing;
    else delete from pocketdex_private.cards where member_id=target and dex=num; end if;
  end loop;
end $$;

create function public.pd_create_invite(child_email text) returns text
language plpgsql security definer set search_path='' as $$
declare code text; normalized text;
begin
  if pocketdex_private.require_member()<>'master' then raise exception 'Master account required' using errcode='42501'; end if;
  normalized:=lower(btrim(child_email));
  if normalized is null or length(normalized)>254 or normalized !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'Enter a valid email address'; end if;
  if exists(select 1 from auth.users where lower(email)=normalized) then raise exception 'An account already exists for that email'; end if;
  delete from pocketdex_private.invites where expires_at<=now();
  code:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  insert into pocketdex_private.invites(digest,email,expires_at,created_by)
    values(sha256(convert_to(code,'UTF8')),normalized,now()+interval '30 minutes',auth.uid())
    on conflict(email) do update set digest=excluded.digest,expires_at=excluded.expires_at,created_by=excluded.created_by;
  return code;
end $$;

-- Supabase Auth hashes passwords and validates sessions. This trigger adds a family
-- membership ONLY if signup includes a valid, unused, email-bound master invitation.
-- Signup without an invitation rolls back; metadata can never grant a master role.
create function pocketdex_private.enroll_invited_user() returns trigger
language plpgsql security definer set search_path='' as $$
declare code text; display_name text; claimed bytea;
begin
  code:=new.raw_user_meta_data->>'pd_invite'; display_name:=btrim(new.raw_user_meta_data->>'pd_name');
  if new.email is null or code is null or code !~ '^[0-9a-f]{64}$' or display_name is null or length(display_name) not between 1 and 32 then
    raise exception 'A valid family invitation is required' using errcode='42501';
  end if;
  delete from pocketdex_private.invites i where i.digest=sha256(convert_to(code,'UTF8')) and i.email=lower(new.email) and i.expires_at>now()
    and exists(select 1 from pocketdex_private.members m where m.id=i.created_by and m.active and m.role='master') returning digest into claimed;
  if claimed is null then raise exception 'Invitation invalid, expired, or already used' using errcode='42501'; end if;
  insert into pocketdex_private.members(id,name,role) values(new.id,display_name,'member');
  -- The code is already consumed and cannot be used again; remove it from saved metadata.
  update auth.users set raw_user_meta_data=raw_user_meta_data-'pd_invite' where id=new.id;
  return new;
end $$;
revoke all on function pocketdex_private.enroll_invited_user() from public,anon,authenticated;
create trigger pocketdex_invited_signup after insert on auth.users for each row execute function pocketdex_private.enroll_invited_user();

create function public.pd_revoke(target uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  if pocketdex_private.require_member()<>'master' then raise exception 'Master account required' using errcode='42501'; end if;
  update pocketdex_private.members set active=false where id=target and role='member';
  if not found then raise exception 'Cannot revoke that profile'; end if;
end $$;

revoke all on function public.pd_snapshot() from public,anon,authenticated;
revoke all on function public.pd_set_cards(jsonb) from public,anon,authenticated;
revoke all on function public.pd_create_invite(text) from public,anon,authenticated;
revoke all on function public.pd_revoke(uuid) from public,anon,authenticated;
grant execute on function public.pd_snapshot(),public.pd_set_cards(jsonb),public.pd_create_invite(text),public.pd_revoke(uuid) to authenticated;
-- v4 binder extension (included for a fresh installation).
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
-- Run once on a v4 database. Existing layouts and checkmarks are preserved as custom.
begin;
alter table pocketdex_private.members
  add column binder_mode text not null default 'custom' check (binder_mode in ('custom','dex')),
  add column binder_duplicates boolean not null default false,
  add column binder_warn boolean not null default true,
  add constraint pd_order_options check (binder_mode='custom' or (not binder_duplicates and binder_warn));
create table pocketdex_private.card_copies (
  member_id uuid not null,
  copy_id uuid not null,
  dex integer not null check(dex between 1 and 1025),
  page_no integer not null check(page_no between 1 and 2000),
  slot_no integer not null check(slot_no between 1 and 36),
  primary key(member_id,copy_id),
  foreign key(member_id,dex) references pocketdex_private.cards(member_id,dex) on delete cascade,
  unique(member_id,page_no,slot_no)
);
alter table pocketdex_private.card_copies enable row level security;
revoke all on pocketdex_private.card_copies from public,anon,authenticated;
create function pocketdex_private.parse_options(l jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare mode text; dup boolean; warn boolean;
begin
  if (l ? 'mode' and (jsonb_typeof(l->'mode') is distinct from 'string' or l->>'mode' not in ('custom','dex'))) or
     (l ? 'duplicates' and jsonb_typeof(l->'duplicates') is distinct from 'boolean') or
     (l ? 'warn' and jsonb_typeof(l->'warn') is distinct from 'boolean') then
    raise exception 'Invalid binder options' using errcode='22023';
  end if;
  mode:=coalesce(l->>'mode','custom'); dup:=mode='custom' and coalesce((l->>'duplicates')::boolean,false); warn:=mode='dex' or coalesce((l->>'warn')::boolean,true);
  return jsonb_build_object('mode',mode,'duplicates',dup,'warn',warn);
end $$;
revoke all on function pocketdex_private.parse_options(jsonb) from public,anon,authenticated;
create or replace function public.pd_snapshot() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor text; result jsonb;
begin
 actor:=pocketdex_private.require_member();
 select jsonb_build_object('binder_version',2,'me',auth.uid(),'role',actor,'profiles',coalesce(jsonb_agg(
  jsonb_build_object('id',m.id,'name',m.name,'role',m.role,
   'binder',jsonb_build_object('rows',m.binder_rows,'columns',m.binder_columns,'pages',m.binder_pages,'configured',m.binder_configured,'mode',m.binder_mode,'duplicates',m.binder_duplicates,'warn',m.binder_warn),
   'owned',coalesce((select jsonb_agg(c.dex order by c.dex) from pocketdex_private.cards c where c.member_id=m.id),'[]'::jsonb),
   'locations',coalesce((select jsonb_object_agg(c.dex::text,jsonb_build_object('page',c.page_no,'slot',c.slot_no)) from pocketdex_private.cards c where c.member_id=m.id and c.page_no is not null),'{}'::jsonb),
   'copies',coalesce((select jsonb_agg(jsonb_build_object('copy_id',c.copy_id,'dex',c.dex,'page',c.page_no,'slot',c.slot_no) order by c.page_no,c.slot_no) from pocketdex_private.card_copies c where c.member_id=m.id),'[]'::jsonb))
   order by m.created_at,m.id),'[]'::jsonb)) into result
 from pocketdex_private.members m where m.active;
 return result;
end $$;
create or replace function public.pd_set_cards(changes jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare actor text; item jsonb; target uuid; num integer; yes boolean; operation uuid; dims integer[]; pg integer; sl integer; m pocketdex_private.members%rowtype; pos jsonb; opts jsonb; mode text; dup boolean; copy uuid; kind text; per integer;
begin
 actor:=pocketdex_private.require_member();
 if changes is null or jsonb_typeof(changes) is distinct from 'array' then raise exception 'Invalid changes'; end if;
 if jsonb_array_length(changes)>300 then raise exception 'Too many changes'; end if;
 -- Serialize ALL position changes for each member, across both card tables.
 perform m0.id from pocketdex_private.members m0 where m0.id in (select (x.value->>'member_id')::uuid from jsonb_array_elements(changes) x) order by m0.id for update;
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
  kind:=coalesce(item->>'kind','card');
  if kind='layout' then
   dims:=pocketdex_private.parse_layout(item->'binder');
   opts:=pocketdex_private.parse_options(jsonb_build_object('mode',m.binder_mode,'duplicates',m.binder_duplicates,'warn',m.binder_warn)||(item->'binder'));
   mode:=opts->>'mode'; dup:=(opts->>'duplicates')::boolean; per:=dims[1]*dims[2];
   if (dims[1]<>m.binder_rows or dims[2]<>m.binder_columns) and (exists(select 1 from pocketdex_private.cards where member_id=target and page_no is not null) or exists(select 1 from pocketdex_private.card_copies where member_id=target)) then raise exception 'Unassign placed cards before changing rows or columns' using errcode='22023'; end if;
   if exists(select 1 from pocketdex_private.cards where member_id=target and page_no>dims[3]) or exists(select 1 from pocketdex_private.card_copies where member_id=target and page_no>dims[3]) then raise exception 'Cannot remove pages containing cards' using errcode='22023'; end if;
   if not dup and exists(select 1 from pocketdex_private.card_copies where member_id=target) then raise exception 'Remove extra copies before disabling duplicate tracking or switching to Pokedex order' using errcode='22023'; end if;
   if mode='dex' then
    if exists(select 1 from pocketdex_private.cards where member_id=target and dex>per*dims[3]) then raise exception 'Expand the binder to fit all collected Pokedex numbers' using errcode='22023'; end if;
    if exists(select 1 from pocketdex_private.cards where member_id=target and page_no is not null and (page_no<>(dex-1)/per+1 or slot_no<>(dex-1)%per+1)) then raise exception 'Existing cards do not match Pokedex order. Move or unassign them first.' using errcode='22023'; end if;
    update pocketdex_private.cards set page_no=(dex-1)/per+1,slot_no=(dex-1)%per+1 where member_id=target and page_no is null;
   end if;
   update pocketdex_private.members set binder_rows=dims[1],binder_columns=dims[2],binder_pages=dims[3],binder_configured=true,binder_mode=mode,binder_duplicates=dup,binder_warn=(opts->>'warn')::boolean where id=target;
   continue;
  end if;
  if kind not in ('card','copy') or jsonb_typeof(item->'dex') is distinct from 'number' or (item->>'dex') !~ '^[0-9]+$' or jsonb_typeof(item->'owned') is distinct from 'boolean' then raise exception 'Invalid card change'; end if;
  num:=(item->>'dex')::integer; yes:=(item->>'owned')::boolean;
  if num not between 1 and 1025 then raise exception 'Invalid Dex number'; end if;
  copy:=null; pg:=null; sl:=null;
  if kind='copy' then
   if not m.binder_configured or m.binder_mode<>'custom' or not m.binder_duplicates then raise exception 'Duplicate tracking is disabled' using errcode='22023'; end if;
   if jsonb_typeof(item->'copy_id') is distinct from 'string' then raise exception 'Invalid copy ID'; end if;
   copy:=(item->>'copy_id')::uuid;
   if exists(select 1 from pocketdex_private.card_copies where member_id=target and copy_id=copy and dex<>num) then raise exception 'Copy belongs to another Pokemon'; end if;
   if not yes then delete from pocketdex_private.card_copies where member_id=target and copy_id=copy; continue; end if;
   if not exists(select 1 from pocketdex_private.cards where member_id=target and dex=num) then raise exception 'Collect the first card before adding a copy'; end if;
  elsif not yes then
   if exists(select 1 from pocketdex_private.card_copies where member_id=target and dex=num) then raise exception 'Remove extra copies before removing the first tracked card' using errcode='22023'; end if;
   delete from pocketdex_private.cards where member_id=target and dex=num; continue;
  end if;
  pos:=item->'position';
  if pos is not null and pos<>'null'::jsonb then
   if not m.binder_configured then raise exception 'Configure the binder first' using errcode='22023'; end if;
   if jsonb_typeof(pos) is distinct from 'object' or jsonb_typeof(pos->'page') is distinct from 'number' or jsonb_typeof(pos->'slot') is distinct from 'number' or (pos->>'page') !~ '^[0-9]+$' or (pos->>'slot') !~ '^[0-9]+$' then raise exception 'Invalid binder position'; end if;
   pg:=(pos->>'page')::integer; sl:=(pos->>'slot')::integer;
  end if;
  if m.binder_mode='dex' then
   per:=m.binder_rows*m.binder_columns;
   if pg is not null and (pg<>(num-1)/per+1 or sl<>(num-1)%per+1) then raise exception 'Use the official Pokedex pocket' using errcode='22023'; end if;
   pg:=(num-1)/per+1; sl:=(num-1)%per+1;
   if not m.binder_configured or pg>m.binder_pages then raise exception 'Expand your binder for this Pokedex number' using errcode='22023'; end if;
  elsif kind='card' and not (item ? 'position') then
   insert into pocketdex_private.cards(member_id,dex) values(target,num) on conflict do nothing; continue;
  end if;
  if kind='copy' and pg is null then raise exception 'Duplicate cards require a pocket' using errcode='22023'; end if;
  if pg is not null then
   if pg not between 1 and m.binder_pages or sl not between 1 and m.binder_rows*m.binder_columns then raise exception 'Position outside binder' using errcode='22023'; end if;
   if exists(select 1 from pocketdex_private.cards where member_id=target and page_no=pg and slot_no=sl and (kind='copy' or dex<>num)) or exists(select 1 from pocketdex_private.card_copies where member_id=target and page_no=pg and slot_no=sl and (kind='card' or copy_id<>copy)) then raise exception 'Pocket already occupied; choose a different slot' using errcode='23505'; end if;
  end if;
  if kind='copy' then
   insert into pocketdex_private.card_copies(member_id,copy_id,dex,page_no,slot_no) values(target,copy,num,pg,sl) on conflict(member_id,copy_id) do update set page_no=excluded.page_no,slot_no=excluded.slot_no;
  else
   insert into pocketdex_private.cards(member_id,dex,page_no,slot_no) values(target,num,pg,sl) on conflict(member_id,dex) do update set page_no=excluded.page_no,slot_no=excluded.slot_no;
  end if;
 end loop;
end $$;
create or replace function pocketdex_private.enroll_invited_user() returns trigger
language plpgsql security definer set search_path='' as $$
declare code text; display_name text; claimed bytea; dims integer[]; configured boolean; opts jsonb;
begin
 code:=new.raw_user_meta_data->>'pd_invite'; display_name:=btrim(new.raw_user_meta_data->>'pd_name');
 if new.email is null or code is null or code !~ '^[0-9a-f]{64}$' or display_name is null or length(display_name) not between 1 and 32 then raise exception 'A valid family invitation is required' using errcode='42501'; end if;
 configured:=coalesce(new.raw_user_meta_data ? 'pd_binder',false);
 dims:=case when configured then pocketdex_private.parse_layout(new.raw_user_meta_data->'pd_binder') else array[3,3,120] end;
 opts:=pocketdex_private.parse_options(coalesce(new.raw_user_meta_data->'pd_binder','{}'::jsonb));
 delete from pocketdex_private.invites i where i.digest=sha256(convert_to(code,'UTF8')) and i.email=lower(new.email) and i.expires_at>now() and exists(select 1 from pocketdex_private.members m where m.id=i.created_by and m.active and m.role='master') returning digest into claimed;
 if claimed is null then raise exception 'Invitation invalid, expired, or already used' using errcode='42501'; end if;
 insert into pocketdex_private.members(id,name,role,binder_rows,binder_columns,binder_pages,binder_configured,binder_mode,binder_duplicates,binder_warn) values(new.id,display_name,'member',dims[1],dims[2],dims[3],configured,opts->>'mode',(opts->>'duplicates')::boolean,(opts->>'warn')::boolean);
 update auth.users set raw_user_meta_data=raw_user_meta_data-'pd_invite'-'pd_binder' where id=new.id;
 return new;
end $$;
revoke all on function public.pd_snapshot() from public,anon,authenticated;
revoke all on function public.pd_set_cards(jsonb) from public,anon,authenticated;
revoke all on function pocketdex_private.enroll_invited_user() from public,anon,authenticated;
grant execute on function public.pd_snapshot(),public.pd_set_cards(jsonb) to authenticated;
commit;
