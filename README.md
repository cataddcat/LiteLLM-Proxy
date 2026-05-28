# LiteLLM Failover Proxy + Continue (VS Code) — Setup from Scratch

Local OpenAI-compatible proxy at `http://localhost:4000/v1` that serves **two client patterns**:

1. **Smart router pattern** (Continue.dev, simple clients) — call alias `hybrid-free-llama`; LiteLLM does simple-shuffle across 5 free providers + auto-fallback to Together AI (paid).
2. **Pass-through pattern** (MiroFish pool router and other clients that pick providers themselves) — call per-provider aliases like `groq-llama-70b`, `sambanova-llama-70b`, etc. Each alias maps 1:1 to a single provider; no shuffle, no fallback. The client owns routing.

Plus `kaggle-llama` / `kaggle-local` for slow bulk jobs (Kaggle self-hosted).

This document is a **disaster-recovery guide**: assume nothing exists, rebuild end-to-end.

---

## 1. Architecture

```
                   Continue (VS Code)
                          │
                          │ OpenAI-compat
                          ▼
              ┌─────────────────────────┐
              │  LiteLLM Proxy          │
              │  localhost:4000         │
              │                         │
              │  ┌─ hybrid-free-llama ──┴─┐
              │  │   simple-shuffle       │
              │  │   ├── Groq            (30 RPM,  100K TPD)
              │  │   ├── SambaNova       (30 RPM,  no TPD cap)
              │  │   ├── Cerebras        (30 RPM,  1M tok/day)
              │  │   ├── OpenRouter      ( 5 RPM,  50 RPD free)
              │  │   └── Gemini Flash    (15 RPM,  1000 RPD)
              │  │   cooldown 600s on fail, retries 5
              │  └─ fallback ─► together-paid  ($0.88/M, $5 free credit)
              │                                                       │
              │     kaggle-local (bulk only, ~1-2 tok/s, URL rotates) │
              └────────────────────────────────────────────────────────┘
```

**Why this exists:** free LLM APIs each have low rate limits or quotas. Aggregating five behind one router gives effective throughput close to a paid plan. Together AI is the safety net when all five are cooling down. Kaggle is for slow bulk jobs only.

---

## 2. Prerequisites

| Item | Version | Notes |
|---|---|---|
| Windows | 10/11 | Tested: Windows 11 IoT LTSC 2024 |
| Python | 3.12 | 3.11+ works, 3.12 recommended |
| `uv` | latest | `pip install uv` or `winget install astral-sh.uv` |
| VS Code | latest | For Continue extension |
| Continue extension | latest | From VS Code Marketplace |

---

## 3. Bootstrap the proxy

### 3.1 Create project directory + venv

```powershell
cd d:\_Projects
mkdir LiteLLM-Proxy
cd LiteLLM-Proxy

uv venv --python 3.12
.\.venv\Scripts\Activate.ps1
uv pip install "litellm[proxy]>=1.55.0"
```

### 3.2 Get API keys (free tiers)

Sign up at each, copy the API key:

| Provider | Sign-up URL | Free tier | Used by |
|---|---|---|---|
| Groq | https://console.groq.com/keys | 100K TPD, 30 RPM | hybrid-free-llama, `groq-llama-70b` |
| SambaNova | https://cloud.sambanova.ai/apis | No TPD cap, 30 RPM | hybrid-free-llama, `sambanova-llama-70b` |
| Cerebras | https://cloud.cerebras.ai | 1M tokens/day | hybrid-free-llama, `cerebras-llama-70b` |
| OpenRouter | https://openrouter.ai/keys | 50 RPD free models; 1000 RPD with $10+ credit | hybrid-free-llama, `openrouter-llama-70b` |
| Google AI Studio (Gemini) | https://aistudio.google.com/apikey | 15 RPM, 1000 RPD | hybrid-free-llama, `gemini-flash` |
| GitHub Models | https://github.com/settings/tokens (Fine-grained PAT, "Models: read") | ~150 RPD (gpt-4o-mini) | `github-gpt4o-mini` |
| Together AI (paid) | https://api.together.xyz/settings/api-keys | $5 free credit on signup | hybrid-free-llama fallback, `together-llama-70b` |
| Cohere (experimental) | https://dashboard.cohere.com/api-keys | trial credits | `cohere-cmd-r-plus` |
| Mistral (experimental) | https://console.mistral.ai/ | trial credits | `mistral-small` |
| DeepSeek (experimental) | https://platform.deepseek.com/ | pay-per-use | `deepseek-coder` |

