# Smoke-test every alias against the running proxy.
# Usage:   .\test-aliases.ps1
# Pre-req: proxy running at http://localhost:4000  +  .env loaded with master key

$key = (Get-Content .\.env | Where-Object { $_ -match '^LITELLM_MASTER_KEY=' }) -replace '^LITELLM_MASTER_KEY=', ''
if (-not $key) { Write-Host "LITELLM_MASTER_KEY not found in .env" -ForegroundColor Red; exit 1 }
$headers = @{ "Authorization" = "Bearer $key"; "Content-Type" = "application/json" }

$ok = 0; $fail = 0

# ── Chat completions ────────────────────────────────────────────
Write-Host "─── Chat completions ───" -ForegroundColor Cyan
$chatAliases = @(
  "groq-llama-70b","sambanova-llama-70b","cerebras-llama-70b",
  "openrouter-llama-70b","gemini-flash","github-gpt4o-mini",
  "together-llama-70b",
  "cohere-cmd-r-plus","mistral-small","deepseek-coder",
  "kaggle-llama","hybrid-free-llama"
)
foreach ($alias in $chatAliases) {
  $body = @{ model = $alias; messages = @(@{ role = "user"; content = "ping" }); max_tokens = 10 } | ConvertTo-Json -Compress
  try {
    $r = Invoke-RestMethod -Uri "http://localhost:4000/v1/chat/completions" `
        -Method Post -Headers $headers -Body $body -TimeoutSec 60 -ErrorAction Stop
    $reply = $r.choices[0].message.content
    if ($reply.Length -gt 50) { $reply = $reply.Substring(0,50) + "..." }
    Write-Host ("[OK]   {0,-22}  -> {1}" -f $alias, $reply) -ForegroundColor Green
    $ok++
  } catch {
    $msg = $_.Exception.Message
    if ($_.ErrorDetails.Message) {
      try { $errBody = $_.ErrorDetails.Message | ConvertFrom-Json; $msg = $errBody.error.message } catch {}
    }
    if ($msg.Length -gt 110) { $msg = $msg.Substring(0,110) + "..." }
    Write-Host ("[FAIL] {0,-22}  -> {1}" -f $alias, $msg) -ForegroundColor Red
    $fail++
  }
}

# ── FIM completion (Continue tab-autocomplete) ──────────────────
Write-Host ""
Write-Host "─── FIM (autocomplete) ───" -ForegroundColor Cyan
$fimBody = @{ model = "codestral-fim"; prompt = "def add(a, b):`n    return "; suffix = ""; max_tokens = 20 } | ConvertTo-Json -Compress
try {
  $r = Invoke-RestMethod -Uri "http://localhost:4000/v1/fim/completions" `
      -Method Post -Headers $headers -Body $fimBody -TimeoutSec 30 -ErrorAction Stop
  $text = $r.choices[0].text
  if ($text.Length -gt 50) { $text = $text.Substring(0,50) + "..." }
  Write-Host ("[OK]   {0,-22}  -> {1}" -f "codestral-fim", $text) -ForegroundColor Green
  $ok++
} catch {
  $msg = $_.Exception.Message
  if ($_.ErrorDetails.Message) {
    try { $errBody = $_.ErrorDetails.Message | ConvertFrom-Json; $msg = $errBody.error.message } catch {}
  }
  if ($msg.Length -gt 110) { $msg = $msg.Substring(0,110) + "..." }
  Write-Host ("[FAIL] {0,-22}  -> {1}" -f "codestral-fim", $msg) -ForegroundColor Red
  $fail++
}

# ── Embeddings (Continue @codebase) ─────────────────────────────
Write-Host ""
Write-Host "─── Embeddings ───" -ForegroundColor Cyan
$embedBody = @{ model = "gemini-embed"; input = "hello world" } | ConvertTo-Json -Compress
try {
  $r = Invoke-RestMethod -Uri "http://localhost:4000/v1/embeddings" `
      -Method Post -Headers $headers -Body $embedBody -TimeoutSec 30 -ErrorAction Stop
  $dim = $r.data[0].embedding.Count
  Write-Host ("[OK]   {0,-22}  -> {1}-dim vector" -f "gemini-embed", $dim) -ForegroundColor Green
  $ok++
} catch {
  $msg = $_.Exception.Message
  if ($_.ErrorDetails.Message) {
    try { $errBody = $_.ErrorDetails.Message | ConvertFrom-Json; $msg = $errBody.error.message } catch {}
  }
  if ($msg.Length -gt 110) { $msg = $msg.Substring(0,110) + "..." }
  Write-Host ("[FAIL] {0,-22}  -> {1}" -f "gemini-embed", $msg) -ForegroundColor Red
  $fail++
}

Write-Host ""
Write-Host ("Summary: {0} OK / {1} FAIL" -f $ok, $fail) -ForegroundColor Cyan
