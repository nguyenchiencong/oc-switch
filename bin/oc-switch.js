#!/usr/bin/env node

const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");
const readline = require("node:readline");
const crypto = require("node:crypto");

const packageJsonPath = path.resolve(__dirname, "..", "package.json");
const packageJson = JSON.parse(fs.readFileSync(packageJsonPath, "utf8"));

// Standard HSL-like ANSI colors
const colors = {
  green: (text) => `\x1b[32m${text}\x1b[0m`,
  cyan: (text) => `\x1b[36m${text}\x1b[0m`,
  yellow: (text) => `\x1b[33m${text}\x1b[0m`,
};

const homeDir = os.homedir();
const opencodeDir = path.join(homeDir, ".local", "share", "opencode");
const accountsDir = path.join(opencodeDir, "accounts");
const authPath = path.join(opencodeDir, "auth.json");
const currentNamePath = path.join(opencodeDir, "current_profile.txt");
const accountNamePattern = /^[a-zA-Z0-9][a-zA-Z0-9._-]*$/;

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

function normalizeAccountName(rawName) {
  if (!rawName || typeof rawName !== "string" || !rawName.trim()) {
    throw new Error("Account name is required.");
  }
  let trimmed = rawName.trim();
  if (trimmed.toLowerCase().endsWith(".json")) {
    trimmed = trimmed.substring(0, trimmed.length - 5);
  }
  if (!accountNamePattern.test(trimmed)) {
    throw new Error("Invalid account name. Allowed: letters, numbers, dot, underscore, hyphen.");
  }
  return trimmed;
}

function getAccountFilePath(accountName) {
  return path.join(accountsDir, `${accountName}.json`);
}

function ensureDir(dirPath) {
  if (!fs.existsSync(dirPath)) {
    fs.mkdirSync(dirPath, { recursive: true });
  }
}

function getAccountNames() {
  if (!fs.existsSync(accountsDir)) {
    return [];
  }
  return fs
    .readdirSync(accountsDir)
    .filter((file) => file.endsWith(".json"))
    .map((file) => path.basename(file, ".json"))
    .sort();
}

function getCurrentAccountName() {
  if (fs.existsSync(currentNamePath)) {
    const current = fs.readFileSync(currentNamePath, "utf8").trim();
    if (current) {
      return current;
    }
  }
  return null;
}

function setCurrentAccountName(accountName) {
  ensureDir(opencodeDir);
  fs.writeFileSync(currentNamePath, `${accountName}\n`, "utf8");
}

function clearCurrentAccountName() {
  if (fs.existsSync(currentNamePath)) {
    fs.unlinkSync(currentNamePath);
  }
}

function syncCurrentAccountSnapshot() {
  const current = getCurrentAccountName();
  if (!current) {
    return;
  }
  if (!fs.existsSync(authPath)) {
    return;
  }
  const destination = getAccountFilePath(current);
  ensureDir(accountsDir);
  fs.copyFileSync(authPath, destination);
}

function saveAccount(rawName, setCurrent = true) {
  const accountName = normalizeAccountName(rawName);
  if (!fs.existsSync(authPath)) {
    throw new Error(`Missing opencode auth file: ${authPath}`);
  }
  ensureDir(accountsDir);
  const destination = getAccountFilePath(accountName);
  fs.copyFileSync(authPath, destination);
  if (setCurrent) {
    setCurrentAccountName(accountName);
  }
  console.log(colors.green(`Saved current opencode auth as '${accountName}'.`));
}

function useAccount(rawName) {
  const accountName = normalizeAccountName(rawName);
  const source = getAccountFilePath(accountName);
  if (!fs.existsSync(source)) {
    throw new Error(`Account '${accountName}' not found at ${source}`);
  }
  ensureDir(opencodeDir);
  ensureDir(accountsDir);
  syncCurrentAccountSnapshot();

  if (process.platform === "win32") {
    fs.copyFileSync(source, authPath);
  } else {
    if (fs.existsSync(authPath)) {
      try {
        fs.unlinkSync(authPath);
      } catch (err) {
        fs.rmSync(authPath, { recursive: true, force: true });
      }
    }
    fs.symlinkSync(path.resolve(source), authPath);
  }
  setCurrentAccountName(accountName);
  console.log(colors.green(`Switched opencode auth to '${accountName}'.`));
}

function removeAccount(rawName) {
  const accountName = normalizeAccountName(rawName);
  const source = getAccountFilePath(accountName);
  if (!fs.existsSync(source)) {
    throw new Error(`Account '${accountName}' not found at ${source}`);
  }
  const current = getCurrentAccountName();
  if (current === accountName) {
    throw new Error(`Cannot remove active account '${accountName}'. Switch to another account first.`);
  }
  fs.unlinkSync(source);

  if (fs.existsSync(currentNamePath)) {
    const marker = fs.readFileSync(currentNamePath, "utf8").trim();
    if (marker === accountName) {
      clearCurrentAccountName();
    }
  }
  console.log(colors.green(`Removed saved opencode account '${accountName}'.`));
}

