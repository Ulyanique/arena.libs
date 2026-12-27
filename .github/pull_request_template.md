## What changed

<!-- one or two lines -->

## Checklist (see docs/roadmap.md §5 for the vendor rules)

- [ ] `./scripts/gen-manifest.sh` output committed (checksums + inventory)
- [ ] `./scripts/audit-deps.sh` shows no new missing dependencies
- [ ] `./scripts/verify.sh` is green on a fresh VM
- [ ] `shellcheck -x scripts/*.sh scripts/lib/*.sh` is clean
- [ ] new capability documented in README.md + docs/ (and doctor.sh, verify.sh)
