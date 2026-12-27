#Requires -Version 5.1
<#
.SYNOPSIS
    Download everything the arena.ai VM needs but cannot fetch itself.

.DESCRIPTION
    One-shot Windows wrapper around tools/fetch/fetch_deps.py.

    Default run - the essentials (C/C++ with GUI, display, OpenGL, PDFium, debuggers, Rust):

        debs    cpp-base, display, gl, pdf, debug   (spec.json -> default_profiles)
        rust    rustc + cargo + clippy + rustfmt + libstd (PyPI wheels)
        verify  re-check every checksum that was written
        bundle  dist\arena-libs-bundle-<stamp>.zip  ->  carry to the VM

    Options for the rest:

        -WithStacks   Go, JDK (with javac), .NET, PHP, jq/rg/fzf/gh/yq
        -Everything   every .deb profile (= -Profile full) plus -WithStacks
        -LockFile     vendor the crates of a Cargo.lock as well
        -DryRun       resolve and print, download nothing

.PARAMETER Profile
    One or more .deb profiles from spec.json:
    cpp-base, cpp-gui, tauri, display, gl, pdf, debug, full.

.PARAMETER Everything
    Shortcut for -Profile full -WithStacks.

.PARAMETER WithStacks
    Also download language runtimes that only exist on blocked hosts
    (go.dev, builds.dotnet.microsoft.com, GitHub release assets).

.PARAMETER SkipDebs
    Do not download .deb files.
.PARAMETER SkipRust
    Do not download the Rust toolchain.
.PARAMETER SkipBundle
    Do not zip the result.
.PARAMETER SkipVerify
    Do not re-check checksums at the end.

.PARAMETER DryRun
    Print what would be downloaded and stop. Nothing is written.

.PARAMETER RustVersion
    Override the Rust version pinned in spec.json (e.g. 1.97.0).

.PARAMETER RustSource
    pypi (default, works from anywhere) or rust-lang (needs static.rust-lang.org).

.PARAMETER LockFile
    Path to a Cargo.lock whose crates should be downloaded too.

.PARAMETER PythonExe
    Full path to python.exe, if auto-detection cannot find one (e.g. a store
    install or a non-standard location).

.PARAMETER CheckPython
    Only report how Python was located (or why it was not), then exit.

.PARAMETER Full
    Include the Rust wheel payload (~282 MB) in the bundle. By default the
    bundle is "lean": pypi.org is reachable from the VM, so bootstrap.sh
    downloads Rust there instead of carrying it over.

.PARAMETER SplitMb
    Also cut the bundle into parts of at most this many MiB (default 95), so
    every file stays under GitHub's 100 MB per-file limit and can be committed.
    Pass 0 to keep a single archive.

.PARAMETER OutDir
    Where to put the bundle (default: <repo>\dist).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1 -Everything

.EXAMPLE
    .\tools\fetch\fetch-all.ps1 -Profile cpp-gui,debug -WithStacks -LockFile C:\src\app\Cargo.lock

.EXAMPLE
    .\tools\fetch\fetch-all.ps1 -DryRun -Profile tauri
