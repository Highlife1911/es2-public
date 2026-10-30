# The checks the setup scripts share (docs/dependencies.md): each tool's folder in the dependency directory holds an
# install.json with the tool's name, its version and the SHA-256 of every archive it was unpacked from. The scripts
# and the repository rules (MODULE.bazel) compare that record with their pins; nothing here downloads or writes.

$script:Problems = 0

function Reset-Es2Verdicts { $script:Problems = 0 }
function Get-Es2VerdictProblems { $script:Problems }

# One line "[OK|MISSING|MISMATCH|WARN] item - detail"; MISSING and MISMATCH count as problems.
function Write-Es2Verdict([string]$Status, [string]$Item, [string]$Detail) {
    Write-Output "[$Status] $Item - $Detail"
    if ($Status -in 'MISSING', 'MISMATCH') { $script:Problems++ }
}

# Compares <Folder>\install.json with a pin: Name, Version, Archives (archive name -> SHA-256) and Extra fields.
# Returns @{ Status = 'OK' | 'MISSING' | 'MISMATCH'; Detail = ...; Record = <parsed install.json or $null> }.
function Test-Es2InstallRecord {
    param(
        [Parameter(Mandatory)] [string]$Folder,
        [Parameter(Mandatory)] [string]$Name,
        [Parameter(Mandatory)] [string]$Version,
        [Parameter(Mandatory)] [hashtable]$Archives,
        [hashtable]$Extra = @{}
    )
    $path = Join-Path $Folder 'install.json'
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        $what = if (Test-Path -LiteralPath $Folder) { "$Folder has no install.json" } else { "$Folder absent" }
        return @{ Status = 'MISSING'; Detail = $what; Record = $null }
    }
    try { $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
    catch { return @{ Status = 'MISMATCH'; Detail = "$path is not valid JSON"; Record = $null } }
    $problems = @()
    if ($record.name -ne $Name -or $record.version -ne $Version) { $problems += "it names $($record.name) $($record.version)" }
    foreach ($archive in $Archives.Keys) {
        $has = if ($record.archives) { $record.archives.$archive } else { $null }
        if ($has -ne $Archives[$archive]) { $problems += "archive $archive has $(if ($has) { $has } else { 'no entry' }), the pin is $($Archives[$archive])" }
    }
    foreach ($field in $Extra.Keys) {
        if ($record.$field -ne $Extra[$field]) { $problems += "$field is '$($record.$field)', the pin is '$($Extra[$field])'" }
    }
    if ($problems) { return @{ Status = 'MISMATCH'; Detail = "$path does not hold the pin: $($problems -join '; ')"; Record = $record } }
    return @{ Status = 'OK'; Detail = "$Name $Version, $path matches the pinned archive SHA-256"; Record = $record }
}

# The text of a pin for a MISSING line: where its archive comes from.
function Format-Es2Pin([hashtable]$Pin) { "pinned archive $($Pin.archive) ($($Pin.url), SHA-256 $($Pin.sha256))" }

Export-ModuleMember -Function Reset-Es2Verdicts, Get-Es2VerdictProblems, Write-Es2Verdict, Test-Es2InstallRecord, Format-Es2Pin
