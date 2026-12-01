# Start two linked MAME instances (side A = 1P/2P console, side B = 3P/4P).
# usage: .\link2.ps1 [-Rom out\puyo2_link.md] [-Mame path\to\mame.exe]
param(
    [string]$Rom = "$PSScriptRoot\out\puyo2_link.md",
    [string]$Mame = "mame.exe"
)
$romPath = (Resolve-Path -LiteralPath $Rom -ErrorAction Stop).ProviderPath
if (-not (Test-Path -LiteralPath $Mame -PathType Leaf)) { throw "MAME not found: $Mame (pass -Mame)" }
$mameDir = Split-Path $Mame
$session = Join-Path $env:TEMP ("md4plink-" + (Get-Date -Format yyyyMMdd-HHmmss))
New-Item -ItemType Directory $session | Out-Null
# Start-Process does not quote array elements: quote the paths ourselves
$mameArgs = @('megadrij', '-cart', "`"$romPath`"", '-pluginspath', "`"$PSScriptRoot\mame;$mameDir\plugins`"",
              '-plugin', 'md4plink', '-window', '-nomax', '-skip_gameinfo')
$env:MD4PLINK_DIR = $session
foreach ($side in 'A', 'B') {
    $env:MD4PLINK_SIDE = $side
    Start-Process $Mame -ArgumentList $mameArgs -WorkingDirectory $mameDir
}
Remove-Item Env:MD4PLINK_SIDE, Env:MD4PLINK_DIR
"session folder (logs): $session"
