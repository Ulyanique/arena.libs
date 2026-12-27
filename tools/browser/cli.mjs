#!/usr/bin/env node
// arena.libs browser CLI - headless Chromium for visual checks, screenshots, PDFs.
//
// The Chromium binary comes from @sparticuz/chromium (brotli-packed, no download
// from storage.googleapis.com, which is blocked on the VM) and is driven through
// puppeteer-core. @sparticuz/chromium targets Amazon Linux 2023, so the install
// script also unpacks the bundled AL2023 NSS libraries; this CLI points
// LD_LIBRARY_PATH at them, which is what makes it run on Debian 12.
//
//   arena-browser screenshot https://example.com --out shot.png
//   cat page.html | arena-browser screenshot - --out shot.png --width 1440 --height 900
//   arena-browser pdf https://example.com --out page.pdf
//   arena-browser text https://example.com                  # DOM text, no rendering
//   arena-browser check https://example.com --out shot.png \
//       --expect-text "Dashboard" --expect-selector "#main" --fail-on-console-error
//
// Exit codes: 0 ok, 1 a check failed, 2 usage error.

import { readFileSync, existsSync } from "node:fs";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const USAGE = `arena-browser <command> <url|file|-> [options]

commands:
  screenshot   render and write a PNG (default)
  pdf          render and write a PDF
  text         print the DOM text (no pixels)
  html         print the serialised HTML
  check        screenshot + assertions (exit 1 on failure)
  version      print browser + puppeteer versions

options:
  --out PATH              output file (screenshot/pdf)
  --width N               viewport width           (default 1280)
  --height N              viewport height          (default 800)
  --scale N               device pixel ratio       (default 1)
  --full-page             capture the whole document, not just the viewport
  --wait-ms N             extra settle time        (default 0)
  --wait-for SELECTOR     wait until this element exists
  --expect-text STRING    check: page text must contain this
  --expect-selector SEL   check: this element must exist
  --console               print page console messages
  --fail-on-console-error check: any console error / pageerror fails the run
  --timeout MS            navigation timeout       (default 30000)
  --dark                  prefers-color-scheme: dark
  --no-animations         freeze CSS animations and transitions (stable shots)
  --json                  machine-readable summary on stdout
  --selector SEL          screenshot/PDF only this element

input: an http(s) URL, a local file path, or "-" to read HTML from stdin.`;

// --- locate the installed packages -----------------------------------------
// cli.mjs runs both from the installed tree (/opt/arena/libs/browser) and
// straight from the repo (tools/browser), so resolve the packages rather than
// assuming a node_modules next door.
function loadModules() {
  const roots = [
    process.env.ARENA_BROWSER_DIR,
    "/opt/arena/libs/browser",
    resolve(import.meta.dirname ?? ".", "..", ".."),
    process.cwd(),
  ].filter(Boolean);

  const problems = [];
  for (const root of roots) {
    const anchor = join(root, "package.json");
    try {
      const require = createRequire(anchor);
      return {
        root,
        puppeteer: require.resolve("puppeteer-core"),
        chromium: require.resolve("@sparticuz/chromium"),
        puppeteerDir: join(root, "node_modules", "puppeteer-core"),
        chromiumDir: join(root, "node_modules", "@sparticuz", "chromium"),
      };
    } catch (err) {
      problems.push(`${root}: ${err.code || err.message}`);
    }
  }
  console.error(
    "arena-browser: puppeteer-core/@sparticuz/chromium not found.\n" +
      "Install them with:  sudo scripts/install-browser.sh\n" +
      "Tried:\n  " + problems.join("\n  "),
  );
  process.exit(2);
}

