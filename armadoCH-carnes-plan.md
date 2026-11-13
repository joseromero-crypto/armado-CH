# Armado CH — Carnes + armado sin señal (plan)

> Status: **Phase 0 built 2026-11-12 (not pushed)** — `normUnit`/`qtyTol`; abarrotes R1 + R2 reports byte-identical to `203a26e`
> on the 19/10 fixture; carnes congelados: only the 4 `kg`/`PZ` rows changed. **Phases 0–6 built 2026-11-12, committed 2026-11-13, push pending**, see §4. Written 2026-11-11 from `index.html` at `203a26e` and handoff §1–13, updated the
> same day with Jose's answers and two real carnes orders (CH → MH Contry, in `fixtures/carnes_{a,b}_fixture.csv`).

## 0. Answers and what the sample files show

| # | Question | Answer |
|---|---|---|
| 1 | Same CSV as abarrotes? | **Yes, exactly the same 30 columns.** Mon/Wed/Fri = frozen (`Temp -18`), Tue/Thu = frescos (`Temp 1`). Abarrotes is `Temp Ambiente`/`24` |
| 2 | Scale labels (`2…` barcodes)? | No. 0 of 171 barcodes in the samples start with `2` or look like a placeholder. Nothing to build |
| 3 | Kg tolerance | **Proposed: Completo within ±10 % of the request, never tighter than ±0.10 kg** (§2.3). Jose to confirm |
| 4 | Retool, complemento, cierre | Same as abarrotes. Carnes gets R2 and cierre too |
| 5 | Phones per order | Usually 1, maybe 2. Jose confirms 2026-11-12. Plan builds the merge (§3.4) because 2 is possible |
| 6 | Semáforo | Keep it, same rules |

What the two files contain (activos = requested with `Inventario hub saliente > 0`, what assemblers see):

| | Frescos (Tue) | Congelados (Wed) |
|---|---|---|
| Rows / activos | 380 / 109 | 245 / 140 |
| Kg rows (activos) | 0 | 28 |
| No barcode (activos) | 27 (cold-pressed juices, smoothies, shots) | 51 (22 Kg meat, 29 Pz: Kowi pork, etc.) |
| Barcodes found in Masterview | 78 of 82 | 89 of 89 |
| `Posición armado` filled | 98 of 109 | 134 of 140 |

- The area isn't only meat: dairy, juices, bread, frozen. It's everything from the cold rooms. The UI says
  **Carnes** because that's what staff call it.
- **Masterview doesn't have the missing barcodes.** Of the 78 activos without one, only the 6 Calii Fresh cut
  fruits (each in both files) have a barcode in Masterview under the same name. The others have none anywhere, so
  they stay as `Sin código en sistema` (no scan, as today). The 6 fruits are better fixed in Retool than guessed by
  name in the app. 66 of the 78 do have a photo by name.
- Masterview has no units, but the order has `Kg/Pz` on every row, so the app doesn't need Masterview for units.
- **Bug found, also affects abarrotes in principle:** the congelados file has `Kg` (25), **`kg` (3)** and **`PZ` (1)**.
  The code compares `unit==='Kg'` in 23 places, so a `kg` row is treated as pieces: `Math.ceil` on the request, a
  whole-number stepper and ±0.5 tolerance. Fix: one `itemUnit()` that normalizes case, used everywhere. Today's
  abarrotes orders are all `Pz` (451/451 in the 19/10 fixture), so their reports don't change.

## 1. What changes, in one paragraph

A second **area** (`abarrotes` | `carnes`) runs through the whole app. Same screens, same flow, same safety rules.
Abarrotes keeps every path, key, filename and column it has today (rule 5): an empty area means abarrotes. Carnes
gets its own folders, its own upload button per hub, and its own statuses. Assemblers pick the area once on the
setup screen. Carnes adds a **"Preparar sin señal"** step at the cold-room door, after which a whole assembly works
with no connection and syncs when the signal comes back.

## 2. Carnes

### 2.1 Area in storage and state
- `S.area` = `'abarrotes'|'carnes'`, remembered per device in `calii_area`.
- One helper replaces direct `HUB_SLUG[hub]` uses in paths: `areaSlug(hub, area)` → `mh-contry` (abarrotes,
  unchanged) or `mh-contry-carnes`. Every `orders/`, `partials/`, `reports/`, `pedido_completo/`, `metrics/`,
  `respaldos/`, `verificaciones/` path then splits by area with no other change to the listing code.
- `inventario_dia/{date}.json` → carnes writes `inventario_dia/carnes/{date}.json` (separate baseline).
  `inventario_cierre/` likewise gets `carnes/` (cierre is per area).
