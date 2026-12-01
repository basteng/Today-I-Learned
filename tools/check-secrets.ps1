#Requires -Version 5.1
<#
.SYNOPSIS
    Scan every file that would be pushed, looking for things that should not be
    published to a public repository: credentials, real public IPs, private keys,
    personal email addresses.

.DESCRIPTION
    Scope is "what git would push": by default only tracked files are scanned
    (git ls-files). Use -All to scan the whole working tree instead.

    Severities:
      HIGH  blocks the upload: private keys, credential-looking assignments,
            public IPs used as a network endpoint
      LOW   warnings, shown only with -IncludeLow: bare public IPv4s, emails

    Lines matching tools/secret-allowlist.txt (one regex per line, '#' comments)
    are skipped, so known-safe lines can be whitelisted deliberately.

    Exit codes: 0 = no HIGH findings, 1 = HIGH findings, 2 = internal error.

.PARAMETER Path
    Repository root. Defaults to the current directory.

.PARAMETER All
    Scan all files on disk instead of only git-tracked files.

.PARAMETER IncludeLow
    Also report LOW findings (emails, bare public IPs).

.EXAMPLE
    pwsh tools/check-secrets.ps1

.EXAMPLE
    pwsh tools/check-secrets.ps1 -IncludeLow
#>
[CmdletBinding()]
param(
    [string]$Path = (Get-Location).Path,
    [switch]$All,
    [switch]$IncludeLow
)

$ErrorActionPreference = 'Stop'
$CJK = '[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef]'

# ---------------------------------------------------------------- helpers ----

function Get-RepoRoot([string]$p) {
    try {
        $r = git -C $p rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE -eq 0 -and $r) { return (Resolve-Path $r).Path }
    } catch { }
    return (Resolve-Path $p).Path
}

function Get-Snippet([string]$s) {
    $t = $s.Trim()
    if ($t.Length -gt 100) { $t = $t.Substring(0, 100) + '...' }
    return $t
}

$root = Get-RepoRoot $Path
Set-Location $root

$selfSkip = @(
    'tools/check-secrets.ps1',
    'tools/check-secrets.cmd',
    'tools/secret-allowlist.txt'
)

$binaryExt = @(
    '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.ico', '.svgz',
    '.pdf', '.zip', '.gz', '.7z', '.rar', '.xz', '.bz2', '.zst',
    '.xlsx', '.xls', '.docx', '.doc', '.pptx', '.ppt', '.odt',
    '.exe', '.dll', '.so', '.dylib', '.bin', '.pyc', '.class', '.jar',
    '.mp4', '.mov', '.avi', '.mp3', '.wav', '.flac',
    '.woff', '.woff2', '.ttf', '.otf', '.eot',
    '.pack', '.idx', '.lock'
)

# Values that are placeholders rather than secrets.
$placeholderPattern = '^(<[^>]*>|\*{3,}|x{3,}|X{3,}|\.{3,}|…+|REPLACE[_A-Z]*|YOUR[_A-Z]*|TODO|CHANGE[_A-Z]*|待填.*|示例.*|密码|IP|MY-VPS|<.*>)$'

function Test-Placeholder([string]$v) {
    if ([string]::IsNullOrWhiteSpace($v)) { return $true }
    if ($v -match $placeholderPattern) { return $true }
    if ($v -match '^\$\{?[A-Za-z_]') { return $true }          # shell variable
    if ($v -match '^[`\{%]') { return $true }                   # template / format string
    if ($v -match $CJK) { return $true }                        # prose, not a value
    return $false
}

function Test-SecretLooking([string]$v) {
    if ($v.Length -lt 8) { return $false }
    $hasDigit = $v -match '\d'
    $hasUpper = $v -cmatch '[A-Z]'
    $hasLower = $v -cmatch '[a-z]'
    $hasSym   = $v -match '[^A-Za-z0-9]'
    if ($hasDigit -and ($hasUpper -or $hasLower)) { return $true }
    if ($hasUpper -and $hasLower -and $v.Length -ge 16) { return $true }
    if ($hasSym -and $v.Length -ge 16) { return $true }
    return $false
}

