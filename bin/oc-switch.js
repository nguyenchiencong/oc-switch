#!/usr/bin/env node

const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

const packageJsonPath = path.resolve(__dirname, "..", "package.json");
const scriptPath = path.resolve(__dirname, "..", "set-opencode-acc.ps1");
const packageJson = JSON.parse(fs.readFileSync(packageJsonPath, "utf8"));

function normalizeCliArgs(args) {
  if (args[0] !== "login") {
    return args;
  }

  const delimiterIndex = args.indexOf("--");
  if (delimiterIndex === -1) {
    return args;
  }

  return [...args.slice(0, delimiterIndex), ...args.slice(delimiterIndex + 1)];
}

function printHelp() {
  process.stdout.write(
    [
      "oc-switch",
      "",
      "Usage:",
      "  oc-switch save <name>",
      "  oc-switch login <name> [-- opencode login args...]",
      "  oc-switch use [name]",
      "  oc-switch rm <name>",
      "  oc-switch list",
      "  oc-switch current",
      "",
      "Flags:",
      "  -h, --help     Show this help",
      "  -v, --version  Show installed version",
      "",
      "Examples:",
      "  oc-switch save work",
      "  oc-switch login personal --with-api-key",
    ].join("\n") + "\n"
  );
}

function resolvePwsh() {
  const candidates = process.platform === "win32" ? ["pwsh.exe", "pwsh"] : ["pwsh"];

  for (const candidate of candidates) {
    const probe = spawnSync(candidate, ["-NoProfile", "-Command", "$PSVersionTable.PSVersion.Major"], {
      stdio: "ignore",
      windowsHide: true,
    });

    if (!probe.error && typeof probe.status === "number" && probe.status === 0) {
      return candidate;
    }
  }

  return null;
}

function main() {
  const args = normalizeCliArgs(process.argv.slice(2));

  if (args.length > 0 && ["--help", "-h"].includes(args[0])) {
    printHelp();
    return;
  }

  if (args.length > 0 && ["--version", "-v"].includes(args[0])) {
    process.stdout.write(`${packageJson.version}\n`);
    return;
  }

  if (!fs.existsSync(scriptPath)) {
    process.stderr.write(`oc-switch launcher error: script not found at ${scriptPath}\n`);
    process.exit(1);
  }

  const pwsh = resolvePwsh();
  if (!pwsh) {
    process.stderr.write("oc-switch requires PowerShell 7 (`pwsh`) on PATH.\n");
    process.exit(1);
  }

  const result = spawnSync(pwsh, ["-NoProfile", "-File", scriptPath, ...args], {
    stdio: "inherit",
    windowsHide: false,
  });

  if (result.error) {
    process.stderr.write(`oc-switch launcher error: ${result.error.message}\n`);
    process.exit(1);
  }

  process.exit(typeof result.status === "number" ? result.status : 1);
}

main();