- localStorage keys that hold an order or partial get the area too (`calii_partial_MH_Contry__carnes__{date}`,
  `calii_order_cache_mh-contry-carnes`). Abarrotes keys stay as they are.
- `picks` and `partial_events`: **add `area text not null default 'abarrotes'`**, and `client_ts timestamptz` on
  `picks` (§3.3). Add only, nothing renamed. Old rows read as abarrotes. Recovery, semáforo and faltantes filter on
  `area`. Existing tables, so no new grants, but check the anon insert policy accepts the new columns. SQL is shown
  to Jose before it runs on prod.
- Report: **same columns and filename as round 1**, only the folder differs (`reports/mh-contry-carnes/…`).
  **Changed in phase 1:** the `Hub` column reads `MH Contry · Carnes`, because the area rides on the hub name (below).
- **Built (phase 1) — the area rides on the hub name instead of an `areaSlug(hub, area)` parameter.** 67 call sites use
  `HUB_SLUG[hub]`; making `'MH Contry · Carnes'` a hub of its own (slug `mh-contry-carnes`) split every path, key and
  `hub=eq.` query without touching them, so only the cross-hub queries needed an `area` filter.

### 2.2 Screens
- **Setup (assembler):** a two-option control `Abarrotes · Carnes` above the hub grid. Changing it resets the hub.
  The status strip names the area: `Carnes — Cargado el … — N productos`.
- **List header:** a small `Carnes` tag next to the hub, so a phone left on the wrong area is obvious.
- **Coordinator (built differently, phase 2):** one `Abarrotes · Carnes` switch under the menu for **every** page, instead of
  two rows per Pedidos card. One control instead of six; carnes orders are uploaded at another time of day than abarrotes,
  so the coordinator works one area at a time. Carnes cards read `MH Contry · Carnes` with `Subir CSV carnes`; upload stop,
  🗑, 🛟, Cerrar and Respaldos work unchanged because the area is in the hub name. The morning banner counts the shown area.
  Trade-off: an unfinished carnes order isn't visible from the abarrotes view (possible follow-up: a count on the Carnes tab).
- **Wrong-button guard on upload, using `Temp`:** most activos at `Ambiente`/≥15 → abarrotes; at ≤ 4 → carnes. A
  mismatch shows a modal ("Este archivo parece de abarrotes — lo subiste con el botón de carnes") with
  `Subir de todos modos` / `Cancelar`. Nothing is written until answered. No `Temp` data → no warning.

### 2.3 Barcodes and Kg
- A blank `Código de barras` keeps today's flow: `Sin código en sistema`, no scan needed. The photo is the main check
  for those rows, so carnes photos get pre-cached (§3.2). No barcode filling from Masterview (see §0).
- `itemUnit()` normalizes `kg`/`KG` → `Kg` and `pz`/`PZ` → `Pz`, and all 23 `==='Kg'` comparisons go through it.
- **Kg tolerance (proposed):** Completo when `|armado − solicitado| ≤ max(10 % × solicitado, 0.10 kg)`, as
  `KG_TOL_PCT = 0.10`, `KG_TOL_MIN = 0.10`. Above → Sobrante, below → Parcial, as today.
  - Why: meat comes in fixed packs (350 g, 500 g, 700 g), so an exact kg is rarely possible. ±0.05 kg would make nearly
    every kg row Sobrante or Parcial and bury the real ones under "Revisar".
  - In the congelados file, the 17 kg rows that shipped were −3 % to +931 % off the request. With this rule 6 are
    Completo (−3, −3, +9, +9, +9 %, and −0.04 kg). The other 11 are +14 % and up, real overshoots worth reviewing.
  - MH Recibo already uses `max(5 %, 0.10 kg)` for reception (`kgTol`), so the floor matches.
  - Applies to Kg in **both areas** (abarrotes has no Kg rows today). Pz stays exact (±0.5 on a rounded-up request).
- No new input fields (rule 1).

## 3. Armado sin señal

### 3.1 What already works offline (from the code)
- Shell from the service worker; Masterview from Cache Storage; last loaded order from `calii_order_cache_*`.
- Every confirm saves the partial locally; the remote save retries (D5) and the sync chip shows it.
- Picks and Terminar armado go to the outbox; the partial stays until the queued report lands (§8.5).