#>
[CmdletBinding()]
param(
    [string[]]$Profile,
    [switch]$Everything,
    [switch]$WithStacks,
    [switch]$SkipDebs,
    [switch]$SkipRust,
    [switch]$SkipBundle,
    [switch]$SkipVerify,
    [switch]$DryRun,
    [string]$RustVersion,
    [string]$RustSource = 'pypi',
    [string]$LockFile,
    [string]$OutDir,
    [string]$PythonExe,
    [switch]$CheckPython,
    [switch]$Full,
    [int]$SplitMb = 95
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- locations --
$here = $PSScriptRoot
if (-not $here) {
    $here = Split-Path -Parent $MyInvocation.MyCommand.Definition
}
$repoRoot = Split-Path -Parent (Split-Path -Parent $here)
$fetchScript = Join-Path $here 'fetch_deps.py'
$distDir = $OutDir
if (-not $distDir) {
    $distDir = Join-Path $repoRoot 'dist'
}

if (-not (Test-Path -LiteralPath $fetchScript)) {
    Write-Host ""
    Write-Host "ERROR: tools\fetch\fetch_deps.py was not found next to this script." -ForegroundColor Red
    Write-Host ("       looked in: " + $here)
    Write-Host "       Clone the repository first, then run the script from inside the checkout:"
    Write-Host "         git clone https://github.com/Ulyanique/arena.libs"
    Write-Host "         cd arena.libs"
    Write-Host "         powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1"
    exit 1
}

# ------------------------------------------------------------------- python --
# Finding Python on Windows is harder than it looks: the `python` on PATH is
# often the Microsoft Store app-alias stub (a 0-byte reparse point that opens
# the Store and exits 9009), while the real interpreter sits in
# %LOCALAPPDATA%\Programs\Python\PythonXY and is only reachable through `py`.
# So: try the launcher first, ask it what it knows, then probe the usual
# install directories, and report what happened for every candidate.
function Get-PythonCandidates {
    param([string]$Explicit)

    $raw = New-Object System.Collections.ArrayList
    if ($Explicit) { [void]$raw.Add(@($Explicit)) }

    [void]$raw.Add(@('py', '-3'))
    [void]$raw.Add(@('py'))

    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if (Get-Command py -ErrorAction SilentlyContinue) {
            foreach ($line in (& py '-0p' 2>&1)) {
                $found = [regex]::Match("$line", '([A-Za-z]:\\[^"\r\n]*?python\.exe)')
                if ($found.Success) { [void]$raw.Add(@($found.Groups[1].Value)) }
            }
        }
    } catch {
        # no launcher: the directory probe below still applies
    }
    $ErrorActionPreference = $oldEap

    [void]$raw.Add(@('python'))
    [void]$raw.Add(@('python3'))

    $patterns = @()
    if ($env:LOCALAPPDATA) {
        $patterns += (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python3*\python.exe')
    }
    if ($env:ProgramFiles) {
        $patterns += (Join-Path $env:ProgramFiles 'Python3*\python.exe')
    }
    if (${env:ProgramFiles(x86)}) {
        $patterns += (Join-Path ${env:ProgramFiles(x86)} 'Python3*\python.exe')
    }
    $patterns += 'C:\Python3*\python.exe'
    # Conda/Miniconda are common on developer machines and never register with
    # the py launcher.
    foreach ($root in @($env:USERPROFILE, $env:LOCALAPPDATA, $env:ProgramData)) {
        if (-not $root) { continue }
        $patterns += (Join-Path $root 'anaconda3\python.exe')
        $patterns += (Join-Path $root 'miniconda3\python.exe')
        $patterns += (Join-Path $root 'anaconda3\envs\*\python.exe')
        $patterns += (Join-Path $root 'miniconda3\envs\*\python.exe')
    }
    foreach ($pattern in $patterns) {
        foreach ($file in (Get-ChildItem -Path $pattern -ErrorAction SilentlyContinue |
                           Sort-Object -Property FullName -Descending)) {
            [void]$raw.Add(@($file.FullName))
        }
    }

    $unique = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($call in $raw) {
        $key = ($call -join ' ')
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        [void]$unique.Add($call)
    }
    return ,$unique
}

function Test-PythonCall {
    param([object[]]$Call)

    $exe = [string]$Call[0]
    $prefix = @()
    if ($Call.Count -gt 1) { $prefix = @($Call[1..($Call.Count - 1)]) }

    $probe = [pscustomobject]@{
        Command = ($exe + ' ' + ($prefix -join ' ')).Trim()
        Path    = ''
        Ok      = $false
        Version = ''
        Detail  = ''
    }

    $cmd = Get-Command $exe -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { $probe.Path = [string]$cmd.Source }
    if (-not $cmd) {
        $probe.Detail = 'not found (PATH lookup and given path)'
        return $probe
    }
    if ($probe.Path -like '*\WindowsApps\*') {
        $probe.Detail = 'Microsoft Store app-alias stub, not a real interpreter'
        return $probe
    }

    # Two probes, because argument quoting is the thing that breaks native calls
    # in Windows PowerShell 5.1: it does not escape embedded double quotes, so
    # 'print("3")' reaches Python as 'print(3)' -> SyntaxError -> looks exactly
    # like "no Python installed". `--version` needs no quoting at all, and the
    # -c fallback deliberately contains no quote characters either.
    $attempts = @()
    $attempts += ,@('--version')
    $attempts += ,@('-c', 'import sys; print(sys.version.split()[0])')

    $failure = 'no output'
    foreach ($extra in $attempts) {
        $probeArgs = @()
        $probeArgs += $prefix
        $probeArgs += $extra

        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $code = -1
        $text = ''
        try {
            $out = & $exe @probeArgs 2>&1
            $code = $LASTEXITCODE
            $text = ((@($out) | ForEach-Object { "$_" }) -join ' ').Trim()
        } catch {
            $code = -1
            $text = 'could not start: ' + $_.Exception.Message
        }
        $ErrorActionPreference = $oldEap

        if ($text.Length -gt 150) { $text = $text.Substring(0, 147) + '...' }

        if ($code -ne 0) {
            $failure = 'exit code ' + $code
            if ($text) { $failure = $failure + ': ' + $text }
            continue
        }

        $match = [regex]::Match($text, '([0-9]+)\.([0-9]+)')
        if (-not $match.Success) {
            $failure = 'unexpected output: ' + $text
            continue
        }

        $major = [int]$match.Groups[1].Value
        $minor = [int]$match.Groups[2].Value
        if (($major -lt 3) -or (($major -eq 3) -and ($minor -lt 8))) {
            $probe.Detail = 'Python ' + $major + '.' + $minor + ' is too old (3.8+ required)'
            return $probe
        }

        $probe.Ok = $true
        $probe.Version = $match.Value
        $probe.Detail = 'ok'
        return $probe
    }

    $probe.Detail = $failure
    return $probe
}

$py = $null
$pythonDiagnostics = New-Object System.Collections.ArrayList
foreach ($candidate in (Get-PythonCandidates -Explicit $PythonExe)) {
    $result = Test-PythonCall -Call $candidate
    [void]$pythonDiagnostics.Add($result)
    if (-not $result.Ok) { continue }
    $prefix = @()
    if ($candidate.Count -gt 1) { $prefix = @($candidate[1..($candidate.Count - 1)]) }
    $py = [pscustomobject]@{
        Exe     = [string]$candidate[0]
        Prefix  = $prefix
        Version = $result.Version
        Path    = $result.Path
        Label   = $result.Command
    }
    break
}

if (-not $py) {
    Write-Host ''
    Write-Host 'ERROR: no usable Python 3.8+ interpreter found.' -ForegroundColor Red
    Write-Host ''
    Write-Host '  What was tried:' -ForegroundColor Yellow
    foreach ($item in $pythonDiagnostics) {
        Write-Host ('    {0,-34} {1}' -f $item.Command, $item.Detail) -ForegroundColor DarkGray
        if ($item.Path) {
            Write-Host ('    {0,-34} -> {1}' -f '', $item.Path) -ForegroundColor DarkGray
        }
    }
    Write-Host ''
    Write-Host '  Fix one of these, then re-run the same command:' -ForegroundColor Cyan
    Write-Host '    1. see what Windows thinks is installed:'
    Write-Host '         where.exe py ; where.exe python ; py -0p'
    Write-Host '    2. install Python 3.12 with the launcher and PATH:'
    Write-Host '         winget install --id Python.Python.3.12 -e'
    Write-Host '       (or https://www.python.org/downloads/windows/ , tick "Add python.exe to PATH")'
    Write-Host '    3. if python.exe opens the Microsoft Store, disable the alias:'
    Write-Host '         Settings > Apps > Advanced app settings > App execution aliases'
    Write-Host '         -> turn OFF python.exe and python3.exe'
    Write-Host '    4. or name the interpreter yourself:'
    Write-Host '         powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1'
    Write-Host '             -PythonExe "C:\Users\<you>\AppData\Local\Programs\Python\Python312\python.exe"'
    Write-Host ''
    Write-Host ('  host: PowerShell ' + $PSVersionTable.PSVersion.ToString() +
               ', ' + [System.Environment]::OSVersion.VersionString)
    exit 1
}

if ($CheckPython) {
    Write-Host ''
    Write-Host 'Python detection' -ForegroundColor Cyan
    foreach ($item in $pythonDiagnostics) {
        $mark = 'skip'
        if ($item.Ok) { $mark = 'USE ' }
        Write-Host ('  {0} {1,-34} {2}' -f $mark, $item.Command, $item.Detail) -ForegroundColor DarkGray
        if ($item.Path) {
            Write-Host ('       {0,-34} -> {1}' -f '', $item.Path) -ForegroundColor DarkGray
        }
    }
    Write-Host ''
    Write-Host ('  chosen: ' + $py.Path + '  (Python ' + $py.Version + ')') -ForegroundColor Green
    Write-Host '  nothing was downloaded; drop -CheckPython to run the real thing'
    Write-Host ''
    exit 0
}

# ---------------------------------------------------------------- pester-free helpers --
$script:stepNo = 0
$script:stepTotal = 1
if (-not $SkipDebs) { $script:stepTotal++ }
if (-not $SkipRust) { $script:stepTotal++ }
if ($LockFile) { $script:stepTotal++ }
if ($WithStacks -or $Everything) { $script:stepTotal++ }
if (-not $SkipVerify) { $script:stepTotal++ }
if (-not $SkipBundle -and -not $DryRun) { $script:stepTotal++ }

function Write-Step {
    param([string]$Text)
    $script:stepNo++
    Write-Host ""
    Write-Host ("[" + $script:stepNo + "/" + $script:stepTotal + "] " + $Text) -ForegroundColor Cyan
}

function Invoke-Fetch {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$Label = 'fetch',
        [switch]$AllowFailure,
        [switch]$NoDryRunSupport
    )
    $callArgs = @()
    $callArgs += $py.Prefix
    $callArgs += $fetchScript
    $callArgs += $Arguments
    if ($DryRun -and $NoDryRunSupport) {
        Write-Host ("  [dry-run] would run: " + $py.Exe + " " + ($callArgs -join ' ')) -ForegroundColor DarkYellow
        return
    }
    Write-Host ("  > " + $py.Exe + " " + ($callArgs -join ' ')) -ForegroundColor DarkGray
    & $py.Exe @callArgs
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        if ($AllowFailure) {
            Write-Warning ("'" + $Label + "' exited with code " + $code + " (continuing)")
        } else {
            throw ("'" + $Label + "' failed with exit code " + $code)
        }
    }
}

