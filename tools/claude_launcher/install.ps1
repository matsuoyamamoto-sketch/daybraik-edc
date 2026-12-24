# EDC の「Claude Code を開く」の準備（PC ごと・環境ごとに 1 回。管理者の権限は要らない。README.md）
#   準備:   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Name edc-uat -Url https://<UAT のホスト名>/mcp
#   外す:   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Name edc-uat -Remove
# 置き場所は %LOCALAPPDATA%\edc-claude、リンクの登録は HKEY_CURRENT_USER（どちらもこの利用者だけ）
param(
  [Parameter(Mandatory)][ValidatePattern('\Aedc-(dev|uat|prod)\z')][string]$Name,
  [string]$Url,
  [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:LOCALAPPDATA 'edc-claude'
$key = 'HKCU\Software\Classes\edc-claude'
$config = Join-Path $folder "$Name.json"

if ($Remove) {
  if (Test-Path -LiteralPath $config) { [IO.File]::Delete($config) }
  if (-not (Test-Path -Path (Join-Path $folder 'edc-*.json'))) {
    [IO.File]::Delete((Join-Path $folder 'open.ps1'))
    & reg.exe query $key *> $null
    if ($LASTEXITCODE -eq 0) { & reg.exe delete $key /f | Out-Null }
  }
  Write-Host "$Name を外しました。"
  exit 0
}

# https だけ（この PC の中の開発の環境だけ http も）
if ($Url -cnotmatch '\A(https://[A-Za-z0-9.-]+|http://(localhost|127\.0\.0\.1))(:[0-9]{1,5})?/mcp\z') {
  Write-Host 'URL の形が違います。EDC の画面に出るコマンドをそのまま流してください。' -ForegroundColor Yellow
  exit 1
}
[void][IO.Directory]::CreateDirectory($folder)
# 書き写すので、ダウンロードの印（Mark of the Web）は付かない。PowerShell 5.1 が日本語を読めるよう BOM を付ける
$script = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'open.ps1'))
[IO.File]::WriteAllText((Join-Path $folder 'open.ps1'), $script, (New-Object Text.UTF8Encoding $true))
$json = '{"mcpServers":{"' + $Name + '":{"type":"http","url":"' + $Url + '","oauth":{"clientId":"claude-code"}}}}'
[IO.File]::WriteAllText($config, $json, (New-Object Text.UTF8Encoding $false))

$shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$command = '"' + $shell + '" -NoProfile -ExecutionPolicy RemoteSigned -File "' + (Join-Path $folder 'open.ps1') + '" "%1"'
$classes = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Classes\edc-claude')
$classes.SetValue('', 'URL:EDC Claude Code')
$classes.SetValue('URL Protocol', '')
$open = $classes.CreateSubKey('shell\open\command')
$open.SetValue('', $command)
$open.Close(); $classes.Close()
Write-Host "準備ができました: $Name（$Url）。EDC の「Claude Code を開く」から開いてください。"