Optional — Kaggle bulk model: only needed for non-interactive batch jobs. Skip unless you have an existing Kaggle notebook running Ollama + Cloudflare tunnel.

### 3.3 `.env`

Copy `.env.example` to `.env` and fill in keys:

```dotenv
GROQ_API_KEY=gsk_...
SAMBANOVA_API_KEY=...
CEREBRAS_API_KEY=csk-...
OPENROUTER_API_KEY=sk-or-v1-...
GEMINI_API_KEY=AIza...
TOGETHER_API_KEY=...

# Optional bulk path — leave defaults if not using Kaggle
KAGGLE_API_KEY=12345
KAGGLE_BASE_URL=https://example-tunnel.trycloudflare.com/v1

# Master key — clients (Continue) send this as Bearer token
# Generate a fresh one with:
#   python -c "import secrets; print('sk-localproxy-' + secrets.token_hex(8))"
LITELLM_MASTER_KEY=sk-localproxy-CHANGE-ME
```

**`LITELLM_MASTER_KEY`** is the password between Continue and your local proxy. Pick anything — only your machine sees it. Copy the same value into Continue's config (Section 5).

### 3.4 `config.yaml`

Recreate from this template (matches the working config in this repo):

```yaml
model_list:
  # ── 5 free providers, all aliased "hybrid-free-llama" ───────────
  - model_name: hybrid-free-llama
    litellm_params:
      model: groq/llama-3.3-70b-versatile
      api_key: os.environ/GROQ_API_KEY
      rpm: 30
    model_info: { id: groq-llama-3-3-70b }

  - model_name: hybrid-free-llama
    litellm_params:
      model: sambanova/Meta-Llama-3.3-70B-Instruct
      api_key: os.environ/SAMBANOVA_API_KEY
      rpm: 30
    model_info: { id: sambanova-llama-3-3-70b }

  - model_name: hybrid-free-llama
    litellm_params:
      model: cerebras/qwen-3-235b-a22b-instruct-2507
      api_key: os.environ/CEREBRAS_API_KEY
      rpm: 30
    model_info: { id: cerebras-qwen-3-235b }

  - model_name: hybrid-free-llama
    litellm_params:
      model: openrouter/meta-llama/llama-3.3-70b-instruct:free
      api_key: os.environ/OPENROUTER_API_KEY
      rpm: 5
    model_info: { id: openrouter-llama-3-3-70b-free }

  # Gemini: use OpenAI-compat base URL — NOT native gemini/ provider.
  # Trailing slash on api_base is required by AI Studio.
  - model_name: hybrid-free-llama
    litellm_params:
      model: openai/gemini-2.5-flash-lite
      api_base: https://generativelanguage.googleapis.com/v1beta/openai/
      api_key: os.environ/GEMINI_API_KEY
      rpm: 15
    model_info: { id: gemini-2-5-flash-lite }

  # ── Paid fallback ────────────────────────────────────────────────
  - model_name: together-paid
    litellm_params:
      model: together_ai/meta-llama/Llama-3.3-70B-Instruct-Turbo
      api_key: os.environ/TOGETHER_API_KEY
      rpm: 60
    model_info: { id: together-llama-3-3-70b-turbo }

  # ── Bulk slow ────────────────────────────────────────────────────
  - model_name: kaggle-local
    litellm_params:
      model: openai/llama3.1:8b
      api_base: os.environ/KAGGLE_BASE_URL
      api_key: os.environ/KAGGLE_API_KEY
      rpm: 1000
      timeout: 600
    model_info: { id: kaggle-llama-3-1-8b }

router_settings:
  routing_strategy: simple-shuffle
  num_retries: 5
  retry_after: 5
  allowed_fails: 1
  cooldown_time: 600
  enable_pre_call_checks: true
  fallbacks:
    - hybrid-free-llama: [together-paid]
  context_window_fallbacks:
    - hybrid-free-llama: [together-paid]

litellm_settings:
  drop_params: true
  set_verbose: false
  json_logs: false
  request_timeout: 120

general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
  database_url: null
```

### 3.5 `start-proxy.bat`

Convenience launcher. Recreate at the project root:

