# Calii Armado CH — Handoff

> **Source of truth: the code.** This file was rewritten on 2026-10-20 by reading all of `index.html`
> (4,407 lines) at commit `ea20426`. It describes what the app **does today**, not what any plan said
> it would do. Where the code and an older plan disagree, the code wins and this file follows the code.
>
> The plan files (`armadoCH-v2-plan.md`, `-v2.1-plan.md`, `-v2.2-partials-plan.md`) are now **history**:
> they explain *why* things were built. They are all shipped. Read them only for the reasoning
> behind a decision; never use them to learn current behaviour.
>
> **Rule:** a change that ships without updating this file did not happen. Update the relevant section
> in the same commit.

Contents: [1 What it is](#1-what-it-is) · [2 Repo & workflow](#2-repo-deploy-workflow) ·
[3 Supabase](#3-supabase) · [4 Storage map](#4-storage-map) · [5 localStorage](#5-localstorage-keys) ·
[6 Data model](#6-data-model) · [7 Screens](#7-screens--flows) · [8 Lifecycles](#8-lifecycles--when-things-exist-and-what-deletes-them) ·
[9 Subsystems](#9-subsystems) · [10 Report CSV](#10-report-csv) · [11 Ground rules](#11-ground-rules--settled-decisions) ·
[12 Known issues](#12-known-issues--unverified) · [13 Backlog](#13-backlog)

---

## 1. What it is

Mobile web app for assembling **inter-hub orders** at Calii (grocery delivery, Monterrey). All seven
hubs (MH Contry, Cumbres, Guadalupe, San Nicolás, Avícola, Condesa, Zapopan) are picked from one
CH (CH Guadalupe — `HUB_CH` maps every hub to `'CH-GDLP'`).

| Role | Does |
|---|---|
| **Coordinador** (PIN) | Uploads each hub's order CSV, manages the assembler list, downloads reports, runs the registration copilot, metrics, inventory conflicts, closing-inventory cross-check, round-2 complementos, 🛟 recovery |
| **Armador** (no PIN) | Picks hub + name, assembles item by item (scan barcode, type quantity), saves & exits or finishes |
| **Inventory owner** | Receives the daily faltantes CSV |

Registration into **Retool is manual typing** by people. There is no Retool connection, no write access,
and that is a deliberate boundary (see §11). The app only makes the typing faster (§9.9).

The user-facing manual is `manual/manual-armado-ch.md` (Spanish, for staff). This file is for whoever
works on the code.

---

## 2. Repo, deploy, workflow

```
armado-CH/
├── index.html                  # the entire app — HTML + CSS + JS, one file, no build step
├── sw.js                       # service worker, network-first shell cache (CACHE_NAME 'calii-armado-v2-4-carnes')
├── netlify.toml                # cache headers + X-Frame-Options/nosniff
├── imagedb.json                # bundled copy of masterview/latest.json (~2.0 MB) — the FALLBACK, not the source (§9.10)
├── manual/manual-armado-ch.md  # staff manual; fetched at runtime by the in-app 📖 screen
├── manual/manual-armado-ch.pdf # stale snapshot of the .md — the in-app ⬇ PDF button supersedes it
├── armadoCHhandoff.md          # this file
├── CLAUDE.md                   # short working rules for Claude Code sessions
├── armadoCH-v2*.md             # historical plans (shipped)
├── armadoCH-carnes-plan.md     # carnes area + offline (phases 0–6 built 2026-11-12) — reasoning and test log
├── sql/                        # SQL run by hand on prod (2026-11-12_carnes_area.sql = picks/partial_events area + client_ts)
└── Claude outputs/             # untracked scratch (contains the separate sorting-hub plan)
```

- **Hosting:** Netlify, auto-deploys `main` of GitHub `joseromero-crypto/armado-CH` (public repo).
- **Local dev:** `python3 -m http.server 8080` → `http://localhost:8080`. `imagedb.json` and the manual
  don't load over `file://`.
- **Local testing hits production.** The anon key and URL in `index.html` are prod. Any upload, pick or
  partial written from localhost lands in the live bucket/tables. Stub `sbUpload`/`pgInsert`/`sbDelete`
  in the browser before exercising write flows.
- **Deploy:** `find .git -name "*.lock" -delete 2>/dev/null; git add . && git commit -m "…" && git push`
- **Before every deploy:** bump `CACHE_NAME` in `sw.js` when `index.html` changed; run one full
  assembly end to end if `confirmItem` / `generateCSV` / status maps changed; update this file.
- **Never commit business data.** `.gitignore` covers `fixtures/`, `*_fixture.csv`, `inventario_*.csv`,
  `registro_de_inventario*.csv`, `pedido_completo*.csv`. Real exports go in `fixtures/`.

---

## 3. Supabase

```js
SB_URL = 'https://uuqqtksxlgkztenojufm.supabase.co'
SB_KEY = <anon public JWT, in index.html>
BUCKET = 'solcitudesarmado'   // intentional typo — matches the real bucket
```

Raw `fetch` calls, no supabase-js. Helpers (all near the top of the script):

| Helper | Does | Notes |
|---|---|---|
| `sbUpload(path, body, type)` | `POST /storage/v1/object/{bucket}/{path}` with `x-upsert:true` | Throws `Error("NNN: body")` on non-2xx |
| `sbFetch(path)` | `GET …/object/public/{bucket}/{path}` → text | Throws `Error("NNN")` |
| `sbList(prefix)` | `POST …/object/list/{bucket}`, limit 500, name desc | |
| `sbDelete(path)` | `DELETE …/object/{bucket}/{path}` (single-object endpoint) | The batch prefixes endpoint does not work for exact paths |
| `pgInsert(table,row)` / `pgSelect(table,query)` | PostgREST `/rest/v1/{table}` | **Max rows = 1000** per response |
| `sbReq(url,opts)` | every helper above/below goes through it: **max 8 requests in flight**, and a **429** waits (Retry-After or 0.5/1/2/4 s) and retries up to 4 times | v2.3 — unthrottled bursts got rate-limited and hubs rendered empty |
| `pgSelectAll(table,query)` | pages `pgSelect` (`limit`/`offset`, adds `order=id.asc` if none) | Use for anything day-wide (v2.3) |
| `sbReplace(path,body,type,{backup})` | upsert; on a 4xx delete-then-insert. `backup` keeps a respaldo of the old file first | For paths that may already exist (v2.3) |
| `latestOrderFile(files)` | `{date, base, r2, chosen}` — THE rule for a hub's current order | Every caller uses it (v2.3) |

**Storage policies (anon):** INSERT + SELECT + DELETE. **No UPDATE.** Overwriting an existing object with
upsert is treated as UPDATE and fails, so files rewritten in place use **delete-then-insert**
(`assemblers.json`, `inventario_dia`, `imagedb/*`). Partials avoid the problem by never overwriting (§8.2).
⚠ Several writers still rely on plain upsert over a possibly-existing path — see §12.

**Tables** (both exist and receive rows — verified 2026-10-20):

`picks` — one row per confirm or faltante (`recordPick`). Anon INSERT + SELECT.
```sql
id bigserial pk, fecha date, hub text, ronda int default 1, sku_key text, producto text, unidad text,
cantidad numeric, senal text /* null|'no_encontrado'|'fecha_corta' */, luz text, seg_busqueda int,
armador text, order_date date /* bare date — v2.3 sends bareOrderDate(); `ronda` separates R1/R2 */, ts timestamptz default now(),
area text not null default 'abarrotes' /* 2026-11-12, carnes plan */, client_ts timestamptz /* confirm time on the phone; null before 2026-11-12 */
```
**2026-11-12 (`sql/2026-11-12_carnes_area.sql`, applied as migration `carnes_area`):** `picks.area`, `picks.client_ts`,
`partial_events.area` added (add-only; every existing row is `abarrotes`). `picks_por_pedido` now groups by `area` too (new
last column) and its `primero`/`ultimo` use `coalesce(client_ts, ts)`. No check constraint on `area` on purpose: a
rejected pick is dropped by `recordPick`.
**The app (carnes phase 1):** `recordPick` sends `area` + `client_ts` (= `serverNow()` at confirm), `recordPartialEvent` sends
`area`, both from `hubArea(hub)`. Queries by `hub` are already split by area (the hub name carries it, §4). Only the
**cross-hub** reads filter on `area`: the semáforo (`loadPicks`/`pollPicks`, the assembler's own area) and the coordinator's
faltantes/desmentido and last-20 `partial_events` (`area=eq.abarrotes` until the phase 2 area switch).
`partial_events` — one row per partial save / clear / restore (`recordPartialEvent`).
Columns: `hub, order_date, ronda, action ('saved'|'cleared'|'restored'), reason, armador, done, total, device_id, ts, area` (`area` 2026-11-12).
`reason` ∈ `discard_button · report_uploaded · outbox_report · coordinator_upload · rebuild_from_picks` (null on saves,
except `merged` on a `saved` row that only carries other phones' work — Pasillos, §9.13).

Neither table is ever deleted from by the app. `picks` is load-bearing for the semáforo, the faltantes
views **and recovery** — never rename or drop `hub, order_date, ronda, sku_key, cantidad, senal, armador, ts`.

**New tables need explicit grants.** From 2026-10-30, Supabase stops auto-granting Data API access to new
`public` tables. Any table created after that date returns `permission denied` until granted, in the same
migration that creates it:
```sql
grant select, insert on public.<table> to anon;   -- trim to what the table needs
```
RLS policies still decide which rows. `picks` / `partial_events` predate the change and are unaffected.
Ref: https://github.com/orgs/supabase/discussions/45329

`rec_events` belongs to MH Recibo. Read-only from here, for the error metrics (§9.8).

---

## 4. Storage map

Every path the app reads or writes, who writes it, and how it dies.

| Path | Written by | Read by | Deleted by |
|---|---|---|---|
| `orders/{slug}/{YYYY-MM-DD}.csv` | `doUpload` (date = **today**, always) | assembler `fetchOrderForHub`, coordinator, rebuild, inv-today, faltantes CSV | coordinator 🗑 `clearHubOrder` only |
| `orders/{slug}/{date}-r2.csv` | `generarComplemento` | `fetchOrderForHub` (preferred over the base file for the same date) | coordinator 🗑, only if it is the row the 🗑 points at (§12) |
| `pedido_completo/{slug}/{date}.json` | `doUpload` via outbox | 📄 No surtido, Revisar (cierre) | never |
| `inventario_dia/{date}.json` | `mergeInventarioDia` (every upload) | semáforo `loadInvDia`, coordinator conflicts | never (one file per day accumulates) |
| `partials/{slug}/{orderDate}__{epochMs}_{seq}_{deviceId}.json` (pre-2026-10-21 files have no `_{deviceId}`) | `savePartialToSupabase` | `fetchRemotePartial` | `prunePartialVersions` (newest 5 + each device's newest), `clearPartialSave` |
| `partials/{slug}/{orderDate}.json` | nothing (pre-v2.2 legacy) | read as a fallback | `clearPartialSave` |
| `reports/{slug}/{orderDate}_{finishDate}_{HH-MM}_{Armadores}.csv` | `finalizeAssembly` (v2.3 two-date name) | coordinator lists, registro, 📋 Pedidos armados, `armadoMapForHub` | coordinator 🗑 `deleteReport` (respaldo first) |
| `reports/{slug}/{orderDate}_r2_{finishDate}_{HH-MM}_{Armadores}.csv` | same, ronda 2 | same | same |
| `verificaciones/{slug}/{orderDate}.json` | `vcSave` (Verificar captura) — summary + only the rows with a finding; a re-upload replaces it via `sbReplace` (old one → respaldo) | Pedidos status chip, morning banner, Verificar page | replaced on re-upload |
| `respaldos/{slug}/{orderDate}__{epochMs}__{motivo}.json` | `writeRespaldo` — before every partial clear, order 🗑, report 🗑, same-day overwrite | (Phase 4: Respaldos panel) | `pruneRespaldos` after 30 days |
| `metrics/{slug}/{report stem}.json` | `uploadMetricsSidecar` | metrics screen | with its report, or 🗑 on the metrics row |
| `inventario_cierre/{date}.json` | `uploadCierre` | `loadCierre` (newest file) | never |
| `imagedb/latest.json`, `imagedb/version.txt` | nothing since 2026-11-05 | nothing (dead files, left in place) | never |
| `assemblers.json` | `saveAssemblers` (delete-then-insert) | setup + coordinator | replaced on save |
| `coordinator_pin.txt` | edited by hand in the dashboard | `validatePin` | — |

`{slug}` = `HUB_SLUG[hub]` (`mh-contry`, `mh-cumbres`, `mh-guadalupe`, `mh-san-nicolas`, `mh-avicola`,
`mh-condesa`, `mh-zapopan`).

**Areas (carnes, 2026-11-12).** Carnes is the same hub with `CARNES_SUFFIX` on its name: `'MH Contry · Carnes'`, slug
`mh-contry-carnes`. So every path above, every localStorage key (`calii_partial_MH_Contry_Carnes__…`,
`calii_order_cache_mh-contry-carnes`), every `hub=eq.` query, `picks.hub`, the report's `Hub` column and the list header split
by area with no other code. Helpers: `hubArea(hub)`, `baseHub(hub)`, `areaHub(hub, area)`. `HUBS` = the 7 base (abarrotes) hubs;
`ALL_HUBS` = all 14 (local sweeps iterate it). `S.area` (default `abarrotes`) is applied in `pickHub`. The inventory baseline
is per area: `invDiaPath(day, area)` → `inventario_dia/{date}.json` or `inventario_dia/carnes/{date}.json`. Abarrotes names,
slugs, keys and reports are unchanged. The coordinator iterates `coordHubs()` = the 7 hubs in the selected area (§7.5).

> **Report filenames (v2.3):** `{orderDate}_{finishDate}_{HH-MM}_{Armadores}` — the first 10 chars are always the
> order date, which is what every grouping uses. **Pre-v2.3 names** are `{finishDate}_{HH-MM}_…` (one date): for
> those the first 10 chars are the finish date, so a legacy multi-day report still groups under the wrong day.
> `reportDisplayInfo` returns `{dateStr (order), finishDate, label, isR2}` for both formats.

---

## 5. localStorage keys

All access is wrapped in try/catch. Writes that matter go through `trySetLocalStorage` (§8.2).

| Key | Content | Lifetime |
|---|---|---|
| `calii_partial_{slugify(hub)}__{orderDate}` (e.g. `calii_partial_MH_Contry__2026-10-20`) | full partial payload | until `clearPartialSave` — **old dates are never swept** |
| `calii_partial_{slugify(hub)}` | pre-v2.2 date-less key | removed the first time that hub's partial is loaded |
| `calii_order_cache_{slug}` | last loaded order `{orderDate, ronda, baseDate, items}` (projected rows) | overwritten per load; evicted on quota pressure |
| `calii_outbox` | queued uploads (§8.5) | until each lands |
| `calii_device_id` | random device id | forever |
| `calii_imgdb_cache` | old image DB copy, replaced by Cache Storage `calii-masterview` (§9.10) | removed at the start of every `loadImageDB` |
| `calii_order_history` | today's finished report CSVs (silent backup) | filtered to today on every save |
| `calii_metrics_cache` | metrics sidecars keyed by path | pruned to files that still exist |
| `calii_rec_match` | reception → assembly match `{od, pct}` by `rec_events` id (§9.8) | forever |
| `calii_ordercount_{slug}` | `{date, activos, reserva}` from this device's last upload | coordinator display only |
| `calii_registro_ticks_{reportPath}` | ticked rows in the registration copilot | forever |
| `calii_sum_sort` | summary-screen sort preference | forever |
| `calii_coord_page` | last coordinator page (v2.3) | forever |
| `calii_area` | assembler's area, `abarrotes`/`carnes` (carnes phase 3) | forever |
| `calii_coord_area` | coordinator's area switch (carnes phase 2) | forever |
| `calii_prepared_{slug}` | carnes only: `{orderDate, at}` of the last time the server answered this order's progress check (§8.2, carnes phase 4) | overwritten per check; honoured 12 h (`PREP_MAX_MS`) |
| `calii_assemblers` | last `assemblers.json` this phone read, used only when the read fails on a network error | overwritten per read/save |
| `calii_skew` | last measured clock skew `{ms, at}`, used at boot until the server answers (§9.1) | 30 days |
| `calii_partial_pending_sync` | newest partial save that didn't reach the server `{payload, since}` (v2.3/D5) | until it lands, is superseded, or is >3 days old |
| `calii_local_sweep` | day the old-local-copies sweep last ran (v2.3/D6) | overwritten daily |
| `calii_aisles_{slug}__{orderDate}` | this phone's chosen aisles for that order, e.g. `["A","B"]` (Pasillos, §9.13); absent = whole order | forever (tiny) |
| `calii_coord_maint` | day the coordinator maintenance (sweep + respaldo pruning) last ran on this device | overwritten daily |

---

## 6. Data model

### 6.1 Order row (input CSV from Calii's system)
Parsed with PapaParse, `header:true, dynamicTyping:false` (keeps barcodes as strings). Rows with
`Solicitud (kg/pz) > 0` only. The app reads exactly these fields — `ORDER_ROW_FIELDS`, used to project
rows before persisting (partials, order cache):

`Producto · Código de barras · Kg/Pz · Solicitud (kg/pz) · Posición armado · Inventario hub saliente ·
Vida anaquel usuarios (min. días) · Vida anaquel usuarios (min. fecha) · Salida (kg/pz) · Envío - Solicitud (#)`

**If you read a new order column anywhere, add it to `ORDER_ROW_FIELDS`** or resumed sessions see it blank.
(`pedido_completo` and the r2 generator keep every column verbatim; they don't go through the projection.)

### 6.2 Global state `S`
`hub, assembler, assemblers[], items[], results[], imgDb, activeIdx, orderDate, segments[], ronda,
baseDate, _r1Armado, _recuperado, _orderLoaded, _orderStale, _partialCheck ('pending'|'none'|'found'|'error'),
_picks, _picksMaxTs, _picksDay, _lights, _contradicted, _pollTimer, _picksReachable, _invDia, _invDiaDay,
_localBackupFailed, aisles, _splitTimer`. `S.aisles` = this phone's aisle letters, or null for the whole order (§9.13).

`S.orderDate` is the **order file's name without `.csv`**: `2026-10-20` for round 1, `2026-10-20-r2` for a
complemento. It is the partial's identity and is stamped on every pick as `order_date`.

Module-level state worth knowing: `_pendingPartial`, `_pendingPartialOtherDevice`, `_recoverablePartial`,
`_partialSaveSeq`, `_pendingReport`, `_expandedIdx`, `_listFilter`, `_staleAck`, `_partialCheckRetried`,
`_sumRows/_sumSort/_sumFilter`, `_regState`, `_cierrePerHub`.

### 6.3 Result object (one per item, `S.results[i]`)
```
status, picked, bcStatus, scannedBC, confirmedAt (Date), assembler,
openedAt, firstOpenedAt, touches, handleSec, bcAttempts,      // timing
luzAlSkip, _invAmbiguo, _senal, _contradicted, _contradictedBy, _restored
```
Per-item `assembler` = whoever resolved that row, so multi-person orders attribute correctly.

### 6.4 Status vocabularies
- `ITEM_STATUS` — `pending · completed · sobrante · partial · skipped · shortdate`, plus legacy
  `nobc · wrongsys` (no longer produced; kept so old partials/reports render).
  `SKIP_STATUSES = [skipped, shortdate]`; `QTY_ISSUE_STATUSES = [partial, sobrante, nobc, wrongsys]`.
- **Estado is purely the quantity outcome.** `confirmItem`: `picked===0` → skipped; `|picked−req| ≤ tol`
  → completed; `> req` → sobrante; else partial. `tol` = `qtyTol(unit, req)`: Kg `max(10 % × req, 0.10 kg)`
  (`KG_TOL_PCT`, `KG_TOL_MIN`; meat comes in fixed packs — carnes plan §2.3), Pz 0.5. `req` = `Math.ceil` for Pz.
  Recovery from picks uses the same rule. (Before 2026-11-12 Kg was ±0.05 kg.)
- **Units go through `normUnit` / `itemUnit`.** The order export writes `Kg`, `kg`, `Pz` and `PZ`; anything that
  decides Kg vs Pz (display, stepper, tolerance, report `Unidad`, semáforo buckets, cierre, Verificar, registro) reads
  the normalized value. Comparing `item['Kg/Pz']==='Kg'` directly treats `kg` rows as pieces (ceil'd request).
- `BC_STATUS` — `pending · scanned · unavail · wrongsys · nosys`. The barcode axis lives only here and in
  the report's `Verificación código` column. A bad barcode shows a small `⚠` next to the row icon; it
  never changes Estado.

---

## 7. Screens & flows

Screens are `<div id="screen-X" class="screen">`; `showScreen(name)` swaps them.

**Back gesture (swipe / browser back, 2026-11-27).** URLs never change. `backArm()` keeps one extra history entry
(`{appBack:1}`) on top; the `popstate` listener runs `appBack()` and re-arms, so `history.length` never grows. One step
back, reusing each screen's own handlers: general modal open → nothing (answer it with its buttons), except the
Pasillos picker → its Cancelar · PIN modal → `closePinModal()` · list: faltante branch → `cancelFaltanteReasons()`,
open detail → `collapseDetail()`, else `cancelOrBack()` (asks "Guardar y salir" if work exists) · summary: open search →
close it, else the visible `btn-seguir` / `btn-sum-back`; while finalizing/finished (neither shown) → nothing · coordinator,
setup → home · registro → coordinator · respaldos → `closeRespaldos()` · manual → `_manualReturn`. Home → returns false and
the browser leaves. Errors are logged and count as handled (never leave by accident).

### 7.0 Visual design (Calii theme, 2026-11-06)
White + Calii teal, Plus Jakarta Sans. The `<style>` starts with `calii-theme.css` v1 pasted whole; the app layer below it
keeps the class names the JS uses and only reads `--c-*` tokens. Reference implementation: Calii Sorting Hub.
- **Emoji in this document are names, not pixels.** The app shows SVG icons from the sprite at the top of `<body>`
  (`ic(name)`, `stIc(name,kind)`, `dot(kind)`), or just the words. Status chips draw their dot with `::before`.
- **The manual keeps its emoji** as text tokens. `_mdIc` turns each into the same icon or dot at render time (also the
  legend). A new emoji in the .md needs an entry in `MD_IC`, or it shows as an emoji.
- **Semáforo:** nothing / yellow dot (`amarillo`) / danger dot (`rojo`). `--c-warn` is the one hue outside the theme, kept
  on purpose because staff know the semáforo by its colors, and it's used only for this dot (ink ring so it shows on grey).
  Other needs-attention states stay ink, including `🟠 Posible error de armado`; `⚫` in the manual is an ink dot.
- **Item panel:** Solicitado is the `c-highlight` hero, so Confirmar is ink, not teal. The sticky title repeats the quantity,
  because the qty field's focus scrolls the hero away. `bc-field` is focused with `preventScroll` (no keyboard there).
- Modals stay centered on phones (the theme's bottom sheet would sit under the keyboard on the PIN and typed confirms).
  `--list-header-h` is 164px. `.sum-actions` is deliberately not sticky: the summary is a review step (§11).

### 7.1 Home
Coordinador (PIN) · Armar pedido · 📖 Manual · `⏳ N pendiente(s) de enviar` outbox pill (tap = flush).

### 7.2 Setup (assembler)
0. **Área** `Abarrotes · Carnes` (`#area-seg`, `setAssemblerArea`, carnes phase 3) above the hubs. `S.area` is remembered in
   `calii_area`. Changing it drops the selected hub, status, partial card and name (the other area is a different order), and
   reloads 📋 Pedidos armados if open. Status texts start with `Carnes · ` for carnes (`areaPrefix`).
1. Tap a hub → `pickHub` resets per-hub state → `S.hub=areaHub(name, S.area)` → `fetchOrderForHub` (§8.1).
2. Status strip: `✓ Cargado el {date} — N productos`, `🔄 Complemento del {date}`, amber
   `⚠ Tu solicitud es del dd/mm (N días) — NO es de hoy` (tap re-opens the stale modal), or
   `⚠ Sin conexión — usando el pedido guardado`.
3. `finishOrderLoad`: reload `assemblers.json`, show the name dropdown, then **await**
   `checkForPartialSave` (§8.2).
4. One of three cards may appear in `#partial-save-notice`:
   - **📂 Pedido en progreso** — `↩ Continuar pedido` / `Empezar de cero` (danger modal naming count,
     armadores and date). Shows `Continuado en otro dispositivo a las HH:MM` when the winning copy came from
     another device. **`↩ Continuar pedido` re-checks the server first** (v2.3, `resumePartialSave`): the card is
     drawn when the hub is tapped and can sit on screen for hours, so the tap reads `Verificando…` while it
     looks again. Newer remote copy → continues from that one (toast `↻ Se usó el avance más reciente: N de M
     (guardado HH:MM)`). Every remote copy gone and a report covers the work → redraws as ✅ "ya se terminó" (no
     resume). Server unreachable → continues with what the phone has, toast `⚠ Sin conexión — no se pudo confirmar…`.
   - **🛟 Recuperar armado** — no partial found, but picks exist and no report → rebuild from picks.
   - **✅ Este pedido ya se terminó** (v2.3) — a partial was found, but the order already has a report
     (`reportsForOrder`) and nothing in the partial was confirmed after it. No "Continuar" is offered, and the
     leftover is archived + deleted (`leftover_after_report`). This is what stops finished orders being resumed.
   - nothing.
4b. **Zapopan / Condesa only (`isSplitHub`, both areas):** `¿Qué vas a armar?` — `Todo el pedido · Por pasillos` + one chip
   per aisle letter with its pending count (from the resume card's partial, else the order). `Por pasillos` with no chip
   picked keeps Iniciar / Continuar blocked (`aisleBlocked`). §9.13.
5. **Iniciar armado** is enabled only when: hub + order loaded, a name is picked (if any are configured),
   the stale modal was acknowledged (`_staleAck`), and `_partialCheck` is `'none'` with no pending
   partial. While checking it reads `Verificando progreso…`. On `'error'`: `⚠ No pude verificar… ·
   Reintentar`, and after one failed retry `Empezar de cero de todos modos` (danger modal).
6. Clock warning (red) if the device clock is off by more than 5 min from the server.
7. **Carnes: `#offline-ready` line** under the status (`renderOfflineReady`): `Listo para armar sin señal · fotos N de M` after an
   online check (preparation is automatic: opening the hub with signal is the preparation); `Sin señal · preparado a las HH:MM`
   offline; `Sin señal y este teléfono no se preparó…` when the check failed. Photos are pre-loaded with `new Image()`
   (`preloadOrderPhotos`, §9.11).
7. **📋 Pedidos armados** — finished reports for orders still in the bucket; opens the summary read-only.

### 7.3 List (assembling)
- Header row 1: `←` (`cancelOrBack`) · hub (`baseHub`) · `Carnes` tag (`#list-area`, carnes only — its own element so a long hub
  name truncates before it does) · ❓ legend · 💾 save & exit · `🔁 N` chip. Under the header: the
  `☁ Sin sincronizar` chip (v2.3/D5) and the `⚠ Sin respaldo local` chip when they apply.
  Row 2: `N/N` (tap = refresh semáforo) · Finalizar pedido. Then `Todos · Pendientes` filter, progress bar.
  `--list-header-h` keeps the panel's sticky title and row scroll offset aligned with this header.
- Rows sorted by `Posición armado` (`parsePos` → `[letter, n1, n2]`). Pending rows never move.
  Contradicted skips (🔁) collect in an always-expanded section at the bottom.
- Row: image, 2-line name, position, requested qty, `📅 DD/MM` min-expiry chip, 🟡/🔴 light, status icon.
- Tapping a row opens an inline panel (accordion; one at a time; `_expandedIdx`). Panel: sticky title,
  🔁 note naming the finder, image, tags, requested qty, barcode section, semáforo block, min-expiry
  banner, qty input with ± steppers, `⚑ Faltante` / `Confirmar ✓`.
- `⚑ Faltante` → `📭 No se encontró` (skipped) / `📅 Fecha no cumple` (shortdate) / `←`. Two taps, always.
- After confirm/faltante the next **pending** item further down auto-opens (`advanceToNextPending`; within this phone's
  aisles).
- **Siguiente ›** (2026-11-12) in list-header row 2 next to Finalizar (`#next-hdr-btn`, `goNextItem` / `nextPendingIdx`;
  `updateNextHdrBtn` shows it only while a product is open, from `openDetail` / `collapseDetail` / `updateListProgress`): opens the next pending
  item in list order (🔁 section last), wrapping to the top. **Navigation only** — the open item stays as it was, nothing
  is saved or recorded, so it is not a skip (rule 3). Hidden when no other item is pending.
- Zapopan/Condesa: a chip in row 1 after the hub name (`Pasillos A, B` / `Todo el pedido`, `openAislePicker`) changes the aisles mid-assembly;
  `N/N` and the Pendientes filter count only this phone's aisles. Rows outside them get `aisle-out` (hidden, still in
  `S.items`); `rowCls(i)` builds the row class — `updateListRow` overwrites `className`, so keep using it.
- Every confirm/faltante: `savePartialProgress()` + `recordPick()` + `pollPicks()`.
- `←` with nothing resolved → `newOrder()` (keeps any existing partial). With work → save & exit modal.

### 7.4 Summary
Reached from **Finalizar pedido** (`showSummary`, mode `'live'`) or from 📋 Pedidos armados
(`openFinishedSummary`, mode `'readonly'`).
- Tiles (Total / Completos / Parciales / Faltantes) always count the **full** set.
- Sort `Posición | A–Z | Estado` (persisted), search (product or barcode), chips
  `Todos · Faltantes · Revisar · Sin armar`, `Mostrando N de M · Ver todos`. Display only — sorts a copy.
- Live mode: `← Seguir armando` (reopens a timing segment) and **Terminar armado**. **Nothing uploads
  until Terminar** (`finalizeAssembly`). `_pendingReport` is built in `showSummary` from `S.items/S.results`
  directly, never from the displayed rows.
- Upload outcomes: `✅ Reporte guardado` → `Listo →` (clears the partial) · `📶 Sin conexión — se enviará
  solo` → `Listo →` (partial kept until the queued report lands) · `❌ Error al guardar` (hard 4xx) →
  Reintentar / `Salir (reporte pendiente)` (`exitKeepingPartial`).

### 7.5 Coordinator (PIN from `coordinator_pin.txt`, cached for the session)
**Pages under a sticky top menu (v2.3 Phase 2)** — one `<section class="coord-page">` visible at a time inside
`screen-coordinator`. Header: `←` · ↺ reload (only), then the menu (scrolls sideways on a phone).

**Area switch (carnes phase 2, 2026-11-12).** `Abarrotes · Carnes` under the menu (`#coord-area-seg`, hidden on Armadores and
Imágenes). `_coordArea` is remembered per device in `calii_coord_area`; `setCoordArea` clears the drawn pages and calls
`loadCoordinatorScreen()`. Every page loop runs over `coordHubs()` (never `HUBS`), so one view = one area: Pedidos cards and
the morning banner, Armados (+ Historial hub filter), Verificar, Faltantes (`invDiaPath`, `area=eq.{area}` on picks and the
last-20 `partial_events`, `faltantes_carnes_{date}.csv`), Métricas (carnes sidecars; **Errores de recepción only for
abarrotes**, the metrics cache prunes only the shown area), Cierre (`inventario_cierre/carnes/` for carnes), Revisar/complemento.
Carnes cards are named `MH Contry · Carnes` and their upload button reads `Subir CSV carnes`. Download names use `fileHub()`
(`…_carnes`; abarrotes names unchanged).
**Wrong-file check (`csvTempArea`):** before anything is written, the order's `Temp` column decides what the file looks like:
`Ambiente`/≥15 → abarrotes, ≤8 → carnes, 80 % of rows with a Temp must agree (≥5 rows), else no opinion. A mismatch with the card's
area → modal "Este archivo parece de …", `Subir de todos modos` (`processHubUpload(…, {areaOk:true})`) or cancel. Real files:
abarrotes `Ambiente`/24, frescos `1`, congelados `-18`.

- `showCoordPage(name)` shows one page, saves it to `calii_coord_page`, and loads that page's data.
- `loadCoordinatorScreen()` = drop cached data + flush the outbox + reload the **current** page. Called by ↺, PIN
  entry, the Métricas/Registro `←`, and after every upload/delete — so those keep the page you were on.
- **Two-stage load.** `getCoordHubData()` = stage 1, each hub's `orders/` + `reports/` + `partials/` lists
  (`fetchCoordHubData`, 21 requests) — enough to draw the Pedidos cards and all of Armados, shared until the next
  `loadCoordinatorScreen()`. `getCoordStatuses()` = stage 2 (`computeCoordStatuses`): status per hub, older
  unfinished orders, `pedido_completo` lists and the morning banner. Pedidos draws cards after stage 1 (chips `…`,
  "Cargando estado…") and redraws after stage 2; Armados never waits for stage 2. Measured 2026-10-20: cards 0.8 s,
  statuses 1.4 s cold / 1.0 s warm.
- A failed load shows `⚠ No se pudo cargar … Reintentar` (`coordLoadFailed`) — per page, or per hub card.
- `runCoordMaintenance` (leftover sweep + respaldo pruning, §8.2) runs **once a day per device**
  (`calii_coord_maint`, `calii_coord_maint_carnes` for the carnes view), hub by hub, after stage 2 — never during the page load. Skipped when localStorage is
  unavailable (e.g. a `file://` tab).

| Menu | Page id | Content | Loader |
|---|---|---|---|
| 📦 Pedidos | `pedidos` | **Morning banner** (v2.3/B2): the newest order date before today from `pedido_completo/` (order CSVs are deleted daily), `N de M armados · K sin terminar`, a chip per unfinished hub that scrolls to its card. **Hub cards** (v2.3/B1): name + status chip (`⚪ Pendiente` · `🟡 En progreso N/M` · `🟡 Continuado después del reporte` · `✅ Armado N/M` / `con pendientes` · `🔴 Se perdió el avance`), `✓ Pedido dd/mm` badge (amber if not today, `· 🔄 R2`) + `N activos · M reserva`, who/when line, then `Subir CSV`, `📄 No surtido`, `🛟 Recuperar` (status = perdido), `Cerrar como terminado` (status 🟡/🔴, §8.2c), `🗂 Respaldos` (§8.2c), `🗑` / `🗑 R1`·`🗑 R2`. **Upload stop** (v2.3/C3): `Subir CSV` for a new day over a current order that isn't ✅ → red typed-`SUBIR` dialog (`unfinishedOrderBlock`), nothing written until confirmed; override logged as `coordinator_override` | `renderMorningBanner`, `renderPedidosPage`, `uploadHubCSV` → `processHubUpload` |
| ✅ Armados | `armados` | `Hoy` = reports for the currently loaded orders (filename date ≥ the hub's order date) · `Historial` = everything older, dimmed, with hub + 7/30/90/todo filters (default 30). Both are **grouped by order date** (`renderReportGroups`): one collapsible block per day headed `Lunes 19 oct 2026 · ayer` with `N armados · M complementos`; inside, by hub, R2 indented under R1. Newest 3 days open in Historial. Each row: time — armador (+ `· terminado dd/mm` when finished on a later day), `📋` registro, `⬇ CSV`, `🗑`. Legacy one-date reports group under their finish date | `renderArmadosPage`, `renderArchive`, `setArchFilter`, `setArmadosView` |
| ☑️ Verificar captura | `verificar` | **Same layout as Pedidos:** one card per hub = its newest order with a round-1 report, status chip (`⚪ Sin verificar` / `☑️ Capturado` / `⚠️ Captura con errores (N)`), its own `Subir exportación` and `Ver detalle`; a line per older recent order that has a verification (§9.12) | `vcInit`, `vcRenderHubs`, `vcUploadHub`, `vcShowHub` |
| 📭 Faltantes | `faltantes` | `📭 Faltantes del día (CSV)` + ⚠️ conflicts (`Inv > 0` and demand across hubs > Inv), 📭 today's faltantes (desmentido markers), 📜 last 20 `partial_events` | `loadInvToday` |
| 📊 Métricas | `metricas` | the metrics table (§7.6, §9.8) — moved from its own screen into the menu (2026-10-21). `.coord-body.wide` (900 px) on this page only. ↺ here = `loadMetrics(false)` (lists every sidecar, fetches only new ones) | `loadMetrics`, `renderMetrics` |
| 🔄 Cierre | `cierre` | closing-inventory upload, `Revisar` → candidates → `Generar complemento` / `Generar todos` (§9.7) | `refreshCierreStatus` |
| 👤 Armadores | `armadores` | add / remove names | `loadAssemblers` + `renderAssemblerList` |
| 🖼 Imágenes | `imagenes` | Read-only: `Masterview actualizado el dd/mm · se sube desde Invoice Reader (admin)` + product count (§9.10) | `refreshImgDbStatus` |

### 7.6 Metrics, Registro, Manual
- **📊 Métricas** (coordinator page, not a screen since 2026-10-21) — `Por armador` rollup + `Por armado` table, one row per
  sidecar; filters (armador, hub, 7/30/90/todo, solo irregulares), sortable headers, weighted SKUs/hr footer, `⬇ CSV` of
  the armado table, per-row 🗑 (§9.8).
- **📋 Registro** — registration copilot (§9.9).
- **📖 Manual** — renders `manual/manual-armado-ch.md` at runtime with a tiny Markdown converter
  (`_mdToHtml`), one collapsible per `## ` section; `⬇ PDF` = `window.print()` with a print stylesheet.
  **To change the manual, edit the .md** — no code change needed.

---

## 8. Lifecycles — when things exist, and what deletes them

This is the section to read before touching saving, deleting or recovery.

### 8.1 Orders — when is an order available for assembly?
- A coordinator upload writes `orders/{slug}/{todayStr()}.csv`. **There is no way to upload for another
  date.** The full request also goes to `pedido_completo/` and merges into `inventario_dia/` (§9.6).
- `fetchOrderForHub` lists `orders/{slug}/`, takes the **max date** (by filename, `-r2` stripped), and loads
  `{date}-r2.csv` if it exists, else `{date}.csv`. Only that one file is ever reachable by an assembler.
- Rows filtered to `Solicitud > 0`, then to **activos** (`Inventario hub saliente > 0`). Fallback: if no row
  has inventory, or it's an r2, every requested row is shown. Reserva rows are never shown.
- **An order is available until a newer date is uploaded for that hub, or it is deleted.** No expiry. If
  it isn't today's, the stale modal must be acknowledged, but it can still be assembled.
- **Deleting the newest order silently falls back to the previous date's file** (the next max). 🗑 has one
  confirmation and checks nothing (partials, reports, picks).
- Offline: falls back to `calii_order_cache_{slug}`.
- Older order files are never deleted automatically; they just become unreachable.

### 8.2 Partials — how long they live
**Identity:** one partial per `(hub, orderDate)`. Never per assembler or device. Any armador on any phone on
any day can resume it.

**Save** (`savePartialProgress`, on every confirm/faltante, resume, save & exit, `exitKeepingPartial`):
- Skipped when nothing is resolved yet (no empty partials).
- Payload: `{hub, items (projected), results, segments, ronda, baseDate, r1Armado, savedAt, orderDate, deviceId}`.
- Local: `trySetLocalStorage` → on `QuotaExceededError` evicts other hubs' order caches →
  order history, retrying after each. If it still fails, the list shows
  `⚠ Sin respaldo local en este dispositivo`.
- Remote: **POST a new versioned file** `{orderDate}__{epochMs}_{seq}_{deviceId}.json`. Never overwrites, so a remote
  copy always exists. After a 2xx, `prunePartialVersions` deletes all but the newest **5** (`PARTIAL_KEEP_VERSIONS`)
  **plus the newest copy of every other device** (v2.3, after Contry 21/10: a phone that continued an old copy was
  3 saves away from pruning another phone's newer work). The device comes from the filename; older names without
  it are read once for `deviceId`; an unreadable file is kept.
  `_partialSaveSeq` drops a save superseded by a newer save or a clear before it POSTs.
- **A failed remote write is retried (v2.3/D5).** The newest unsent payload sits in one slot (`_syncSlot`, mirrored
  to `calii_partial_pending_sync` so a reload keeps it); retries at 5 s, 15 s, then every 60 s, plus on `online`,
  from the home pill and on boot (`loadPendingSync`; slots older than 3 days are dropped, not pushed). Any newer
  save that lands supersedes it (`partialSynced`); a clear drops it (`clearPartialSync`). After 2 min behind, the
  list shows `☁ Sin sincronizar desde HH:MM — tu avance está en este teléfono` (`#sync-chip`); the home pill counts
  it; *Guardar y salir* warns not to clear browser data or switch phones until it's sent.
- **Old local copies (v2.3/D6):** once a day, ~20 s after boot (`sweepLocalPartials`, stamp `calii_local_sweep`),
  this phone's `calii_partial_*` keys older than 7 days are removed — only when the order has a report
  (`reportsForOrder`). No report, or reports unreadable → kept.
- Each save writes a `partial_events` row (`saved`).

**Load** (`loadPartialProgress` → `loadNewestPartial`; Zapopan/Condesa then merge every phone's copy into it, §9.13): reads local **and** remote, returns the newer by `savedAt`, and writes a
newer remote back to local. It runs when the hub is tapped; `↩ Continuar pedido` re-checks the remote copy (§7.2). Remote read = newest versioned file that parses, falling back to older versions,
then the legacy flat file. Returns `found | none | error`; `error` (couldn't confirm either way) keeps
Iniciar armado blocked.
**Offline pass (carnes only, phase 4, 2026-11-12):** every time the remote read succeeds for a carnes hub, `markPrepared` stamps
`calii_prepared_{slug}`. Later, with **no signal** (`isNetErr`), **no local copy**, and a stamp for the same `orderDate` under 12 h
old (`preparedFor`), `loadNewestPartial` returns `none` + `offlinePreparedAt` instead of `error`, so Iniciar armado works in the
cold room. Unprepared or stale → `error` as before. A local copy → `found` as before. Abarrotes never gets the pass.
Another phone that starts the same order after the stamp isn't seen until signal returns; then the per-item merge (§9.13,
`mergesCopies` covers carnes) combines both.

**What deletes a partial** — `async clearPartialSave(hub, orderDate, reason, done, total, {payload})` (v2.3):
1. finds the newest copy (local vs remote by `savedAt`, or `opts.payload`);
2. **writes it to `respaldos/` first** (motivo from `RESPALDO_MOTIVO`). If that write fails, or the remote state
   can't be confirmed, it **deletes nothing** and resolves `false`;
3. then removes the local key + every remote version + the legacy file, and logs `cleared`.

Exactly these callers:

| Trigger | Reason logged | Respaldo motivo | On respaldo failure |
|---|---|---|---|
| Report uploaded (`finalizeAssembly`) | `report_uploaded` | `terminado` | partial stays (swept later) |
| Queued report finally lands (`flushOutbox`) | `outbox_report` | `terminado` | partial stays (swept later) |
| `Empezar de cero` → danger modal → confirm | `discard_button` | `empezar_de_cero` | toast, card stays, nothing deleted |
| Coordinator same-day re-upload → `Subir y borrar progreso` | `coordinator_upload` | `subida_coordinador` | toast, upload aborted |
| Coordinator screen sweep (`sweepLeftoverPartials`) | `leftover_after_report` | `terminado` | stays |
| Coordinator `Cerrar como terminado` (report uploaded first) | `cerrado_coordinador` | `cerrado_por_coordinador` | partial stays |

Nothing else deletes a partial. (Pasillos merges never delete anything: they add other phones' resolved rows — §9.13.) `newOrder()` no longer clears anything (v2.3 removed its silent re-clear, which
could delete without a respaldo); `←`, `saveAndExit`, `startAssembly` keep it.

**Leftover sweep** (once per hub per session, on opening the coordinator): a partial whose order already has a
report **and** holds no product confirmed after that report's time is archived + deleted. It is judged on the last
`confirmedAt`, not the save time — see §12 item 11d for why.

**How long it lives:** remote — until one of the triggers above; its last copy then lives 30 days in respaldos.
Local — indefinitely, old dates are never swept.

**Order and report deletes** (`clearHubOrder`, `deleteReport`) also write a respaldo first (the CSV text; a report
also carries its metrics sidecar) and refuse to delete if it can't be written. `pruneRespaldos` removes respaldos
older than `RESPALDO_DAYS` (30) once per hub per session.

**When a partial becomes unreachable without being deleted:**
- **A newer order date is uploaded for that hub.** The assembler only checks the latest `orderDate`, and the
  coordinator's 🛟 only checks the latest order. The old partial survives in the bucket, but no screen shows it.
  The upload modal doesn't warn either, because the check is scoped to today's date. This is how a multi-day
  hub (Condesa, Zapopan) loses its resume card the next morning.
- **The order CSV is deleted.** The partial survives, but the hub now loads a different date (or nothing).
- **A complemento (`-r2`) is generated for the date.** The assembler then loads the r2. Generation is blocked
  while an R1 partial exists, so this only bites a fresh R1 started after generation.

**Starting fresh over existing work:**
- `forceStartIgnoringPartialCheck` (after a failed check + failed retry) starts fresh. Its first save becomes
  the newest version, and after 3 saves the old versions are pruned.
- When the 🛟 card is showing, `Iniciar armado` is **enabled**. Starting fresh writes a new partial, and
  recovery is then never offered again for that order (it is only offered when no partial exists).

### 8.2b Order status (v2.3 Phase 3)
`orderStatus(hub, od, partialFiles, reportFiles)` — used by the Pedidos cards and the morning banner:
1. `reportsForOrder(hub, od, reportFiles)` — reports whose name starts with the order date; for pre-v2.3
   one-date names, legacy reports finished within 21 days whose **metrics sidecar `orderDate`** matches
   (sidecars cached via `cachedMetrics` in `calii_metrics_cache`). The same lookup feeds the resume guard and
   the leftover sweep, so they always agree on "is this order finished?".
2. Report found → **✅ armado** with N/M from its sidecar (`skusArmados/skusTotal`) — **unless** a partial for the
   same order has a product confirmed after the report time → **🟡 continuado**.
3. No report, partial found → **🟡 progreso** (done/total/armadores/savedAt from the newest version).
4. Neither → one `limit=1` picks query: picks → **🔴 perdido** (🛟 offered), else **⚪ pendiente**.

**Status is only about the hub's current order** (Jose, 2026-10-20). Older orders are not looked up or shown on
the cards; the morning banner covers yesterday. (An earlier build listed older unfinished partials in red —
Contry 14/09-r2 at 1/7, Cumbres 01/10 at 1/56 — and was removed as noise.)

### 8.2c Respaldos screen and Cerrar como terminado (v2.3 Phase 4)
**🗂 Respaldos** (`screen-respaldos`, `openRespaldos(hub)`) — everything kept for one hub:
- *Avance guardado ahora* — newest version of every partial in `partials/{slug}/`.
- *🔴 Avance perdido* — order dates in the `picks_por_pedido` view (last 14 days) with scans but no partial and no
  report → **Reconstruir…** (`rebuildPartialFromPicks`; for the current order: save as progress or close; for an older
  one: close only). Without the view the section is replaced by a note.
- *Respaldos (30 días)* — `respaldos/{slug}/`, newest first, bodies loaded 15 at a time (`respLoadMore`).
- *📜 Eventos* — last 20 `partial_events` for the hub.

Actions: **Ver** (partial or deleted report in the read-only summary; `← Volver` returns here via `_sumReturn`) ·
**Restaurar…** a partial copy — only for the order loaded now and only when it has no report (a restored copy with
no later work would just be swept as finished); written as a new version, so the current one stays among the copies ·
**Restaurar pedido / reporte…** — puts a deleted order CSV or report (+ metrics) back when its path is free; warns
when a newer order is loaded · **Cerrar como terminado** · **⬇** (CSV for orders/reports, JSON otherwise).

**Cerrar como terminado** (`confirmCloseOrder` → `closeOrderAsFinished`) — typed `CERRAR`. Builds the report from the
partial exactly like `finalizeAssembly` (same columns and path rules; pending rows = `Pendiente`; armador fallback
"Coordinador"), uploads via the outbox path, clears the partial archive-first (`cerrado_coordinador`), writes the
sidecar with `INCOMPLETO` + `CERRADO_COORDINADOR` 🔒 (+ `RECUPERADO` when rebuilt). Status then shows
`🔒 Cerrado por coordinador N/M`. Offered from the hub card (status 🟡 or 🔴 — a lost one is rebuilt first) and from
Respaldos.

`rebuildPartialFromPicks` falls back to `pedido_completo` when the order CSV is gone (R1 only) — H§12 item 2.

**Typed confirmations** (`showTypedConfirm`): the instruction is spelled out ("escribe la palabra CERRAR en el cuadro
de abajo y toca 'Cerrar'"), the button stays grey until the word matches (`typedWord`: any case, accents and spaces
ignored). Used by SUBIR (upload stop), CERRAR, and BORRAR (v2.3/E):

| Action | Confirm |
|---|---|
| Order 🗑 (`clearHubOrder`) | pre-flight: status of that order + **what assemblers will see afterwards** (previous order, none, or "no change — not the order they're viewing"). Finished/not started → plain confirm (deleting yesterday's finished order is a daily routine). In progress / lost / unknown → typed **BORRAR** |
| Report 🗑 (`deleteReport`) | always typed **BORRAR**; says how many products and how many rows were already ticked in the registro copilot |
| "Subir y borrar progreso" (same-day re-upload over progress) | typed **BORRAR**; "Subir sin borrar el progreso" stays one tap |
| Assembler "Empezar de cero" | typed **BORRAR** |

### 8.3 Recovery from picks (🛟)
`rebuildPartialFromPicks(hub, orderDate, ronda)`:
1. Re-reads `orders/{slug}/{orderDate}.csv` with the same filters as the assembler (needs the order file).
2. `picks` where `hub, order_date, ronda` match, ordered by `client_ts` when present, else `ts` (a pick queued offline
   arrives late; stable sort, 2026-11-12). Keyed on `order_date`, never `fecha`, because a multi-day assembly spans
   several `fecha` values.
3. Dedup by `sku_key`, last pick wins. Status derived with `confirmItem`'s rule.
4. `bcStatus` = scanned for positive picks, `confirmedAt` = pick ts, `handleSec` = `seg_busqueda`.
   Opens/touches/bc attempts are not recoverable. One synthetic segment first → last pick.
5. Tagged `_restored`, payload `restoredFrom:'picks'`; written through the normal versioned save; logs
   `restored / rebuild_from_picks`.

Surfaces: the assembler 🛟 card (only for the order on screen, only when no partial and no report) and the
coordinator 🛟 button (only for each hub's latest order). A recovered assembly finishes with
`S._recuperado` → metrics flag `RECUPERADO` 🛟, and timing/rate fields set to null.

### 8.4 Reports
- Path computed in `showSummary` from the **finish** time; uploaded in `finalizeAssembly` through
  `sbUploadQueued`. Never auto-deleted.
- **Active vs historial** on the coordinator screen: active = filename date ≥ the hub's latest order date.
- Deleting a report also deletes its metrics sidecar. It does **not** recreate a partial; if picks exist,
  the 🛟 button will appear for that order.

### 8.5 Outbox (`calii_outbox`)
- `sbUploadQueued` tries now; on a network error (`isNetErr`: message doesn't start with `NNN:`), it queues.
  A hard 4xx rejects to the caller.
- Kinds: `report`, `metrics`, `pick`, `pedido_completo`, `inventario_dia` (delete-then-insert on flush),
  `partial_event`.
- `flushOutbox` runs on boot, `online`, opening the coordinator screen, tapping the home pill, and every 30 s
  while non-empty. A landed `report` clears its partial. Non-report entries with a hard error are dropped
  after 2 tries; reports are kept forever.
- **Invariant:** a queued report does not clear the partial. Only the landed report does.

### 8.6 The safety invariant, as implemented
Any assembly with ≥1 resolved item leaves at least one of: a remote partial version, a local partial, a
report (uploaded or queued), and — independently — one `picks` row per resolved item (with its own outbox).
`picks` is the only copy that **no code path deletes**.

---

## 9. Subsystems

### 9.1 Time
- Every date/time goes through `serverNow()` (device clock + skew from Supabase's `Date` header, synced on
  boot and on return to foreground; v2.3 — taken from a `HEAD` on `picks`, because `HEAD /rest/v1/` now returns
  401 with no readable `Date`, which had silently switched the correction off) and `TZ='America/Monterrey'` formatters (`localDateStr`, `localHM`,
  `todayStr`). Fallback: fixed UTC-6. Reason: phones shipped set to UTC+8 were stamping the wrong day.
- Each successful sync stores the skew in `calii_skew`; boot reuses it (≤30 days) until the server answers, so a phone restarted
  with no signal (cold room) still stamps server time (carnes phase 4).
- Never use `new Date()` / `toISOString().slice(0,10)` / `toTimeString()` for a stamped date.

### 9.2 Barcodes
- `cleanBC` fixes Excel/Sheets damage (scientific notation, trailing `.0`).
- `bcMatch` accepts a match after stripping leading zeros on both sides (scanners add a `0`).
- `bcKey` strips leading zeros for image DB lookups.
- Upload check `detectSuspiciousBarcodes`: ends in 3+ zeros and isn't in the image DB → warning modal.
- Panel: scan field (`inputmode="none"`, Bluetooth scanner types + Enter), `No puedo escanear` (unavail),
  `Código equivocado en sistema` (wrongsys, requires a scan, saves the physical code). No barcode in the
  system → nosys, no scan needed. Confirm is blocked until the barcode is resolved.

### 9.3 Quantity & expiry
- Qty field starts empty on purpose; blank is rejected. Pz picked shown with `Math.round`, Kg `.toFixed(2)`.
- Minimum expiry is **read-only**: `computeMinExpDate` = `Vida anaquel (min. fecha)` + `(min. días)`;
  dates more than 60 days in the past roll to next year. Shown as an amber banner above the qty field and a
  `📅 DD/MM` chip on the row; written to the report as `Vencimiento mínimo`.

### 9.4 Timing
- `openDetail` stamps `openedAt` (every open), `firstOpenedAt`, `touches`. Confirm/faltante set
  `handleSec` (capped at `MAX_HANDLE_SEC` 300).
- `S.segments` — one per working session (`startAssembly`/resume open one; `showSummary`, `saveAndExit`,
  `exitKeepingPartial` close it). The gap between segments (e.g. overnight) is never counted.

### 9.5 Inventory semáforo
- Polls `picks` for **today's `fecha`** and the current `ronda` every `POLL_MS` (10 s) while the list is
  visible, plus after each own confirm, on load, and on tapping `N/N`. Incremental by `ts`.
- `disponible = inventario − consumed by OTHER hubs today`. Own hub's picks don't count.
  - No consumption and fewer than 3 "not found" reports → green (nothing shown), whatever the stock.
  - 🟡 `0 < disponible < solicitado`, or ≥ `FLAG_NOTFOUND_MIN` (3) assemblers reported not found.
  - 🔴 `disponible ≤ 0` — arithmetic only. Capped to 🟡 when the key is a name join (`norm:`), the
    inventory came from the file instead of today's baseline, or the baseline was uploaded after the
    first pick on that SKU (`invAmbiguo`).
- The open panel is never re-rendered by a poll. Nothing is disabled or reordered by a light.
- 🔁 contradiction: you marked `no se encontró` and someone else has a positive pick on that SKU today →
  row moves to the 🔁 section, the panel names who/where/when.
- Day rollover while open: picks reloaded from scratch for the new day; `S.results`, segments and the
  partial are untouched.
- `picks` unreachable → no lights, no errors.

### 9.6 Inventory baseline (`inventario_dia`)
Every upload merges the hub's `Inventario hub saliente` per SKU into `inventario_dia/{today}.json`; per SKU
the **latest upload wins** (even if lower). `itemInventario(item)` returns `{inv, fuente:'dia'|'archivo'}`.
`checkSalidaEnvio` warns if an uploaded order already has non-zero `Salida`/`Envío` (the semáforo assumes
assembly outflow isn't yet discounted in the snapshot).

### 9.7 Reserva, cierre and round 2
- **Reserva** = requested rows with zero inventory; never shown to assemblers. `📄 No surtido` downloads them
  from `pedido_completo`.
- **Cierre:** coordinator uploads Retool's *Registro de inventario* export → reduced to
  `{bc, nk, producto, unidad, final, recepcion, recepcionTs}` → `inventario_cierre/{date}.json`.
- **Revisar** (`revisarCierre`) per hub: outstanding = `solicitado − armado` (from the latest R1 report + all
  R2 reports, via `armadoMapForHub`). Candidates:
  - **Class A** — was reserva and `Final [AUTO] > 0` now.
  - **Class B** — was an activo still short, and `Recepción > 0` with `Actualización recepción` after the
    order upload (`parseMxTs` reads tz-less timestamps as CST).
  - Unmatched rows listed separately. Already-generated SKUs are skipped (idempotent).
- **Generar complemento** (blocked while an R1 partial exists) writes `orders/{slug}/{date}-r2.csv`
  (original columns, `Solicitud` = outstanding balance). It loads as `🔄 Complemento del {date}`,
  `S.ronda=2`, `S.orderDate={date}-r2`, `S._r1Armado` = R1 quantities.
- R2 report: only touched SKUs, first line `# COMPLEMENTO — capturar "Salida (kg/pz)"…`, extra columns
  `Armado en la mañana · Armado complemento · Salida (kg/pz)` (cumulative — the Retool field is a running total).

### 9.8 Metrics
- Sidecar from `computeOrderMetrics`: `minutosReloj` (Σ segments) and `minutosActivos` (minus inter-item gaps
  > `IDLE_GAP_MIN` 5 min) — both reported, never merged; SKUs/hr; median sec/SKU; counts and
  `% completo/parcial/sobrante/faltante/surtido`; `porArmador`; semáforo accuracy counters; `flags`.
- Flags: `CRUZA_DIA` · `MULTI_SESION` · `PAUSA_LARGA` (>15 min) · `MULTI_ARMADOR` · `PEDIDO_CHICO` (<10 SKUs) ·
  `INCOMPLETO` · `REPORTE_DIFERIDO` · `PEDIDO_VIEJO` · `SIN_TIEMPO` · `CERRADO_COORDINADOR` · `RECUPERADO`. Shown as
  words in the last column, Notas (`FLAG_META[f].corto`). Irregular rows are flagged, never dropped.
- **Two rates on screen:** `SKUs/hr reloj` (`skusHrReloj`) and `SKUs/hr app` (`skusHrActivo`; `minutosActivos` is labelled
  Min app). Reloj swings with pauses (rate vs idle share r = −0.67, median 23 % of the clock idle). App = gaps over 5 min
  between two confirms removed. Seg/SKU left the table (still in the CSV).
- ⚠ **`handleSec` / `seg_busqueda` / `segMedianoPorSku` before the 2026-11-06 deploy are unreliable.** `openedAt` is stamped with
  `serverNow()` but `computeHandleSec` subtracted it from `Date.now()`, so the phone's clock skew landed in every value and a
  slow phone clamped to 0 (16 of Daniel's 21 assemblies since 2026-10-20). Fixed: both sides are `serverNow()`. Old reports,
  picks and sidecars keep the bad values. Any duration must take both instants from `serverNow()`.
- Footer rates = total SKUs ÷ total hours (not mean of rates), only rows with `minutosActivos > 0`.
- **Errores (`loadErroresRecepcion`, 2026-11-06)** — reads MH Recibo's `rec_events` (anon SELECT, `area=abarrotes`,
  `cerrar` + `admin`), never writes there. Nothing is stored: rows get `m._rec = {fecha, lista}` in memory on each load,
  after the table has rendered; a failed read leaves `—` and a note. Latest state per session as MH Recibo's `listCerradas`.
  - **Match (`_matchRecepcion`):** Abarrotes is assembled one day and received the next morning. Among the hub's picks dated
    **before** the reception, within `REC_MAX_DIAS` (10), take the order covering the most lines of the envío file
    (`recibo/{cerrar.detalle.envio}`), at least `REC_MIN_COINCIDE` (80 %). Real data: 98–100 % for the right one, ≤15 % for any
    other. Below it nothing is attributed and the note counts it. A match is cached in `calii_rec_match` by event id.
  - **Only `enviado` and `recibido` are read from `cerrar.detalle.errores`.** A comes from `picks` (latest row per
    sku+ronda, rondas summed) and `clasificarErrores` redoes the origin, because receptions closed before MH Recibo's
    2026-11-06 fix stored `armado`/`origen` from that morning's assembly (both 2026-11-05 receptions have A=0 on every line).
  - **Types:** A=R≠E `captura` · A=E, R>E `de_mas` · A=E, R<E `faltante` · else `revisar` · exact −n/+n of one family =
    one `cruce`. Assembler errors = `faltante`, `de_mas`, `cruce`. Transport can't lose stock (tarimas are wrapped and
    the truck sealed), so a faltante is the assembler's. `captura` and `revisar` don't count.
  - **Who:** the armador of the sku's latest pick. Never picked → the assembly's only armador, else `Sin asignar`.
  - Receptions closed before 2026-11-03 have no `errores`: with differences they stay `—`. Rates divide only by assemblies
    with a reception. Fecha corta / dañadas from the reception are not counted (`cerrar` has totals, not lines).

### 9.9 Registration copilot (📋 on a report)
Parses the report, drops `Pendiente` rows, sorts **A–Z by product** (Retool is sorted the same way, so both
lists run together), splits into ⚠️ Revisar (Estado ≠ Completo, or a barcode exception) and ✅ Completos.
Each row: tick box + `Salida` + `Faltante`. Ticks persist per report. `⬇` exports `Producto, Salida, Faltante`.
Row keys `'r'+i` are assigned **before** the sort — keep it that way or saved ticks bind to the wrong product.
There is no comparison against what was actually typed into Retool.

### 9.10 Image DB
Masterview is the shared all-cities catalog, **uploaded only from Invoice Reader's admin screen**. Armado CH just reads
it from the public bucket `masterview` in this same project (`latest.json`, `version.txt`; no anon write policy).
Boot (`loadImageDB`): remove the old `calii_imgdb_cache` → `masterview/version.txt`, cached copy if the version matches,
else `latest.json` → if that fails, the last cached copy whatever its version → else the bundled `./imagedb.json`
(a full copy of `latest.json`; refresh it by hand when a deploy needs a newer offline floor). The old flat bundled file
is still accepted, because a phone's HTTP cache can hold it. The copy lives in Cache Storage `calii-masterview`, the
same name as Sorting Hub and MH Recibo, and `sw.js` keeps it across deploys.
Barcode entries are `{url, name, sku, c}`, name entries plain URLs: read them through `imgUrl()` / `imgName()`.
`detectSuspiciousBarcodes` only asks whether the key exists, so a known barcode with no image isn't suspicious.
Lookup (`getImgUrl`): bcKey → exact name → 📦. **No photo beats a wrong photo:** the first-word and prefix guesses are
gone, because products missing from Masterview got another product's photo. A barcode entry is also skipped when its
Masterview name shares no word with the order's name (`nameClash`; sizes, units and `IMG_FILLER` don't count, a shared
brand does), since a reused barcode is another product. `doUpload` logs how many rows of the full order clash, in the
console only: no UI, nothing blocked. An entry with no `url` falls through to the next step. **No city logic here:** `alt` and `hubCities` are
not read, and nothing is filtered or reordered by city (rule 2). The old `solcitudesarmado/imagedb/` files stay in the
bucket; nothing reads them.

### 9.12 Verificar captura (v2.3 Part F)
Catches misclicks made while typing salidas into Retool. The coordinator uploads each hub's Retool export **on that
hub's card** (same table as the order CSV with `Salida (kg/pz)` filled; it has no hub column).
- **The cross-check is a guard against the wrong file** (`vcUploadHub`): `sameOrderScore` against the hub's newest
  `VC_MATCH_ORDERS` (3) orders with a report. Best ≥ `CAPT_SAME_WARN` → compared against that order (if it's an older
  one, a toast says which). Otherwise → **"⛔ Archivo equivocado"** modal, nothing compared or saved, its button
  re-opens that hub's file picker; `detectCapturaOrder` names the hub the file seems to belong to, when one matches.
- `loadCapturaRefs(hub, od)` — order rows from `pedido_completo/{slug}/{date}.json` (order CSVs are deleted daily;
  falls back to the CSV), reports via `reportsForOrder` (newest R1 + all R2, summed → matches Retool's cumulative Salida).
- `compareCaptura(orderRows, reportRows, retoolRows)` — join `capKey` = `bcKey(cleanBC(barcode))` else `norm:name`:
  1. **Same order?** share of products whose `Solicitud (kg/pz)` is identical (long decimals). ≥ `CAPT_SAME_OK` 90 % ✅,
     ≥ `CAPT_SAME_WARN` 60 % ⚠, below ⛔ — then it is **not saved** (button "Guardar de todos modos") and the rows are
     hidden behind "ver la comparación de todos modos".
  2. **Capture, A vs R (exact; Kg ±0.01):** `diferente` (tagged *intercambiado con «X»* / *es el valor de «X» (renglón
     vecino)* / *un dígito de más o de menos* — neighbours checked in A–Z order and in the export's own order),
     `no_capturado` (A>0, R blank), `sin_armar` (R>0, A 0 or not assembled — e.g. a reserva row). **Only real
     mistakes:** a faltante left blank in Retool is fine (Jose, 2026-10-20 — faltantes don't need capturing).
  3. **Assembly, A vs S:** `asm` when Pz A ≥ `CAPT_PZ_X`·S (5) and ≥ S+`CAPT_PZ_MIN` (10); Kg 3× and +2 kg. Whole
     boxes reach 3.8× in real data, so normal sobrantes never trip it.
- Rows listed worst first (🔴, 🟠, ✅). `⬇ CSV` exports every row, each carrying `Hub` and `Pedido` (dd/mm/aaaa) so
  rows copied or forwarded elsewhere still say where to fix them. Saved to `verificaciones/` (only rows with a
  finding); Pedidos shows `☑️ Capturado` / `⚠️ Captura con errores (N)` / `⛔ Captura de otro pedido` next to the order
  badge, and the morning banner counts capturados (`verifSummary`, one `verificaciones/` listing per hub in stage 2).
- Validated 2026-10-20 on MH Contry 19/10 (fixtures/): 451/451 same order, 152/153 correct, Prispas armado 6 not typed;
  planted swap / neighbour / ×10 / wrong value / salida on a faltante all caught. Contry's file on the Cumbres card →
  "⛔ Archivo equivocado … solo 33 de 511 coinciden. Parece ser el archivo de MH Contry (pedido del 19/10)", nothing
  saved, "Subir otro archivo" re-opens the Cumbres picker. A non-Retool CSV → same warning.

### 9.13 Pasillos — Zapopan & Condesa split by aisle (2026-11-12)
Several assemblers work **the same order at the same time**, each on their own phone and aisles. `SPLIT_HUBS` (base names,
so carnes too).
**Two gates (carnes phase 5, 2026-11-12):** `isSplitHub(hub)` = the aisle picker / chip / aisle-filtered progress (Zapopan, Condesa,
both areas). `mergesCopies(hub)` = `isSplitHub` **or any carnes hub** = the merge: `loadPartialProgress`, `resumePartialSave`,
`syncSplitProgress` (+ its 20 s timer and the call after Iniciar) and `requestFinish`. So every carnes order merges every phone's
copy per product, with no picker (`S.aisles` null → "other aisles" is always empty and Finalizar behaves as before, except the
`Revisando el avance de los otros teléfonos…` toast and, offline, `Sin conexión — no pude ver…`). Reason: two phones working one
carnes order with no signal would otherwise lose one phone's work to newest-copy-wins when they sync. Aisle = letter of `Posición armado` (`itemAisle`, via `parsePos`); no position → `—` "Sin posición".
- **Only the view is split.** `S.items`/`S.results`, the partial and the report stay the whole order: **one report per
  order**, R1 columns and filename unchanged (the filename lists every armador, e.g. `…_Ana_Beto.csv`).
- **Merge** (`mergeResultsInto`): per product, keyed `skuKeyOf|Posición|occurrence` (`itemKeys`). Resolved beats pending;
  both resolved → later `confirmedAt` wins; never un-resolves. The product open on screen is never swapped (next sync takes
  it). `mergeSegments` adds the other phones' segments (this phone's open segment stays last — `closeOpenSegment` closes
  the last one), so minutes = person-minutes and overlap; `MULTI_ARMADOR` is set.
- **Sources:** `deviceCopies` = newest version file per device in `partials/{slug}/` (device from the filename; version
  files never change, so they're cached in `_devCopyCache`). Pruning already keeps each device's newest (§8.2).
- **When:** `syncSplitProgress` every `SPLIT_SYNC_MS` (20 s) while the list is visible (timer lives with the picks poll),
  once after Iniciar, and on Finalizar. A merge that changed something re-saves at once (`savePartialProgress('merged')`), so
  this phone's newest copy holds everyone's work. Setup and Continuar use `mergeCopiesIntoPartial` (local + every device).
- **Finalizar** (`requestFinish`): merges first; pending items in **other** aisles → modal `Faltan N productos de otros
  pasillos` listing them: `Guardar y salir` (default) or `Ver resumen de todas formas` (sends with `Pendiente`, as today).
  Offline: it says it couldn't see the other phones.
- After the report, `clearPartialSave` removes every device's versions (archive-first). A phone still working after that
  re-creates versions → the coordinator shows `🟡 Continuado después del reporte` (existing).
- Coordinator status (§8.2b) still reads the newest version only; with the 20 s merge it's close to the total, not exact.
- Tested 2026-11-12 on localhost, all Supabase stubbed (in-memory bucket, Contry 19/10 fixture as Zapopan): two phones,
  A–B on one and the rest on a crafted second-device copy; merge rules, resume card counts (30/152), Finalizar modal, one
  152-row report with per-row armador, respaldo + every version cleared. Contry unchanged (no picker, no timer).

### 9.11 Offline & service worker
`sw.js` is **network-first** for same-origin + cdnjs (online always gets the latest deploy; offline falls
back to cache). Precaches the shell, `imagedb.json`, the manual and PapaParse. Never intercepts `supabase.co`.
On activate it deletes every old cache except `calii-masterview` (§9.10).
`skipWaiting` + `clients.claim`. **Bump `CACHE_NAME` on every deploy that changes `index.html`.**
**Offline product photos (carnes phase 4):** the photo host (S3) sends **no CORS headers**, so photos can only be stored as
opaque responses, which Chrome counts as several MB each against the origin quota: 140+ of them could get the whole origin
(localStorage partials included) evicted. So they are **not** put in Cache Storage. `preloadOrderPhotos` loads each order's photos
while online, and offline they come from the browser's HTTP cache (`Last-Modified` 2024 → heuristic freshness of weeks; the SW's
`fetch()` uses that cache). Not proven with a real network cut: the browser pane can't go offline (2026-11-12). A photo that isn't
cached shows the placeholder, as before.
**Sync chip in carnes:** for the first 2 h without signal (`SYNC_CALM_MS`) it's calm (`is-calm`): `Sin señal desde HH:MM · N de M
guardados en este teléfono`; after that, the usual ink warning.
`beforeunload` warns when an order is open and you're not on the summary.

---

## 10. Report CSV

Round 1 columns (unchanged since v2 — **byte-for-byte stable; Retool registration depends on it**):
```
Hub, Armador, Fecha, Hora, Posición armado, Producto, Código en sistema, Código físico escaneado, Unidad,
Solicitado, Inventario CH, Armado, Verificación código, Estado, Vencimiento mínimo, Segundos en producto
```
- `Armador`, `Fecha`, `Hora` are **per row** (who resolved it and when); pending rows use the session
  assembler and the report time.
- `Estado` ∈ `Completo · Sobrante · Parcial · Faltante · Faltante (fecha corta) · Pendiente`
  (legacy nobc/wrongsys → `Parcial`).
- `Verificación código` ∈ `Confirmado · No disponible (ilegible) · Discrepancia — código físico ≠ sistema ·
  Sin código en sistema · No escaneado`.
- All cells quoted, CRLF. A BOM is added only on browser download (`triggerDownload`), not in the bucket.
- R2 adds three columns and a leading `#` comment line (§9.7).
- Filename stem `{finishDate}_{HH-MM}_{Armadores}` (armador slugs sorted and joined with `_`);
  `reportDisplayInfo` turns it into `HH:MM — Name` (legacy stems still parse).

---

## 11. Ground rules & settled decisions

From Jose, repeated across every planning session. Changes must not break them.

1. **No cheap exits or skips.** No bulk actions, no one-tap abandon. Faltante is two taps everywhere.
2. **The only assembler inputs are barcode and quantity.** Everything else is displayed.
3. **Advisory, never blocking.** Lights and warnings inform; they never disable, auto-skip or reorder.
   (The stale-list modal and the partial check are gates on *starting*, not on items.)
4. **Safety invariant.** Any assembly with ≥1 resolved item leaves a report or a resumable partial.
5. **Round 1 is sacred.** Its report shape, filename and registration step don't change.
6. **Measure before building**, and **facts, not forecasts** — when the app estimates, it shows the arithmetic.

Settled — don't relitigate without new data:
- Qty prefill → deferred (invites confirming an uncounted quantity).
- Testimony never makes 🔴; queue priority for the light rejected; websocket as source of truth rejected.
- Semáforo consumption is keyed on `fecha` (today), never `order_date`. `order_date` is for recovery only.
- Merging a corrected order file into an in-flight partial → **rejected** (a changed `Solicitud` silently turns
  a correct sobrante into an unflagged parcial). Use `Subir sin borrar el progreso` + a complemento instead.
- Consolidated R1+R2 report → rejected (R1 is registered immediately; it would double-count).
- Any automated write into Retool → impossible by design (no connection or permission). Scripted UI filling
  was rejected.
- Bucket UPDATE policy as a substitute for versioned partials → rejected (it can be added *as well*, not instead).

---

## 12. Known issues & unverified

Found while reading the code on 2026-10-20. None fixed yet.

**Safety / recovery gaps**
1. Older partials become invisible to assemblers when a newer order date is uploaded (§8.2). **Mitigated (v2.3):**
   the upload stop warns before it happens, and 🗂 Respaldos lists every partial of a hub (view, close, restore).
2. ~~🛟 recovery needs the order CSV~~ — **fixed (v2.3 Phase 4):** falls back to `pedido_completo` (R1).
3. **The 🛟 card doesn't block Iniciar armado**, so a fresh start buries recoverable work.
4. ~~Order 🗑 checks nothing~~ — **fixed (v2.3 Phase 5):** pre-flight + typed BORRAR when work is attached (§8.2c).
5. ~~Remote partial writes have no retry~~ — **fixed (v2.3 Phase 7, D5).**
6. ~~Local partials never cleaned up~~ — **fixed (v2.3 Phase 7, D6):** finished orders older than 7 days.
7. The legacy flat partial fallback is still read (the v2.2 plan said to drop it after 30 days).

**Date-equality assumptions (report filename date ≠ order date)**
8. **Fixed for new reports (v2.3 Phase 1):** names now start with the order date (Jose approved the change).
   Still true for **pre-v2.3** reports finished on a later day than their order: `hasReportForOrderDate` /
   `armadoMapForHub` match `name.startsWith(orderDate)`, so those old multi-day reports are not found (🛟 can be
   offered for them; Revisar can over-propose). Ages out with the old files.

**Round-2 inconsistencies**
9. **Fixed (v2.3 Phase 1):** every caller uses `latestOrderFile()`. The coordinator row shows `· 🔄 R2` and a
   separate `🗑 R1` / `🗑 R2`. (Before: `localeCompare` ranked the R1 file first, so 🗑 deleted R1 while
   assemblers loaded the r2.)
10. **Verified 2026-10-20:** `picks.order_date` is a `date` column. `recordPick` sends `S.orderDate`
    (`2026-09-11-r2`); Postgres stores `2026-09-11`, and a query filtering on `…-r2` is coerced the same way and
    matches. So R2 recovery works by accident; `ronda` is what actually separates R1 from R2 picks. Don't rely on
    the coercion: send/query the bare date + `ronda`. **Fixed (v2.3 Phase 1):** `recordPick`, recovery queries and
    `partial_events` send `bareOrderDate()`.

**Overwrite-without-delete**
11. **Handled (v2.3 Phase 1):** `doUpload` (order CSV + `pedido_completo`), `generarComplemento` and `uploadCierre`
    use `sbReplace` (upsert, then delete-then-insert on a 4xx; the replaced order is kept as a respaldo). Whether
    a plain upsert would have failed is still unverified (11e), but the code is now correct either way.

**Row limits**
11b. **Verified 2026-10-20: max rows = 1000** (`picks` holds 22,256 rows; an unpaged query returns 0–999).
    Daily picks across all hubs ran 442–870 in mid-October (870 on 20/10), so the cap is close. No `pgSelect`
    paginates; day-wide queries will truncate silently: `loadPicks` (self-heals over a few polls, since each poll continues from the last
    `ts`), the `cantidad=gt.0` "positives" queries behind desmentido detection and the faltantes CSV (do **not**
    self-heal), and any future cross-hub query. **Fixed (v2.3 Phase 1):** every day-wide picks query uses
    `pgSelectAll`. Only the `limit=1` existence check stays on `pgSelect`.

**How the bucket is actually used (observed 2026-10-20)**
11c. **The coordinator deletes each day's order.** Every hub had exactly one file in `orders/` (today's); Condesa
    and Zapopan had none. So order 🗑 is a daily routine, and anything needing an older order must read
    `pedido_completo/` (Contry: 42 days kept), not `orders/`.
11d. **Finished orders get resumed (resurrected partials).** `partials/mh-contry/` held files for 13/10 and 08/10
    whose every confirmed product predates the order's report (last confirm 12:57 vs report 13:27; 9:56 vs 10:36),
    but were **saved hours after** the report: the 13/10 one shows a new segment by "Rangel" at 15:56. Someone
    resumed an already-finished order — a stale local or remote copy offered the "Continuar" card — and
    `resumePartialSave` re-saved it at once. The sweep now archives these (judged on last `confirmedAt`).
    **Fixed (v2.3 Phase 3):** `checkForPartialSave` now asks `reportsForOrder` first and, for a finished order with no
    later work, shows "✅ Este pedido ya se terminó" instead of "Continuar" and archives the leftover.
    The 14/09-r2 partial is different: a complemento with no R2 report — genuinely unfinished.
11g. **Stale resume card (2026-10-21, MH Contry).** Ángel's phone loaded the resume card at ~09:34 while Daniel
    was at 82/191, and tapped Continuar at 11:34 — after Daniel had reached 113/191 on his phone. `resumePartialSave`
    used the 2-hour-old copy, so its saves (82/191) became the newest versions and the coordinator showed 82; Daniel's
    113 copy (`2026-10-21__1792599437043_36.json`) was 3 saves from being pruned. **Fixed (v2.3):** Continuar re-checks
    the server (§7.2) and pruning keeps each device's newest copy (§8.2). Not fixed for most hubs: two phones genuinely working at
    the same time still each continue their own copy — newest-by-`savedAt` wins on the next load, no per-item merge.
    **Zapopan/Condesa and every carnes hub have the per-item merge (Pasillos §9.13, `mergesCopies`).**
11e. Re-upload overwrite (item 11) is still unverified: no order file shows `updated_at > created_at`, so no
    same-day overwrite has ever succeeded — or none was tried.

**Testing incident (2026-10-20)**
11f. During v2.3 testing the editor auto-opened `index.html` as a `file://` tab in the browser pane, which runs the
    local code against production with no write stub. The coordinator was opened in it and the Phase 1 sweep really
    archived + deleted Contry's 13/10 and 08/10 leftover partials. Both are preserved in `respaldos/mh-contry/`
    (`…__terminado.json`, 151/174 and 96/130, all work pre-dating their reports). Lesson: test only in the
    stubbed `http://localhost:8080` tab and close any `file://` tab after edits.

**Docs**
12. `manual/manual-armado-ch.md` predates v2.2: it still says "Nuevo armado" (now "Empezar de cero" with a
    danger modal) and doesn't mention 🛟 Recuperar, "Verificando progreso…", "Subir sin borrar el progreso",
    the summary sort/filter, or the clock warning.
13. `manual/manual-armado-ch.pdf` is stale; regenerate from the in-app ⬇ PDF or delete it.

---

## 13. Backlog

Next (v2.3, being planned):
- Bigger safety net for assembly saving; cautious order deletes; a coordinator recovery console listing every
  partial and recoverable assembly across hubs and dates (closes §12 items 1–4, 8).
- UX edits (to be specified).
- ~~Retool capture verification~~ — built (v2.3 Part F, §9.12).

Deferred (v3), with reasoning in `armadoCH-v2-plan.md` §6:
- Prefilled quantity (only if data shows qty entry is a top-3 time sink).
- Parallel multi-assembler picking (needs real-time claim locking; `picks` is the foundation).
- Collapsing UNAVAIL/WRONGSYS.
- Automatic round-2 generation; Realtime as a speed layer over the poll.
- Retool live inventory (read-only) to replace the cierre upload.

Open questions for Jose:
- What time is the closing-inventory export pulled? (Assumed ~17:00.)
- Should the report filename carry the order date (§12 item 8)? That touches R1's "sacred" filename.