function Test-PublicIPv4([string]$ip) {
    $o = $ip.Split('.')
    if ($o.Count -ne 4) { return $false }
    foreach ($x in $o) { if ([int]$x -gt 255) { return $false } }
    $a = [int]$o[0]; $b = [int]$o[1]
    if ($a -eq 0 -or $a -eq 10 -or $a -eq 127) { return $false }
    if ($a -eq 169 -and $b -eq 254) { return $false }
    if ($a -eq 172 -and $b -ge 16 -and $b -le 31) { return $false }
    if ($a -eq 192 -and $b -eq 168) { return $false }
    if ($a -eq 100 -and $b -ge 64 -and $b -le 127) { return $false }   # CGNAT / Tailscale
    if ($a -eq 198 -and $b -ge 18 -and $b -le 19) { return $false }    # RFC2544 benchmark range
    if ($a -eq 192 -and $b -eq 0 -and [int]$o[2] -eq 2) { return $false }   # TEST-NET-1
    if ($a -eq 198 -and $b -eq 51 -and [int]$o[2] -eq 100) { return $false } # TEST-NET-2
    if ($a -eq 203 -and $b -eq 0 -and [int]$o[2] -eq 113) { return $false }  # TEST-NET-3
    if ($a -ge 224) { return $false }
    return $true
}

# ---------------------------------------------------------------- rules -----

$rePrivateKey = [regex]'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----'
$reCredAssign = [regex]'(?i)\b(password|passwd|pwd|passphrase|token|secret|api[_-]?key|apikey|access[_-]?key)\b\s*[:=]\s*["'']?([^\s"'',;\]\)`]+)'
$reIPv4       = [regex]'\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b'
$reEndpoint   = [regex]'(?i)(://|@|\bssh\b|\bscp\b|\bport\b|\bserver\b|\bhost\b|\baddr\b|\bip\b|\bproxy\b)'
$reEmail      = [regex]'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}'

$allowFile = Join-Path $root 'tools/secret-allowlist.txt'
$allowList = @()
if (Test-Path $allowFile) {
    $allowList = @(Get-Content $allowFile -Encoding UTF8 |
        Where-Object { $_ -and -not $_.TrimStart().StartsWith('#') })
}
function Test-AllowListed([string]$line) {
    foreach ($p in $allowList) {
        try { if ($line -match $p) { return $true } } catch { }
    }
    return $false
}

# --------------------------------------------------------------- collect ----

