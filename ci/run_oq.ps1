<#
  OQ の自動のテストをまとめて流す（DS-14 3 章・15 章 No.7、design/open_items.md OI-B08）。CI のコンテナ（ci/Dockerfile）と Windows の両方で動く。

    pwsh -NoProfile -File ci/run_oq.ps1 [-PgBin <PostgreSQL の bin>] [-RecordDir <記録の置き場所>] [-Python <python>] [-Ruby <ruby>]
                                        [-DiffCases 10000] [-DiffSeed 20261204] [-SkipDdl]

  1. DDL のテスト（design/detailed/ddl/tests/run_tests.ps1。-RecordDir で OQ の自動の記録を残す）
  2. spec と MCP の Python のテスト（spec/tests・mcp/tests）
  3. Ruby のテスト: EC-DSL の共通のテストケースと spec のテスト（spec/ruby/test_ecdsl.rb）、AI ビュー（mcp/prototype_rb/test_ai_view.rb）
  4. EC-DSL の Python と Ruby の差分テスト（spec/tests/test_ecdsl_diff.py。乱数の種を固定して再現できるようにする）
  -PgBin を省くと環境変数 PGBIN（コンテナで設定済み）を使う。MCP の Ruby の試作サーバのテスト（gem が要る）は含めない。
  どれかが失敗したら終了コード 1。
#>
param(
  [string]$PgBin = $env:PGBIN,
  [string]$RecordDir = '',
  [string]$Python = '',
  [string]$Ruby = '',
  [int]$DiffCases = 10000,
  [int]$DiffSeed = 20261204,
  [switch]$SkipDdl
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$env:PYTHONIOENCODING = 'utf-8'   # -I では効かないため、呼び出しに -X utf8 も付ける

function Find-Command([string]$given, [string[]]$names, [string]$versionPattern, [string]$label) {
  $cands = if ($given) { @($given) } else { $names }
  foreach ($n in $cands) {
    if (-not (Get-Command $n -CommandType Application -ErrorAction SilentlyContinue)) { continue }
    $v = try { (& $n --version 2>&1 | Out-String).Trim() } catch { '' }
    if ($v -match $versionPattern) { return $n }
  }
  throw "$label が見つかりません（$($cands -join '、')）"
}
$py = Find-Command $Python $(if ($onWindows) { @('python', 'python3') } else { @('python3', 'python') }) '^Python 3\.' 'Python 3'
$rb = Find-Command $Ruby @('ruby') '^ruby ' 'Ruby'

$results = [ordered]@{}
function Invoke-Step([string]$name, [scriptblock]$body) {
  Write-Host "=== $name"
  $global:LASTEXITCODE = 0
  try {
    & $body
    $ok = ($LASTEXITCODE -eq 0)
  } catch {
    Write-Host "NG  $name が止まりました: $_"
    $ok = $false
  }
  $results[$name] = $ok
}

if (-not $SkipDdl) {
  if (-not $PgBin) { throw '-PgBin か環境変数 PGBIN で PostgreSQL の bin フォルダを指定します' }
  $ddlArgs = @{ PgBin = $PgBin; Python = $py }
  if ($RecordDir) { $ddlArgs.RecordDir = $RecordDir }
  $runner = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $root 'design') 'detailed') 'ddl') 'tests') 'run_tests.ps1'
  Invoke-Step 'DDL のテスト（run_tests.ps1）' { & $runner @ddlArgs }
}

$pyTests = @('spec/tests/test_ec_refs.py', 'spec/tests/test_export_names.py', 'spec/tests/test_retired.py',
             'spec/tests/test_ecdsl_cases.py', 'spec/tests/test_yaml_scalars.py', 'spec/tests/test_roles.py', 'spec/tests/test_ops_lint.py',
             'mcp/tests/test_ai_view.py', 'mcp/tests/test_mcp_tools_check.py', 'tools/institutions/tests/test_make_institutions.py')
foreach ($t in $pyTests) {
  $path = Join-Path $root $t
  Invoke-Step $t { & $py -I -X utf8 $path | Select-Object -Last 1 }
}
foreach ($t in @('spec/ruby/test_ecdsl.rb', 'mcp/prototype_rb/test_ai_view.rb')) {
  $path = Join-Path $root $t
  Invoke-Step $t { & $rb $path | Select-Object -Last 1 }
}
$diff = Join-Path $root 'spec/tests/test_ecdsl_diff.py'
Invoke-Step "spec/tests/test_ecdsl_diff.py（$DiffCases ケース、種 $DiffSeed）" {
  & $py -I -X utf8 $diff --ruby $rb --n $DiffCases --seed $DiffSeed | Where-Object { $_ -match '^(差分テスト|  |YAML|結果)' }
}

Write-Host ''
Write-Host '=== まとめ'
foreach ($k in $results.Keys) { Write-Host "$(if ($results[$k]) { 'OK' } else { 'NG' })  $k" }
$ng = @($results.Values | Where-Object { -not $_ }).Count
Write-Host "結果: $(if ($ng -eq 0) { 'すべて合格' } else { "不合格 $ng 件" })（$($results.Count) 件）"
if ($ng -eq 0) { exit 0 } else { exit 1 }
