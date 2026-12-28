# Thin, memorable entry points for scripts/. Nothing here needs network access.
#
#   make            -> help
#   make bootstrap  -> provision this VM (packages + toolchains + env)
#   make verify     -> build/run every smoke test
#   make preflight  -> manifest-check + audit + selftest + verify + resources
#   make doctor     -> what can this VM do right now
#   make display    -> start the virtual X display and print the DISPLAY value

SHELL := /usr/bin/env bash
S     := scripts

.DEFAULT_GOAL := help
.PHONY: help bootstrap setup online debs toolchains rust xvfb-static crates fetch-help \
        pytools pytools-all browser node-tools runtimes stack-help gl-stub doctor \
        verify selftest preflight audit manifest manifest-check resources vendor-prune \
        display display-stop display-status display-gl screenshot web-shot clean

help: ## show this help
	@printf '\narena.libs targets:\n\n'
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[1m%-16s\033[0m %s\n", $$1, $$2}'
	@printf '\nPrefix: %s\n\n' "$${ARENA_PREFIX:-/opt/arena/libs}"

bootstrap: ## install vendored packages + toolchains, write env, run doctor
	@$(S)/bootstrap.sh

setup: ## full one-shot provisioning: offline vendor/ + online PyPI/npm
	@$(S)/bootstrap.sh --online

debs: ## install only the vendored .deb set
	@$(S)/install-debs.sh

toolchains: ## unpack only cmake/pdfium (Rust has its own target)
	@$(S)/install-toolchains.sh

rust: ## install Rust (rustc+cargo+clippy+rustfmt) from the vendored pypi wheels
	@$(S)/install-rust.sh

rust-download: ## install Rust, downloading the wheels from PyPI first
	@$(S)/install-rust.sh --source pypi --download

xvfb-static: ## unpack the dependency-free Xvfb builds (glx + noglx)
	@$(S)/install-xvfb-static.sh

crates: ## vendor vendored .crate files into a project (PROJECT=/path, needs Cargo.lock)
	@$(S)/install-crates.sh "$${PROJECT:?set PROJECT=/path/to/cargo/project}"

fetch-help: ## how to fetch blocked dependencies on Windows
	@sed -n '2,80p' tools/fetch/README.md

online: ## install everything reachable from the VM (PyPI + npm): Rust, browser, Go, bun/deno
	@$(S)/provision-online.sh

browser: ## headless Chromium for screenshots/PDF/visual checks (needs npm registry)
	@$(S)/install-browser.sh

node-tools: ## bun, deno, esbuild, tsc, sharp from npm
	@$(S)/install-node-tools.sh --profile full

runtimes: ## Go / JRE / uv from PyPI, plus anything in vendor/stacks
	@$(S)/install-runtimes.sh --pypi all
	@[ -n "$$(find vendor/stacks -mindepth 2 -type f ! -name '.gitkeep' ! -name '*.md' -print -quit 2>/dev/null)" ] && $(S)/install-runtimes.sh --vendor || true

stack-help: ## what this toolchain can build, per stack
	@sed -n '1,120p' docs/stack.md

web-shot: ## screenshot a URL: make web-shot URL=https://example.com OUT=/tmp/shot.png
	@$(S)/browser.sh screenshot "$${URL:?set URL=https://...}" --out "$${OUT:-/tmp/arena-web.png}" --width "$${WIDTH:-1440}"

pytools: ## add ninja/meson/pytest/... from PyPI (needs network)
	@$(S)/install-pytools.sh --profile base

pytools-all: ## every PyPI tool this repo knows about (zig, linters, ...)
	@$(S)/install-pytools.sh --profile all

gl-stub: ## build the emergency libGL.so.1 shim for Xvfb
	@$(S)/xvfb-gl-stub.sh

doctor: ## capability report for the current VM
	@$(S)/doctor.sh

verify: ## build and run all smoke tests
	@$(S)/verify.sh

selftest: ## offline self-tests for fetcher and repository scripts
	@python3 tools/fetch/fetch_deps.py selftest
	@$(S)/test-scripts.sh

preflight: ## manifest-check + audit + selftest + verify + resources in one shot
	@$(MAKE) --no-print-directory manifest-check
	@$(MAKE) --no-print-directory audit
	@$(MAKE) --no-print-directory selftest
	@$(MAKE) --no-print-directory verify
	@$(MAKE) --no-print-directory resources

resources: ## what this VM actually has: cpu, RAM, disk, GPU, KVM, ulimits
	@$(S)/resources.sh

vendor-prune: ## drop superseded .deb versions (dry run; VENDOR_PRUNE_APPLY=1 to delete)
	@if [ -n "$${VENDOR_PRUNE_APPLY:-}" ]; then $(S)/prune-debs.sh --apply; else $(S)/prune-debs.sh; fi

audit: ## check the vendored package set for missing dependencies
	@$(S)/audit-deps.sh

manifest: ## regenerate manifest/SHA256SUMS + inventory
	@$(S)/gen-manifest.sh

manifest-check: ## verify vendored files against the committed manifest
	@$(S)/gen-manifest.sh --check

display: ## start the virtual X display (prints: export DISPLAY=:99)
	@$(S)/display.sh start

display-gl: ## start the display with a GLX-capable server (OpenGL, llvmpipe)
	@$(S)/display.sh start --xvfb static-glx

display-stop: ## stop every managed virtual display
	@$(S)/display.sh stop --all

display-status: ## list running virtual displays
	@$(S)/display.sh status

screenshot: ## capture the display to /tmp/arena-shot.png
	@$(S)/screenshot.sh /tmp/arena-shot.png

clean: ## remove build output and managed display state
	@rm -rf "$${ARENA_BUILD_DIR:-/tmp/arena-build}" "$${ARENA_STATE_DIR:-/tmp/arena-libs}"
	@printf 'cleaned build output and display state\n'
