$ErrorActionPreference = "Stop"

$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$errors = New-Object System.Collections.Generic.List[string]

$helpers = @(
    "ksc_check.sh", "ksc_free_gpus.sh", "ksc_guard.sh", "ksc_queue_add.sh",
    "ksc_queue_move.sh", "ksc_run.sh", "ksc_status.sh", "ksc_submit.sh",
    "ksc_upload.sh", "ksc_watch.sh", "ksc_watch_events.sh",
    "sbatch_container_template.sh", "sbatch_slots.sh",
    "sbatch_slots_hangang.sh", "sbatch_slots_hangang_cpu.sh"
)
$required = @(
    "README.md", "NOTICE", "LICENSE_AUDIT.md", "THIRD_PARTY_NOTICES.md",
    "install.ps1", "install.sh", "skills/ksc-auto/SKILL.md"
) + ($helpers | ForEach-Object { "skills/ksc-auto/scripts/$_" })

foreach ($name in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $root $name) -PathType Leaf)) {
        $errors.Add("Missing $name")
    }
}

$skillFile = Join-Path $root "skills/ksc-auto/SKILL.md"
if (Test-Path -LiteralPath $skillFile -PathType Leaf) {
    $skill = [System.IO.File]::ReadAllText($skillFile)
    $front = [regex]::Match($skill, "\A---\r?\n(.*?)\r?\n---\r?\n", [System.Text.RegularExpressions.RegexOptions]::Singleline)
    $validFront = $front.Success -and
        [regex]::IsMatch($front.Groups[1].Value, "(?m)^name:\s*ksc-auto\s*$") -and
        [regex]::IsMatch($front.Groups[1].Value, "(?m)^description:\s*\S")
    if (-not $validFront) {
        $errors.Add("Invalid SKILL.md frontmatter: expected name ksc-auto and a description")
    }
}

# Public-package patterns: the repository is public and the skill must stay free of account data.
$patterns = [ordered]@{
    "absolute Windows user path" = '(?i)\b[A-Z]:[\\/]+Users[\\/]'
    "WSL Windows user path"      = '(?i)/mnt/[a-z]/Users/'
    "KSC account-like ID"        = '(?i)\b[a-z]\d{3,4}[a-z]\d{2}\b'
    "e-mail address"             = '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}'
    "credential pattern"         = 'gh[pousr]_[A-Za-z0-9]{20,}|\bsk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----'
}

$self = $MyInvocation.MyCommand.Path
$textFiles = Get-ChildItem -LiteralPath $root -Recurse -File |
    Where-Object { $_.Extension -in ".md", ".sh", ".ps1" -or $_.Name -eq "NOTICE" } |
    Where-Object { $_.FullName -ne $self }

foreach ($file in $textFiles) {
    $rel = $file.FullName.Substring($root.Length + 1)
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    # A CR before a line end breaks the bash scripts under WSL; .ps1 files follow the repository rule (CRLF).
    if ($file.Extension -in ".md", ".sh" -and $bytes -contains 13) {
        $errors.Add("CR line ending (LF required): $rel")
    }
    $text = [System.IO.File]::ReadAllText($file.FullName)
    foreach ($label in $patterns.Keys) {
        if ([regex]::IsMatch($text, $patterns[$label])) {
            $errors.Add("Public-package ${label}: $rel")
        }
    }
}

if ($errors.Count -gt 0) {
    throw ($errors -join [Environment]::NewLine)
}
Write-Output "KSC auto harness structure OK."
