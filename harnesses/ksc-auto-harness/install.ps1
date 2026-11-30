param(
    [Alias("CodexHome")]
    [string]$AgentHome = $(if ($env:AAALAB_AGENT_HOME) { $env:AAALAB_AGENT_HOME } elseif ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE ".codex" })
)

$ErrorActionPreference = "Stop"
$packRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$source = Join-Path $packRoot "skills\ksc-auto"
$targetSkills = Join-Path $AgentHome "skills"
$target = Join-Path $targetSkills "ksc-auto"

if (-not (Test-Path -LiteralPath $source)) {
    throw "Missing source skill: $source"
}

New-Item -ItemType Directory -Force -Path $targetSkills | Out-Null
if (Test-Path -LiteralPath $target) {
    Remove-Item -Recurse -Force -LiteralPath $target
}
Copy-Item -Recurse -Force -LiteralPath $source -Destination $targetSkills
Write-Output "Installed ksc-auto -> $target"
Write-Output "Restart your agent runtime so its skill registry reloads."
