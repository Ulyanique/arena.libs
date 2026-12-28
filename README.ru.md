# arena.libs

Вендорные зависимости и скрипты провижининга для **VM агента arena.ai** — всё,
что нужно, чтобы *собирать*, *запускать на виртуальном дисплее*, *тестировать* и
*отлаживать* софт на машине, у которой нет доступа к зеркалам Debian.

```console
$ sudo ./scripts/bootstrap.sh      # поставить всё, что есть в vendor/ (или --online вместе с PyPI+npm)
$ ./scripts/doctor.sh              # что эта VM умеет прямо сейчас
$ ./scripts/verify.sh              # собрать и запустить все smoke-тесты (23 проверки)
```

Одна команда для всего, что VM может скачать дополнительно (PyPI + npm) — либо `sudo ./scripts/bootstrap.sh --online` / `sudo make setup`:

```console
$ sudo scripts/provision-online.sh   # Rust, Go, bun/deno/tsc, Chromium, zig, pytest
$ scripts/verify.sh                  # 23 проверки: сборка, запуск, рендер, gtk, отладка, реверс, скриншот
$ scripts/resources.sh               # 2 vCPU / 3.9 ГБ / 9.2+ ГБ свободно / без GPU
```

Закрытая зависимость (GTK3, JDK, .NET, PHP, статические утилиты)? Скачайте её на Windows и принесите на VM:

```powershell
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui   # цепочка -dev для C++ GUI
py -3 tools\fetch\fetch_deps.py rust --source pypi       # тулчейн Rust
py -3 tools\fetch\fetch_deps.py bundle                   # -> dist/*.zip для VM
```

Английская версия (основная): [README.md](README.md).

---

## 1. Задача, которую решает репозиторий

VM arena.ai — это Debian 12 с урезанным базовым образом и белым списком сети.
Замеры на чистом инстансе:

| Хост | Состояние | Следствие |
|------|-----------|-----------|
| `pypi.org`, `files.pythonhosted.org` | доступен | `pip install` работает |
| `registry.npmjs.org` | доступен | `npm install` работает |
| `github.com`, `codeload.github.com`, `api.github.com` | доступен | `git clone`, API, codeload-тарболлы |
| `release-assets.githubusercontent.com` | **заблокирован** | ассеты GitHub-релизов скачать нельзя — только на Windows |
| `raw.githubusercontent.com` | **заблокирован** | используйте API `api.github.com` (см. `tools/arena_crates.py`) |
| `go.dev`, `nodejs.org`, `builds.dotnet.microsoft.com` | **заблокированы** | Go берём из PyPI (`go-bin`), остальное — бандлом |
| `deb.debian.org` | **заблокирован** | `apt-get install` мёртв: нет ни заголовочных файлов, ни X-сервера |
| `static.crates.io` | **заблокирован** | cargo не может скачать крейты |
| `proxy.golang.org` | **заблокирован** | go modules недоступны |
| `static.rust-lang.org`, `sh.rustup.rs` | **заблокирован** | нет rustup, нет rust-std, нет cargo |

В базовом образе есть только `gcc`, `g++`, `make`, `python3`, `node`, `npm`,
`perl`, `git`, `imagemagick`. Нет `cmake`, нет `pkg-config`, нет X-заголовков,
нет `Xvfb`, нет отладчика.

Отсюда два жёстких требования: любой отсутствующий компонент должен лежать
**в этом репозитории**, а все скрипты должны работать **без сети**, на свежем
клоне, от обычного пользователя с `sudo`.

## 2. Что даёт репозиторий

