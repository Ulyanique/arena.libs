#Requires -Version 5.1
<#
.SYNOPSIS
    Download everything the arena.ai VM needs but cannot fetch itself.

.DESCRIPTION
    One-shot Windows wrapper around tools/fetch/fetch_deps.py.

    Default run - the essentials (C/C++ with GUI, display, OpenGL, PDFium, Rust):

        debs    cpp-base, display, gl, pdf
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
    [string]$OutDir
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
function Get-PythonCommand {
    $candidates = @(
        @('py', '-3'),
        @('python'),
        @('python3')
    )
    foreach ($candidate in $candidates) {
        $exe = $candidate[0]
        $prefix = @()
        if ($candidate.Count -gt 1) {
            $prefix = $candidate[1..($candidate.Count - 1)]
        }
        if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
            continue
        }
        $callArgs = @()
        $callArgs += $prefix
        $callArgs += @('-c', 'import sys; print("%d.%d" % sys.version_info[:2])')
        $version = $null
        try {
            $version = (& $exe @callArgs 2>$null | Select-Object -Last 1)
        } catch {
            continue
        }
        if ($LASTEXITCODE -ne 0 -or -not $version) {
            continue
        }
        $version = ([string]$version).Trim()
        $parts = $version.Split('.')
        if ([int]$parts[0] -lt 3 -or ([int]$parts[0] -eq 3 -and [int]$parts[1] -lt 8)) {
            Write-Warning ("$exe reports Python $version; 3.8 or newer is required.")
            continue
        }
        return [pscustomobject]@{
            Exe     = $exe
            Prefix  = $prefix
            Version = $version
        }
    }
    return $null
}

$py = Get-PythonCommand
if (-not $py) {
    Write-Host ""
    Write-Host "ERROR: no usable Python 3.8+ interpreter found." -ForegroundColor Red
    Write-Host "       Install it with:  winget install Python.Python.3.12"
    Write-Host "       or from https://www.python.org/downloads/windows/ (tick 'Add python.exe to PATH')."
    exit 1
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
    if ($Everything) {
        $debsProfiles = @('full')
        $WithStacks = [switch]$true
    } elseif ($Profile -and $Profile.Count -gt 0) {
        $debsProfiles = $Profile
    } else {
        $debsProfiles = @('cpp-base', 'display', 'gl', 'pdf')
    }

    $modeText = 'download'
    if ($DryRun) { $modeText = 'dry run (nothing is written)' }

    Write-Host ""
    Write-Host "arena.libs :: fetch-all" -ForegroundColor Cyan
    Write-Host ("  repo    : " + $repoRoot)
    Write-Host ("  python  : " + $py.Exe + " " + ($py.Prefix -join ' ') + "  (" + $py.Version + ")")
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
        if ($OutDir) {
            Invoke-Fetch -Arguments @('bundle', '--out', $OutDir) -Label 'bundle'
        } else {
            Invoke-Fetch -Arguments @('bundle') -Label 'bundle'
        }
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
            Write-Host ""
            Write-Host ("  bundle : " + $bundlePath.FullName)
            Write-Host ("  size   : " + $size + " MB")
            Write-Host ("  sha256 : " + $hash)
            Write-Host ""
            Write-Host "  Carry it to the VM, then:" -ForegroundColor Cyan
            Write-Host ("    unzip " + $bundlePath.Name + " -d ~/arena.libs")
            Write-Host "    cd ~/arena.libs"
            Write-Host "    sudo ./scripts/bootstrap.sh"
            Write-Host "    ./scripts/verify.sh                  # 18 checks"
            if ($WithStacks -or $Everything) {
                Write-Host "    sudo ./scripts/install-runtimes.sh --vendor   # Go, JDK, .NET, PHP, devtools"
            }
            Write-Host ""
            Write-Host "  No shared folder? Publish it as a release asset and pull it on the VM:"
            Write-Host ('    gh release create bundle "' + $bundlePath.FullName + '" --repo Ulyanique/arena.libs')
            Write-Host "    gh release download bundle --pattern '*.zip' --repo Ulyanique/arena.libs"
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
