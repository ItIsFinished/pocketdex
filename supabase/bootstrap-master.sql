-- Replace the placeholder with the UUID of your EXISTING Auth user; change Dad if desired.
-- Run only in SQL Editor, never put a password into this file.
insert into pocketdex_private.members(id,name,role)
values ('REPLACE_WITH_MASTER_USER_UUID'::uuid,'Dad','master');
