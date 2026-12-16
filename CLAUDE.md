# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.
Machine-specific setup (bench path, local site URL/credentials) lives in `CLAUDE.local.md`, which is
gitignored — see that file if you need to run bench commands or hit the local ERPNext site.

## Project State

Implementation is underway. **Do not assume any step is done or pending from memory — always check GitHub
first:**

```bash
gh issue list                  # open issues = pending work; closed = done
gh pr list --state all         # legacy PRs (the PR workflow has been dropped — see Branch Workflow)
git branch -r                  # unmerged phase-<N>-* branches = in-progress / awaiting review
git log --oneline -20          # recent commits for context
```

`docs/IMPLEMENTATION_PLAN.md` is the **ordered** source of truth for what needs to be built (Step 0 →
Step 16). "Each step depends on the ones before it. Do not reorder." Treat `docs/ARCHITECTURE.md` as the
source of truth for data flow and schema details; treat `docs/DEPLOYMENT.md` as the source of truth for
auth/deployment when those steps come up.

---

## Branch Workflow

**Every phase of remaining work must follow this workflow without exception.**

### Rules

1. **Never commit directly to `main`** for any new feature or phase work. Create a dedicated branch first.
2. **Branch naming** — `phase-<N>-<short-slug>`, e.g. `phase-3-pipeline`.
3. **Check with the user before every `git commit`.** Make the edits, show what will be staged, and wait
   for an explicit go-ahead. This holds even for doc-only changes and even when the underlying edit was
   already approved. Approval of the *task* ("do #N") is not approval of the *commit*.
4. **`git push` is a separate go-ahead** — don't push a branch until the user asks.
5. **No pull requests.** The PR route has been dropped — branch, commit (once approved), push (once
   asked), and leave the branch for the user to review and merge. No `gh pr create`, no PR template.
6. **Do not merge to `main`** yourself unless the user explicitly says "merge" for the branch in front
   of you; that approval doesn't roll forward to the next branch.

### Cross-referencing on GitHub

- **Commit → Issue**: include `Refs #<N>` or `Closes #<N>` in the commit message body when the commit
  addresses an open issue. `Closes` auto-closes on merge; `Refs` links without closing.
- **Issue updates**: when posting a progress comment on an issue, include the branch name so the issue
  thread tells the full story.

### Roadmap tracking — issue #17

**Issue #17** (`📍 Project Roadmap`) is the single source of truth for overall progress. Keep it in sync:

- **When a step-level issue is closed**: the checkbox in #17 auto-ticks if the issue number is listed
  there — no manual edit needed. But do post a comment on #17 noting what shipped and referencing the
  commit SHA and branch.
- **When a commit lands on a phase branch**: if it completes a step, close the corresponding step issue
  (`gh issue close <N> --comment "Completed in <sha> on branch <branch>"`); #17's checkbox updates
  automatically.
- **When a phase is fully done**: post a summary comment on #17 (e.g. "Phase 3 complete — all checkboxes
  ticked, merged in <sha>") and update the phase heading in #17's body to add ✅
  (`gh issue edit 17 --body "$(gh issue view 17 --json body -q .body | sed ...)"` — or edit via the
  GitHub UI if the sed approach is fragile).

### Workflow checklist (per phase)

1. Check GitHub state: `gh issue list` + `git branch -r` + `gh issue view 17`
2. `git checkout -b phase-<N>-<slug>` from latest `main`
3. Implement the step(s) for this phase
4. Show the user the diff and get an explicit go-ahead, then commit with `Refs #<step-issue>` or
   `Closes #<step-issue>` in each commit message body
5. `git push -u origin <branch>` once the user asks
6. Post a comment on issue #17 with the branch name and what shipped
7. Leave the branch for the user to review and merge

---

The commands to use:

```bash
# Run the API
uvicorn api.main:app --reload

# Run the frontend
streamlit run frontend/app.py

# Start infra (Qdrant + Langfuse + Postgres)
docker compose up qdrant langfuse postgres -d

# Trigger a full ingest
curl -X POST http://localhost:8000/ingest/full -H "X-Admin-Secret: <ADMIN_SECRET>"

# Lint
ruff check .

# Tests (must run with no network — OpenAI/Qdrant are mocked)
pytest tests/

# Single test
pytest tests/test_chunker.py::test_name -v

# RAGAS evaluation
python evaluation/evaluate.py
```

## Architecture