| Область | Что есть | Примечание |
|---------|----------|-----------|
| C / C++ | `gcc` / `g++` 12.2 (из образа) | C11/C17, C++17, большая часть C++20 |
| Системы сборки | **CMake 3.31.12** (`cmake`, `ctest`, `cpack`), GNU Make 4.3, `pkg-config` (алиас на `pkgconf`) | Ninja и Meson доставляются из PyPI, см. §4.5 |
| Скриптовые языки | Python 3.11 (+pip → PyPI), Node 22 (+npm), Perl 5.36 | `tkinter` отсутствует |
| Rust | **rustc 1.97.0 + `libstd` + cargo + clippy + rustfmt + LLVM-инструменты + std для wasm32**, офлайн-сборка крейтов | из wheel-пакетов `arena-rust-toolchain`; см. [docs/rust.md](docs/rust.md) |
| Go | **go 1.27.5**, сборка модулей через `GOPROXY=direct` (git) | PyPI `go-bin`; точная версия — `fetch_deps.py stacks --name go` |
| Bun / Deno / TS | **bun 1.5.0**, **deno 2.9.10**, tsc 7.1, esbuild 0.28, @swc/core, sharp | из npm: `install-node-tools.sh --profile full` |
| Браузер | **Chromium 158** (`@sparticuz/chromium`) + puppeteer-core 26 | скриншоты, PDF, текст DOM, WebGL (SwiftShader), проверка ошибок консоли → [docs/stack.md](docs/stack.md#36-browser-based-visual-checks) |
| Zig / Java | **Temurin JDK 21** (`javac`, `java`, `jar`, `jshell`) в `vendor/stacks/jdk/`; плюс **Java 25 JRE** (`jdk4py`) и `ziglang` 0.17 (`zig cc`) из PyPI | `bootstrap.sh` ставит JDK 21 автоматически; `install-runtimes.sh --pypi all` сохраняет Java 25 JRE для Ghidra |
| Реверс-инжиниринг | **Ghidra 12.2** (`analyzeHeadless`, `ghidraRun`, `PyGhidra`) в `vendor/stacks/ghidra/` | требует Java 25+; `install-runtimes.sh --vendor` настраивает fallback на PyPI `jdk4py` 25 рядом с JDK 21 |
| Виртуальный дисплей | `Xvfb` 21.1.7, `xauth`, `xdotool`, `scrot`, `x11vnc`, `xvfb-run` **и** два статических `Xvfb` без зависимостей | `display.sh --xvfb auto|system|static-glx|static-noglx` |
| OpenGL | Mesa 22.3.6 **llvmpipe**, GL 4.5 (compatibility), GLX | только программный рендеринг; проверено `examples/gl/gl_info.c` |
| X11 для разработки | `libX11`, `libxcb`, `libXext`, `libXrender`, `libXaw`, `libXt`, `libxkbcommon` — заголовки и библиотеки | хватает для приложений на чистом Xlib/Xaw |
| Изображения | `libpng`, `libjpeg`, `libtiff`, `libwebp`, `liblcms2`, `zlib`, `liblzma`, `libzstd`, `libdeflate` + `-dev` | в виде `.deb` |
| PDF | **PDFium 152.0.7947.0**: `.so`, заголовки, CMake-конфиг | без Poppler и Chromium |
| Скриншоты | ImageMagick `import`/`convert` (из образа) | обёрнуто в `scripts/screenshot.sh` |
| Крейты | архивы `.crate` в `vendor/crates/`, сверяются с `Cargo.lock` | `scripts/install-crates.sh <проект>`, затем `cargo build --locked --offline` |
| Загрузка | `tools/fetch/fetch_deps.py` — только стандартная библиотека, работает на Windows | резолвер `.deb`, тулчейн Rust, крейты, релизы GitHub, сборка бандла |
| Отладка | **`gdb` 13.1** (+ `libc6-dbg`), **`strace`**, **`ltrace`**, **`valgrind`**, `file`, `addr2line`, `readelf`, `objdump`, `ldd` | вендорено; `scripts/debug-core.sh` снимает backtrace без PTY |

Проверяется командой `scripts/verify.sh` на чистой VM:

```
PASS c    PASS cpp     PASS cmake  PASS python  PASS node    PASS x11
PASS pdfium PASS rust  PASS cargo  PASS crates  PASS gl      PASS go
PASS java PASS bun     PASS deno   PASS nodetools PASS browser PASS zig
PASS debug PASS ghidra PASS display
23 passed, 0 failed, 0 skipped
```

Нативный GUI на Xvfb (X11 + OpenGL 4.5 llvmpipe) и веб-страница, отрендеренная
headless-браузером — оба скриншота сделаны внутри VM:

| X11 + OpenGL | Headless Chromium |
|---|---|
| ![Smoke-тест X11](docs/assets/x11-smoke.png) | ![Визуальная проверка браузером](docs/assets/browser-smoke.png) |

## 3. Структура

```
arena.libs/
├── vendor/
│   ├── deb/bookworm/amd64/      441 .deb (252 МБ) — замена apt (полное замыкание вкл. GTK3 и WebKitGTK 4.1)
│   ├── toolchains/              cmake, pdfium, 2 статических Xvfb
│   │   └── rust-pypi/           4 колеса arena-rust-toolchain (283 МБ, офлайн Rust)
│   ├── crates/                  архивы .crate для офлайн-сборки cargo
│   └── stacks/                  jdk/ (JDK 21, 206 МБ), ghidra/ (12.2, 567 МБ) + Go/.NET/PHP/devtools
├── manifest/                    SHA256SUMS, packages.tsv, toolchains.tsv,
│                                INVENTORY.md, missing-packages.txt,
│                                base-image-packages.txt, sources.json
├── scripts/                     bootstrap, install-debs, install-toolchains,
│                                install-rust, install-crates, install-xvfb-static,
│                                install-browser, install-node-tools, install-runtimes,
│                                provision-online, browser,
│                                install-pytools (PyPI), display, run-in-display,
│                                screenshot, doctor, debug-core, verify, audit-deps,
│                                xvfb-gl-stub, gen-manifest, env, fetch-vendor
├── tools/                       vendor-audit.py, rust_toolchain.py, crates_vendor.py,
│                                arena_crates.py, zstd_decompress.py,
│                                browser/cli.mjs, fetch/fetch_deps.py + spec.json
├── examples/                    C, C++, CMake, Python, Node, TS, Go, X11, PDFium, Rust, OpenGL
│   ├── rust-offline/            cargo-проект, собираемый через --locked --offline
│   └── browser/, go/, ts/       примеры для smoke-проверок
├── .github/workflows-updates/   ci.yml — скопировать в .github/workflows/ci.yml
├── AGENTS.md                    одна страница для агента, которому дали только ссылку
└── docs/                        покрытие стека, инвентарь, Rust, дисплей, рецепты
```

## 4. Использование

### 4.1 Провижининг

```bash
git clone https://github.com/Ulyanique/arena.libs && cd arena.libs
sudo ./scripts/bootstrap.sh          # ~40 c, идемпотентно
source /opt/arena/libs/env.sh        # для не-login shell'ов (агенты!)
```

Флаги: `--strict` (не форсировать зависимости), `--check` (только проверить),
`--verify-checksums`, `--skip-debs`, `--skip-toolchains`, `--skip-rust`, `--force`.

### 4.2 Виртуальный дисплей

```bash
./scripts/display.sh start --size 1600x900x24   # печатает: export DISPLAY=:99
./scripts/display.sh start --xvfb static-glx    # сервер без зависимостей, с OpenGL
./scripts/display.sh start --xvfb static-noglx  # самый маленький (4 МБ), без GLX
eval "$(./scripts/display.sh env)"              # или подключиться к существующему
./scripts/screenshot.sh /tmp/shot.png --delay 1
./scripts/display.sh stop --all

# разовый запуск: старт, скриншот, гарантированное завершение, код возврата
./scripts/run-in-display.sh --screenshot /tmp/app.png -- ./my-gui-app --selftest
```

### 4.2b Браузер: скриншоты и визуальные проверки веб-страниц

X-дисплей не нужен вообще: Chromium рендерит сам, а пакет приносит свои NSS-библиотеки.

```bash
sudo scripts/install-browser.sh                     # Chromium 158 + puppeteer-core

scripts/browser.sh screenshot https://localhost:3000 --out /tmp/shot.png --width 1440
scripts/browser.sh check dist/index.html --out /tmp/shot.png \
    --expect-text "Sign in" --expect-selector "#app" --fail-on-console-error
scripts/browser.sh pdf report.html --out /tmp/report.pdf
cat page.html | scripts/browser.sh screenshot - --out /tmp/shot.png --no-animations
```

`check` — это и есть проверка: код возврата 1, если нет ожидаемого текста или
селектора либо если страница пишет в консоль ошибку. WebGL работает через
SwiftShader, поэтому canvas/three.js тоже рендерятся.

### 4.3 Сборка

```bash
gcc -O2 -o /tmp/hello examples/c/hello.c -lm && /tmp/hello

cmake -S examples/cmake -B /tmp/build -DCMAKE_BUILD_TYPE=Release
cmake --build /tmp/build -j"$(nproc)"
ctest --test-dir /tmp/build --output-on-failure

gcc examples/x11/window.c -o /tmp/win -lX11

export PDFIUM_ROOT=/opt/arena/libs/pdfium
gcc examples/pdfium/pdf_pages.c -I"$PDFIUM_ROOT/include" \
    -L"$PDFIUM_ROOT/lib" -lpdfium -Wl,-rpath,"$PDFIUM_ROOT/lib" -o /tmp/pdf_pages

# Rust и офлайн-крейты
rustc -O examples/rust/hello.rs -o /tmp/hello_rs && /tmp/hello_rs
scripts/install-crates.sh examples/rust-offline
cd examples/rust-offline && cargo run --locked --offline

# Go (модули тянутся через git)
go mod init example.com/app && go build ./... && go test ./...

# TypeScript, бандлинг, альтернативные рантаймы
npx tsc --noEmit
npx esbuild src/app.ts --bundle --outfile=dist/app.js
bun run src/app.ts && deno run --allow-read src/app.ts

# OpenGL на виртуальном дисплее (llvmpipe, GL 4.5)
./scripts/display.sh start --xvfb static-glx
gcc -O2 examples/gl/gl_info.c -o /tmp/gl_info -lGL -lX11 && /tmp/gl_info
./scripts/display.sh stop --all
```

### 4.4 Проверка и отладка

```bash
./scripts/verify.sh                    # весь smoke-набор, exit 1 при падении
./scripts/verify.sh --only x11 --keep  # одна проверка, дерево сборки сохранить
./scripts/verify.sh --json             # машинно-читаемый отчёт (схема в docs/architecture.md)
./scripts/doctor.sh --json             # карта возможностей для инструментов
make preflight                         # manifest-check + audit + selftest + verify + resources
./scripts/audit-deps.sh                # закрыт ли набор зависимостей
./scripts/audit-deps.sh --missing-list # список того, что надо довендорить
```

### 4.5 Дополнительные инструменты из PyPI

PyPI доступен с VM, поэтому многие «apt-only» инструменты ставятся колёсами:

```bash
./scripts/install-pytools.sh                  # ninja, meson, pytest (по умолчанию)
./scripts/install-pytools.sh --profile lint   # ruff, shellcheck, clang-format, mypy
./scripts/install-pytools.sh --profile zig    # ziglang: zig + `zig cc` как C-компилятор
./scripts/install-pytools.sh --profile java   # jdk4py: JRE 25 (не затирает JDK javac)
./scripts/install-pytools.sh --profile native # scons, patchelf, maturin
./scripts/install-pytools.sh --profile data   # sqlite-utils, duckdb
./scripts/install-pytools.sh --profile all
```

Всё ставится в venv `/opt/arena/libs/pytools` и линкуется в `/usr/local/bin`.
Это единственный сетевой установщик в репозитории — `bootstrap.sh` остаётся
полностью офлайн.

## 5. Как добавить пакет

VM не может качать пакеты — ваша машина может. Два способа.

### 5.0 С самой VM (всё, что доступно из PyPI/npm/GitHub)

```bash
sudo scripts/provision-online.sh          # Rust, Go, bun/deno/tsc, Chromium, zig, pytest
```

### 5.1 С Windows (одна команда)

На машине, где нет таких блокировок, как на VM:

```powershell
git clone https://github.com/Ulyanique/arena.libs
cd arena.libs
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1
# -Everything   -> все профили .deb + Go, JDK, .NET, PHP, jq/rg/fzf/gh
# -WithStacks   -> только эти рантаймы
# -DryRun       -> показать план, ничего не качать
# -Full         -> тащить колёса Rust (282 МБ), а не качать их на VM
```

Скрипт проверяет хост, скачивает основные профили `.deb` (`cpp-base`, `display`,
`gl`, `pdf`, `debug` — последний добавляет `gdb`/`strace`/`valgrind`/`ltrace`,
+~25 МБ; из-за точных версий `libpython3.11`/`libc6-dbg` на VM может понадобиться
обычный graceful-режим `bootstrap.sh`, а не `--strict`) и тулчейн Rust,
сверяет контрольные суммы и оставляет `dist\arena-libs-bundle-<stamp>.zip`
для переноса — по умолчанию **«тощий»** (колёса Rust не везём: VM скачает их
с PyPI, 571 МБ → ~211 МБ) и **нарезанный на части по 95 МБ** (`-SplitMb 95`),
потому что GitHub не принимает файлы больше 100 МБ:

```powershell
# части: ...zip.part-000 / part-001 / … + ...zip.parts.json
git add -f dist\arena-libs-bundle-*.zip.part-* dist\arena-libs-bundle-*.zip.parts.json
# на VM:
python3 tools/fetch/fetch_deps.py join arena-libs-bundle-*.zip.parts.json --out /tmp/bundle.zip
unzip /tmp/bundle.zip -d ~/arena.libs
```

Ручные шаги, которые он выполняет, — ниже. После докачки проверьте дубли:
`scripts/prune-debs.sh` (или `make vendor-prune`) убирает старые версии `.deb`,
если один пакет попал в двух версиях.

### 5.2 С Windows (вручную, по шагам)

```powershell
py -3 tools\fetch\fetch_deps.py doctor                    # что доступно здесь
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui    # 40+ пакетов с замыканием
py -3 tools\fetch\fetch_deps.py debs --add libpq-dev --add libsqlite3-dev
py -3 tools\fetch\fetch_deps.py rust --source pypi --version 1.97.0
py -3 tools\fetch\fetch_deps.py crates --lock C:\src\app\Cargo.lock
py -3 tools\fetch\fetch_deps.py bundle                    # -> dist/*.zip + .sha256
```

Дальше распаковать бандл на VM, `sudo scripts/bootstrap.sh`, `scripts/verify.sh`.
Полное руководство: [tools/fetch/README.md](tools/fetch/README.md). Версии — в
[tools/fetch/spec.json](tools/fetch/spec.json): правится пин, а не код.

### 5.3 С Linux-машины, у которой есть доступ к зеркалам

```bash
./scripts/fetch-vendor.sh --missing               # известные пробелы
./scripts/fetch-vendor.sh --add libgl1 x11-utils  # что угодно ещё
./scripts/fetch-vendor.sh --rust                  # официальные торренты rust-lang
./scripts/gen-manifest.sh                         # обновить контрольные суммы
git add vendor manifest && git commit -m "vendor: add libgl1"
# на VM:
git pull && ./scripts/install-debs.sh --strict && ./scripts/verify.sh
```

Правила: воспроизводимый источник, **полное** замыкание зависимостей
(`audit-deps.sh`), закоммиченный манифест, зелёный `verify.sh`.

## 6. Принципы

- **Никакой сети в провижининге.** Единственное исключение — `fetch-vendor.sh`,
  он предназначен для машины с сетью.
- **Идемпотентность.** Любой скрипт можно запускать повторно.
- **Не-login shell'ы в приоритете.** Агент почти всегда получает `bash -c`,
  поэтому окружение пишется в `/opt/arena/libs/env.sh`, а не только в `profile.d`.
- **Деградировать честно.** Нет возможности — печатается `SKIP`/`PARTIAL` с
  причиной и командой-лечением, а не молчаливый `PASS`.
- **Хак помечается хаком.** GL-заглушка опциональна, о ней сообщается, и она
  не попадает в стандартный путь загрузчика.

## 7. Ограничения VM — что нельзя обойти даже с докачкой

Ресурсы замерены `scripts/resources.sh` 2026-12-27. Подробности, замеры
пропускной способности и таблица «можно ли это здесь запустить» —
[docs/limits.md](docs/limits.md).

| Ресурс | Замерено | Что это значит |
|---|---|---|
| CPU | **2 vCPU** Xeon 2.6 ГГц, AVX2 + AVX-512 | сборки идут примерно вдвое медленнее, `-j4` ничего не даёт |
| RAM | **3.9 ГБ**, swap **0** | один линк LLVM или модель на 3 ГБ — уже потолок |
| Диск | **20.3 ГБ**, свободно **~10.6 ГБ** | JDK и .NET влезают, датасет на 5 ГБ — нет |
| GPU | нет `/dev/dri`, нет `nvidia-smi` | CUDA/ROCm невозможны; рендер — llvmpipe и SwiftShader на CPU |
| Виртуализация | `/dev/kvm` отсутствует | Android-эмулятор, вложенные VM, KVM-CI — невозможны |
| Контейнеры | нет docker/podman, нет сокета | `docker build`, compose, testcontainers — невозможны |
| Устройства | нет `/dev/snd`, `/dev/video0`; есть `/dev/fuse`, `/dev/loop0`, `/dev/net/tun` | аудио и видео-захват невозможны; FUSE и loop-монтирование — можно |
| Права | uid 1001 + sudo без пароля | доступно всё на машине; ограничение — в её размере |
| ulimits | nofile **1024** / 524288, locked memory 8 МБ | браузер или проект на 500 файлов упирается в 1024 дескриптора |

Жёсткие ограничения — не лечатся ни бандлом, ни установкой пакетов:

- **нет GPU** → обучение и fine-tune, CUDA-сборки torch, 60 fps графика —
  вычёркиваем. CPU-инференс (llama.cpp с AVX2, onnxruntime) и OpenGL 4.5 через
  llvmpipe работают, но медленно;
- **нет контейнерного движка** — если задача сформулирована как «в docker»,
  её надо переписать, а не обходить;
- **нет `/dev/kvm`** — никакой вложенной виртуализации; Xvfb — это не
  виртуализация, а пользовательский X-сервер, поэтому он работает;
- **≈10 ГБ свободного диска** — большие SDK влезают, датасеты и модели нет;
- **вне репозитория ничего не сохраняется** между сессиями: `/opt/arena/libs`,
  установленные `.deb` и ссылки в `/usr/local/bin` исчезают, `sudo
  scripts/bootstrap.sh` (~2 мин, без сети) запускается заново;
- **одна команда агента ограничена ~30 минутами**, поэтому долгие сборки и
  dev-серверы — только фоновыми процессами; наружу открыт лишь allow-list из
  пяти хостов (см. [docs/inventory.md](docs/inventory.md)).

Мягкие ограничения — лечатся на месте, всё проверено на VM:

| Ограничение | Чем лечится |
|---|---|
| нет swap | `sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile` |
| nofile 1024 | `ulimit -n 65535` перед тяжёлой задачей (жёсткий предел 524288) |
| 2 ядра | `MAKEFLAGS=-j2`, `CARGO_BUILD_JOBS=2`, `GOFLAGS=-p=2` |
| C-локаль | `export LANG=C.UTF-8 LC_ALL=C.UTF-8` |
| мало `/dev/shm` | `sudo mount -t tmpfs -o size=4g tmpfs /mnt/shm` или `--disable-dev-shm-usage` |
| долгая сборка | `nohup ./build.sh >/tmp/build.log 2>&1 &` и чтение лога отдельно |

```bash
scripts/resources.sh            # таблица ресурсов
scripts/resources.sh --json     # то же машинно-читаемо
scripts/resources.sh --net      # + проверка пяти доступных хостов
scripts/resources.sh --bench    # + замер CPU и диска
```

## 8. Известные пробелы

Замеры — в [docs/inventory.md](docs/inventory.md), приоритеты — в
[docs/roadmap.md](docs/roadmap.md). Кратко:

1. **GUI-тулкиты (GTK3 / WebKitGTK 4.1 / Tauri)**: полное замыкание
   собрано — **441 из 441 `.deb` ставятся в режиме `--strict` (`0` заблокированных,
   `0` отсутствующих, `0` дрейфа версий)**; Qt/wxWidgets/FLTK при необходимости
   добираются через `fetch_deps.py debs --add ...`;
2. **языки**: Java 21 (`javac`/`java`), Go, Bun, Deno, Zig и Rust работают;
   пока нет .NET, Ruby, Lua, Haskell и PHP — всё это требует
   `fetch_deps.py stacks` + бандл (Ghidra 12.2 работает поверх `jdk4py` Java 25
   JRE; для компиляции `.java`-скриптов внутри Ghidra нужен `javac` 25);
3. **Rust**: нет `rustdoc` (значит нет `cargo doc`), нет бинарника
   `rust-analyzer`, кросс-таргеты только `x86_64-unknown-linux-gnu` и
   `wasm32-unknown-unknown`.

## 9. Документация

| Документ | Содержание |
|----------|------------|
| [AGENTS.md](AGENTS.md) | **одна страница, которую дают агенту вместе со ссылкой на репозиторий** |
| [docs/stack.md](docs/stack.md) | **матрица покрытия стека** и рецепт на каждую экосистему |
| [docs/limits.md](docs/limits.md) | **ресурсы VM и ограничения, которые не обойти докачкой** (нет GPU, нет KVM, 2 vCPU, 4 ГБ RAM) |
| [docs/inventory.md](docs/inventory.md) | **что работает, а что заблокировано на arena.ai** — с замерами |
| [docs/architecture.md](docs/architecture.md) | как всё устроено, поток провижининга, контракт путей |
| [docs/rust.md](docs/rust.md) | тулчейн Rust, офлайн-крейты, подводные камни |
| [docs/virtual-display.md](docs/virtual-display.md) | Xvfb, GL-заглушка, скриншоты, подводные камни GUI |
| [docs/offline-recipes.md](docs/offline-recipes.md) | что делать, когда зеркало закрыто (по экосистемам) |
| [docs/languages.md](docs/languages.md) | статус каждого языка и как добавить новый |
| [docs/troubleshooting.md](docs/troubleshooting.md) | таблица «симптом → причина → лечение» |
| [docs/roadmap.md](docs/roadmap.md) | предложения по улучшению с приоритетами |
| [tools/fetch/README.md](tools/fetch/README.md) | загрузчик для Windows: команды, профили, сценарии |
| [.github/workflows-updates/ci.yml](.github/workflows-updates/ci.yml) | CI (скопировать в `.github/workflows/ci.yml`) |

## Лицензия

MIT — см. [LICENSE](LICENSE). Вендорные бинарники сохраняют свои лицензии;
`.deb` — неизменённые пакеты Debian bookworm, точные версии зафиксированы в
`manifest/packages.tsv`.
