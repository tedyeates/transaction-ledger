-- ============================================================================
-- Move the transaction ledger from public into a dedicated ledger schema
--
-- The ledger now lives beside the welding app's `welding` schema in the same
-- project instead of occupying `public`. The source objects were created in
-- `public`, so this migration moves them by OID rather than recreating them.
-- Moving by OID preserves indexes, constraints, triggers, policies, grants,
-- and function dependencies.
--
-- Supabase's public.rls_auto_enable helper stays in public; it is platform
-- tooling, not ledger data.
-- ============================================================================

begin;

create schema if not exists ledger;

grant usage on schema ledger to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Tables
--
-- Associated indexes, constraints, triggers, policies, and owned sequences
-- move with the table.
-- ---------------------------------------------------------------------------

alter table public.transactions set schema ledger;
alter table public.user_roles set schema ledger;

-- The sequence is owned by transactions.id and normally follows the table.
-- Move it explicitly if this Postgres version left it behind.
do $$
begin
    if exists (
        select 1
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public'
          and c.relname = 'transactions_id_seq'
    ) then
        execute 'alter sequence public.transactions_id_seq set schema ledger';
    end if;
end $$;

-- ---------------------------------------------------------------------------
-- Functions
--
-- Move every ledger function. rls_auto_enable is intentionally excluded.
-- ---------------------------------------------------------------------------

do $$
declare
    r record;
begin
    for r in
        select p.oid::regprocedure as sig
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.prokind = 'f'
          and p.proname in (
              'get_latest_balance',
              'get_transaction_stats',
              'get_transaction_stats_v2',
              'get_transactions',
              'get_transactions_v2',
              'import_transactions',
              'update_memo',
              'update_remark',
              'toggle_highlight',
              'delete_transaction',
              'update_updated_at',
              'parse_legacy_effective_date',
              'derive_transaction_normalised_fields'
          )
    loop
        execute format('alter function %s set schema ledger', r.sig);
    end loop;
end $$;

-- SECURITY DEFINER functions must not resolve unqualified names from the
-- caller's search_path. Pin them to the new schema.
do $$
declare
    r record;
begin
    for r in
        select p.oid::regprocedure as sig
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'ledger'
          and p.prokind = 'f'
          and p.prosecdef
    loop
        execute format(
            'alter function %s set search_path = ledger, public, pg_temp',
            r.sig
        );
    end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Default privileges for future ledger functions
--
-- Existing object ACLs moved with their objects. These defaults keep new
-- functions closed to anon/PUBLIC and available to authenticated/service_role.
-- ---------------------------------------------------------------------------

alter default privileges in schema ledger
    revoke execute on functions from public;
alter default privileges in schema ledger
    revoke execute on functions from anon;
alter default privileges in schema ledger
    grant execute on functions to authenticated, service_role;

commit;