```bat
@echo off
setlocal EnableDelayedExpansion
cd /d "%~dp0"

REM Force UTF-8 (avoids cp1252 crash on banner)
set PYTHONIOENCODING=utf-8
set PYTHONUTF8=1

if not exist ".venv\Scripts\activate.bat" (
    echo [ERROR] .venv not found. Run:
    echo   uv venv --python 3.12
    echo   .venv\Scripts\Activate.ps1
    echo   uv pip install "litellm[proxy]^>=1.55.0"
    exit /b 1
)
call ".venv\Scripts\activate.bat"

if not exist ".env" (
    echo [ERROR] .env not found. Copy .env.example to .env and fill keys.
    exit /b 1
)
for /f "usebackq eol=# tokens=1,* delims==" %%A in (".env") do (
    set "%%A=%%B"
)

echo Starting LiteLLM proxy on http://localhost:4000 ...
litellm --config config.yaml --host 127.0.0.1 --port 4000
endlocal
```

---

## 4. Smoke test the proxy

```powershell
# Terminal 1 — start the proxy
cd d:\_Projects\LiteLLM-Proxy
.\start-proxy.bat
```

Wait for the banner. Then in a second terminal:

```powershell
# Terminal 2 — health check
curl http://localhost:4000/health -H "Authorization: Bearer sk-localproxy-CHANGE-ME"

# Test a chat completion (replace key with your LITELLM_MASTER_KEY)
curl -X POST http://localhost:4000/v1/chat/completions `
  -H "Authorization: Bearer sk-localproxy-CHANGE-ME" `
  -H "Content-Type: application/json" `
  -d '{\"model\":\"hybrid-free-llama\",\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}]}'
