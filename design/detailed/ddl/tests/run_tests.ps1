<#
  DS-01〜DS-13 の DDL を、使い捨ての PostgreSQL で検証する（DS-14 の並行性と R による割付の再計算を含む）。

    .\run_tests.ps1 -PgBin <PostgreSQL の bin フォルダ> [-Port 55432] [-Rscript <Rscript>] [-Python <python>] [-RecordDir <記録の置き場所>] [-Keep]

  Windows（PowerShell 5.1 / 7）と Linux（PowerShell 7。CI のコンテナ ci/Dockerfile）の両方で動く。Linux では root で動かさない
  （initdb が root を拒む）。サーバは 127.0.0.1 の TCP だけで待ち受け、Unix ソケットは作らない。

  1. 一時フォルダに initdb し、127.0.0.1 の指定ポートだけで起動する
  2. 00_bootstrap_roles.sql → 01_foundation.sql → tests\01_foundation_test.sql
  3. テストが出力した外部保管形式のファイルを verify_export.py で DB なしで検証する
  4. 別のデータベース edc_modules に 00 と同じ設定で 01 → 02 → 03 → 04 → 05 → 06 → 07 → tests\03_identity_test.sql
     → tests\04_study_build_test.sql → tests\05_sites_test.sql → tests\06_subjects_test.sql → tests\07_edit_checks_test.sql
     → tests\08_queries_test.sql → 08_mcp.sql → tests\09_mcp_test.sql → 09_randomization.sql → tests\10_randomization_test.sql
     → 10_signatures.sql → tests\11_signatures_test.sql → 11_release.sql → tests\12_release_test.sql
     → 12_exports.sql → tests\13_exports_test.sql → 13_archive.sql → tests\14_archive_test.sql
     → 14_job_queue.sql → tests\16_job_queue_test.sql
     （01 のテストデータはパスワードのない有効な利用者を含み、02 の制約と両立しないため分ける）
     （08_mcp.sql は MCP 経路の変更に apply 中の plan を求める。03〜08 のテストは架空の plan ID で MCP 経路を試すため、
       08_mcp.sql はそれらのテストの後に当てる。plan の確認そのものは 09 のテストで確かめる）
     割付のテストが出力した再計算用の記録（JSON Lines）を verify_replay.py（Python）と r_verify.R（R。DS-14 6 章）が
     DB なしで独立に再計算する
     アーカイブのテストが作ったアーカイブ（一時フォルダの archive）を、その中の tools\verify_archive.py が DB なしで検証する
     （テストの途中でも psql の \! で 2 回（作成の後と、追補を置いた後）実行して結果を DB に記録する。一時フォルダのパスに空白があると psql のメタコマンドに
       渡せないため止める）
  5. 並行性（02_concurrency.sql）
  6. 割付と電子署名の並行性（15_concurrency_test.sql。DS-14 7 章）: edc_modules に 14 のテストの後。同時の割付の記録も
     verify_replay.py と r_verify.R で再計算する
  7. 停止して一時フォルダを消す（-Keep で残す）
  -RecordDir を付けると、出力をすべて <RecordDir>\oqrun_<UTC の日時>.log に残し、結果・環境の版・対象ファイルの SHA-256 を
  .json と .md に書く（OQ の自動の記録。DS-14 8.1）
  R は -Rscript か PATH、なければ（Windows だけ）C:\Program Files\R の最新版を使う。見つからなければ止める（飛ばさない）。
  Python は -Python か PATH（Windows は python → python3、Linux は python3 → python の順）。psql の \! にも渡すため、空白を含めない。
  実データは使わない。本番・UAT のデータベースには接続しない。
