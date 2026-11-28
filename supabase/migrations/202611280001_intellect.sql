begin;

create sequence if not exists public.intellect_revision as bigint;

create table if not exists public.intellect_records (
    owner uuid not null references auth.users(id) on delete cascade,
    record_key text not null check (length(record_key) between 1 and 250),
    revision bigint not null,
    record jsonb not null,
    primary key (owner, record_key)
);

create unique index if not exists intellect_owner_revision on public.intellect_records(owner, revision);
alter table public.intellect_records enable row level security;
revoke all on public.intellect_records from public, anon, authenticated;
revoke all on sequence public.intellect_revision from public, anon, authenticated;
grant select on public.intellect_records to authenticated;

drop policy if exists intellect_read_own on public.intellect_records;
create policy intellect_read_own on public.intellect_records
    for select to authenticated using ((select auth.uid()) = owner);

create or replace function public.intellect_push(changes jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    account uuid := auth.uid();
    entry jsonb;
    entry_key text;
    entry_version bigint;
    entry_writer text;
    entry_deleted boolean;
    previous jsonb;
begin
    if account is null then
        raise exception 'Authentication required' using errcode = '42501';
    end if;
    if jsonb_typeof(changes) is distinct from 'array' or jsonb_array_length(changes) > 8 then
        raise exception 'Invalid batch' using errcode = '22023';
    end if;
    -- Keep revision order identical to commit order for each account.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(account::text, 731301));
    for entry in select value from pg_catalog.jsonb_array_elements(changes)
    loop
        entry_key := entry->>'key';
        entry_version := (entry->>'version')::bigint;
        entry_writer := entry->>'writer';
        entry_deleted := (entry->>'deleted')::boolean;
        if entry_key is null or length(entry_key) > 250 or
           entry_key !~ '^(article:|state:article:|position:article:|note:|interval:|settings$)' or
           entry_version is null or entry_version < 1 or entry_version >= 9007199254740991 or
           entry_writer is null or entry_writer !~ '^[0-9a-f-]{36}$' or entry_deleted is null or
           (not entry_deleted and jsonb_typeof(entry->'payload') is distinct from 'object') or
           (entry_deleted and entry->'payload' is not null) or pg_catalog.octet_length(entry::text) > 1500000 then
            raise exception 'Invalid record' using errcode = '22023';
        end if;

        select r.record into previous
        from public.intellect_records as r where r.owner = account and r.record_key = entry_key;
        if previous is null or
           (entry_deleted, entry_version, entry_writer collate "C") >
           ((previous->>'deleted')::boolean, (previous->>'version')::bigint, (previous->>'writer') collate "C")
        then
            insert into public.intellect_records (owner, record_key, revision, record)
            values (account, entry_key, pg_catalog.nextval('public.intellect_revision'), entry)
            on conflict (owner, record_key) do update
                set revision = excluded.revision, record = excluded.record;
        end if;
    end loop;
end;
$$;

revoke all on function public.intellect_push(jsonb) from public, anon, authenticated;
grant execute on function public.intellect_push(jsonb) to authenticated;

commit;