### 3.2 What breaks today in a cold room, and the fix
| Today | Fix |
|---|---|
| Hub tapped with no signal → partial check returns `error` → **Iniciar armado blocked** | **Preparar sin señal** (below). A check done online during preparation counts; offline the card says `Preparado a las HH:MM` and allows start/continue |
| `Continuar` re-checks the server; offline it continues with a toast | Keep. Use the prepared copy; toast says when it was prepared |
| Product photos are S3 URLs the SW never caches → no photos offline | Preparation fetches the order's photos into Cache Storage `calii-img-carnes`; `getImgUrl` falls back to it |
| `assemblers.json` not cached → empty name list offline | Cache the last list in localStorage |
| Clock skew lives in memory only → a phone restarted in the cold room stamps its own clock (the UTC+8 phones) | Persist `_skewMs` + when it was measured; use it until the next sync |
| Queued picks get `ts = now()` when they land, so recovery orders them by arrival, not by confirm | `client_ts` (§3.3) |
| The sync chip after 2 min reads as a warning | For carnes it's expected: calm chip `Sin señal · 12 guardados en este teléfono`; the alarm only after 2 h |

**Preparar sin señal** (carnes setup, before the door): with signal, pick area + hub + name → the app loads the order,
runs the partial check, caches photos, assemblers and skew, and shows `✓ Listo para armar sin señal`. Nothing to type.
If the phone wasn't prepared and there's no signal, the cached order still loads, and start stays behind the existing
`Empezar de cero de todos modos` path.

### 3.3 Picks written late
- Each pick carries `client_ts = serverNow()` at confirm.
- Recovery (`rebuildPartialFromPicks`) orders by `coalesce(client_ts, ts)`.
- The semáforo keeps polling by `ts` (arrival), so late picks still reach other phones, counted on the `fecha` they
  were confirmed.

### 3.4 Two phones, no signal, same order
Today the newest `savedAt` wins with no per-item merge (§12 11g). Offline that **loses work**: phone A does items 1–20,
phone B 21–40, B syncs last, A's 20 drop out of the partial (they survive only in `picks`). Fix: when the remote and
local partials have both diverged, merge **per item** (resolved beats pending; both resolved → later `confirmedAt`
wins), save the merge as a new version, log `partial_events` `merged`. Touches §8.2 load logic, so it gets its own
tests. If Jose confirms "always one phone", this drops to a warning.

### 3.5 Safety invariant with no signal
Rule 4 holds on the phone alone: the local partial is written on every confirm, and nothing local is deleted until a
report actually lands. The remaining risk is the phone itself (lost, battery, browser data cleared) before it syncs.
The chip says how many products live only on this phone, and `Guardar y salir` keeps the "no borres datos ni cambies
de teléfono" warning.

## 4. Build phases (each ends with a few localhost checks, writes stubbed)
0. **Unit fix** (`itemUnit` everywhere) + Kg tolerance. Check: congelados fixture → `kg` rows show 2 decimals; an
   abarrotes R1 report byte-identical to the 19/10 fixture.
1. **Area plumbing**: `S.area`, `areaSlug`, area-aware keys, SQL for `area`/`client_ts` (asked before running).
   - **SQL applied to prod 2026-11-12** (migration `carnes_area`; verified: 33,866 picks + 32,257 events read `abarrotes`, view keeps
     `security_invoker` and grants, anon REST reads 200). File: `sql/2026-11-12_carnes_area.sql` (add-only, defaults to abarrotes, safe before the deploy; no check
     constraint so a bad value can never drop a pick). Live schema read 2026-11-12: anon INSERT/SELECT policies are
     `true`, so the new columns need no grants; `picks_por_pedido` is `security_invoker`.
   - App reads that must add `area=eq.{area}` once the column exists, or carnes and abarrotes mix:
     semáforo `loadPicks` / `pollPicks` · desmentido + faltantes (`loadInvToday`, faltantes CSV) · 🛟 existence check
     (`orderStatus`) · `rebuildPartialFromPicks` (also `order=client_ts.asc.nullslast,ts.asc`) · `picks_por_pedido` in
     Respaldos · both `partial_events` lists · **Errores de recepción** (`loadErroresRecepcion`) is abarrotes-only
     (`rec_events area=abarrotes`), so its picks queries filter `area=eq.abarrotes` until carnes receptions exist.
   - App writes: `recordPick` sends `area` + `client_ts`; `recordPartialEvent` sends `area`.
