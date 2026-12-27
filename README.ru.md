# arena.libs

Вендорные зависимости и скрипты провижининга для **VM агента arena.ai** — всё,
что нужно, чтобы *собирать*, *запускать на виртуальном дисплее*, *тестировать* и
*отлаживать* софт на машине, у которой нет доступа к зеркалам Debian.

```console
$ sudo ./scripts/bootstrap.sh      # поставить всё, что есть в vendor/
$ ./scripts/doctor.sh              # что эта VM умеет прямо сейчас
$ ./scripts/verify.sh              # собрать и запустить все smoke-тесты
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
| Rust | компилятор `rustc` 1.97.0 | ⚠️ **нет `libstd` и `cargo`** — собирается только `no_std` |
| Zig / Java | через wheel-пакеты PyPI: `ziglang` 0.17 (в т.ч. `zig cc`), `jdk4py` 25 (только JRE) | `scripts/install-pytools.sh --profile zig|java` |
| Виртуальный дисплей | `Xvfb` 21.1.7, `xauth`, `xvfb-run` | запускается даже без `libGL` — через [GL-заглушку](docs/virtual-display.md) |
| X11 для разработки | `libX11`, `libxcb`, `libXext`, `libXrender`, `libXaw`, `libXt`, `libxkbcommon` — заголовки и библиотеки | хватает для приложений на чистом Xlib/Xaw |
| Изображения | `libpng`, `libjpeg`, `libtiff`, `libwebp`, `liblcms2`, `zlib`, `liblzma`, `libzstd`, `libdeflate` + `-dev` | в виде `.deb` |
| PDF | **PDFium 152.0.7947.0**: `.so`, заголовки, CMake-конфиг | без Poppler и Chromium |
| Скриншоты | ImageMagick `import`/`convert` (из образа) | обёрнуто в `scripts/screenshot.sh` |
| Отладка | `addr2line`, `readelf`, `objdump`, `ldd`, ASan/UBSan/TSan из gcc | `gdb`, `lldb`, `valgrind`, `strace` **не вендорены** |

Проверяется командой `scripts/verify.sh` на чистой VM:

```
PASS c      PASS cpp    PASS cmake  PASS python  PASS node
PASS x11    PASS pdfium PASS zig    PASS display
SKIP rust   (в тулчейне нет libstd)
```

![Smoke-тест X11 на Xvfb](docs/assets/x11-smoke.png)

## 3. Структура

```
arena.libs/
├── vendor/
│   ├── deb/bookworm/amd64/      85 .deb (187 МБ) — замена apt
│   └── toolchains/              архивы cmake, rustc, pdfium
├── manifest/                    SHA256SUMS, packages.tsv, toolchains.tsv,
│                                INVENTORY.md, missing-packages.txt
├── scripts/                     bootstrap, install-debs, install-toolchains,
│                                install-pytools (PyPI), display, run-in-display,
│                                screenshot, doctor, verify, audit-deps,
│                                xvfb-gl-stub, gen-manifest, env, fetch-vendor
├── tools/vendor-audit.py        офлайн-резолвер зависимостей
├── examples/                    C, C++, CMake, Python, Node, X11, PDFium, Rust
└── docs/                        архитектура, дисплей, офлайн-рецепты, пробелы
```

## 4. Использование

### 4.1 Провижининг

```bash
git clone https://github.com/Ulyanique/arena.libs && cd arena.libs
sudo ./scripts/bootstrap.sh          # ~40 c, идемпотентно
source /opt/arena/libs/env.sh        # для не-login shell'ов (агенты!)
```

Флаги: `--strict` (не форсировать зависимости), `--check` (только проверить),
`--verify-checksums`, `--skip-debs`, `--skip-toolchains`, `--force`.

### 4.2 Виртуальный дисплей

```bash
./scripts/display.sh start --size 1600x900x24   # печатает: export DISPLAY=:99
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

VM не может качать пакеты — машина разработчика может:

```bash
./scripts/fetch-vendor.sh --missing               # известные пробелы
./scripts/fetch-vendor.sh --add libgl1 x11-utils  # что угодно ещё
./scripts/fetch-vendor.sh --rust                  # rust-std + cargo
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

Подробно — [docs/roadmap.md](docs/roadmap.md). Кратко:

1. замыкание `.deb` неполное: нет `libgl1`, `libxpm4`, `x11-common`, `x11-utils`
   (12 пакетов отсутствуют, 3 — расхождение версий), поэтому `Xvfb` ставится
   только в «мягком» режиме и работает через GL-заглушку;
2. Rust не собирает обычные программы (нет `libstd`, нет `cargo`);
3. нет отладчика (`gdb`/`strace`/`valgrind`);
4. нет ни одного GUI-тулкита (только чистый Xlib/Xaw);
5. из языков реально доступны C, C++, Python, Node, Perl (+Zig и JRE через PyPI);
   Go, Java (компилятор), .NET, Ruby, PHP, Lua, Haskell — нет.

## 8. Документация

| Документ | Содержание |
|----------|------------|
| [docs/architecture.md](docs/architecture.md) | как всё устроено, поток провижининга, контракт путей |
| [docs/virtual-display.md](docs/virtual-display.md) | Xvfb, GL-заглушка, скриншоты, подводные камни GUI |
| [docs/offline-recipes.md](docs/offline-recipes.md) | что делать, когда зеркало закрыто (по экосистемам) |
| [docs/languages.md](docs/languages.md) | статус каждого языка и как добавить новый |
| [docs/troubleshooting.md](docs/troubleshooting.md) | таблица «симптом → причина → лечение» |
| [docs/roadmap.md](docs/roadmap.md) | предложения по улучшению с приоритетами |

## Лицензия

MIT — см. [LICENSE](LICENSE). Вендорные бинарники сохраняют свои лицензии;
`.deb` — неизменённые пакеты Debian bookworm, точные версии зафиксированы в
`manifest/packages.tsv`.
