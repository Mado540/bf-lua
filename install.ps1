# bf-lua installer for Windows PowerShell — downloads the BF-Tools scripts
# into an EdgeTX SD card root (the drive that contains SCRIPTS\ or RADIO\,
# or a removable USB drive).
#
# Usage:
#   .\install.ps1                 -> scans drives and asks (menu if several)
#   .\install.ps1 -Path E:\
# or from GitHub:
#   $s = "$env:TEMP\bf-install.ps1"
#   Invoke-WebRequest -UseBasicParsing -Uri https://raw.githubusercontent.com/Mado540/bf-lua/main/install.ps1 -OutFile $s
#   powershell -ExecutionPolicy Bypass -File $s
#
# Env: BF_LUA_BASE overrides the raw source URL (for testing / forks).
param([string]$Path = "")

$ErrorActionPreference = "Stop"
$Base = if ($env:BF_LUA_BASE) { $env:BF_LUA_BASE } else { "https://raw.githubusercontent.com/Mado540/bf-lua/main" }

function Get-Candidates {
  $seen = @{}
  $list = @()
  try {
    Get-CimInstance Win32_LogicalDisk | ForEach-Object {
      if ($_.DeviceID -and $_.DriveType -ne 4) {
        $root = "$($_.DeviceID)\"
        $edge = (Test-Path (Join-Path $root 'SCRIPTS')) -or (Test-Path (Join-Path $root 'RADIO'))
        if ($_.DriveType -eq 2 -or $edge) {
          if (-not $seen[$root]) {
            $seen[$root] = $true
            $list += [pscustomobject]@{ Root = $root; Edge = $edge; Label = $_.VolumeName }
          }
        }
      }
    }
  } catch { }
  return $list
}

$Dest = ""
if ($Path) {
  $Dest = $Path.Trim()
} else {
  $c = @(Get-Candidates)
  if ($c.Count -eq 0) {
    Write-Host "No removable drive and no drive with SCRIPTS\ or RADIO\ found."
    $ans = Read-Host "Plug the radio in via USB, or type the SD card path (e.g. E:\), Enter to abort"
    if ($ans -and (Test-Path $ans)) { $Dest = $ans } else { exit 1 }
  } elseif ($c.Count -eq 1) {
    $Dest = $c[0].Root
    Write-Host "SD card: $Dest"
  } else {
    Write-Host "Select SD card:"
    for ($i = 0; $i -lt $c.Count; $i++) {
      $tag = if ($c[$i].Edge) { "  (EdgeTX)" } else { "" }
      Write-Host ("  {0}) {1} {2}{3}" -f ($i + 1), $c[$i].Root, $c[$i].Label, $tag)
    }
    $ans = Read-Host "Number or path [1-$($c.Count)]"
    if ($ans -match '^\d+$' -and [int]$ans -ge 1 -and [int]$ans -le $c.Count) {
      $Dest = $c[([int]$ans - 1)].Root
    } elseif ($ans -and (Test-Path $ans)) {
      $Dest = $ans
    } else {
      Write-Host "aborted: no valid selection"
      exit 1
    }
  }
}

if (-not (Test-Path $Dest)) { Write-Host "not a directory: $Dest"; exit 1 }
$Dest = (Resolve-Path $Dest).Path
if (-not (Test-Path (Join-Path $Dest 'SCRIPTS')) -and -not (Test-Path (Join-Path $Dest 'RADIO'))) {
  Write-Host "note: $Dest does not look like an EdgeTX SD card (no SCRIPTS\, no RADIO\)"
}
$Tools = Join-Path $Dest 'SCRIPTS\TOOLS'

$files = @(
  @('bf_tools.lua', 'bf_tools.lua'),
  @('BFTOOLS/bf_probe.lua', 'BFTOOLS/bf_probe.lua'),
  @('BFTOOLS/bf_modes.lua', 'BFTOOLS/bf_modes.lua'),
  @('wtshtf/bf_blackbox.lua', 'WTSHTF/bf_blackbox.lua'),
  @('wtshtf/bf_idle.lua', 'WTSHTF/bf_idle.lua')
)
foreach ($f in $files) {
  $dstRel = $f[1].Replace('/', '\')
  $dst = Join-Path $Tools $dstRel
  $dir = Split-Path $dst -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
  Invoke-WebRequest -UseBasicParsing -Uri "$Base/$($f[0])" -OutFile $dst
  Write-Host "installed SCRIPTS\TOOLS\$dstRel"
}

# remove the old top-level layout (they would show up as extra Tools entries)
foreach ($old in @('bf_probe.lua', 'bf_modes.lua', 'wtshtf.lua')) {
  $p = Join-Path $Tools $old
  if (Test-Path $p) { Remove-Item -Force $p; Write-Host "removed old SCRIPTS\TOOLS\$old" }
}

Write-Host "done. On the radio: SYS -> Tools -> BF-Tools"