function parseArgs(argv) {
  const opts = {
    command: "screenshot",
    input: "",
    width: 1280,
    height: 800,
    scale: 1,
    fullPage: false,
    waitMs: 0,
    waitFor: "",
    expectText: "",
    expectSelector: "",
    selector: "",
    console: false,
    failOnConsoleError: false,
    timeout: 30000,
    dark: false,
    animations: true,
    json: false,
    out: "",
    headers: {},
  };
  const rest = [];
  let command = "";

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const value = () => {
      const next = argv[++i];
      if (next === undefined) fail(`missing value for ${arg}`);
      return next;
    };
    switch (arg) {
      case "-h": case "--help": console.log(USAGE); process.exit(0); break;
      case "screenshot": case "pdf": case "text": case "html": case "check": case "version":
        if (!command) command = arg; else rest.push(arg);
        break;
      case "--out": opts.out = value(); break;
      case "--width": opts.width = Number(value()); break;
      case "--height": opts.height = Number(value()); break;
      case "--scale": opts.scale = Number(value()); break;
      case "--full-page": opts.fullPage = true; break;
      case "--wait-ms": opts.waitMs = Number(value()); break;
      case "--wait-for": opts.waitFor = value(); break;
      case "--expect-text": opts.expectText = value(); break;
      case "--expect-selector": opts.expectSelector = value(); break;
      case "--selector": opts.selector = value(); break;
      case "--console": opts.console = true; break;
      case "--fail-on-console-error": opts.failOnConsoleError = true; break;
      case "--timeout": opts.timeout = Number(value()); break;
      case "--dark": opts.dark = true; break;
      case "--no-animations": opts.animations = false; break;
      case "--json": opts.json = true; break;
      case "--header": {
        const header = value();
        const idx = header.indexOf(":");
        if (idx < 1) fail("--header wants 'Name: value'");
        opts.headers[header.slice(0, idx).trim()] = header.slice(idx + 1).trim();
        break;
      }
      default:
        if (arg.startsWith("--")) fail(`unknown option: ${arg}`);
        rest.push(arg);
    }
  }
  opts.command = command || "screenshot";
  opts.input = rest[0] || "";
  if (opts.command !== "version" && !opts.input) fail("no input (url, file or -)");
  return opts;
}

function fail(message, code = 2) {
  console.error(`arena-browser: ${message}`);
  console.error(`run with --help for usage`);
  process.exit(code);
}

function resolveTarget(input) {
  if (input === "-" || input === "/dev/stdin") {
    const html = readFileSync(0, "utf8");
    return { kind: "html", value: html };
  }
  if (/^https?:\/\//i.test(input) || input.startsWith("data:") || input.startsWith("about:")) {
    return { kind: "url", value: input };
  }
  const path = resolve(input);
  if (!existsSync(path)) fail(`no such file: ${input}`);
  return { kind: "file", value: pathToFileURL(path).href };
}

