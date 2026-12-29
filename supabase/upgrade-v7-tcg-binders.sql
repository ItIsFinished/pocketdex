-- PocketDex 7.0: expansion and mixed TCG binders. Run after v6 and v6.1.
-- Additive; existing Dex/custom binders remain untouched. Keep RLS enabled.
begin;
alter table pocketdex_private.binders add column if not exists tcg jsonb;
alter table pocketdex_private.binders enable row level security;
revoke all on pocketdex_private.binders from public,anon,authenticated;
-- Older clients never see TCG binders as if they were species binders.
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
 from pocketdex_private.members m join pocketdex_private.binders b on b.owner_id=m.id where m.active and b.tcg is null;
 return result;
end $$;
create or replace function public.pd_snapshot_v7() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor text; result jsonb;
begin
 actor:=pocketdex_private.require_member();
 select jsonb_build_object('binder_version',2,'binder_name_version',1,'multi_binder_version',1,'tcg_version',1,'me',auth.uid(),'role',actor,'profiles',coalesce(jsonb_agg(
  jsonb_build_object('id',b.id,'owner_id',m.id,'name',m.name,'binder_name',b.binder_name,'role',m.role,'tcg',b.tcg,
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
  if m.tcg is not null and kind<>'rename' then raise exception 'Use the v7 card-level API for TCG binders' using errcode='22023'; end if;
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

-- Validate client-supplied catalog metadata and the complete physical layout.
-- Public metadata is informational, not a trusted official grading/checklist service.
create or replace function pocketdex_private.validate_tcg(t jsonb, dims integer[], dup boolean) returns void
language plpgsql set search_path='' as $$
declare n integer; total integer; per integer; cap integer; x jsonb; pos integer;
begin
 if jsonb_typeof(t) is distinct from 'object' or jsonb_typeof(t->'kind') is distinct from 'string' or jsonb_typeof(t->'order') is distinct from 'string' or jsonb_typeof(t->'scope') is distinct from 'string' or jsonb_typeof(t->'set_name') is distinct from 'string' or jsonb_typeof(t->'set_id') is distinct from 'string' or coalesce(t->>'kind','') not in ('mixed','set') or coalesce(t->>'order','') not in ('numbered','custom') or (t->>'kind'='mixed' and t->>'order'<>'custom') or coalesce(t->>'scope','') not in ('all','core') or char_length(btrim(coalesce(t->>'set_name',''))) not between 1 and 120 or (t->>'set_name') ~ '[[:cntrl:]]' or (t->>'kind'='set' and coalesce(t->>'set_id','') !~ '^[A-Za-z0-9._~%:!?+/\-]{1,160}$') or jsonb_typeof(t->'catalog') is distinct from 'array' or jsonb_typeof(t->'cards') is distinct from 'array' then raise exception 'Invalid TCG collection' using errcode='22023'; end if;
 if octet_length(t::text)>1500000 then raise exception 'TCG binder too large' using errcode='22023'; end if;
 if (t-array['kind','order','set_id','set_name','scope','catalog','cards'])<>'{}'::jsonb then raise exception 'Unexpected TCG fields' using errcode='22023'; end if;
 total:=jsonb_array_length(t->'catalog'); n:=jsonb_array_length(t->'cards'); per:=dims[1]*dims[2]; cap:=per*dims[3];
 if total>2000 or n>3000 or (t->>'kind'='set' and total=0) or (t->>'order'='numbered' and total>cap) then raise exception 'Checklist exceeds binder capacity or supported size' using errcode='22023'; end if;
 for x in select value from jsonb_array_elements(t->'catalog') loop
  if jsonb_typeof(x) is distinct from 'object' or jsonb_typeof(x->'key') is distinct from 'string' or jsonb_typeof(x->'name') is distinct from 'string' or jsonb_typeof(x->'number') is distinct from 'string' or jsonb_typeof(x->'set') is distinct from 'string' or jsonb_typeof(x->'image') is distinct from 'string' or coalesce(x->>'key','') !~ '^[A-Za-z0-9._~%:!?+/\-]{1,160}$' or char_length(btrim(coalesce(x->>'name',''))) not between 1 and 120 or char_length(btrim(coalesce(x->>'number',''))) not between 1 and 40 or char_length(btrim(coalesce(x->>'set',''))) not between 1 and 120 or (coalesce(x->>'image','')<>'' and (char_length(x->>'image')>300 or x->>'image' !~ '^https://assets[.]tcgdex[.]net/[A-Za-z0-9._~%/!+?\-]+$')) or (x->>'name') ~ '[[:cntrl:]]' or (x->>'number') ~ '[[:cntrl:]]' or (x->>'set') ~ '[[:cntrl:]]' then raise exception 'Invalid checklist entry' using errcode='22023'; end if;
  if (x-array['key','name','number','set','image'])<>'{}'::jsonb then raise exception 'Unexpected checklist fields' using errcode='22023'; end if;
 end loop;
 if exists(select 1 from jsonb_array_elements(t->'catalog') v group by v->>'key' having count(*)>1) then raise exception 'Duplicate catalog entry' using errcode='22023'; end if;
 for x in select value from jsonb_array_elements(t->'cards') loop
  if jsonb_typeof(x) is distinct from 'object' or jsonb_typeof(x->'uid') is distinct from 'string' or jsonb_typeof(x->'key') is distinct from 'string' or jsonb_typeof(x->'variant') is distinct from 'string' or jsonb_typeof(x->'condition') is distinct from 'string' or jsonb_typeof(x->'language') is distinct from 'string' or jsonb_typeof(x->'note') is distinct from 'string' or coalesce(x->>'uid','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or not exists(select 1 from jsonb_array_elements(t->'catalog') v where v->>'key'=x->>'key') or coalesce(x->>'variant','') not in ('Standard','Holo','Reverse holo','First edition','Stamped / promo','Other') or coalesce(x->>'condition','') not in ('Unspecified','Mint','Near mint','Lightly played','Moderately played','Heavily played','Damaged') or coalesce(x->>'language','') not in ('English','Japanese','Korean','Chinese','French','German','Italian','Spanish','Portuguese','Other') or char_length(coalesce(x->>'note',''))>240 or coalesce(x->>'note','') ~ '[[:cntrl:]]' or not (x ? 'page' and x ? 'slot') then raise exception 'Invalid physical card' using errcode='22023'; end if;
  if (x-array['uid','key','variant','condition','language','note','page','slot'])<>'{}'::jsonb then raise exception 'Unexpected card fields' using errcode='22023'; end if;
  if (x->>'page' is null)<>(x->>'slot' is null) then raise exception 'Invalid pocket' using errcode='22023'; end if;
  if x->>'page' is not null then
   if jsonb_typeof(x->'page')<>'number' or jsonb_typeof(x->'slot')<>'number' or x->>'page' !~ '^[0-9]+$' or x->>'slot' !~ '^[0-9]+$' or (x->>'page')::integer not between 1 and dims[3] or (x->>'slot')::integer not between 1 and per then raise exception 'Pocket outside binder' using errcode='22023'; end if;
  end if;
 end loop;
 if exists(select 1 from jsonb_array_elements(t->'cards') v group by v->>'uid' having count(*)>1) then raise exception 'Duplicate physical card ID' using errcode='22023'; end if;
 if not dup and exists(select 1 from jsonb_array_elements(t->'cards') v group by v->>'key' having count(*)>1) then raise exception 'Duplicate tracking is disabled' using errcode='22023'; end if;
 if exists(select 1 from jsonb_array_elements(t->'cards') v where v->>'page' is not null group by (v->>'page')::integer,(v->>'slot')::integer having count(*)>1) then raise exception 'Pocket already occupied' using errcode='23505'; end if;
 if t->>'order'='numbered' and exists(
  select 1 from jsonb_array_elements(t->'cards') c join jsonb_array_elements(t->'catalog') with ordinality e(v,i) on c->>'key'=e.v->>'key'
  where c->>'page' is null or (((c->>'page')::integer-1)*per+(c->>'slot')::integer<=total and ((c->>'page')::integer-1)*per+(c->>'slot')::integer<>e.i)
  or not exists(select 1 from jsonb_array_elements(t->'cards') q where q->>'key'=c->>'key' and ((q->>'page')::integer-1)*per+(q->>'slot')::integer=e.i)
 ) then raise exception 'Use the reserved set pocket first; extra copies go after the checklist' using errcode='22023'; end if;
end $$;
revoke all on function pocketdex_private.validate_tcg(jsonb,integer[],boolean) from public,anon,authenticated;
-- Create atomically with the catalog. No extra authentication account is needed.
create or replace function public.pd_create_tcg_binder(new_id uuid,new_name text,new_layout jsonb,new_tcg jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare dims integer[]; opts jsonb; m pocketdex_private.binders%rowtype;
begin
 perform pocketdex_private.require_member();
 perform id from pocketdex_private.members where id=auth.uid() for update;
 perform pocketdex_private.require_member();
 select * into m from pocketdex_private.binders where id=new_id;
 if found then
  if m.owner_id<>auth.uid() or m.tcg is null then raise exception 'Binder ID already in use' using errcode='42501'; end if;
  return new_id;
 end if;
 dims:=pocketdex_private.parse_layout(new_layout); opts:=pocketdex_private.parse_options(new_layout);
 if opts->>'mode'<>'custom' then raise exception 'TCG layout must use card-level mode'; end if;
 perform pocketdex_private.validate_tcg(new_tcg,dims,(opts->>'duplicates')::boolean);
 if jsonb_array_length(new_tcg->'cards')<>0 or (new_tcg->>'kind'='mixed' and jsonb_array_length(new_tcg->'catalog')<>0) then raise exception 'New TCG binder must be empty'; end if;
 perform public.pd_create_binder(new_id,new_name,new_layout);
 update pocketdex_private.binders set tcg=new_tcg where id=new_id;
 return new_id;
end $$;
-- One RPC supports legacy and TCG operations; membership and ownership are checked
-- for every mutation. Operation UUIDs make offline retry safe. Lock ordering matches v6.
create or replace function public.pd_set_cards_v7(changes jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare actor text; item jsonb; target uuid; m pocketdex_private.binders%rowtype; t jsonb; c jsonb; entry jsonb; uid text; old_card jsonb; dims integer[]; opts jsonb; kind text; op uuid;
begin
 actor:=pocketdex_private.require_member();
 if jsonb_typeof(changes) is distinct from 'array' or jsonb_array_length(changes)>300 then raise exception 'Invalid changes'; end if;
 perform u.id from pocketdex_private.members u where u.id=auth.uid() or u.id in (select b.owner_id from pocketdex_private.binders b where b.id in (select (x.value->>'member_id')::uuid from jsonb_array_elements(changes) x)) order by u.id for update;
 actor:=pocketdex_private.require_member();
 perform b.id from pocketdex_private.binders b where b.id in (select (x.value->>'member_id')::uuid from jsonb_array_elements(changes) x) order by b.id for update;
 for item in select value from jsonb_array_elements(changes) loop
  target:=(item->>'member_id')::uuid; kind:=coalesce(item->>'kind','card');
  if kind not in ('tcg_layout','tcg_card') then perform public.pd_set_cards(jsonb_build_array(item)); continue; end if;
  select b.* into m from pocketdex_private.binders b join pocketdex_private.members u on u.id=b.owner_id where b.id=target and u.active;
  if not found then raise exception 'Binder unavailable' using errcode='42501'; end if;
  if m.owner_id<>auth.uid() and actor<>'master' then raise exception 'Read-only collection' using errcode='42501'; end if;
  if m.tcg is null then raise exception 'Not a TCG binder' using errcode='22023'; end if;
  op:=(item->>'op_id')::uuid; if op is null then raise exception 'Operation ID required'; end if;
  insert into pocketdex_private.applied_operations(actor,op_id) values(auth.uid(),op) on conflict do nothing; if not found then continue; end if;
  t:=m.tcg; dims:=array[m.binder_rows,m.binder_columns,m.binder_pages];
  if kind='tcg_layout' then
   dims:=pocketdex_private.parse_layout(item->'binder'); opts:=pocketdex_private.parse_options(item->'binder');
   if opts->>'mode'<>'custom' then raise exception 'TCG binder cannot change collection type'; end if;
   if (dims[1]<>m.binder_rows or dims[2]<>m.binder_columns) and exists(select 1 from jsonb_array_elements(t->'cards') v where v->>'page' is not null) then raise exception 'Remove or unplace cards before changing rows or columns'; end if;
   perform pocketdex_private.validate_tcg(t,dims,(opts->>'duplicates')::boolean);
   update pocketdex_private.binders set binder_rows=dims[1],binder_columns=dims[2],binder_pages=dims[3],binder_duplicates=(opts->>'duplicates')::boolean,binder_warn=(opts->>'warn')::boolean where id=target;
   continue;
  end if;
  uid:=item->>'uid'; if uid is null or uid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or jsonb_typeof(item->'owned') is distinct from 'boolean' then raise exception 'Invalid card change'; end if;
  select v into old_card from jsonb_array_elements(t->'cards') v where v->>'uid'=uid;
  t:=jsonb_set(t,'{cards}',coalesce((select jsonb_agg(v) from jsonb_array_elements(t->'cards') v where v->>'uid'<>uid),'[]'::jsonb));
  if (item->>'owned')::boolean then
   c:=(item->'card')||jsonb_build_object('uid',uid);
   if old_card is not null and old_card->>'key' is distinct from c->>'key' then raise exception 'Cannot change card identity'; end if;
   if not exists(select 1 from jsonb_array_elements(t->'catalog') v where v->>'key'=c->>'key') then
    entry:=item->'item'; if t->>'kind'<>'mixed' or entry->>'key' is distinct from c->>'key' then raise exception 'Card is not in this set'; end if;
    t:=jsonb_set(t,'{catalog}',(t->'catalog')||jsonb_build_array(entry));
   end if;
   t:=jsonb_set(t,'{cards}',(t->'cards')||jsonb_build_array(c));
  end if;
  if t->>'kind'='mixed' then t:=jsonb_set(t,'{catalog}',coalesce((select jsonb_agg(v) from jsonb_array_elements(t->'catalog') v where exists(select 1 from jsonb_array_elements(t->'cards') q where q->>'key'=v->>'key')),'[]'::jsonb)); end if;
  perform pocketdex_private.validate_tcg(t,dims,m.binder_duplicates);
  update pocketdex_private.binders set tcg=t where id=target;
 end loop;
end $$;
revoke all on function public.pd_snapshot_v7(),public.pd_create_tcg_binder(uuid,text,jsonb,jsonb),public.pd_set_cards_v7(jsonb) from public,anon,authenticated;
grant execute on function public.pd_snapshot_v7(),public.pd_create_tcg_binder(uuid,text,jsonb,jsonb),public.pd_set_cards_v7(jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