function selectAccountInteractive() {
  const accounts = getAccountNames();
  if (accounts.length === 0) {
    throw new Error("No saved accounts. Run: oc-switch save <name>");
  }

  const current = getCurrentAccountName();
  console.log(colors.cyan("Select account:"));
  for (let i = 0; i < accounts.length; i++) {
    const name = accounts[i];
    const marker = name === current ? "*" : " ";
    console.log(`[${i + 1}] ${marker} ${name}`);
  }

  if (!process.stdin.isTTY) {
    throw new Error("Interactive selection requires a TTY. Use: oc-switch use <name>");
  }

  return new Promise((resolve, reject) => {
    const rl = readline.createInterface({
      input: process.stdin,
      output: process.stdout,
    });

    rl.question("Enter number or account name: ", (choice) => {
      rl.close();
      const trimmed = choice.trim();
      if (!trimmed) {
        reject(new Error("No selection provided."));
        return;
      }
      const selectedIndex = parseInt(trimmed, 10);
      if (!isNaN(selectedIndex)) {
        if (selectedIndex < 1 || selectedIndex > accounts.length) {
          reject(new Error("Selection out of range."));
          return;
        }
        resolve(accounts[selectedIndex - 1]);
        return;
      }
      if (accounts.includes(trimmed)) {
        resolve(trimmed);
        return;
      }
      reject(new Error("Invalid selection. Enter a number from the list or an exact account name."));
    });
  });
}

function showAccounts() {
  const accounts = getAccountNames();
  if (accounts.length === 0) {
    console.log(colors.yellow("No saved opencode accounts. Run: oc-switch save <name>"));
    return;
  }
  const current = getCurrentAccountName();
  for (const account of accounts) {
    const marker = account === current ? "*" : " ";
    console.log(`${marker} ${account}`);
  }
}

function showCurrent() {
  const current = getCurrentAccountName();
  if (current) {
    console.log(current);
  } else {
    console.log(colors.yellow("No opencode account is active yet."));
  }
}