# ---------------------------------------------------------------- transcript --
$transcriptStarted = $false
try {
    if (-not (Test-Path -LiteralPath $distDir)) {
        New-Item -ItemType Directory -Force -Path $distDir | Out-Null
    }
    $logPath = Join-Path $distDir ('fetch-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
    try {
        Start-Transcript -Path $logPath -Force | Out-Null
        $transcriptStarted = $true
    } catch {
        $logPath = $null
    }

    # ------------------------------------------------------------- resolution --
    $defaultProfiles = @('cpp-base', 'display', 'gl', 'pdf', 'debug')
    $specPath = Join-Path $here 'spec.json'
    if (Test-Path -LiteralPath $specPath) {
        try {
            $specData = (Get-Content -LiteralPath $specPath -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($specData.default_profiles -and @($specData.default_profiles).Count -gt 0) {
                $defaultProfiles = @($specData.default_profiles | ForEach-Object { [string]$_ })
            }
        } catch {
            # fall back to the built-in default_profiles list
        }
    }

    if ($Everything) {
        $debsProfiles = @('full')
        $WithStacks = [switch]$true
    } elseif ($Profile -and $Profile.Count -gt 0) {
        $debsProfiles = $Profile
    } else {
        $debsProfiles = $defaultProfiles
    }

    $modeText = 'download'
    if ($DryRun) { $modeText = 'dry run (nothing is written)' }

    Write-Host ""
    Write-Host "arena.libs :: fetch-all" -ForegroundColor Cyan
    Write-Host ("  repo    : " + $repoRoot)
    Write-Host ("  python  : " + $py.Version + "  " + $py.Path)
    Write-Host ("  mode    : " + $modeText)
    if (-not $SkipDebs) {
        Write-Host ("  debs    : " + ($debsProfiles -join ', '))
    }
    if (-not $SkipRust) {
        $rustLabel = 'from spec.json'
        if ($RustVersion) { $rustLabel = $RustVersion }
        Write-Host ("  rust    : " + $rustLabel + "  (source: " + $RustSource + ")")
    }
    if ($LockFile) {
        Write-Host ("  crates  : " + $LockFile)
    }
    if ($WithStacks -or $Everything) {
        Write-Host "  stacks  : Go, JDK, .NET, PHP, jq/rg/fzf/gh/yq"
    }
    if (-not $SkipBundle) {
        $bundleKind = 'lean (Rust comes from PyPI on the VM)'
        if ($Full) { $bundleKind = 'full (Rust wheels included)' }
        Write-Host ("  bundle  : " + $bundleKind)
    }
    Write-Host ("  output  : " + $distDir)

    # ---------------------------------------------------------------- preflight --
    Write-Step 'Preflight: python, network, blocked hosts'
    Invoke-Fetch -Arguments @('doctor') -Label 'doctor' -AllowFailure

    # --------------------------------------------------------------------- debs --
    if (-not $SkipDebs) {
        Write-Step ('Debian packages: ' + ($debsProfiles -join ', '))
        $debArgs = @('debs')
        foreach ($p in $debsProfiles) {
            $debArgs += @('--profile', $p)
        }
        if ($DryRun) {
            $debArgs += '--dry-run'
        }
        Invoke-Fetch -Arguments $debArgs -Label 'debs'
    }

    # --------------------------------------------------------------------- rust --
    if (-not $SkipRust) {
        Write-Step 'Rust toolchain (rustc, cargo, clippy, rustfmt, libstd)'
        $rustArgs = @('rust', '--source', $RustSource)
        if ($RustVersion) {
            $rustArgs += @('--version', $RustVersion)
        }
        Invoke-Fetch -Arguments $rustArgs -Label 'rust' -NoDryRunSupport:([bool]$DryRun)
    }

    # ------------------------------------------------------------------- crates --
    if ($LockFile) {
        Write-Step ('Crates for ' + $LockFile)
        $crateArgs = @('crates', '--lock', $LockFile)
        if ($DryRun) {
            $crateArgs += '--dry-run'
        }
        Invoke-Fetch -Arguments $crateArgs -Label 'crates'
    }

    # ------------------------------------------------------------------- stacks --
    if ($WithStacks -or $Everything) {
        Write-Step 'Language runtimes the VM cannot reach (blocked hosts only)'
        Invoke-Fetch -Arguments @('stacks', '--all') -Label 'stacks'
    }

    # ------------------------------------------------------------------- verify --
    if (-not $SkipVerify -and -not $DryRun) {
        Write-Step 'Checksums of everything that was downloaded'
        Invoke-Fetch -Arguments @('verify') -Label 'verify'
    }

    # ------------------------------------------------------------------- bundle --
    $bundlePath = $null
    if (-not $SkipBundle -and -not $DryRun) {
        Write-Step 'Bundle for the VM'
        $bundleArgs = @('bundle')
        if ($OutDir) { $bundleArgs += @('--out', $OutDir) }
        if (-not $Full) { $bundleArgs += '--lean' }
        if ($SplitMb -gt 0) { $bundleArgs += @('--split', [string]$SplitMb) }
        Invoke-Fetch -Arguments $bundleArgs -Label 'bundle' 
        $bundlePath = Get-ChildItem -Path $distDir -Filter 'arena-libs-bundle-*.zip' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
    }

    # ------------------------------------------------------------------ summary --
    Write-Host ""
    if ($DryRun) {
        Write-Host "Dry run finished - nothing was downloaded." -ForegroundColor Yellow
        Write-Host "Drop -DryRun (or run without it) to actually fetch these files."
    } else {
        Write-Host "Done." -ForegroundColor Green
        if ($bundlePath) {
            $size = [math]::Round($bundlePath.Length / 1048576, 1)
            $hash = (Get-FileHash -Path $bundlePath.FullName -Algorithm SHA256).Hash.ToLower()
            $parts = @(Get-ChildItem -Path $bundlePath.DirectoryName `
                        -Filter ($bundlePath.Name + '.part-*') -ErrorAction SilentlyContinue |
                        Sort-Object Name)
            Write-Host ""
            Write-Host ("  bundle : " + $bundlePath.FullName)
            Write-Host ("  size   : " + $size + " MB")
            Write-Host ("  sha256 : " + $hash)
            if ($parts.Count -gt 0) {
                $partMb = [math]::Round($parts[0].Length / 1048576, 1)
                Write-Host ("  parts  : " + $parts.Count + " x <= " + $partMb + " MB (GitHub allows 100 MB per file)")
            }
            Write-Host ""
            Write-Host "  Carry it to the VM, then:" -ForegroundColor Cyan
            if ($parts.Count -gt 0) {
                Write-Host "    python3 tools/fetch/fetch_deps.py join *.parts.json --out /tmp/bundle.zip"
                Write-Host "    unzip /tmp/bundle.zip -d ~/arena.libs"
                Write-Host "    # without python: cat *.part-* > bundle.zip"
                Write-Host "    #   Windows side: cmd /c copy /b " + $bundlePath.Name + ".part-* bundle.zip"
            } else {
                Write-Host ("    unzip " + $bundlePath.Name + " -d ~/arena.libs")
            }
            Write-Host "    cd ~/arena.libs"
            Write-Host "    sudo ./scripts/bootstrap.sh"
            Write-Host "    ./scripts/verify.sh                  # 19 checks"
            Write-Host "    sudo ./scripts/gen-manifest.sh        # checksums for the new .deb files"
            if ($WithStacks -or $Everything) {
                Write-Host "    sudo ./scripts/install-runtimes.sh --vendor   # Go, JDK, .NET, PHP, devtools"
            }
            Write-Host ""
            if ($parts.Count -gt 0) {
                Write-Host "  Every part is under GitHub's 100 MB per-file limit, so this works:"
                Write-Host ("    git add -f dist\" + $bundlePath.Name + ".part-* dist\" + $bundlePath.Name + ".parts.json")
                Write-Host "    git commit -m 'carry the bundle' ; git push        # dist/ is gitignored -> -f"
                Write-Host "    # on the VM: git clone <repo> /tmp/t && python3 tools/fetch/fetch_deps.py join /tmp/t/*.parts.json"
                Write-Host ""
            } elseif ($size -ge 100) {
                Write-Host "  WARNING: this file is over GitHub's 100 MB per-file limit." -ForegroundColor Yellow
                Write-Host "  Re-run with -SplitMb 95 (or use the file panel / scp)." -ForegroundColor Yellow
                Write-Host ""
            }
            Write-Host "  No shared folder? Upload it in the arena.ai chat/file panel (the file lands"
            Write-Host "  in the workspace), or scp it. A GitHub release asset will NOT work: the VM"
            Write-Host "  cannot reach release-assets.githubusercontent.com."
        } else {
            Write-Host ("  files are in " + (Join-Path $repoRoot 'vendor'))
        }
        if ($logPath) {
            Write-Host ""
            Write-Host ("  log    : " + $logPath) -ForegroundColor DarkGray
        }
    }
    Write-Host ""
    $exitCode = 0
} catch {
    Write-Host ""
    Write-Host ("FAILED: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host "Nothing was deleted; re-run the same command to continue where it stopped." -ForegroundColor Yellow
    Write-Host "If a host looks blocked, see docs/inventory.md for what the VM can reach." -ForegroundColor Yellow
    $exitCode = 1
} finally {
    if ($transcriptStarted) {
        try { Stop-Transcript | Out-Null } catch { }
    }
}

exit $exitCode
