# open.ps1 の確かめ（偽の claude を PATH の先頭に置く。リンクの登録と本物の Claude Code には触らない）
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('edc-claude-test-' + [guid]::NewGuid().ToString('N'))
$bin = Join-Path $root 'bin'; $work = Join-Path $root '作業 & (1)'
foreach ($d in $bin, $work) { [void][IO.Directory]::CreateDirectory($d) }
[IO.File]::Copy((Join-Path $PSScriptRoot 'open.ps1'), (Join-Path $root 'open.ps1'))
[IO.File]::WriteAllText((Join-Path $root 'edc-uat.json'), '{}')
[IO.File]::WriteAllText((Join-Path $bin 'claude.cmd'), "@echo ARGS=%*`r`n@cd > `"$root\cwd.txt`"`r`n", [Text.Encoding]::ASCII)
$env:PATH = "$bin;$env:PATH"
$shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$enc = [uri]::EscapeDataString($work)
$failed = 0

function Test-Link([string]$Label, [string]$Link, [bool]$Runs) {
  $out = ('' | & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'open.ps1') $Link 2>&1 | Out-String)
  $ran = $out -match 'ARGS=--mcp-config \S*edc-uat\.json\s'
  $ok = ($ran -eq $Runs) -and ($Runs -or $out -notmatch 'ARGS=')
  if (-not $ok) { $script:failed++; Write-Host $out }
  Write-Host ("{0}  {1}" -f $(if ($ok) { 'OK' } else { 'NG' }), $Label)
}

Test-Link '環境とフォルダ（空白・日本語・記号）' "edc-claude://open?mcp=edc-uat&cwd=$enc" $true
$leaf = Get-Item -LiteralPath (Join-Path $root 'cwd.txt')
if ($leaf.Length -lt $work.Length) { $failed++; Write-Host 'NG  選んだフォルダで開いていない' } else { Write-Host 'OK  選んだフォルダで開く' }
Test-Link 'フォルダなし（ホーム）' 'edc-claude://open?mcp=edc-uat' $true
Test-Link 'ブラウザが / を足した形' 'edc-claude://open/?mcp=edc-uat' $true
Test-Link '準備していない環境' 'edc-claude://open?mcp=edc-prod' $false
Test-Link '知らない名前' 'edc-claude://open?mcp=evil' $false
Test-Link '名前でほかのファイルを指す' 'edc-claude://open?mcp=..%5Cedc-uat' $false
Test-Link '余分な値（依頼文）' 'edc-claude://open?mcp=edc-uat&q=hello' $false
Test-Link '余分なオプション' 'edc-claude://open?mcp=edc-uat --dangerously-skip-permissions' $false
Test-Link 'ネットワークのフォルダ' 'edc-claude://open?mcp=edc-uat&cwd=%5C%5Cserver%5Cshare' $false
Test-Link '上のフォルダへ戻る' ('edc-claude://open?mcp=edc-uat&cwd=' + $enc + '%5C..') $false
Test-Link 'ないフォルダ' ('edc-claude://open?mcp=edc-uat&cwd=' + $enc + '%5Cnone') $false
Test-Link '改行の入ったフォルダ' ('edc-claude://open?mcp=edc-uat&cwd=' + $enc + '%0Acalc') $false
[IO.Directory]::Delete($root, $true)
if ($failed) { Write-Host "$failed 件が不合格"; exit 1 }
Write-Host 'すべて合格'
