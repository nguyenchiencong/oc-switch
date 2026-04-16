# oc-switch

`oc-switch` is an npm-installable CLI for managing multiple opencode accounts.

It keeps the existing PowerShell implementation as the core logic, while exposing
it through a stable command name that works cleanly across shells.

## Features

- Save the current `~/.local/share/opencode/auth.json` as a named account snapshot
- Log into a new opencode account in an isolated temp home and import it
- Switch active account quickly
- Remove saved account snapshots
- List saved accounts and mark the active one
- Show the current active account
- Sync the active account snapshot before switching away so refreshed tokens are kept

## Requirements

- Node.js 18+
- PowerShell 7 (`pwsh`) available on `PATH`
- `opencode` available on `PATH`
- opencode auth file at `~/.local/share/opencode/auth.json` (for `save` and normal switching flows)

## Install

Local development in this repo:

```powershell
npm link
npm install -g .
```

## Usage

```powershell
# Save current login as a named account
oc-switch save work

# Log into a new account safely without touching main ~/.local/share/opencode/auth.json
oc-switch login personal

# Pass through opencode login flags if needed
oc-switch login api-key-account -- --provider openai

# Switch to account by name
oc-switch use work

# Interactive picker (if no name is provided)
oc-switch use

# Remove a saved account
oc-switch rm old-account

# List all saved accounts (* = active)
oc-switch list

# Show active account name
oc-switch current
```

## Command Reference

Primary interface:

```text
oc-switch save <name>
oc-switch login <name> [-- opencode login args...]
oc-switch use [name]
oc-switch rm <name>
oc-switch list
oc-switch current
```

Utility flags:

- `oc-switch --help`
- `oc-switch --version`

## Storage

- Accounts directory: `~/.local/share/opencode/accounts/<name>.json`
- Active auth file: `~/.local/share/opencode/auth.json`
- Current account marker: `~/.local/share/opencode/current_profile.txt`

On Windows, switching copies the selected snapshot into `auth.json`.
On non-Windows systems, switching uses a symlink to the selected snapshot.

The `login` command runs `opencode auth login` in a temporary isolated home. Because newer versions of `opencode` securely lock new OAuth tokens inside an internal SQLite database (`opencode.db`) during login, the script bypasses this limitation by natively querying the isolated sandbox database upon completion, extracting the secure token, and forging a perfectly valid legacy object to safely import into `~/.local/share/opencode/accounts/<name>.json`. It then safely destroys the temp home.

The `rm` command deletes `~/.local/share/opencode/accounts/<name>.json` but refuses to remove
the currently active account.

## Testing

The project uses the native Node.js test runner (`node:test`) requiring zero external dependencies.

To run the end-to-end CLI tests:

```bash
npm run test
```

## Compatibility: direct PowerShell script usage

The PowerShell script remains supported during the migration to npm CLI:

```powershell
./set-opencode-acc.ps1 save work
./set-opencode-acc.ps1 login personal
./set-opencode-acc.ps1 use work
```

`oc-switch` is the recommended primary interface going forward.
