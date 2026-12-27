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
