-- Armado CH — carnes plan, phase 1: area + client_ts
-- Drafted 2026-11-12 from the live schema (columns, policies, grants, view read; no rows).
-- NOT RUN YET. Jose reviews, then it runs once on prod (project uuqqtksxlgkztenojufm).
--
-- Safe to run before the app deploy: every change is add-only with a default, so the app version on
-- phones today keeps inserting exactly as before and its rows land as area = 'abarrotes'.
-- Nothing is renamed, dropped or rewritten. Adding a column with a constant default is instant in PG ≥ 11
-- (no table rewrite), so picks (~30k rows) isn't locked for long.

begin;

-- 1. picks: which area a scan belongs to, and when it was confirmed on the phone.
--    area      — old rows (and any insert that leaves it out) are abarrotes.
--    client_ts — serverNow() at confirm. ts stays the arrival time (default now()), which the semáforo
--                polls on; recovery orders by coalesce(client_ts, ts). Null on every row before this.
alter table public.picks
  add column if not exists area text not null default 'abarrotes',
  add column if not exists client_ts timestamptz;

-- 2. partial_events: same area split for the event log (its ts is already sent by the phone).
alter table public.partial_events
  add column if not exists area text not null default 'abarrotes';

-- No check constraint on area, on purpose: a pick rejected by a constraint is a 4xx, and recordPick drops
-- a hard-error pick after logging it. picks is the one copy nothing deletes (handoff §8.6), so a typo must
-- never cost a row. The app writes area only from one constant.

-- 3. picks_por_pedido (Respaldos → "Avance perdido"): split by area, and use the confirm time when known.
--    create or replace keeps the grants and security_invoker; the new column goes last, as Postgres requires.
create or replace view public.picks_por_pedido with (security_invoker = true) as
  select hub,
         order_date,
         ronda,
         count(*)                                                   as picks,
         count(distinct sku_key)                                    as skus,
         array_agg(distinct armador) filter (where armador is not null) as armadores,
         min(coalesce(client_ts, ts))                               as primero,
         max(coalesce(client_ts, ts))                               as ultimo,
         area
    from public.picks
   group by hub, order_date, ronda, area;

-- 4. Grants: both tables and the view predate the 2026-10-30 change and anon already has INSERT + SELECT
--    (RLS policies: insert with check (true), select using (true)). New columns are covered by the existing
--    table grants and policies, so nothing to grant. Listed here so the next reader doesn't have to check.

commit;

-- ── Verify (run right after) ─────────────────────────────────────────────────────────────
-- select column_name, data_type, column_default, is_nullable from information_schema.columns
--  where table_schema='public' and table_name in ('picks','partial_events') and column_name in ('area','client_ts');
-- select area, count(*) from public.picks group by 1;                  -- expect only 'abarrotes'
-- select reloptions from pg_class where relname='picks_por_pedido';     -- expect {security_invoker=true}

-- ── Rollback (only if nothing has written carnes rows yet) ───────────────────────────────
-- begin;
-- drop view public.picks_por_pedido;
-- create view public.picks_por_pedido with (security_invoker = true) as
--   select hub, order_date, ronda, count(*) as picks, count(distinct sku_key) as skus,
--          array_agg(distinct armador) filter (where armador is not null) as armadores,
--          min(ts) as primero, max(ts) as ultimo
--     from public.picks group by hub, order_date, ronda;
-- grant select on public.picks_por_pedido to anon, authenticated;
-- alter table public.picks drop column client_ts, drop column area;
-- alter table public.partial_events drop column area;
-- commit;