function loginAccount(rawName, loginArgs = []) {
  const accountName = normalizeAccountName(rawName);
  ensureDir(accountsDir);

  const uuid = crypto.randomUUID().replace(/-/g, "");
  const tempRoot = path.join(os.tmpdir(), `opencode-switch-login-${uuid}`);
  const tempOpencodeDir = path.join(tempRoot, ".local", "share", "opencode");
  const mainAuthBackupPath = path.join(tempRoot, "main-auth-backup.json");

  const originalMainAuthExists = fs.existsSync(authPath);

  // Backup original main auth
  ensureDir(tempRoot);
  if (originalMainAuthExists) {
    fs.copyFileSync(authPath, mainAuthBackupPath);
  }

  console.log(colors.cyan(`Launching opencode login in isolated temp home for '${accountName}'...`));

  // Prepare isolated environment variables
  const appData = path.join(tempRoot, "AppData", "Roaming");
  const localAppData = path.join(tempRoot, "AppData", "Local");
  const xdgConfigHome = path.join(tempRoot, ".config");
  const xdgDataHome = path.join(tempRoot, ".local", "share");

  ensureDir(appData);
  ensureDir(localAppData);
  ensureDir(xdgConfigHome);
  ensureDir(xdgDataHome);

  // Resolve Homedrive and Homepath for Windows
  let homeDrive = "";
  let homePath = tempRoot;
  if (process.platform === "win32") {
    const parsed = path.parse(tempRoot);
    homeDrive = parsed.root.replace(/[\\/]$/, "");
    homePath = tempRoot.substring(parsed.root.length - 1);
  }

  const customEnv = {
    ...process.env,
    HOME: tempRoot,
    USERPROFILE: tempRoot,
    APPDATA: appData,
    LOCALAPPDATA: localAppData,
    XDG_CONFIG_HOME: xdgConfigHome,
    XDG_DATA_HOME: xdgDataHome,
  };

  if (process.platform === "win32") {
    customEnv.HOMEDRIVE = homeDrive;
    customEnv.HOMEPATH = homePath;
  }

  try {
    // Run "opencode auth login"
    const cleanedLoginArgs = (loginArgs || []).filter((arg) => arg && arg.trim() !== "");
    const loginResult = spawnSync("opencode", ["auth", "login", ...cleanedLoginArgs], {
      stdio: "inherit",
      env: customEnv,
      shell: process.platform === "win32",
    });

    if (loginResult.status !== 0) {
      throw new Error(`opencode auth login failed with exit code ${loginResult.status}`);
    }

    console.log(colors.cyan("Extracting secure token from internal SQLite sandbox..."));

    // Query SQLite via opencode db command
    const sqliteScript = "SELECT access_token, refresh_token, token_expiry FROM account";
    let dbResult = spawnSync("opencode", ["db", "--format", "json", sqliteScript], {
      env: customEnv,
      encoding: "utf8",
      shell: process.platform === "win32",
    });

    let dbOutput = dbResult.stdout || "";

    // Check if empty or error
    if (
      dbResult.error ||
      !dbOutput ||
      dbOutput.trim() === "" ||
      dbOutput.includes("syntax error") ||
      dbOutput.includes("no such table") ||
      dbOutput.trim() === "[]"
    ) {
      const sqliteScript2 = "SELECT access_token, refresh_token, token_expiry FROM control_account";
      dbResult = spawnSync("opencode", ["db", "--format", "json", sqliteScript2], {
        env: customEnv,
        encoding: "utf8",
        shell: process.platform === "win32",
      });
      dbOutput = dbResult.stdout || "";
    }

    let success = false;

    if (
      dbOutput &&
      dbOutput.trim() !== "" &&
      dbOutput.trim() !== "[]" &&
      !dbOutput.includes("syntax error") &&
      !dbOutput.includes("no such table")
    ) {
      try {
        const rows = JSON.parse(dbOutput);
        if (Array.isArray(rows) && rows.length > 0) {
          const row = rows[0];

          const oauthProviders = ["github-copilot", "google", "openai", "azure", "gitlab-duo", "codex", "amazon-bedrock"];
          const apiProviders = [
            "anthropic",
            "deepseek",
            "groq",
            "mistral",
            "openrouter",
            "together",
            "fireworks",
            "cohere",
            "xai",
            "perplexity",
            "opencode-go",
            "zai-coding-plan",
            "kimi-for-coding",
            "replicate",
            "ollama",
            "lmstudio",
            "deepinfra",
            "cloudflare",
          ];

          let providerKey = "github-copilot"; // Default
          // Find provider argument
          const providerArgIndex = cleanedLoginArgs.indexOf("--provider");
          if (providerArgIndex >= 0 && providerArgIndex + 1 < cleanedLoginArgs.length) {
            providerKey = cleanedLoginArgs[providerArgIndex + 1];
          } else if (row.url && row.url.includes("github")) {
            providerKey = "github-copilot";
          } else if (row.url && row.url.includes("google")) {
            providerKey = "google";
          } else if (row.url && row.url.includes("openai")) {
            providerKey = "openai";
          } else if (row.url && row.url.includes("anthropic")) {
            providerKey = "anthropic";
          }

          const destFile = getAccountFilePath(accountName);
          let baseJson = {};
          if (fs.existsSync(destFile)) {
            try {
              baseJson = JSON.parse(fs.readFileSync(destFile, "utf8"));
            } catch (err) {
              console.warn("Could not parse original account json, starting fresh for profile.");
            }
          } else if (fs.existsSync(authPath)) {
            try {
              baseJson = JSON.parse(fs.readFileSync(authPath, "utf8"));
            } catch (err) {
              console.warn("Could not parse original auth.json, starting fresh for profile.");
            }
          }

          if (!baseJson || typeof baseJson !== "object") {
            baseJson = {};
          }

          if (!baseJson[providerKey]) {
            baseJson[providerKey] = {};
          }

          const target = baseJson[providerKey];
          const isOAuth = oauthProviders.includes(providerKey) || (row.refresh_token && row.refresh_token.trim() !== "");
          const isApi = apiProviders.includes(providerKey) || !isOAuth;

          if (isApi && !isOAuth) {
            target.type = "api";
            if (row.access_token && row.access_token.trim() !== "") {
              target.key = row.access_token;
            }
          } else {
            target.type = "oauth";
            if (row.access_token && row.access_token.trim() !== "") {
              target.access = row.access_token;
            }
            if (row.refresh_token && row.refresh_token.trim() !== "") {
              target.refresh = row.refresh_token;
            }
            target.expires = row.token_expiry ? Number(row.token_expiry) : 0;
            if (row.id && row.id.trim() !== "") {
              target.accountId = row.id;
            }
          }

          fs.writeFileSync(destFile, JSON.stringify(baseJson, null, 2), "utf8");
          console.log(colors.green(`Successfully intercepted SQLite token for '${providerKey}' and updated '${accountName}'!`));
          success = true;
        } else {
          throw new Error("SQLite array found but was empty.");
        }
      } catch (err) {
        console.error(`Failed to parse JSON extracted from opencode.db: ${err.message}`);
      }
    }

    if (!success) {
      // Fallback: search for auth.json copies in tempRoot
      const candidateAuthPaths = [
        path.join(tempOpencodeDir, "auth.json"),
        path.join(appData, "opencode", "auth.json"),
        path.join(localAppData, "opencode", "auth.json"),
        path.join(xdgConfigHome, "opencode", "auth.json"),
      ].filter((p) => fs.existsSync(p));

      // Recursive search function for auth.json under tempRoot
      function findAuthJsonFiles(dir) {
        let results = [];
        if (!fs.existsSync(dir)) return results;
        let list;
        try {
          list = fs.readdirSync(dir);
        } catch (e) {
          return results;
        }
        for (const file of list) {
          const fullPath = path.join(dir, file);
          let stat;
          try {
            stat = fs.statSync(fullPath);
          } catch (e) {
            continue;
          }
          if (stat.isDirectory()) {
            results = results.concat(findAuthJsonFiles(fullPath));
          } else if (file === "auth.json" && fullPath.includes("opencode")) {
            results.push(fullPath);
          }
        }
        return results;
      }

      const discoveredAuthPaths = findAuthJsonFiles(tempRoot);
      const authCandidates = Array.from(new Set([...candidateAuthPaths, ...discoveredAuthPaths]));

      if (authCandidates.length > 0) {
        const destFile = getAccountFilePath(accountName);
        let baseJson = {};
        if (fs.existsSync(destFile)) {
          try {
            baseJson = JSON.parse(fs.readFileSync(destFile, "utf8"));
          } catch (e) {}
        } else if (fs.existsSync(authPath)) {
          try {
            baseJson = JSON.parse(fs.readFileSync(authPath, "utf8"));
          } catch (e) {}
        }

        if (!baseJson || typeof baseJson !== "object") {
          baseJson = {};
        }

        let newAuth = {};
        try {
          newAuth = JSON.parse(fs.readFileSync(authCandidates[0], "utf8"));
        } catch (e) {}

        if (newAuth && typeof newAuth === "object") {
          for (const key of Object.keys(newAuth)) {
            baseJson[key] = newAuth[key];
          }
        }

        fs.writeFileSync(destFile, JSON.stringify(baseJson, null, 2), "utf8");
        console.log(colors.green(`Imported and merged legacy login as '${accountName}'.`));
      } else {
        throw new Error(`No tokens found in sandbox opencode.db, and no auth.json fallback spotted in ${tempRoot}.`);
      }
    }
  } finally {
    // Restore original auth.json
    if (fs.existsSync(mainAuthBackupPath)) {
      fs.copyFileSync(mainAuthBackupPath, authPath);
    } else if (fs.existsSync(authPath) && !originalMainAuthExists) {
      fs.unlinkSync(authPath);
    }

    // Cleanup tempRoot
    if (fs.existsSync(tempRoot)) {
      try {
        fs.rmSync(tempRoot, { recursive: true, force: true });
      } catch (err) {}
    }
  }

  // If we just updated the currently active account, apply the changes to auth.json immediately
  if (accountName === getCurrentAccountName()) {
    fs.copyFileSync(getAccountFilePath(accountName), authPath);
  }
}

