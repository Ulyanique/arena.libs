# arena.libs

Вендорные зависимости и скрипты провижининга для **VM агента arena.ai** — всё,
что нужно, чтобы *собирать*, *запускать на виртуальном дисплее*, *тестировать* и
*отлаживать* софт на машине, у которой нет доступа к зеркалам Debian.

```console
$ sudo ./scripts/bootstrap.sh      # поставить всё, что есть в vendor/
$ ./scripts/doctor.sh              # что эта VM умеет прямо сейчас
$ ./scripts/verify.sh              # собрать и запустить все smoke-тесты (13 проверок)
```

Закрытая зависимость? Скачайте её на Windows и принесите на VM:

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
| `github.com`, `codeload.github.com`, `api.github.com` | доступен | `git clone`, релизы — работают |
| `raw.githubusercontent.com` | **заблокирован** | используйте API `api.github.com` (см. `tools/arena_crates.py`) |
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
| Zig / Java | через wheel-пакеты PyPI: `ziglang` 0.17 (в т.ч. `zig cc`), `jdk4py` 25 (только JRE) | `scripts/install-pytools.sh --profile zig|java` |
| Виртуальный дисплей | `Xvfb` 21.1.7, `xauth`, `xvfb-run` **и** два статических `Xvfb` без зависимостей | `display.sh --xvfb auto|system|static-glx|static-noglx` |
| OpenGL | Mesa 22.3.6 **llvmpipe**, GL 4.5 (compatibility), GLX | только программный рендеринг; проверено `examples/gl/gl_info.c` |
| X11 для разработки | `libX11`, `libxcb`, `libXext`, `libXrender`, `libXaw`, `libXt`, `libxkbcommon` — заголовки и библиотеки | хватает для приложений на чистом Xlib/Xaw |
| Изображения | `libpng`, `libjpeg`, `libtiff`, `libwebp`, `liblcms2`, `zlib`, `liblzma`, `libzstd`, `libdeflate` + `-dev` | в виде `.deb` |
| PDF | **PDFium 152.0.7947.0**: `.so`, заголовки, CMake-конфиг | без Poppler и Chromium |
| Скриншоты | ImageMagick `import`/`convert` (из образа) | обёрнуто в `scripts/screenshot.sh` |
| Крейты | архивы `.crate` в `vendor/crates/`, сверяются с `Cargo.lock` | `scripts/install-crates.sh <проект>`, затем `cargo build --locked --offline` |
| Загрузка | `tools/fetch/fetch_deps.py` — только стандартная библиотека, работает на Windows | резолвер `.deb`, тулчейн Rust, крейты, релизы GitHub, сборка бандла |
| Отладка | `addr2line`, `readelf`, `objdump`, `ldd`, ASan/UBSan/TSan из gcc | `gdb`, `lldb`, `valgrind`, `strace` **не вендорены** |

Проверяется командой `scripts/verify.sh` на чистой VM:

```
PASS c      PASS cpp      PASS cmake   PASS python  PASS node
PASS x11    PASS pdfium   PASS rust    PASS cargo   PASS crates
PASS gl     PASS zig      PASS display
13 passed, 0 failed, 0 skipped
```

![Smoke-тест X11 на Xvfb](docs/assets/x11-smoke.png)

## 3. Структура

```
arena.libs/
├── vendor/
│   ├── deb/bookworm/amd64/      103 .deb (66 МБ) — замена apt
│   ├── toolchains/              cmake, pdfium, 2 статических Xvfb, rustc 1.97.0
│   │   └── rust-pypi/           опционально: 4 колеса arena-rust-toolchain (283 МБ)
│   └── crates/                  архивы .crate для офлайн-сборки cargo
├── manifest/                    SHA256SUMS, packages.tsv, toolchains.tsv,
│                                INVENTORY.md, missing-packages.txt,
│                                base-image-packages.txt, sources.json
├── scripts/                     bootstrap, install-debs, install-toolchains,
│                                install-rust, install-crates, install-xvfb-static,
│                                install-pytools (PyPI), display, run-in-display,
│                                screenshot, doctor, verify, audit-deps,
│                                xvfb-gl-stub, gen-manifest, env, fetch-vendor
├── tools/                       vendor-audit.py, rust_toolchain.py, crates_vendor.py,
│                                arena_crates.py, fetch/fetch_deps.py + spec.json
├── examples/                    C, C++, CMake, Python, Node, X11, PDFium, Rust, OpenGL
│   ├── rust-offline/            cargo-проект, собираемый через --locked --offline
│   └── ci/github-actions.yml    готовый CI (нужен scope `workflows`)
└── docs/                        инвентарь, Rust, дисплей, офлайн-рецепты, пробелы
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

# OpenGL на виртуальном дисплее (llvmpipe, GL 4.5)
./scripts/display.sh start --xvfb static-glx
gcc -O2 examples/gl/gl_info.c -o /tmp/gl_info -lGL -lX11 && /tmp/gl_info
./scripts/display.sh stop --all
```

