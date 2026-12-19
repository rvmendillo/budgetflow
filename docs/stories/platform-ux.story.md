# Story: Decluttered UI, public REST API and paid licensing (0.30.0)

## Status
Ready for Done (QA gate: CONCERNS, see QA Results)

## Story
**As** the owner of BudgetFlow,
**I want**:
- a cleaner app where every feature is easy to find;
- a public, production-grade REST API;
- a way to sell Pro features and API access through the app,

**so that** I and paying users get a focused app, and developers can build on the engine.

## Acceptance Criteria
1. **AC1 – Navigation.** Tabs are Home · Records · Insights (Overview/Review/Breakdown) · Plan (Budgets & goals/Forecast) · More. More is grouped into sections, every row has a subtitle, and search covers every screen.
2. **AC2 – Home.** Hero with 3 metrics, a "Needs attention" card (≤ 3 items) and the dashboard, then 3 recent records. Other cards are opt-in via Customize Home.
3. **AC3 – Forecast.** A plain-language summary sentence. Scope moves into a menu, details sit in a disclosure, and warnings collapse. A Cash/Crypto switch replaces the separate link.
4. **AC4 – REST API.**
   - Endpoints: `/v1/forecast`, `/v1/analytics` and `/v1/crypto/forecast`, served by the Swift engine (`bfengine`).
   - API keys: hashed, scoped, revocable.
   - Limits: per-plan rate limits and monthly quotas, answered with 429 and Retry-After.
   - Request handling: idempotency keys, structured errors with a request id, 1 MB body cap.
   - Operations: health/readiness checks, OpenAPI 3.1 spec and `/docs`.
5. **AC5 – Selling.**
   - Stripe Checkout and a signature-verified, de-duplicated webhook.
   - Ed25519 license tokens: issued after payment, refreshed while active, expired after a 7-day grace.
   - In the app: a paywall, license activation by deep link or paste, and a Developer API key manager.
6. **AC6 – Free/personal builds.** A build without a seller key unlocks everything. The free tier keeps import, records, insights, budgets and the statistical forecast. Pro gates the ML models, crypto forecast, widgets, local API and Wallet live sync.
7. **AC7 – Tests.** Core, server and UI tests cover the above.

## Tasks
- [x] T1 Core: `EngineAPI` + `bfengine` executable (AC4)
- [x] T2 Core: `License`, `Entitlement`, `ProFeature`, `LicenseVerifier`; `ModelCatalog.statistical`; `homeSections` (AC5, AC6)
- [x] T3 Server: `platform/` (db, plans, license, billing, ratelimit, engine, routes, openapi.json, docs.html); wired into `app.js`; graceful shutdown (AC4, AC5)
- [x] T4 App: `LicenseStore` (CryptoKit verify, Keychain, refresh), `PaywallView`, `LicenseView`, `ProGate`, `DeveloperAPIView` (AC5, AC6)
- [x] T5 App: `FeatureCatalog` + grouped, searchable More; `InsightsHubView`; `PlanHubView`; `WidgetsAutomationView` split from Customize (AC1)
- [x] T6 App: Home declutter + `NeedsAttentionCard` + `HomeSectionsEditor` (AC2)
- [x] T7 App: Forecast summary sentence, scope menu, details disclosure, collapsed notes, Cash/Crypto switch (AC3)
- [x] T8 Docs: `docs/api.md`, `docs/selling.md`, `.env.example`, multi-stage Dockerfile; CI on Node 22 (AC4, AC5)
- [x] T9 Tests: `PlatformTests.swift`, `server/test/platform.test.js`, UI test path update (AC7)

## Dev Agent Record
### Debug Log
- `node:sqlite` prints an ExperimentalWarning on Node 22. Only that warning is filtered.
- An oversized body made the client hang because the server answered before the upload finished. The server now drains up to 16 MB, then answers 413.
- `ModelReport` dictionary literals confused the type checker inside `map`. Fixed with an explicitly typed closure.
- `if let (a, b) = …` is not valid Swift. Rewritten.
- The app target can't be compiled on Linux, so macOS CI is the compile check.

### Completion Notes
- Personal builds stay fully unlocked. The public repo has no seller key, so nothing changes for the owner's current use.
- The license store URL and public key come from build settings (`BF_STORE_URL`, `BF_LICENSE_PUBLIC_KEY`, `BF_LICENSE_KEY_ID`).
- License pickup after checkout works by Stripe session id for 24 h. There is no email-based restore; it would need an email provider.