const FREEZE_CSS =
  "*,*::before,*::after{animation:none!important;transition:none!important;" +
  "caret-color:transparent!important}";

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const mods = loadModules();
  const { default: puppeteer } = await import(pathToFileURL(mods.puppeteer).href);
  const { default: chromium } = await import(pathToFileURL(mods.chromium).href);

  // AL2023 NSS/NSPR libraries shipped inside the package: required on Debian.
  const libDir = process.env.ARENA_CHROMIUM_LIBS || "/tmp/al2023/lib";
  if (existsSync(libDir)) {
    process.env.LD_LIBRARY_PATH = [libDir, process.env.LD_LIBRARY_PATH].filter(Boolean).join(":");
  }

  const executablePath = await chromium.executablePath();
  const browser = await puppeteer.launch({
    args: [
      ...chromium.args,
      "--no-sandbox",
      "--disable-dev-shm-usage",
      "--hide-scrollbars",
      "--force-color-profile=srgb",
    ],
    executablePath,
    headless: true,
    defaultViewport: { width: opts.width, height: opts.height, deviceScaleFactor: opts.scale },
  });

  if (opts.command === "version") {
    console.log(JSON.stringify({
      browser: await browser.version(),
      executable: executablePath,
      puppeteer: JSON.parse(readFileSync(join(mods.puppeteerDir, "package.json"), "utf8")).version,
      chromium: JSON.parse(readFileSync(join(mods.chromiumDir, "package.json"), "utf8")).version,
    }, null, 2));
    await browser.close();
    return 0;
  }

  const target = resolveTarget(opts.input);
  const page = await browser.newPage();
  const consoleMessages = [];
  const errors = [];
  page.on("console", (msg) => {
    const entry = { type: msg.type(), text: msg.text() };
    consoleMessages.push(entry);
    if (opts.console) console.error(`[console.${entry.type}] ${entry.text}`);
    if (entry.type === "error") errors.push(`console: ${entry.text}`);
  });
  page.on("pageerror", (err) => {
    errors.push(`pageerror: ${err.message}`);
    if (opts.console) console.error(`[pageerror] ${err.message}`);
  });
  page.on("requestfailed", (req) => {
    errors.push(`requestfailed: ${req.url()} (${req.failure()?.errorText})`);
  });

  await page.setExtraHTTPHeaders(opts.headers);
  await page.emulateMediaFeatures([
    { name: "prefers-color-scheme", value: opts.dark ? "dark" : "light" },
    { name: "prefers-reduced-motion", value: "reduce" },
  ]);
  if (!opts.animations) await page.evaluateOnNewDocument(
    (css) => document.addEventListener("DOMContentLoaded", () => {
      const style = document.createElement("style");
      style.textContent = css;
      document.head.append(style);
    }),
    FREEZE_CSS,
  );

  const started = Date.now();
  if (target.kind === "html") {
    await page.setContent(target.value, { waitUntil: "load", timeout: opts.timeout });
  } else {
    await page.goto(target.value, { waitUntil: "load", timeout: opts.timeout });
  }
  if (opts.waitFor) {
    await page.waitForSelector(opts.waitFor, { timeout: opts.timeout });
  }
  if (opts.waitMs > 0) await new Promise((r) => setTimeout(r, opts.waitMs));
  await page.evaluate(() => document.fonts?.ready);

  const result = { command: opts.command, input: opts.input, ok: true, errors };
  const write = (path) => {
    if (!path) fail("--out is required for this command");
    return path;
  };

  if (opts.command === "text") {
    result.text = (await page.evaluate(() => document.body?.innerText ?? "")).trim();
  } else if (opts.command === "html") {
    result.html = await page.content();
  } else if (opts.command === "pdf") {
    const path = write(opts.out);
    const pdf = await page.pdf({ path, format: "A4", printBackground: true });
    result.out = path;
    result.bytes = pdf?.length ?? 0;
  } else {
    const path = opts.out || "";
    const shot = opts.selector
      ? await (await page.$(opts.selector))?.screenshot({ path: path || undefined, type: "png" })
      : await page.screenshot({ path: path || undefined, type: "png", fullPage: opts.fullPage });
    if (opts.selector && !shot) fail(`--selector ${opts.selector} not found`, 1);
    if (path) result.out = path;
    result.bytes = shot?.length ?? 0;
    result.title = await page.title();
    result.dimensions = await page.evaluate(() => ({
      width: document.documentElement.scrollWidth,
      height: document.documentElement.scrollHeight,
    }));
  }

  if (opts.command === "check") {
    const bodyText = await page.evaluate(() => document.body?.innerText ?? "");
    if (opts.expectText && !bodyText.includes(opts.expectText)) {
      errors.push(`missing text: ${opts.expectText}`);
    }
    if (opts.expectSelector && !(await page.$(opts.expectSelector))) {
      errors.push(`missing selector: ${opts.expectSelector}`);
    }
  }
  if (opts.command === "check" && opts.failOnConsoleError && errors.length === 0) {
    // keep ok
  } else if (opts.command === "check") {
    const pageErrors = errors.filter((e) => !e.startsWith("requestfailed"));
    if (!opts.failOnConsoleError) {
      // request failures alone do not fail a check, console errors do
      result.errors = pageErrors.length ? pageErrors : errors.filter(() => false);
    }
  }
  if (opts.command === "check" && errors.length) result.ok = false;

  result.ms = Date.now() - started;
  result.messages = opts.console ? consoleMessages : undefined;

  if (opts.json || opts.command === "check") {
    console.log(JSON.stringify(result, null, 2));
  } else if (result.text !== undefined) {
    console.log(result.text);
  } else if (result.html !== undefined) {
    console.log(result.html);
  } else if (result.out) {
    console.error(`${result.out}  ${result.bytes ?? "?"} bytes, ${result.ms} ms`);
  }

  await browser.close();
  return result.ok ? 0 : 1;
}

main().then(
  (code) => process.exit(code),
  (err) => {
    console.error(`arena-browser: ${err?.stack || err}`);
    process.exit(1);
  },
);
