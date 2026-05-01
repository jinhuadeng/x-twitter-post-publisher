param(
  [string]$MarkdownPath,
  [string]$PostLabel,
  [string]$Text,
  [int]$MaxChars = 280,
  [string]$ComposeUrl = 'https://x.com/compose/post',
  [string]$ProfileHandle,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function Get-OpenCliCommand {
  $cmd = Get-Command opencli -ErrorAction SilentlyContinue
  if ($cmd) { return 'opencli' }
  $ps1 = 'C:\nvm4w\nodejs\opencli.ps1'
  if (Test-Path $ps1) { return "powershell -ExecutionPolicy Bypass -File `"$ps1`"" }
  throw 'opencli not found in PATH and fallback script path missing.'
}

function Invoke-OpenCli {
  param([string]$Args)
  $opencli = Get-OpenCliCommand
  $command = "$opencli $Args"
  return Invoke-Expression $command
}

function Get-PostFromMarkdown {
  param(
    [Parameter(Mandatory=$true)][string]$Path,
    [Parameter(Mandatory=$true)][string]$Label
  )

  if (-not (Test-Path $Path)) { throw "Markdown file not found: $Path" }
  $content = Get-Content -Raw -LiteralPath $Path

  $escaped = [regex]::Escape($Label)
  $pattern = '(?ms)^\*\*' + $escaped + '[^\r\n*]*\*\*\s*\r?\n(?<body>.*?)(?=\r?\n---\r?\n|\r?\n## |\z)'
  $match = [regex]::Match($content, $pattern)
  if (-not $match.Success) {
    throw "Could not find section for label '$Label' in $Path"
  }

  $body = $match.Groups['body'].Value.Trim()
  if (-not $body) { throw "Section '$Label' was found but is empty." }
  return $body
}

function Get-ButtonStateJson {
  $js = @"
(() => {
  const btn = document.querySelector('[data-testid="tweetButtonInline"]');
  const editor = document.querySelector('[data-testid="tweetTextarea_0"]');
  return JSON.stringify({
    enabled: !!btn && !btn.disabled,
    ariaDisabled: btn ? btn.getAttribute('aria-disabled') : null,
    text: editor ? editor.innerText : null
  });
})()
"@
  $tmp = Join-Path $env:TEMP 'x-post-button-state.js'
  Set-Content -LiteralPath $tmp -Value $js -Encoding UTF8
  $raw = Get-Content -Raw -LiteralPath $tmp
  return Invoke-OpenCli "browser eval `"$raw`""
}

if (-not $Text) {
  if (-not $MarkdownPath -or -not $PostLabel) {
    throw 'Provide -Text, or provide both -MarkdownPath and -PostLabel.'
  }
  $Text = Get-PostFromMarkdown -Path $MarkdownPath -Label $PostLabel
}

$Text = $Text.Trim()
$length = $Text.Length
if ($length -gt $MaxChars) {
  throw "Post too long: $length chars > $MaxChars chars. Shorten before publishing."
}

$result = [ordered]@{
  ok = $false
  length = $length
  profile = $ProfileHandle
  text = $Text
}

if ($DryRun) {
  $result.ok = $true
  $result.mode = 'dry-run'
  $result | ConvertTo-Json -Depth 4
  exit 0
}

Set-Clipboard -Value $Text

Invoke-OpenCli "browser open $ComposeUrl" | Out-Null
Invoke-OpenCli 'browser wait time 3' | Out-Null
Invoke-OpenCli 'browser click ''[data-testid="tweetTextarea_0"]''' | Out-Null
Invoke-OpenCli 'browser keys Control+a' | Out-Null
Invoke-OpenCli 'browser keys Backspace' | Out-Null
Invoke-OpenCli 'browser wait time 1' | Out-Null
Invoke-OpenCli 'browser keys Control+v' | Out-Null
Invoke-OpenCli 'browser wait time 1' | Out-Null

$stateJson = Get-ButtonStateJson
$state = $stateJson | ConvertFrom-Json
if (-not $state.enabled) {
  throw "Post button still disabled after paste. ariaDisabled=$($state.ariaDisabled)"
}

Invoke-OpenCli 'browser click ''[data-testid="tweetButtonInline"]''' | Out-Null
Invoke-OpenCli 'browser wait time 6' | Out-Null

$snippet = if ($Text.Length -gt 80) { $Text.Substring(0, 80) } else { $Text }
$searchJson = Invoke-OpenCli ("twitter search '{0}' --limit 5 -f json" -f ($snippet -replace "'", "''"))
$search = @()
if ($searchJson) {
  try { $search = $searchJson | ConvertFrom-Json } catch {}
}

$match = $null
if ($search) {
  if ($ProfileHandle) {
    $match = $search | Where-Object { $_.author -eq $ProfileHandle } | Select-Object -First 1
  }
  if (-not $match) {
    $match = $search | Select-Object -First 1
  }
}

$result.ok = [bool]$match
$result.verificationSnippet = $snippet
$result.searchCount = @($search).Count
if ($match) {
  $result.url = $match.url
  $result.author = $match.author
  $result.created_at = $match.created_at
  $result.postedText = $match.text
}

$result | ConvertTo-Json -Depth 5
if (-not $result.ok) { exit 2 }
