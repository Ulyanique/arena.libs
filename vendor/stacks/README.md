# vendor/stacks — runtimes carried in from a networked machine

The arena.ai VM can reach PyPI, npm, `github.com`, `api.github.com` and
`codeload.github.com`. It **cannot** reach `go.dev`, `nodejs.org`,
`builds.dotnet.microsoft.com`, `dl.google.com`, `storage.googleapis.com` or any
GitHub *release asset* (`release-assets.githubusercontent.com`). Anything that
only exists on those hosts has to be downloaded elsewhere and dropped here.

```
vendor/stacks/
├── go/          go<version>.linux-amd64.tar.gz
├── jdk/         OpenJDK21U-jdk_x64_linux_hotspot_<version>.tar.gz
├── dotnet/      dotnet-sdk-<version>-linux-x64.tar.gz
├── php/         php-<version>.tar.gz or .tar.zst
└── devtools/    jq, rg, fzf, gh, yq, … (archives or binaries)
```

Fill it on a Windows machine, which is not firewalled the same way:

```powershell
py -3 tools\fetch\fetch_deps.py stacks --all
py -3 tools\fetch\fetch_deps.py bundle          # dist\arena-libs-bundle-<stamp>.zip
```

Then, on the VM, unpack the bundle (or copy this directory) and run:

```bash
scripts/install-runtimes.sh --vendor     # unpacks into /opt/arena/libs/stacks, links binaries
scripts/install-runtimes.sh --list       # what is in the directory right now
```

Notes:

- Archives stay compressed here; the installer unpacks them into
  `/opt/arena/libs/stacks/` and never modifies `vendor/`.
- `.tar.zst` (the PHP build) is decompressed with `tools/zstd_decompress.py`, so
  no `zstd` binary is required.
- Nothing in this directory is committed except this file and `.gitkeep`: real
  runtimes are hundreds of megabytes and belong in a bundle, not in Git.
- Go and a JRE are **already available from PyPI** (`install-runtimes.sh --pypi all`).
  Use `stacks --name go` only when you need a specific version, and
  `stacks --name jdk` when you need `javac`.
