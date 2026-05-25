# LiteLLM Failover Proxy + Continue (VS Code) — Setup from Scratch

Local OpenAI-compatible proxy that aggregates 5 free LLM providers behind one endpoint at `http://localhost:4000/v1`, with paid fallback (Together AI) and bulk option (Kaggle self-hosted). Routes via LiteLLM with cooldown-based failover.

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

| Provider | Sign-up URL | Free tier |
|---|---|---|
| Groq | https://console.groq.com/keys | 100K TPD, 30 RPM |
| SambaNova | https://cloud.sambanova.ai/apis | No TPD cap, 30 RPM |
| Cerebras | https://cloud.cerebras.ai | 1M tokens/day |
| OpenRouter | https://openrouter.ai/keys | 50 RPD free models; 1000 RPD with $10+ credit |
| Google AI Studio (Gemini) | https://aistudio.google.com/apikey | 15 RPM, 1000 RPD |
| Together AI (paid) | https://api.together.xyz/settings/api-keys | $5 free credit on signup |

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

## 10. Related

- Cat_Vault wiki page (Thai-first, conceptual overview): `d:\_Projects\Cat_Vault\wiki\continue-litellm-setup.md`
- LiteLLM router docs: https://docs.litellm.ai/docs/proxy/configs
- Continue config docs: https://docs.continue.dev/reference