### File List
- **Core:**
  - `Package.swift`;
  - `Sources/BudgetFlowCore/API/EngineAPI.swift`;
  - `Sources/BudgetFlowCore/Licensing/License.swift`;
  - `Sources/bfengine/main.swift`;
  - `Forecast/ForecastModels.swift`;
  - `Model/Models.swift`;
  - `Tests/BudgetFlowCoreTests/PlatformTests.swift`.
- **Server:**
  - `src/platform/*`;
  - `src/app.js`, `src/index.js`;
  - `scripts/keygen.js`;
  - `test/platform.test.js`;
  - `package.json`, `Dockerfile`, `.env.example`, `README.md`.
- **App:**
  - new files: `Store/LicenseStore.swift`, `Support/LicenseKeys.swift`, `Support/FeatureCatalog.swift`, `Views/PaywallView.swift`, `Views/DeveloperAPIView.swift`;
  - edited views: `RootView`, `MoreView`, `HomeView`, `InsightsView`, `ForecastView`, `CryptoForecastView`, `CryptoView`, `DashboardViews`;
  - `Store/FinanceStore.swift`, `BudgetFlowApp.swift`, `Info.plist`.
- **Other:**
  - `AppUITests`;
  - `project.yml`;
  - `.github/workflows`;
  - `docs/api.md`, `docs/selling.md`.

### Change Log
| Date | Version | Change |
|---|---|---|
| 2026-12-19 | 0.30.0 | UI declutter, public REST API, licensing and Stripe |

## QA Results
**Gate:** CONCERNS — `docs/qa/gates/platform-ux.yml`

### Traceability
| AC | Evidence |
|---|---|
| AC1 | UI test: Insights segments, Plan › Forecast segment, More search "import" → `moreImport` |
| AC2 | Manual and UI screenshot `02-home`. No automated assertion on the attention logic. |
| AC3 | UI test reaches `forecastCenter` and `calculationLink` in the new layout |
| AC4 | `platform.test.js`: openapi routes, keys, scopes, revoke, rate limit/quota 429, idempotency, validation, 413. Real `bfengine` end-to-end test. `EngineAPITests`. |
| AC5 | `platform.test.js`: checkout → webhook → license → verify; tampered/stale/duplicate webhooks; cancellation + grace; forged tokens. `LicenseTests`. |
| AC6 | `LicenseTests` (entitlement mapping, owner). `allows()` returns true without a seller key, which is the default in CI. |
| AC7 | Core 123 tests and server 26 pass locally. CI compiles and runs the app plus UI tests. |

### Findings
| # | Sev | Finding | Status |
|---|---|---|---|
| 1 | High | Selling with a third-party signing certificate is unsafe and against Apple's terms. | Documented prominently in `docs/selling.md` and the reply. Not solvable in code. |
| 2 | High | An oversized request hung the connection. | Fixed: drain, then 413. |
| 3 | Medium | No email-based license recovery. A buyer who loses the success page after 24 h needs support. | Accepted for now. Follow-up: magic-link email via a provider. |
| 4 | Medium | The in-memory rate limiter is per process, so multiple replicas multiply the limit. | Accepted: single instance. Move to SQLite/Redis buckets when scaling. Quotas are already in SQLite. |
| 5 | Medium | The Docker image isn't built in CI. The Swift 6.0 base image and static stdlib are unverified. | Follow-up: add a Linux docker build job. |
| 6 | Low | `node:sqlite` is experimental on Node 22 (stable in 24). | Accepted: engines ≥ 22.5. Plan an upgrade to Node 24 LTS. |
| 7 | Low | The attention card's bill detection uses the recurring detector, so it can miss irregular bills. | Accepted. |
| 8 | Low | The client can't detect jailbreak tampering with the offline license check. | Accepted: server-side features (API) are enforced on the server. |

### Security
- Secrets are only env vars, and `.env` is git-ignored.
- API keys are stored as SHA-256 hashes and compared in constant time.
- Licenses are Ed25519 signed and checked against the key id.
- The webhook uses HMAC-SHA256 with a 5-minute tolerance and de-duplicates events.
- The success page has a strict CSP and only allows the deep-link scheme.
- Log lines contain no request bodies.