A RAG system that answers natural-language contract questions grounded in ERPNext (Frappe) data.

```
ERPNext --REST API (full ingest) / Webhooks (incremental)--> Ingestion --> Qdrant --> Retrieval --> Pipeline --> FastAPI --> Streamlit
                                                                                                         |
                                                                                                      Langfuse (tracing)
```

**Layers** (see `docs/ARCHITECTURE.md` for full diagrams):

- **Ingestion** (`ingestion/`): `erpnext_client.py` (async httpx wrapper around Frappe REST API) →
  `document_parser.py` (HTML stripping via BeautifulSoup, PDF extraction via pypdf, struct→NL serialization)
  → `chunker.py` (`RecursiveCharacterTextSplitter`, `chunk_size=512`/`chunk_overlap=64`) → `embedder.py`
  (`EMBEDDING_MODEL`, default `text-embedding-3-small`, batched). `webhook_handler.py` is the incremental
  re-indexing entry point.
- **Retrieval** (`retrieval/`): `vector_store.py` (Qdrant wrapper) + `hybrid_search.py` (BM25 in-memory
  index fused with Qdrant vector search via Reciprocal Rank Fusion, `k=60`) + `reranker.py`
  (`cross-encoder/ms-marco-MiniLM-L-6-v2`, lazy singleton, loaded once at startup).