```

Expect a JSON response with `choices[0].message.content`. If you get 401 → key mismatch with `LITELLM_MASTER_KEY`. If 500 → check `proxy-test.log` and `proxy-test-err.log`.

---

## 5. Wire up Continue (VS Code)

Continue config lives at `~/.continue/config.json` (Windows: `C:\Users\<you>\.continue\config.json`).

Replace or merge with:

```json
{
  "models": [
    {
      "title": "Free LLM (auto-failover)",
      "provider": "openai",
      "model": "hybrid-free-llama",
      "apiBase": "http://localhost:4000/v1",
      "apiKey": "sk-localproxy-CHANGE-ME",
      "contextLength": 32000,
      "completionOptions": { "temperature": 0.2 }
    },
    {
      "title": "Together AI (paid emergency)",
      "provider": "openai",
      "model": "together-paid",
      "apiBase": "http://localhost:4000/v1",
      "apiKey": "sk-localproxy-CHANGE-ME",
      "contextLength": 128000,
      "completionOptions": { "temperature": 0.2 }
    },
    {
      "title": "Kaggle local (bulk only — slow)",
      "provider": "openai",
      "model": "kaggle-local",
      "apiBase": "http://localhost:4000/v1",
      "apiKey": "sk-localproxy-CHANGE-ME",
      "contextLength": 8000,
      "completionOptions": { "temperature": 0.2 }
    }
  ],
  "tabAutocompleteModel": {
    "title": "Free LLM (autocomplete)",
    "provider": "openai",
    "model": "hybrid-free-llama",
    "apiBase": "http://localhost:4000/v1",
    "apiKey": "sk-localproxy-CHANGE-ME"
  }
}
```

`apiKey` MUST equal `LITELLM_MASTER_KEY` from `.env`. Reload VS Code window after edits.

---

## 6. Adding custom slash commands (e.g. `/ingest`)

Continue does not read Claude Code's `.claude/commands/*.md`. Use Continue's own prompt-files mechanism:

```
~/.continue/prompts/ingest.md          ← global slash command
<workspace>/.continue/prompts/ingest.md ← workspace-scoped
```

Example `ingest.md` (mirror of Cat_Vault's `.claude/commands/ingest.md`):

```markdown
---
name: Ingest pipeline
description: Run the Cat_Vault ingest workflow
---

You are the Librarian for Cat_Vault. Run the full ingest pipeline:
1. Tell the user to make sure new private notes are in inbox-private/ and new sources are in raw/.
2. Suggest running: python redact.py
3. Read inbox-public/ and raw/ for new/changed content.
4. Apply CLAUDE.md schema to update wiki/. Touch 10–15 pages max. Cross-link via [[wiki-link]].
5. Append a dated entry to Note Timeline Hub.md describing what was ingested.
6. Update index.md if new pages were created.
```

**Important constraints with free models:**
- Use Continue **Agent Mode** (not Chat) so the model can write files autonomously
- Llama 3.3 70B / Qwen 3 235B handle tool-calling but are weaker than Claude — expect to babysit
- Free RPM caps may interrupt long ingests; the router will cool down providers and retry, but a 10-page sweep may take several minutes
- For accurate batch ingests (>5 files), Claude Code is still more reliable. Use Continue for: targeted single-file ingest, low-stakes drafts, autocomplete

---

## 7. Daily operations

**Start the proxy** (do this once per day or after reboot):
```powershell
cd d:\_Projects\LiteLLM-Proxy
.\start-proxy.bat
```
Keep the window open. Ctrl+C to stop.

**Check which provider was last used:** look at `proxy-test.log` — each request logs the resolved deployment id.

**Free quota status:** check each provider's dashboard. Approximate daily ceilings combined: ~1M+ tokens/day across the pool.

---

## 8. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `401 Unauthorized` from Continue | `apiKey` ≠ `LITELLM_MASTER_KEY` | Match them; reload VS Code |
| Banner crash on startup (`cp1252`) | Console encoding | `set PYTHONUTF8=1` (already in `.bat`) |
| `429` from one provider, request still succeeds | Router cooled down that provider | Normal — failover working |
| `429` cascading to `together-paid` repeatedly | All free providers in cooldown | Wait 10 min, or check that all 5 keys are valid |
| Gemini returns 400 | Missing trailing slash on `api_base` | Confirm `.../v1beta/openai/` (slash required) |
| Kaggle path times out | Tunnel URL rotated | Update `KAGGLE_BASE_URL` in `.env`, restart proxy |
| Slow first request | Cold-start on Groq/SambaNova | Normal; subsequent requests are fast |

---

## 9. Restore from disaster

If `d:\_Projects\LiteLLM-Proxy\` is gone:

1. Recreate the directory
2. Sections 3.1, 3.3, 3.4, 3.5 — recreate `.env`, `config.yaml`, `start-proxy.bat` from templates above
3. Use the API keys you've previously stored in your password manager (rotate any that may have been exposed)
4. Section 4 — smoke test
5. Section 5 — confirm `~/.continue/config.json` still has the three model entries; if not, recreate

The only **secret state** is the 6–7 API keys in `.env`. Everything else is reproducible from this file.

---

## 10. Per-provider aliases (pass-through pattern)

Beyond `hybrid-free-llama` (smart-router shuffle), the proxy also exposes one alias per provider. Clients that already do their own routing (e.g. MiroFish's pool router with `light` / `heavy` / `default` workload pools + per-provider cooldown tracking) call these aliases directly. **One alias = one provider. No shuffle. No fallback.** Router-level cooldown/retry does not apply because each alias has a single deployment.

| Alias | Provider | Tier | Notes |
|---|---|---|---|
| `groq-llama-70b` | Groq | free | Fastest cold-start, 100K TPD |
| `sambanova-llama-70b` | SambaNova | free | No daily token cap |
| `cerebras-llama-70b` | Cerebras | free | 1M tok/day, JSON-mode capable |
| `openrouter-llama-70b` | OpenRouter | free | `:free` suffix, 50 RPD |
| `gemini-flash` | Google AI Studio | free | OAI-compat endpoint (trailing slash required) |
| `github-gpt4o-mini` | GitHub Models | free | ~150 RPD, GPT-4o-mini quality |
| `together-llama-70b` | Together AI | paid | $5 free credit, emergency fallback |
| `kaggle-llama` | Kaggle (Ollama) | bulk | Slow (~1-2 tok/s); URL rotates per session |
| `cohere-cmd-r-plus` | Cohere | paid · verified | promoted to MiroFish pool 2026-05-26 |
| `mistral-small` | Mistral | paid · verified | promoted to MiroFish pool 2026-05-26 |
| `deepseek-coder` | DeepSeek | paid · verified | promoted to MiroFish pool 2026-05-26 (answers in Chinese by default) |
| `codestral-fim` | Mistral Codestral | paid | for Continue tab-autocomplete via `/v1/fim/completions`; ~1 RPS / 500K tokens/month free |
| `gemini-embed` | Gemini text-embedding-004 | free | for Continue embeddings; 768-dim, multilingual, 1500 RPD free |

**Promoting an experimental alias** to a downstream project's routing pool:
1. Smoke-test the alias against the proxy (see Section 4).
2. In the downstream project (e.g. MiroFish), add the provider triplet (`LLM_<NAME>_API_KEY=<master-key>`, `LLM_<NAME>_BASE_URL=http://localhost:4000/v1`, `LLM_<NAME>_MODEL_NAME=<alias>`).
3. Add the provider name to the pool string (`LLM_PROVIDERS_LIGHT=...,cohere`).

---

## 11. Downstream project integration

All MiroFish / Cat_Vault / mtr-marketing-lab project secrets live ONLY in this proxy's `.env`. Downstream projects know just two things: the proxy URL and the master key.

### MiroFish (Python / Flask) — pass-through pattern
Set in `d:\_Projects\MiroFish\.env`:
```dotenv
LLM_GROQ_API_KEY=<LITELLM_MASTER_KEY>
LLM_GROQ_BASE_URL=http://localhost:4000/v1
LLM_GROQ_MODEL_NAME=groq-llama-70b
# (repeat per provider — only MODEL_NAME differs)

LLM_PROVIDERS_LIGHT=groq,sambanova,cerebras,openrouter,gemini,github,kaggle,together,mistral,deepseek,cohere
LLM_PROVIDERS_HEAVY=kaggle,sambanova,groq,cerebras,openrouter,together
```
MiroFish's pool router ([`backend/app/utils/llm_client.py`](d:\_Projects\MiroFish\backend\app\utils\llm_client.py)) keeps its own cooldown tracking and dashboard at `/api/llm/dashboard`. The proxy is a dumb pass-through here.

**Smart rotation (MiroFish-side, added 2026-05-26):** the pool router buckets providers into `healthy` / `half-open` / `cooled` tiers and sorts within each tier by average latency. Providers that just emerged from cooldown or recently failed get demoted to half-open and probed with a shorter timeout (`LLM_HALFOPEN_TIMEOUT`, default 10s). `LLM_MAX_ATTEMPTS` (default 3) caps the worst-case fallback chain. Net effect: the order of names in `LLM_PROVIDERS_*` is a **hint**, not a strict order — the runtime prefers fastest-known-healthy. See MiroFish `MANUAL.md` § 8 for all tunables.

### Cat_Vault (Python script) — migrated 2026-05-27 (Hybrid: proxy + Worker fallback)
Cat_Vault's `redact.py` auto-loads `d:\_Projects\MiroFish\.env` (see redact.py:23-26), so it inherits all `LLM_*_*` triplets from MiroFish — no duplication needed. The only Cat_Vault-specific line is the provider chain:
```dotenv
# In d:\_Projects\Cat_Vault\.env
LLM_PROVIDERS=groq,sambanova,cerebras,gemini,cloudflare
```
First 4 names → proxy aliases. `cloudflare` (last) → the original cat-vault-redactor Worker (Workers AI llama-3-8b) as a safety-net fallback when the proxy is down or upstream providers exhaust their quotas. Cat_Vault keeps its own LLMRouter cooldown logic intact.

### mtr-marketing-lab (Cloudflare Worker) — needs tunnel
A Cloudflare Worker cannot reach `localhost:4000`. Two options:
- Run `cloudflared tunnel --url http://localhost:4000` and point the Worker at the public URL (auth still via `LITELLM_MASTER_KEY`).
- Keep the Worker's own provider pool inside the Worker (current state).

### cat-vault-redactor — uses Workers AI binding, no integration needed
Calls Cloudflare's native `env.AI` binding. Not routed through this proxy.

### Zep Cloud (graph memory) — out of scope
Zep is a memory/graph store, not a chat-completion provider. Its SDK calls `app.getzep.com` directly. Keep `ZEP_API_KEY` in each consuming project's own `.env`.

### Key rotation
Rotate any provider key in **one place** — this proxy's `.env`. Restart the proxy (`Ctrl+C` then `.\start-proxy.bat`). All downstream projects pick up the new key without any change.

---

## 12. Continue (VS Code) full setup

Continue is wired end-to-end through this proxy (with one exception — rerank). Config at `C:\Users\Ygoss\.continue\config.json`.

**Roles → aliases:**

| Continue role | Alias | Notes |
|---|---|---|
| Chat (default shuffle) | `hybrid-free-llama` | with `systemMessage` injecting model identity |
| Chat (agent mode, fastest) | `groq-llama-70b` | also wired as `experimental.modelRoles.applyCodeBlock` |
| Chat (JSON / reasoning) | `cerebras-llama-70b` | Qwen 3 235B |
| Chat (long context 1M) | `gemini-flash` | |
| Chat (code) | `deepseek-coder` | answers in Chinese by default; English added in systemMessage |
| Chat (paid emergency) | `together-llama-70b` | |
| Tab autocomplete | `codestral-fim` | uses Mistral Codestral via `/v1/fim/completions` |
| Embeddings | `gemini-embed` | 768-dim, multilingual (Thai supported) |
| Reranker | `cohere/rerank-multilingual-v3.0` | **DIRECT to api.cohere.com — bypasses proxy** (Continue native, no openai-compat rerank route) |

**LLM identity hallucination — important caveat:**
When asked "What model are you?", open-source models (Llama, Qwen, Mistral, DeepSeek) often respond "I am GPT-4o-mini" because their training data is saturated with GPT references. This is **not a config bug** — it's intrinsic to the models. Mitigation in Continue: each chat model entry includes a `systemMessage` explicitly stating the underlying model (e.g. "You are Llama 3.3 70B served by Groq via a LiteLLM proxy — NOT GPT-4o, Claude, or any OpenAI/Anthropic model"). This handles most cases. **To verify the actual model served, check the proxy console log** — every request logs `model=` with the resolved deployment id.

**Slash prompts** in `C:\Users\Ygoss\.continue\prompts\`:
- `/commit` — conventional commit from staged diff (TH body, EN summary)
- `/explain` — explain selected code in Thai
- `/test` — generate unit tests
- `/review` — quick code review with severity emoji

**Single exception to "secrets only in proxy/.env":** `COHERE_API_KEY` lives in both `LiteLLM-Proxy/.env` AND `~/.continue/config.json` (under `reranker.params.apiKey`), because Continue's native `cohere` reranker calls `api.cohere.com` directly — it doesn't support an openai-compat rerank route through a proxy. If rotating the Cohere key, update **both files**.

### Hybrid setup with Roo Code (2026-05-26)

Continue's Agent mode lacks an "agentic loop" — it won't run tests and self-correct on failure. For heavy autonomous coding (multi-file refactors, "implement this feature end-to-end" tasks), [Roo Code](https://docs.roocode.com/) (a Cline fork with multi-mode support) is significantly stronger. Both extensions can run side-by-side and use this same proxy.

**Division of labor:**
- **Continue:** tab autocomplete (FIM via Codestral), light @-context chat, slash prompts. Chat models trimmed to 2 (`hybrid-free-llama`, `groq-llama-70b`) — Roo Code handles the heavy chat work.
- **Roo Code:** Plan/Act agent mode, multi-file refactors, multi-mode workflows (Architect / Code / Debug / Ask / Custom).

**Roo Code configuration (in VS Code settings panel, after install):**
- API Provider: **OpenAI Compatible**
- Base URL: `http://localhost:4000/v1`
- API Key: `<LITELLM_MASTER_KEY>` (same as Continue)
- Model: `groq-llama-70b` (default — fast tool-calling)

**Suggested per-mode model assignments inside Roo Code:**
- Code mode → `groq-llama-70b` (fastest for back-and-forth)
- Architect mode → `cerebras-llama-70b` (Qwen 3 235B, strongest reasoning)
- Debug mode → `cerebras-llama-70b` or `gemini-flash` (long context for stack traces + large files)
- Ask mode → `hybrid-free-llama` (cheap, shuffled across 5 free providers)

All four aliases are already in this proxy's `config.yaml` — no proxy-side changes needed to wire Roo Code in.

---

## 13. Router settings — why `allowed_fails` is high

The default LiteLLM router settings (`allowed_fails: 1`, `cooldown_time: 600`, `enable_pre_call_checks: true`) work great for the multi-deployment `hybrid-free-llama` alias (when one provider 429s, shuffle to another). But they cause a **lockout problem on single-deployment aliases**: a user picks `groq-llama-70b` in Continue, Groq returns 429 → that single deployment is the only one for that alias → alias becomes unusable for 10 minutes → user gets `No deployments available for selected model, Try again in 600 seconds`.

Current settings address this (config.yaml `router_settings`):
- `allowed_fails: 100` — effectively disable cooldown for single-deployment aliases; one 429 doesn't lock them out
- `cooldown_time: 60` — if cooldown ever triggers (after 100 fails), fast recovery
- `num_retries: 2` — fail fast, let the caller decide
- `enable_pre_call_checks: false` — don't preemptively block calls to "cooled" deployments

The `hybrid-free-llama` shuffle pool still works fine because `routing_strategy: simple-shuffle` picks deployments randomly — a transient 429 on one deployment doesn't snowball into all of them being locked out.

---

## 14. Related

- Cat_Vault wiki page (Thai-first, conceptual overview): `d:\_Projects\Cat_Vault\wiki\continue-litellm-setup.md`
- LiteLLM router docs: https://docs.litellm.ai/docs/proxy/configs
- Continue config docs: https://docs.continue.dev/reference