### 4.4 Проверка и отладка

```bash
./scripts/verify.sh                    # весь smoke-набор, exit 1 при падении
./scripts/verify.sh --only x11 --keep  # одна проверка, дерево сборки сохранить
./scripts/doctor.sh --json             # карта возможностей для инструментов
./scripts/audit-deps.sh                # закрыт ли набор зависимостей
./scripts/audit-deps.sh --missing-list # список того, что надо довендорить
```

### 4.5 Дополнительные инструменты из PyPI

PyPI доступен с VM, поэтому многие «apt-only» инструменты ставятся колёсами:

```bash
./scripts/install-pytools.sh                  # ninja, meson, pytest (по умолчанию)
./scripts/install-pytools.sh --profile lint   # ruff, shellcheck, clang-format, mypy
./scripts/install-pytools.sh --profile zig    # ziglang: zig + `zig cc` как C-компилятор
./scripts/install-pytools.sh --profile java   # jdk4py: JRE (без javac)
./scripts/install-pytools.sh --profile all
```

Всё ставится в venv `/opt/arena/libs/pytools` и линкуется в `/usr/local/bin`.
Это единственный сетевой установщик в репозитории — `bootstrap.sh` остаётся
полностью офлайн.

## 5. Как добавить пакет

VM не может качать пакеты — ваша машина может. Два способа.

### 5.1 С Windows (рекомендуется: сам считает замыкание зависимостей)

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

### 5.2 С Linux-машины, у которой есть доступ к зеркалам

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

## 7. Известные пробелы

Замеры — в [docs/inventory.md](docs/inventory.md), приоритеты — в
[docs/roadmap.md](docs/roadmap.md). Кратко:

1. **GUI-тулкиты**: цепочка `-dev` для GTK3/WebKitGTK неполная — из 103
   вендорных пакетов 82 ставятся, 21 нет, 57 имён отсутствуют. Лечится одним
   прогоном `fetch_deps.py debs --profile cpp-gui`;
2. **отладчик**: нет `gdb`/`lldb`/`valgrind`/`strace`; есть `addr2line`,
   `readelf`, `objdump`, LLVM-инструменты, санитайзеры, core dumps;
3. **языки**: нет Go (модули закрыты, тулчейна нет), нет полного JDK (`jdk4py` —
   только JRE), нет .NET/Ruby/PHP/Lua/Haskell. Zig — через PyPI;
4. **Rust**: нет `rustdoc` (значит нет `cargo doc`), нет бинарника
   `rust-analyzer`, кросс-таргеты только `x86_64-unknown-linux-gnu` и
   `wasm32-unknown-unknown`.

## 8. Документация

| Документ | Содержание |
|----------|------------|
| [docs/inventory.md](docs/inventory.md) | **что работает, а что заблокировано на arena.ai** — с замерами |
| [docs/architecture.md](docs/architecture.md) | как всё устроено, поток провижининга, контракт путей |
| [docs/rust.md](docs/rust.md) | тулчейн Rust, офлайн-крейты, подводные камни |
| [docs/virtual-display.md](docs/virtual-display.md) | Xvfb, GL-заглушка, скриншоты, подводные камни GUI |
| [docs/offline-recipes.md](docs/offline-recipes.md) | что делать, когда зеркало закрыто (по экосистемам) |
| [docs/languages.md](docs/languages.md) | статус каждого языка и как добавить новый |
| [docs/troubleshooting.md](docs/troubleshooting.md) | таблица «симптом → причина → лечение» |
| [docs/roadmap.md](docs/roadmap.md) | предложения по улучшению с приоритетами |
| [tools/fetch/README.md](tools/fetch/README.md) | загрузчик для Windows: команды, профили, сценарии |

## Лицензия

MIT — см. [LICENSE](LICENSE). Вендорные бинарники сохраняют свои лицензии;
`.deb` — неизменённые пакеты Debian bookworm, точные версии зафиксированы в
`manifest/packages.tsv`.