#>
param(
  [Parameter(Mandatory = $true)][string]$PgBin,
  [int]$Port = 55432,
  [string]$Rscript = '',
  [string]$Python = '',
  [string]$RecordDir = '',
  [switch]$Keep
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$ddl = Split-Path -Parent $here
# PowerShell 5.1 には $IsWindows がないため、.NET で判定する
$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

function Get-PgTool([string]$name) {
  $f = Join-Path $PgBin $(if ($onWindows) { "$name.exe" } else { $name })
  if (-not (Test-Path $f)) { throw "PostgreSQL の $name がありません: $f" }
  return $f
}

function Resolve-Rscript([string]$path) {
  if ($path) {
    if (Test-Path $path) { return (Resolve-Path $path).Path }
    $c = Get-Command $path -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    throw "Rscript がありません: $path"
  }
  $c = Get-Command Rscript -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  if ($onWindows) {
    $d = Get-ChildItem 'C:\Program Files\R' -Directory -Filter 'R-*' -ErrorAction SilentlyContinue |
           Sort-Object { try { [version]($_.Name -replace '^R-', '') } catch { [version]'0.0' } } -Descending | Select-Object -First 1
    if ($d) {
      $f = Join-Path (Join-Path $d.FullName 'bin') 'Rscript.exe'
      if (Test-Path $f) { return $f }
    }
  }
  throw 'R（Rscript）が見つかりません。-Rscript で指定します（割付の R による再計算に要る。DS-14 6 章）'
}

function Resolve-Python([string]$name) {
  $names = if ($name) { @($name) } elseif ($onWindows) { @('python', 'python3') } else { @('python3', 'python') }
  foreach ($n in $names) {
    if (-not (Get-Command $n -CommandType Application -ErrorAction SilentlyContinue)) { continue }
    # Windows の python・python3 は、ストアへの案内だけの別名のことがある（Python 3 の版を返さない）ため、実際に動かして確かめる
    $v = try { (& $n --version 2>&1 | Out-String).Trim() } catch { '' }
    if ($v -match '^Python 3\.') {
      if ($n -match '\s') { throw "Python のコマンドに空白があります（psql の \! に渡せません）: $n" }
      return $n
    }
  }
  throw "Python が見つかりません（$($names -join '、')）。-Python で指定します"
}
$rscript = Resolve-Rscript $Rscript
$python = Resolve-Python $Python

# OQ の自動の記録（DS-14 8.1）。同じ引数でこのスクリプトをもう一度呼び、出力をすべて残してから、結果と環境を書く
if ($RecordDir) {
  New-Item -ItemType Directory -Force $RecordDir | Out-Null
  $started = [DateTime]::UtcNow
  $runId = 'oqrun_' + $started.ToString("yyyyMMdd'T'HHmmss'Z'")
  $lines = New-Object 'System.Collections.Generic.List[string]'
  $failure = $null
  try {
    & $PSCommandPath -PgBin $PgBin -Port $Port -Rscript $rscript -Python $python -Keep:$Keep *>&1 | ForEach-Object {
      $line = "$_"
      $lines.Add($line)
      $line
    }
  } catch {
    $failure = "$_"
    $lines.Add("NG  実行が止まりました: $failure")
    Write-Host "NG  実行が止まりました: $failure"
  }
  $finished = [DateTime]::UtcNow
  $utf8 = New-Object Text.UTF8Encoding($false)
  $logPath = Join-Path $RecordDir "$runId.log"
  [IO.File]::WriteAllLines($logPath, $lines, $utf8)

  $ok = @($lines | Where-Object { $_ -match '^OK\s' }).Count
  $ng = @($lines | Where-Object { $_ -match '^(NG|ERROR)\s' }).Count
  $passed = (-not $failure) -and $ng -eq 0 -and ($lines -contains '結果: 割付・電子署名の並行性もすべて合格')
  $sections = [ordered]@{}
  $cur = 'Foundation'
  foreach ($l in $lines) {
    if ($l -match '^--- (.+)$') { $cur = $Matches[1]; continue }
    if ($l -match '^OK\s') { $sections[$cur] = 1 + [int]$sections[$cur] }
  }
  function Get-Ver([scriptblock]$b) { try { ((& $b) 2>&1 | Out-String).Trim() } catch { '取得できない' } }
  $osText = try { [Runtime.InteropServices.RuntimeInformation]::OSDescription.Trim() } catch { [Environment]::OSVersion.VersionString }
  $versions = [ordered]@{
    postgresql = Get-Ver { & (Get-PgTool 'postgres') --version }
    python     = Get-Ver { & $python --version }
    r          = Get-Ver { & $rscript -e 'cat(R.version.string, "/ jsonlite", as.character(packageVersion("jsonlite")))' }
    powershell = $PSVersionTable.PSVersion.ToString()
    os         = $osText
  }
  # 実施者と端末。Windows の USERNAME・COMPUTERNAME と Linux の USER・HOSTNAME の違いを .NET で吸収する
  $operator = [Environment]::UserName
  $machine = [Environment]::MachineName
  $files = @(@(Get-ChildItem $ddl -File -Filter '*.sql') + @(Get-ChildItem $here -File | Where-Object { $_.Extension -in '.sql', '.py', '.R', '.ps1' }) |
    Sort-Object FullName | ForEach-Object {
      [ordered]@{ path = $_.FullName.Substring($ddl.Length + 1).Replace('\', '/'); bytes = $_.Length
                  sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower() }
    })
  $logHash = (Get-FileHash $logPath -Algorithm SHA256).Hash.ToLower()
  $rec = [ordered]@{
    format = 'edc-oq-run/1'; run_id = $runId; script = 'ddl/tests/run_tests.ps1'
    started_at = $started.ToString('o'); finished_at = $finished.ToString('o')
    operator = $operator; host = $machine
    result = $(if ($passed) { 'passed' } else { 'failed' }); failure = $failure
    ok_lines = $ok; ng_lines = $ng; sections = $sections; versions = $versions
    log = [ordered]@{ file = "$runId.log"; lines = $lines.Count; sha256 = $logHash }
    files = $files
  }
  [IO.File]::WriteAllText((Join-Path $RecordDir "$runId.json"), ($rec | ConvertTo-Json -Depth 6), $utf8)
  # 日本時間は UTC+9 で夏時間がないため、時刻帯の名前（Windows と Linux で違う）を使わずに 9 時間を足す
  $md = New-Object 'System.Collections.Generic.List[string]'
  $md.Add("# DDL テストの実行記録 $runId")
  $md.Add('')
  $md.Add('| 項目 | 内容 |')
  $md.Add('|---|---|')
  $md.Add("| 実施（日本時間） | $($started.AddHours(9).ToString('yyyy-MM-dd HH:mm:ss'))〜$($finished.AddHours(9).ToString('HH:mm:ss')) |")
  $md.Add("| 実施者・端末 | $operator・$machine |")
  $md.Add("| 結果 | $(if ($passed) { '合格' } else { '不合格' })（OK $ok 行、NG $ng 行$(if ($failure) { "、止まった理由: $failure" })） |")
  foreach ($k in $versions.Keys) { $md.Add("| $k | $($versions[$k] -replace '\r?\n', ' ') |") }
  $md.Add("| ログ | $runId.log（$($lines.Count) 行、SHA-256 $logHash） |")
  $md.Add('')
  $md.Add('## 区分ごとの OK の行数')
  $md.Add('')
  $md.Add('| 区分 | OK |')
  $md.Add('|---|---|')
  foreach ($k in $sections.Keys) { $md.Add("| $k | $($sections[$k]) |") }
  $md.Add('')
  $md.Add('## 対象ファイル')
  $md.Add('')
  $md.Add('| ファイル | バイト | SHA-256 |')
  $md.Add('|---|---|---|')
  foreach ($f in $files) { $md.Add("| $($f.path) | $($f.bytes) | $($f.sha256) |") }
  $md.Add('')
  $md.Add('確認者（記録を確かめた人）: ＿＿＿＿＿＿＿＿　日付: ＿＿＿＿＿＿')
  [IO.File]::WriteAllLines((Join-Path $RecordDir "$runId.md"), $md, $utf8)
  Write-Host "記録: $(Join-Path $RecordDir $runId).log / .json / .md（$(if ($passed) { '合格' } else { '不合格' })）"
  if ($passed) { exit 0 } else { exit 1 }
}

$work = Join-Path ([IO.Path]::GetTempPath()) ("edc_ddl_test_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$data = Join-Path $work 'data'
$export = Join-Path $work 'audit_export.tsv'
$env:PGCLIENTENCODING = 'UTF8'
$psql = Get-PgTool 'psql'

function Invoke-Psql([string]$db, [string]$file, [string[]]$extra = @()) {
  # 判定（OK / NG）は NOTICE（標準エラー）に出る。PowerShell 5.1 は標準エラーを例外にするため、ここでは止めない。
  # 問い合わせの結果表は psql_out.txt に捨てる
  $ErrorActionPreference = 'Continue'
  & $psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p $Port -U postgres -d $db -o (Join-Path $work 'psql_out.txt') @extra -f $file 2>&1 |
    ForEach-Object { ("$_" -replace '^psql:.*?:\d+: (NOTICE|ERROR):\s+', '$1 ') -replace '^NOTICE ', '' }
  if ($LASTEXITCODE -ne 0) { throw "psql が失敗しました: $file" }
}

New-Item -ItemType Directory -Force $work | Out-Null
try {
  & (Get-PgTool 'initdb') -D $data -U postgres -A trust -E UTF8 --locale=C | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'initdb が失敗しました（Linux では root で動かさない）' }
  # 待ち受けは設定ファイルに書く（pg_ctl -o の引用符の扱いが OS で違うため）。Unix ソケットは作らない
  # （Linux の既定の /var/run/postgresql は一般の利用者が書けないことがある。接続はすべて 127.0.0.1 の TCP）
  [IO.File]::AppendAllText((Join-Path $data 'postgresql.conf'),
    "`nlisten_addresses = '127.0.0.1'`nport = $Port`nunix_socket_directories = ''`n", (New-Object Text.UTF8Encoding($false)))
  # パイプにつなぐと、常駐する postgres がパイプを持ち続けて呼び出し元が終わらないため、出力はファイルへ。
  # Start-Process -Wait は子プロセス（postgres）の終了まで待つため使わず、pg_ctl だけの終了を待つ
  $p = Start-Process -FilePath (Get-PgTool 'pg_ctl') -NoNewWindow -PassThru `
         -ArgumentList @('-D', "`"$data`"", '-l', "`"$(Join-Path $work 'pg.log')`"", '-w', 'start') `
         -RedirectStandardOutput (Join-Path $work 'pg_ctl.out') -RedirectStandardError (Join-Path $work 'pg_ctl.err')
  if ($onWindows) { $null = $p.Handle }   # 先に Handle を取らないと、終了後に ExitCode が読めない（PowerShell 5.1）
  if (-not $p.WaitForExit(60000) -or $p.ExitCode -ne 0) { throw 'PostgreSQL を起動できませんでした' }

  Invoke-Psql 'postgres' (Join-Path $ddl '00_bootstrap_roles.sql')
  Invoke-Psql 'edc' (Join-Path $ddl '01_foundation.sql')
  Invoke-Psql 'edc' (Join-Path $here '01_foundation_test.sql') @('-v', "export_file=$export")

  $oldEnc = [Console]::OutputEncoding
  [Console]::OutputEncoding = [Text.Encoding]::UTF8
  $env:PYTHONIOENCODING = 'utf-8'
  & $python -I (Join-Path $here 'verify_export.py') $export --expect-rows 5
  $rc = $LASTEXITCODE
  [Console]::OutputEncoding = $oldEnc
  if ($rc -ne 0) { throw '外部保管形式の検証が失敗しました' }

  # Identity・StudyBuild・Sites・Subjects・EditChecks・Queries（DS-02 16 章、DS-03 16 章、DS-04 12 章、DS-05 17 章、DS-06 14 章、DS-07 15 章）: 空のデータベースに 01 → 07 → テスト
  Write-Host '--- Identity・StudyBuild・Sites・Subjects・EditChecks・Queries'
  $mk = Join-Path $work 'create_identity_db.sql'
  [IO.File]::WriteAllText($mk, @"
CREATE DATABASE edc_modules OWNER edc_owner ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;
ALTER DATABASE edc_modules SET timezone = 'UTC';
REVOKE ALL ON DATABASE edc_modules FROM PUBLIC;
GRANT CONNECT ON DATABASE edc_modules TO edc_migrator, edc_app, edc_unblinded, edc_queue;
"@, (New-Object Text.UTF8Encoding($false)))
  Invoke-Psql 'postgres' $mk
  Invoke-Psql 'edc_modules' (Join-Path $ddl '01_foundation.sql')
  Invoke-Psql 'edc_modules' (Join-Path $ddl '02_identity.sql')
  Invoke-Psql 'edc_modules' (Join-Path $ddl '03_study_build.sql')
  Invoke-Psql 'edc_modules' (Join-Path $ddl '04_sites.sql')
  Invoke-Psql 'edc_modules' (Join-Path $ddl '05_subjects.sql')
  Invoke-Psql 'edc_modules' (Join-Path $ddl '06_edit_checks.sql')
  Invoke-Psql 'edc_modules' (Join-Path $ddl '07_queries.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '03_identity_test.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '04_study_build_test.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '05_sites_test.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '06_subjects_test.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '07_edit_checks_test.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '08_queries_test.sql')
  # Mcp（DS-08 12 章）: 先のテストの後に 08 を当ててからテスト
  Write-Host '--- Mcp'
  Invoke-Psql 'edc_modules' (Join-Path $ddl '08_mcp.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '09_mcp_test.sql')
  # Randomization（DS-09 15 章）: 09 を当ててからテスト。再計算用の記録を verify_replay.py で独立に再計算する
  Write-Host '--- Randomization'
  $replay = Join-Path $work 'rand_replay.jsonl'
  Invoke-Psql 'edc_modules' (Join-Path $ddl '09_randomization.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '10_randomization_test.sql') @('-v', "replay_file=$replay")
  $oldEnc = [Console]::OutputEncoding
  [Console]::OutputEncoding = [Text.Encoding]::UTF8
  & $python -I (Join-Path $here 'verify_replay.py') $replay --expect-allocations 93
  $rc = $LASTEXITCODE
  if ($rc -eq 0) {
    # R による独立した再計算（DS-14 6 章）。同じ記録・同じ件数
    & $rscript (Join-Path $here 'r_verify.R') $replay --expect-allocations 93
    $rc = $LASTEXITCODE
  }
  [Console]::OutputEncoding = $oldEnc
  if ($rc -ne 0) { throw '割付のリプレイ検証が失敗しました' }
  # Signatures（DS-10 10 章）: 10 を当ててからテスト（緊急キーオープンの関数を置き換えるため、割付のテストの後）
  Write-Host '--- Signatures'
  Invoke-Psql 'edc_modules' (Join-Path $ddl '10_signatures.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '11_signatures_test.sql')
  # Release（DS-11 16 章）: 11 を当ててからテスト（版を作る経路と入力に使う版の関数を置き換えるため、既存のテストの後）
  Write-Host '--- Release'
  Invoke-Psql 'edc_modules' (Join-Path $ddl '11_release.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '12_release_test.sql')
  # 出力（DS-12 16 章）: 版の展開は release_deploy_uat を使うため Release の後
  Write-Host '--- Exports'
  Invoke-Psql 'edc_modules' (Join-Path $ddl '12_exports.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '13_exports_test.sql')
  # アーカイブ（DS-13 16 章）: 終了の条件に DS-10 のロックと DS-12 の出力の完了の記録を使うため Exports の後。
  # 行は psql の \o で archive に書き、アーカイブの中の検証ツールで DB なしで確かめる（テストの途中と、DB から削除した後の 2 回）
  Write-Host '--- Archive'
  if ($work -match '\s') { throw "一時フォルダのパスに空白があります（psql のメタコマンドに渡せません）: $work" }
  $arc = Join-Path $work 'archive'
  foreach ($d in 'db', 'db_unblinded', 'audit', 'addendum', 'tools', 'crf', 'casebooks', 'data', 'documents') {
    New-Item -ItemType Directory -Force (Join-Path $arc $d) | Out-Null
  }
  $arcTool = Join-Path (Join-Path $arc 'tools') 'verify_archive.py'
  Copy-Item (Join-Path $here 'verify_archive.py') $arcTool
  Invoke-Psql 'edc_modules' (Join-Path $ddl '13_archive.sql')
  $oldEnc = [Console]::OutputEncoding
  [Console]::OutputEncoding = [Text.Encoding]::UTF8
  $env:PYTHONIOENCODING = 'utf-8'
  try {
    Invoke-Psql 'edc_modules' (Join-Path $here '14_archive_test.sql') @('-v', "archive_dir=$($arc.Replace('\', '/'))", '-v', "work_dir=$($work.Replace('\', '/'))", '-v', "python=$python")
    & $python -I $arcTool $arc
    $rc = $LASTEXITCODE
  } finally { [Console]::OutputEncoding = $oldEnc }
  if ($rc -ne 0) { throw 'アーカイブの DB なしの検証が失敗しました' }

  Invoke-Psql 'edc_modules' (Join-Path $ddl '14_job_queue.sql')
  Invoke-Psql 'edc_modules' (Join-Path $here '16_job_queue_test.sql')

  # 並行性（DS-01 11 章）: 20 本の同時書き込み、試験間で待たないこと
  Write-Host '--- 並行性'
  $conc = Join-Path $here '02_concurrency.sql'
  function Start-Psql([string]$part, [string]$tag) {
    $a = @('-X', '-q', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1', '-p', $Port, '-U', 'postgres', '-d', 'edc',
           '-v', "part=$part", '-v', "w=$tag", '-f', "`"$conc`"")
    $p = Start-Process -FilePath $psql -ArgumentList $a -NoNewWindow -PassThru `
           -RedirectStandardOutput (Join-Path $work "c_$tag.out") -RedirectStandardError (Join-Path $work "c_$tag.err")
    if ($onWindows) { $null = $p.Handle }
    return $p
  }
  $writers = 1..20 | ForEach-Object { Start-Psql 'writer' ('{0}' -f (100 + $_)) }
  foreach ($p in $writers) { if (-not $p.WaitForExit(60000) -or $p.ExitCode -ne 0) { throw "同時書き込みの psql が失敗しました（$($p.Id)）" } }
  Invoke-Psql 'edc' $conc @('-v', 'part=check', '-v', 'w=0')
  $holder = Start-Psql 'holder' '77'
  Start-Sleep -Seconds 2
  Invoke-Psql 'edc' $conc @('-v', 'part=lockcheck', '-v', 'w=0')
  if (-not $holder.WaitForExit(30000) -or $holder.ExitCode -ne 0) { throw 'ロックを持つ psql が失敗しました' }
  Write-Host '結果: 並行性もすべて合格'

  # 割付と電子署名の並行性（DS-14 7 章。DS-09・DS-10 で DS-14 に回したもの）: edc_modules に、14 のテストの後
  Write-Host '--- 並行性（割付・電子署名）'
  $conc2 = Join-Path $here '15_concurrency_test.sql'
  function Start-Part([string]$part, [string]$tag) {
    $a = @('-X', '-q', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1', '-p', $Port, '-U', 'postgres', '-d', 'edc_modules',
           '-v', "part=$part", '-v', "w=$tag", '-f', "`"$conc2`"")
    $p = Start-Process -FilePath $psql -ArgumentList $a -NoNewWindow -PassThru `
           -RedirectStandardOutput (Join-Path $work "m_${part}_$tag.out") -RedirectStandardError (Join-Path $work "m_${part}_$tag.err")
    if ($onWindows) { $null = $p.Handle }
    return $p
  }
  function Wait-Part($p, [string]$what) {
    if (-not $p.WaitForExit(120000) -or $p.ExitCode -ne 0) {
      Get-ChildItem $work -Filter 'm_*.err' | ForEach-Object { Get-Content $_.FullName -Encoding UTF8 | Where-Object { $_ -match 'ERROR|NG' } }
      throw "$what の psql が失敗しました"
    }
  }
  function Invoke-Part([string]$part, [string[]]$extra = @()) { Invoke-Psql 'edc_modules' $conc2 (@('-v', "part=$part", '-v', 'w=0') + $extra) }
  Invoke-Part 'setup'
  # 割付: 20 本が同時に 2 例ずつ → ロックを持つ間の別の試験・同じ試験 → 41 件の確認と再計算
  $ps = 1..20 | ForEach-Object { Start-Part 'rand_writer' "$_" }
  foreach ($p in $ps) { Wait-Part $p '同時の割付' }
  $h = Start-Part 'rand_holder' '0'
  Start-Sleep -Seconds 2
  Invoke-Part 'rand_lockcheck'
  Wait-Part $h '割付のロックを持つ'
  $replay2 = Join-Path $work 'rand_replay_concurrency.jsonl'
  Invoke-Part 'rand_check' @('-v', "replay_file=$replay2")
  $oldEnc = [Console]::OutputEncoding
  [Console]::OutputEncoding = [Text.Encoding]::UTF8
  try {
    & $python -I (Join-Path $here 'verify_replay.py') $replay2 --expect-allocations 41
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
      & $rscript (Join-Path $here 'r_verify.R') $replay2 --expect-allocations 41
      $rc = $LASTEXITCODE
    }
  } finally { [Console]::OutputEncoding = $oldEnc }
  if ($rc -ne 0) { throw '同時の割付のリプレイ検証が失敗しました' }
  # 署名: 値の変更がロックを持つ間の署名、署名がロックを持つ間の値の変更（打ち切るもの・待つもの）→ 10 本の繰り返し
  $h = Start-Part 'sig_hold_edit' '0'
  Start-Sleep -Seconds 2
  Invoke-Part 'sig_wait_sign'
  $l = Start-Part 'sig_late_sign' '0'
  Wait-Part $h '値の変更でロックを持つ'
  Wait-Part $l '待ってから署名する'
  $h = Start-Part 'sig_hold_sign' '0'
  Start-Sleep -Seconds 2
  Invoke-Part 'sig_wait_edit'
  $l = Start-Part 'sig_late_edit' '0'
  Wait-Part $h '署名でロックを持つ'
  Wait-Part $l '待ってから値を変える'
  Invoke-Part 'sig_check1'
  $h = Start-Part 'sig_hold_head' '0'
  Start-Sleep -Seconds 2
  $l = Start-Part 'sig_order_sign' '0'
  Start-Sleep -Seconds 1
  Invoke-Part 'sig_order_check'
  Wait-Part $h '監査証跡の先頭を持つ'
  Wait-Part $l '先頭を待ってから署名する'
  $ps = 1..10 | ForEach-Object { Start-Part 'sig_stress' "$_" }
  foreach ($p in $ps) { Wait-Part $p '署名と値の変更の繰り返し' }
  Invoke-Part 'sig_check'
  Write-Host '結果: 割付・電子署名の並行性もすべて合格'
}
finally {
  & (Get-PgTool 'pg_ctl') -D $data -m fast -w stop 2>$null | Out-Null
  if ($Keep) { Write-Host "残しました: $work" } else { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
}