$files = @()
if ($All) {
    $files = @(Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\\.git\\' })
} else {
    $raw = git -c core.quotePath=false -C $root ls-files
    foreach ($r in $raw) {
        if ([string]::IsNullOrWhiteSpace($r)) { continue }
        if ($r -match '[\\/]$') { continue }
        $full = Join-Path $root $r
        try {
            if (Test-Path -LiteralPath $full -PathType Leaf) { $files += (Get-Item -LiteralPath $full) }
        } catch { }
    }
}

$findings = New-Object System.Collections.ArrayList
$scanned = 0
$skipped = 0

foreach ($f in $files) {
    $rel = $f.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
    if ($selfSkip -contains $rel) { continue }
    if ($binaryExt -contains $f.Extension.ToLower()) { $skipped++; continue }
    if ($f.Length -gt 5MB) { $skipped++; continue }

    $lines = $null
    try { $lines = [System.IO.File]::ReadAllLines($f.FullName) } catch { continue }
    $scanned++

    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if (Test-AllowListed $line) { continue }
        $ln = $i + 1
        $isTocOrHeading = ($line -match '^\s{0,3}#{1,6}\s') -or ($line -match '\]\(#')

        # 1. private key material
        if ($rePrivateKey.IsMatch($line)) {
            [void]$findings.Add([pscustomobject]@{ Sev = 'HIGH'; Rule = 'private-key'; File = $rel; Line = $ln; Text = (Get-Snippet $line) })
            continue
        }

        # 2. credential-looking assignment
        foreach ($m in $reCredAssign.Matches($line)) {
            $val = $m.Groups[2].Value.Trim('"', "'")
            if (Test-Placeholder $val) { continue }
            if (-not (Test-SecretLooking $val)) { continue }
            [void]$findings.Add([pscustomobject]@{ Sev = 'HIGH'; Rule = 'credential'; File = $rel; Line = $ln; Text = (Get-Snippet $line) })
            break
        }

        # 3. IPv4 addresses
        foreach ($m in $reIPv4.Matches($line)) {
            $ip = $m.Value
            if (-not (Test-PublicIPv4 $ip)) { continue }
            $idx = $m.Index
            # skip version numbers / section numbers: 5.49.2.1, v1.2.3.4
            if ($idx -gt 0 -and $line[$idx - 1] -match '[0-9A-Za-z\._\-]') { continue }
            $end = $idx + $ip.Length
            if ($end -lt $line.Length -and $line[$end] -match '[0-9A-Za-z\.\-]') { continue }
            if ($isTocOrHeading) { continue }
            # HIGH only when the IP is actually used as a network endpoint
            $esc = [regex]::Escape($ip)
            $isEndpoint =
                ($line -match "://[^\s]*$esc") -or
                ($line -match "@$esc") -or
                ($line -match "${esc}:\d{2,5}") -or
                ($line -match "(?i)(server|addr|host)\s*[:=]\s*[`"']?$esc")
            $sev = if ($isEndpoint) { 'HIGH' } else { 'LOW' }
            $rule = if ($isEndpoint) { 'public-ip-endpoint' } else { 'public-ip' }
            [void]$findings.Add([pscustomobject]@{ Sev = $sev; Rule = $rule; File = $rel; Line = $ln; Text = (Get-Snippet $line) })
            break
        }

        # 4. personal email
        if (-not $isTocOrHeading) {
            foreach ($m in $reEmail.Matches($line)) {
                $mail = $m.Value
                if ($mail -match '(?i)(example\.(com|org|net)|noreply|no-reply|@localhost|@users\.noreply)') { continue }
                if ($mail -match '(?i)^git@') { continue }
                [void]$findings.Add([pscustomobject]@{ Sev = 'LOW'; Rule = 'email'; File = $rel; Line = $ln; Text = (Get-Snippet $line) })
                break
            }
        }
    }
}

# ---------------------------------------------------------------- report ----

$high = @($findings | Where-Object { $_.Sev -eq 'HIGH' } | Sort-Object File, Line)
$low  = @($findings | Where-Object { $_.Sev -eq 'LOW' }  | Sort-Object File, Line)

Write-Output ""
Write-Output "check-secrets  root=$root"
Write-Output ("scanned={0}  skipped={1}  HIGH={2}  LOW={3}" -f $scanned, $skipped, $high.Count, $low.Count)
Write-Output ""

if ($high.Count -gt 0) {
    Write-Output "=== HIGH (fix or mask before pushing) ==="
    foreach ($x in $high) {
        Write-Output ("  [{0}] {1}:{2}" -f $x.Rule, $x.File, $x.Line)
        Write-Output ("         {0}" -f $x.Text)
    }
    Write-Output ""
}

if ($low.Count -gt 0) {
    if ($IncludeLow) {
        Write-Output "=== LOW (review, usually background noise) ==="
        foreach ($x in $low) {
            Write-Output ("  [{0}] {1}:{2}  {3}" -f $x.Rule, $x.File, $x.Line, $x.Text)
        }
        Write-Output ""
    } else {
        Write-Output ("({0} LOW findings hidden; rerun with -IncludeLow)" -f $low.Count)
        Write-Output ""
    }
}

if ($high.Count -gt 0) {
    Write-Output "RESULT: BLOCK - fix or mask the HIGH findings above, then rerun."
    exit 1
}

Write-Output "RESULT: PASS - no HIGH findings."
exit 0
