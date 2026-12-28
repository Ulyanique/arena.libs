# vendor/stacks — runtimes carried in from a networked machine

The arena.ai VM can reach PyPI, npm, `github.com`, `api.github.com` and
`codeload.github.com`. It **cannot** reach `go.dev`, `nodejs.org`,
`builds.dotnet.microsoft.com`, `dl.google.com`, `storage.googleapis.com` or any
GitHub *release asset* (`release-assets.githubusercontent.com`). Anything that
only exists on those hosts has to be downloaded elsewhere and dropped here.

```
vendor/stacks/
├── jdk/         jdk-21.0.13.1+2.zip.001..003     (Temurin JDK 21 split archive)
├── ghidra/      ghidra_12.2_PUBLIC.zip.001..006  (Ghidra 12.2 split archive)
├── go/          go<version>.linux-amd64.tar.gz
├── dotnet/      dotnet-sdk-<version>-linux-x64.tar.gz
├── php/         php-<version>.tar.gz or .tar.zst
└── devtools/    jq, rg, fzf, gh, yq, … (archives or binaries)
```

Fill additional slots on a Windows machine, which is not firewalled the same way:

```powershell
py -3 tools\fetch\fetch_deps.py stacks --all
py -3 tools\fetch\fetch_deps.py bundle          # dist\arena-libs-bundle-<stamp>.zip
```

Then, on the VM, `scripts/bootstrap.sh` automatically runs:

```bash
scripts/install-runtimes.sh --vendor     # unpacks into /opt/arena/libs/stacks, links binaries
scripts/install-runtimes.sh --list       # what is in the directory right now
```

Notes:

- Archives stay compressed here; the installer unpacks `.tar.gz`, `.tar.zst`,
  `.zip`, and split `.zip.001..00N` parts into `/opt/arena/libs/stacks/` and
  never modifies `vendor/`. Windows-created zip archives are automatically
  scanned to restore `+x` on ELF executables and `#!` scripts.
- `.tar.zst` (the PHP build) is decompressed with `tools/zstd_decompress.py`, so
  no `zstd` binary is required.
- `vendor/stacks/jdk/` and `vendor/stacks/ghidra/` are tracked directly in Git
  using `< 100 MB` split `.zip.00N` parts because GitHub rejects individual files
  over `100 MB` (JDK `lib/modules` alone is `142.5 MB`).
- Coexistence note: `vendor/stacks/jdk/` installs Temurin **JDK 21** (`javac`,
  `java`, `jar`, `jshell`), whereas Ghidra **12.2** requires **Java 25+**.
  Installing `jdk4py` from PyPI (`install-runtimes.sh --pypi jre`, included in
  `bootstrap.sh --online` / `make setup`) keeps Temurin **25.0.5.1** JRE at
  `/opt/arena/libs/jdk`, and `install-runtimes.sh --vendor` configures Ghidra's
  `support/launch.sh` to fall back to that Java 25 runtime automatically while
  leaving `javac`/`java` in `PATH` on JDK 21.
- Go and the Java 25 JRE are **already available from PyPI** (`install-runtimes.sh --pypi all`).
  Use `stacks --name go` only when you need a specific version, and
  `stacks --name jdk` when you need `javac`.
