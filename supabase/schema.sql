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

-- PocketDex 5.2: add an optional binder title, separate from account name.
-- Additive: existing collections, layouts, users and pending operation IDs are preserved.
-- Requires the v5 schema. Safe to re-run after a successful v5.2 migration.
alter table pocketdex_private.members add column if not exists binder_name text
 check (binder_name is null or (char_length(binder_name) between 1 and 60 and binder_name !~ '[[:cntrl:]]' and binder_name = regexp_replace(binder_name,'^[[:space:]]+|[[:space:]]+$','','g')));
create or replace function public.pd_snapshot() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor text; result jsonb;
begin
 actor:=pocketdex_private.require_member();
 select jsonb_build_object('binder_version',2,'binder_name_version',1,'me',auth.uid(),'role',actor,'profiles',coalesce(jsonb_agg(
  jsonb_build_object('id',m.id,'name',m.name,'binder_name',m.binder_name,'role',m.role,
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
  if kind='rename' then
   if jsonb_typeof(item->'binder_name')='null' then
    update pocketdex_private.members set binder_name=null where id=target;
   else
    if jsonb_typeof(item->'binder_name') is distinct from 'string' then raise exception 'Invalid binder name' using errcode='22023'; end if;
    -- Reuse a local text variable; the next operation sets its own mode.
    mode:=regexp_replace(item->>'binder_name','^[[:space:]]+|[[:space:]]+$','','g');
    if char_length(mode) not between 1 and 60 or mode ~ '[[:cntrl:]]' then raise exception 'Enter a binder name of 1 to 60 characters, without control characters' using errcode='22023'; end if;
    update pocketdex_private.members set binder_name=mode where id=target;
   end if;
   continue;
  end if;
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
revoke all on function public.pd_snapshot() from public,anon,authenticated;
revoke all on function public.pd_set_cards(jsonb) from public,anon,authenticated;
grant execute on function public.pd_snapshot(),public.pd_set_cards(jsonb) to authenticated;
commit;

begin;
-- PocketDex 6.0. Run once on an existing v5.0, 5.1 or 5.2 database.
-- A single transaction preserves original binder IDs, cards, copies and operation IDs.
alter table pocketdex_private.members add column if not exists binder_name text
 check (binder_name is null or (char_length(binder_name) between 1 and 60 and binder_name !~ '[[:cntrl:]]' and binder_name = regexp_replace(binder_name,'^[[:space:]]+|[[:space:]]+$','','g')));
-- One account owns many independent binders. Primary binder retains its original UUID.
create table if not exists pocketdex_private.binders (
 id uuid primary key,
 owner_id uuid not null references pocketdex_private.members(id) on delete cascade,
 binder_name text check (binder_name is null or (char_length(binder_name) between 1 and 60 and binder_name !~ '[[:cntrl:]]' and binder_name = regexp_replace(binder_name,'^[[:space:]]+|[[:space:]]+$','','g'))),
 binder_rows integer not null default 3 check (binder_rows between 1 and 6),
 binder_columns integer not null default 3 check (binder_columns between 1 and 6),
 binder_pages integer not null default 120 check (binder_pages between 1 and 2000),
 binder_configured boolean not null default false,
 binder_mode text not null default 'custom' check (binder_mode in ('dex','custom')),
 binder_duplicates boolean not null default false,
 binder_warn boolean not null default true,
 created_at timestamptz not null default now(),
 check (binder_mode='custom' or (not binder_duplicates and binder_warn))
);
create index if not exists pd_binders_owner on pocketdex_private.binders(owner_id);
alter table pocketdex_private.binders enable row level security;
revoke all on pocketdex_private.binders from public,anon,authenticated;
-- Preserve all previous values. Existing rows are never overwritten on re-run.
insert into pocketdex_private.binders(id,owner_id,binder_name,binder_rows,binder_columns,binder_pages,binder_configured,binder_mode,binder_duplicates,binder_warn,created_at)
 select id,id,binder_name,binder_rows,binder_columns,binder_pages,binder_configured,binder_mode,binder_duplicates,binder_warn,created_at from pocketdex_private.members on conflict(id) do nothing;
-- The historical member_id column now contains a binder UUID; original IDs are unchanged.
alter table pocketdex_private.cards drop constraint if exists cards_member_id_fkey;
alter table pocketdex_private.cards drop constraint if exists pd_cards_binder_fkey;
alter table pocketdex_private.cards add constraint pd_cards_binder_fkey foreign key(member_id) references pocketdex_private.binders(id) on delete cascade;
-- The copies table already references cards(member_id,dex), so it follows its binder.
create or replace function pocketdex_private.create_primary_binder() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 insert into pocketdex_private.binders(id,owner_id,binder_name,binder_rows,binder_columns,binder_pages,binder_configured,binder_mode,binder_duplicates,binder_warn,created_at)
 values(new.id,new.id,new.binder_name,new.binder_rows,new.binder_columns,new.binder_pages,new.binder_configured,new.binder_mode,new.binder_duplicates,new.binder_warn,new.created_at);
 return new;
end $$;
revoke all on function pocketdex_private.create_primary_binder() from public,anon,authenticated;
drop trigger if exists pd_primary_binder on pocketdex_private.members;
create trigger pd_primary_binder after insert on pocketdex_private.members for each row execute function pocketdex_private.create_primary_binder();
create or replace function public.pd_snapshot_all() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor text; result jsonb;
begin
 actor:=pocketdex_private.require_member();
 select jsonb_build_object('binder_version',2,'binder_name_version',1,'multi_binder_version',1,'me',auth.uid(),'role',actor,'profiles',coalesce(jsonb_agg(
  jsonb_build_object('id',b.id,'owner_id',m.id,'name',m.name,'binder_name',b.binder_name,'role',m.role,
   'binder',jsonb_build_object('rows',b.binder_rows,'columns',b.binder_columns,'pages',b.binder_pages,'configured',b.binder_configured,'mode',b.binder_mode,'duplicates',b.binder_duplicates,'warn',b.binder_warn),
   'owned',coalesce((select jsonb_agg(c.dex order by c.dex) from pocketdex_private.cards c where c.member_id=b.id),'[]'::jsonb),
   'locations',coalesce((select jsonb_object_agg(c.dex::text,jsonb_build_object('page',c.page_no,'slot',c.slot_no)) from pocketdex_private.cards c where c.member_id=b.id and c.page_no is not null),'{}'::jsonb),
   'copies',coalesce((select jsonb_agg(jsonb_build_object('copy_id',c.copy_id,'dex',c.dex,'page',c.page_no,'slot',c.slot_no) order by c.page_no,c.slot_no) from pocketdex_private.card_copies c where c.member_id=b.id),'[]'::jsonb))
   order by m.created_at,m.id,(b.id<>m.id),b.created_at,b.id),'[]'::jsonb)) into result
 from pocketdex_private.members m join pocketdex_private.binders b on b.owner_id=m.id where m.active;
 return result;
end $$;
create or replace function public.pd_set_cards(changes jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare actor text; item jsonb; target uuid; num integer; yes boolean; operation uuid; dims integer[]; pg integer; sl integer; m pocketdex_private.binders%rowtype; pos jsonb; opts jsonb; mode text; dup boolean; copy uuid; kind text; per integer;
begin
 actor:=pocketdex_private.require_member();
 if changes is null or jsonb_typeof(changes) is distinct from 'array' then raise exception 'Invalid changes'; end if;
 if jsonb_array_length(changes)>300 then raise exception 'Too many changes'; end if;
 -- Lock accounts first; revocation and binder creation serialize with edits.
 perform u.id from pocketdex_private.members u where u.id=auth.uid() or u.id in (select b.owner_id from pocketdex_private.binders b where b.id in (select (x.value->>'member_id')::uuid from jsonb_array_elements(changes) x)) order by u.id for update;
 actor:=pocketdex_private.require_member();
 -- Serialize ALL position changes for each binder, across both card tables.
 perform m0.id from pocketdex_private.binders m0 where m0.id in (select (x.value->>'member_id')::uuid from jsonb_array_elements(changes) x) order by m0.id for update;
 for item in select value from jsonb_array_elements(changes) loop
  if jsonb_typeof(item->'member_id') is distinct from 'string' then raise exception 'Invalid member'; end if;
  target:=(item->>'member_id')::uuid;
  select b.* into m from pocketdex_private.binders b join pocketdex_private.members u on u.id=b.owner_id where b.id=target and u.active;
  if not found then raise exception 'Binder not available' using errcode='42501'; end if;
  if m.owner_id<>auth.uid() and actor<>'master' then raise exception 'Read-only collection' using errcode='42501'; end if;
  if item ? 'op_id' then
   if jsonb_typeof(item->'op_id') is distinct from 'string' then raise exception 'Invalid operation ID'; end if;
   operation:=(item->>'op_id')::uuid;
   insert into pocketdex_private.applied_operations(actor,op_id) values(auth.uid(),operation) on conflict do nothing;
   if not found then continue; end if;
  end if;
  kind:=coalesce(item->>'kind','card');
  if kind='rename' then
   if jsonb_typeof(item->'binder_name')='null' then
    update pocketdex_private.binders set binder_name=null where id=target;
   else
    if jsonb_typeof(item->'binder_name') is distinct from 'string' then raise exception 'Invalid binder name' using errcode='22023'; end if;
    -- Reuse a local text variable; the next operation sets its own mode.
    mode:=regexp_replace(item->>'binder_name','^[[:space:]]+|[[:space:]]+$','','g');
    if char_length(mode) not between 1 and 60 or mode ~ '[[:cntrl:]]' then raise exception 'Enter a binder name of 1 to 60 characters, without control characters' using errcode='22023'; end if;
    update pocketdex_private.binders set binder_name=mode where id=target;
   end if;
   continue;
  end if;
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
   update pocketdex_private.binders set binder_rows=dims[1],binder_columns=dims[2],binder_pages=dims[3],binder_configured=true,binder_mode=mode,binder_duplicates=dup,binder_warn=(opts->>'warn')::boolean where id=target;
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
-- Clients supply a random UUID for safe retries after a dropped response.
-- Creation always belongs to the authenticated account, never a client-specified owner.
create or replace function public.pd_create_binder(new_id uuid, new_name text, new_layout jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare actor text; owner uuid; dims integer[]; opts jsonb; title text;
begin
 actor:=pocketdex_private.require_member();
 perform id from pocketdex_private.members where id=auth.uid() for update;
 actor:=pocketdex_private.require_member();
 if new_id is null or new_id=auth.uid() then raise exception 'Invalid new binder ID' using errcode='22023'; end if;
 title:=regexp_replace(new_name,'^[[:space:]]+|[[:space:]]+$','','g');
 if title is null or char_length(title) not between 1 and 60 or title ~ '[[:cntrl:]]' then raise exception 'Enter a binder name of 1 to 60 characters, without control characters' using errcode='22023'; end if;
 dims:=pocketdex_private.parse_layout(new_layout);
 opts:=pocketdex_private.parse_options(new_layout);
 select owner_id into owner from pocketdex_private.binders where id=new_id;
 if found then
  if owner<>auth.uid() then raise exception 'Binder ID already in use' using errcode='42501'; end if;
  return new_id;
 end if;
 if exists(select 1 from pocketdex_private.members where id=new_id) then raise exception 'Binder ID already in use' using errcode='42501'; end if;
 if (select count(*) from pocketdex_private.binders where owner_id=auth.uid())>=100 then raise exception 'Maximum 100 binders per account' using errcode='22023'; end if;
 insert into pocketdex_private.binders(id,owner_id,binder_name,binder_rows,binder_columns,binder_pages,binder_configured,binder_mode,binder_duplicates,binder_warn)
 values(new_id,auth.uid(),title,dims[1],dims[2],dims[3],true,opts->>'mode',(opts->>'duplicates')::boolean,(opts->>'warn')::boolean);
 return new_id;
end $$;
-- Older cached app versions continue to see their original binders only.
create or replace function public.pd_snapshot() returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb; primary_profiles jsonb;
begin
 result:=public.pd_snapshot_all();
 select coalesce(jsonb_agg(p.value order by p.ord),'[]'::jsonb) into primary_profiles
 from jsonb_array_elements(result->'profiles') with ordinality p(value,ord) where p.value->>'id'=p.value->>'owner_id';
 return jsonb_set(result-'multi_binder_version','{profiles}',primary_profiles);
end $$;
revoke all on function public.pd_snapshot_all(),public.pd_snapshot(),public.pd_set_cards(jsonb),public.pd_create_binder(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.pd_snapshot_all(),public.pd_snapshot(),public.pd_set_cards(jsonb),public.pd_create_binder(uuid,text,jsonb) to authenticated;
commit;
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