async function main() {
  try {
    const args = normalizeCliArgs(process.argv.slice(2));

    if (args.length > 0 && ["--help", "-h"].includes(args[0])) {
      printHelp();
      return;
    }

    if (args.length > 0 && ["--version", "-v"].includes(args[0])) {
      process.stdout.write(`${packageJson.version}\n`);
      return;
    }

    const command = args[0] || "use";
    const name = args[1];
    const extraArgs = args.slice(2);

    switch (command) {
      case "save": {
        if (!name) {
          throw new Error("Usage: oc-switch save <name>");
        }
        saveAccount(name);
        break;
      }
      case "use": {
        let targetName = name;
        if (!targetName) {
          targetName = await selectAccountInteractive();
        }
        useAccount(targetName);
        break;
      }
      case "login": {
        if (!name) {
          throw new Error("Usage: oc-switch login <name> [opencode login args...]");
        }
        loginAccount(name, extraArgs);
        break;
      }
      case "rm": {
        if (!name) {
          throw new Error("Usage: oc-switch rm <name>");
        }
        removeAccount(name);
        break;
      }
      case "list": {
        showAccounts();
        break;
      }
      case "current": {
        showCurrent();
        break;
      }
      default: {
        throw new Error(`Unknown command '${command}'`);
      }
    }
  } catch (err) {
    process.stderr.write(err.message + "\n");
    process.exit(1);
  }
}

main();