- **Pipeline** (`pipeline/`): `query_rewriter.py` (HyDE or step-back rewriting, controlled by
  `QUERY_REWRITE_STRATEGY`, on `REWRITE_MODEL` / default `gpt-4o-mini`) → `query_pipeline.py`
  (orchestrates rewrite → embed the rewritten text once → metadata filter extraction → hybrid
  search top-20 → rerank top-5 → `OPENAI_MODEL` generation, default `gpt-4o`, with required source
  citations). The query is embedded once (in the rewriter) and the vector is passed into hybrid
  search, so the dense leg does not re-embed it (#138). Every step is a Langfuse child observation —
  `rewrite`, `embed_query` and `generate` are `generation`s (token cost tracked; `rewrite` is
  omitted for `QUERY_REWRITE_STRATEGY=none`), the rest plain spans. `OPENAI_MODEL`/`REWRITE_MODEL`/`EMBEDDING_MODEL` are centralized in
  `config.py` (see `docs/ARCHITECTURE.md` § Model Configuration).
- **API** (`api/main.py`): `POST /query`, `POST /webhook/erpnext`, `POST /ingest/full` (background task,
  `X-Admin-Secret`-gated), `GET /health`. Startup hook ensures the Qdrant collection exists, rebuilds the
  BM25 index from Qdrant, and warms the reranker.
- **Frontend** (`frontend/app.py`): Streamlit chat UI with supplier/doctype/date/status filters in the
  sidebar; calls the API over `httpx`.

### Indexing strategy

Both ingested doctypes (Contract, Terms and Conditions, + Contract's attached PDFs) are unstructured
text: HTML-stripped, then split via `RecursiveCharacterTextSplitter`; each chunk carries
`chunk_index`/`total_chunks` for reconstruction.

### Qdrant payload & idempotency

Point ID is deterministic: `uuid5(NAMESPACE_DNS, f"{docname}:{chunk_index}")`. This makes upserts idempotent
— re-ingesting a document overwrites its existing points instead of duplicating them. Payload includes
`source_doctype`, `docname`, `supplier`, `supplier_group`, `start_date`, `end_date`, `status`, `company`,
`chunk_index`, `total_chunks`.

### Incremental indexing (webhooks)

ERPNext fires webhooks on `on_submit`/`on_update`/`on_update_after_submit`/`on_cancel` for `Contract`
and `Terms and Conditions` (`on_update_after_submit` covers `allow_on_submit` field edits, e.g.
`is_signed`, made after submit — see `docs/DEPLOYMENT.md` § Future Enhancements for the fix history).
The handler: verify `X-Frappe-Webhook-Signature`
(HMAC-SHA256) → fetch full doc via `ERPNextClient` → `delete_by_docname` → re-run parse → chunk → embed →
upsert → rebuild BM25 index. No full re-index is needed for routine updates. Both re-indexing paths
(webhook + full ingest) emit Langfuse traces via `ingestion/tracing.py` — `embed` is a `generation`,
so ingestion embedding cost is tracked (see `docs/ARCHITECTURE.md` § Observability).

### Query pipeline order

1. `QueryRewriter.rewrite_text()` — HyDE (default) writes a hypothetical answer document instead of the
   raw query, improving recall for abstract questions; step-back rewrites the question at a higher
   abstraction level instead. Chat-only, on `REWRITE_MODEL` (default `gpt-4o-mini`), not `OPENAI_MODEL`.
2. `QueryRewriter.embed()` — embeds the rewritten text once. The vector is threaded into
   `HybridSearch.search(query_vector=...)` so the dense leg does not embed the same string again (#138).
3. Metadata filter extraction (pure keyword heuristic — doctype/status only, no LLM call, no date-range
   parsing) from the original question. The keyword vocabulary lives in `pipeline/constants.py`
   (`METADATA_FILTER_DOCTYPE_KEYWORDS` / `METADATA_FILTER_STATUS_KEYWORDS`), env-overridable per client.
4. `HybridSearch.search()` — BM25 + Qdrant vector search in parallel, fused via RRF, top-20.
5. `Reranker.rerank()` — cross-encoder scores all 20 `(query, chunk)` pairs, returns top-5.
6. GPT-4o generation with a system prompt that requires `[docname]`-style citations per claim and forbids
   answering outside the provided context.

### Security invariants

- ERPNext API key/secret stay server-side; the webhook endpoint is the only externally reachable path and
  it's HMAC-protected.
- `/ingest/full` requires `X-Admin-Secret`.
- Qdrant filter expressions are built programmatically — never interpolate raw user input into them.

## Deployment

A release is one container image: a `v*` tag on `main` (matching `pyproject.toml`'s version) makes
CI build it and push `ghcr.io/arunjoyt/contract-intelligence:<version>`. `app` and `frontend` run
the same image (CPU-only torch, reranker baked in). `deploy/compose.yml` is an example that runs a
release with every port on `127.0.0.1`; it is not a tested deploy for any one host. The repo names
no hosting provider, instance type, region, or server address — the host supplies the HTTPS proxy,
hostnames, secrets and backups (`docs/DEPLOYMENT.md` § "What a host must give";
`docs/adr/0003-one-image-any-host.md`). `docker-compose.yml` is for local dev and builds from source.

Two access-control options are documented in `docs/DEPLOYMENT.md` — pick based on ERPNext hosting:

- **Option A (Frappe custom app)**: native ERPNext desk integration; a `@frappe.whitelist()` method checks
  `frappe.get_roles()` and calls the FastAPI backend (bound to `127.0.0.1:8000`, loopback-only) using a
  short-lived HMAC token. No separate login. Requires bench access (not available on ERPNext SaaS).
- **Option B (standalone + OAuth2/JWT)**: separate app, "Login with ERPNext" via OAuth2 Authorization Code
  + PKCE; FastAPI exchanges the code, fetches roles, mints an 8-hour JWT. Works with any ERPNext hosting,
  no custom app install. Role changes apply at next login only.

Allowed roles in both options: `Purchase Manager`, `Purchase User`, `Accounts User`, `System Manager`.

`docs/DEPLOYMENT.md`'s "What was built — Option B" table maps these auth additions onto
`IMPLEMENTATION_PLAN.md` Steps 12/13/15 — consult it before modifying those steps.

## CI

GitHub Actions:

- `.github/workflows/ci.yml`: `ruff check .` and `pytest tests/` on every branch push (tests run
  with no network — OpenAI and Qdrant are mocked).
- `.github/workflows/release.yml`: on a `v*` tag — checks the tag is on `main` and matches
  `pyproject.toml`, calls `ci.yml`, builds the image, smoke-tests `GET /health` (Hugging Face
  offline), pushes to GHCR, and optionally sends a release event to `vars.DEPLOY_REPOSITORY`
  (token in `secrets.DEPLOY_TOKEN`).

RAGAS evaluation is **not** in CI — it's a manual local run (`python evaluation/evaluate.py`,
`--split dev|test|all`) against a populated Qdrant collection. `evaluation/results.baseline.json`
is the committed reference (frozen against `--split test`); refresh it deliberately (in the same
branch / commit) when a pipeline change is meant to move the numbers. See `docs/ARCHITECTURE.md` §
Evaluation. The dataset is 92 entries with a dev/test split (#112); an automated gate stays off
the table regardless — the LLM judge is too noisy to threshold, and re-ingest-only changes
(chunking, parsing) never show up in it.
