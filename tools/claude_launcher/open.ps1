# EDC の「Claude Code を開く」から呼ばれる（edc-claude://open?mcp=edc-uat&cwd=<作業フォルダ>。install.ps1 が登録する）
#
# 選んだ作業フォルダで Claude Code を起動し、押した環境の MCP だけを渡す（claude --mcp-config）。Claude Code の登録は変えない。
# リンクはどのサイトからも作れるため、受け取るのは環境の名前とフォルダだけ。つなぐ先の URL は、この PC に準備したファイルから読む
param([string]$Link)
$ErrorActionPreference = 'Stop'

function Stop-Launch([string]$Message) {
  Write-Host $Message -ForegroundColor Yellow
  [void](Read-Host 'Enter キーで閉じます')
  exit 1
}

if ($Link -cnotmatch '\Aedc-claude://open/?\?mcp=(edc-(?:dev|uat|prod))(?:&cwd=([^&#]*))?\z') { Stop-Launch 'リンクの形が違うため、開きませんでした。EDC の画面の「Claude Code を開く」から開いてください。' }
$name = $Matches[1]
$cwd = [uri]::UnescapeDataString([string]$Matches[2])
if ($cwd -eq '') { $cwd = $HOME }

$config = Join-Path $PSScriptRoot "$name.json"
if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { Stop-Launch "この PC では $name の準備がまだです。EDC の「Claude Code を開く」の窓に出る、準備のコマンドを流してください。" }

# EDC の画面と同じ規則（絶対パスだけ。ネットワークのパス・「..」・見えない文字は不可）
$unsafe = '[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]'
if ($cwd -notmatch '\A[A-Za-z]:[\\/]' -or $cwd -match $unsafe -or ($cwd -split '[\\/]') -contains '..') { Stop-Launch '作業フォルダは、C:\Users\name\work のような絶対パスで入れてください。' }
if (-not (Test-Path -LiteralPath $cwd -PathType Container)) { Stop-Launch "作業フォルダがありません: $cwd" }

$claude = @(Get-Command claude -CommandType Application -ErrorAction SilentlyContinue)[0].Source
if (-not $claude) { $claude = Join-Path $HOME '.local\bin\claude.exe' }
if (-not (Test-Path -LiteralPath $claude -PathType Leaf)) { Stop-Launch 'Claude Code が見つかりません。Claude Code を入れてから、もう一度開いてください。' }

Set-Location -LiteralPath $cwd
Write-Host "$name で開きます（作業フォルダ: $cwd）"
& $claude --mcp-config $config