2. **Coordinator** — built 2026-11-12 as the area switch (§2.2). Tested on localhost against an in-memory bucket (every
   Supabase call stubbed): carnes view lists only `-carnes` folders on every page, `area=eq.carnes`, `inventario_dia/carnes/`,
   `inventario_cierre/carnes/`; abarrotes view = old paths. Abarrotes file on a carnes card (and the reverse) → warning,
   nothing written; carnes file on a carnes card → `orders/`, `pedido_completo/` under `mh-contry-carnes`, `inventario_dia/carnes/`.
   `csvTempArea`: abarrotes 19/10 → abarrotes, frescos and congelados samples → carnes.
   - **Tested 2026-11-12 (localhost, every read/write stubbed):** a carnes run touches only `…/mh-contry-carnes/` (order,
     partials, report, metrics, respaldo), `inventario_dia/carnes/`, `area=eq.carnes` on the semáforo; picks/events carry
     `area:'carnes'`, `client_ts`. The same run on abarrotes uses the old paths and `area=eq.abarrotes`. Abarrotes R1/R2
     report hashes = phase 0. Recovery with a late-arriving pick takes the later *confirm* (client_ts), not the later arrival.
3. **Assembler** — built 2026-11-12: `Área: Abarrotes · Carnes` above the hubs (remembered per phone), `Carnes · ` on the status
   line, a `Carnes` tag in the list header separate from the hub name. Tested at 375 px with real taps: default Abarrotes;
   Carnes → hub, status and start cleared; San Nicolás → `MH San Nicolás · Carnes`, `Carnes · Cargado el … — 140 productos`;
   header `MH San Nico…` + `Carnes` tag (the name truncates, the tag doesn't); reload keeps Carnes; abarrotes Contry → no tag.
4. **Offline** — built 2026-11-12. Two changes from §3.2: **preparation is automatic** (opening the hub with signal prepares
   it; the setup line confirms `Listo para armar sin señal · fotos N de M`), and **photos use the HTTP cache, not Cache
   Storage** (the S3 host has no CORS; opaque responses would count MB each and risk evicting the partials — handoff §9.11).
   Tested on localhost (every Supabase call stubbed; "offline" = every call throws a network error): online open → prepared,
   139/139 photos; offline re-open → cached order, `Sin señal · preparado a las …`, Iniciar enabled, names from this phone;
   3 confirms → local partial + 6 queued rows, 0 writes; calm chip, ink after 2 h; Terminar → `Sin conexión — el reporte se
   enviará solo`, partial kept; reconnect → report, metrics, respaldo under `mh-contry-carnes`, 3 picks `area:carnes` with
   `client_ts` before arrival, local partial cleared after the report. Unprepared / 13 h-old preparation → still blocked with
   the reason; abarrotes never gets the pass. **Not tested:** photos with a real network cut (the pane can't go offline).
5. **Merge** — built 2026-11-12 by reusing the Pasillos merge: `mergesCopies(hub)` = Zapopan/Condesa or any carnes hub, on the
   five merge gates; the aisle picker stays Zapopan/Condesa only. Tested (localhost, in-memory bucket, offline = network errors):
   phone A prepared, then offline did items 0–4; phone B (crafted copy, other device) did 5–9 and re-counted item 2 later, and
   synced first. Newest-copy-wins would have kept B's 6 and dropped A's 4. After A reconnects: 10/10 (item 5 was open on A's
   screen, so it came in on the next sync — Pasillos rule), item 2 = B's later count; a fresh phone's resume card shows 10;
   Terminar → one `…_Ana_Beto.csv` report, per-row armador, every device's copy cleared after one respaldo. Abarrotes Contry:
   no merge timer, no extra reads; Zapopan/Condesa keep the picker; carnes Contry has no picker.
6. **Manual, cache, full pass** — done 2026-11-12. Manual: área on setup, *Carnes: armar dentro del cuarto frío* (§3), Kg ±10 %
   rule, the coordinator's area switch + wrong-file warning (§5), carnes in §9, four troubleshooting rows; renders with the
   app's icons (no raw emoji). `CACHE_NAME` → `calii-armado-v2-4-carnes` (active in the pane; `calii-masterview` kept).
   Full pass at 375 px, in-memory bucket: abarrotes R1/R2 report hashes = `203a26e`; coordinator uploads abarrotes + carnes
   Contry (separate `orders/`, `inventario_dia/`); carnes assembler → `Carnes · Cargado…`, `Listo para armar sin señal · fotos
   139 de 139`, 3 Kg at +5 % = Completo, 2 Pz, 1 faltante (two taps) → 16-column report under `mh-contry-carnes`, 6 picks
   `area:carnes` + `client_ts`; coordinator carnes card `Armado con pendientes 6/140`, abarrotes card still `Pendiente`.
   **Still open:** (a) photos with a real network cut — try one phone in airplane mode inside the cold room; (b) the deploy
   (`index.html`, `sw.js`, manual, handoff, plan, `sql/` — together with the uncommitted Pasillos work in the same files).
