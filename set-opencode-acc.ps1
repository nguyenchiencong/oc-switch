#!/usr/bin/env pwsh

[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [ValidateSet("save", "use", "login", "rm", "list", "current")]
    [string]$Command = "use",

    [Parameter(Position=1)]
    [string]$Name,

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$opencodeDir = Join-Path $HOME ".local/share/opencode"
$accountsDir = Join-Path $opencodeDir "accounts"
$authPath = Join-Path $opencodeDir "auth.json"
$currentNamePath = Join-Path $opencodeDir "current_profile.txt"
$accountNamePattern = "^[a-zA-Z0-9][a-zA-Z0-9._-]*$"
$ExtraArgs = @($ExtraArgs | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

function Normalize-AccountName {
    param([string]$RawName)

    if ([string]::IsNullOrWhiteSpace($RawName)) {
        throw "Account name is required."
    }

    $trimmed = $RawName.Trim()
    if ($trimmed.ToLower().EndsWith(".json")) {
        $trimmed = $trimmed.Substring(0, $trimmed.Length - 5)
    }

    if ($trimmed -notmatch $accountNamePattern) {
        throw "Invalid account name. Allowed: letters, numbers, dot, underscore, hyphen."
    }

    return $trimmed
}

function Get-AccountFilePath {
    param([string]$AccountName)
    Join-Path $accountsDir "$AccountName.json"
}

function Ensure-Dir {
    param([string]$Path)
    if (-not (Test-Path $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Get-AccountNames {
    if (-not (Test-Path $accountsDir)) {
        return @()
    }

    return @(Get-ChildItem -Path $accountsDir -Filter "*.json" -File |
        ForEach-Object { [System.IO.Path]::GetFileNameWithoutExtension($_.Name) } |
        Sort-Object)
}

function Get-CurrentAccountName {
    if (Test-Path $currentNamePath) {
        $current = (Get-Content $currentNamePath -Raw).Trim()
        if (-not [string]::IsNullOrWhiteSpace($current)) {
            return $current
        }
    }
    return $null
}

function Set-CurrentAccountName {
    param([string]$AccountName)
    Ensure-Dir $opencodeDir
    Set-Content -Path $currentNamePath -Value "$AccountName`n" -Encoding utf8
}

function Clear-CurrentAccountName {
    if (Test-Path $currentNamePath) {
        Remove-Item -Path $currentNamePath -Force
    }
}

function Sync-CurrentAccountSnapshot {
    $current = Get-CurrentAccountName
    if (-not $current) {
        return
    }

    if (-not (Test-Path $authPath)) {
        return
    }

    $destination = Get-AccountFilePath $current
    Ensure-Dir $accountsDir
    Copy-Item -Path $authPath -Destination $destination -Force
}

function Save-Account {
    param(
        [string]$RawName,
        [switch]$SetCurrent = $true
    )

    $accountName = Normalize-AccountName $RawName
    if (-not (Test-Path $authPath)) {
        throw "Missing opencode auth file: $authPath"
    }

    Ensure-Dir $accountsDir
    $destination = Get-AccountFilePath $accountName
    Copy-Item -Path $authPath -Destination $destination -Force
    if ($SetCurrent) {
        Set-CurrentAccountName $accountName
    }

    Write-Host "Saved current opencode auth as '$accountName'." -ForegroundColor Green
}

function Login-Account {
    param(
        [string]$RawName,
        [string[]]$LoginArgs = @()
    )

    $accountName = Normalize-AccountName $RawName
    Ensure-Dir $accountsDir

    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("opencode-switch-login-" + [System.Guid]::NewGuid().ToString("N"))
    $tempOpencodeDir = Join-Path (Join-Path $tempRoot ".local") "share/opencode"
    $mainAuthBackupPath = Join-Path $tempRoot "main-auth-backup.json"

    $oldHome = $env:HOME
    $oldUserProfile = $env:USERPROFILE
    $oldAppData = $env:APPDATA
    $oldLocalAppData = $env:LOCALAPPDATA
    $oldXdgConfigHome = $env:XDG_CONFIG_HOME
    $oldXdgDataHome = $env:XDG_DATA_HOME
    $oldHomeDrive = $env:HOMEDRIVE
    $oldHomePath = $env:HOMEPATH
    $originalMainAuthExists = Test-Path $authPath

    try {
        Ensure-Dir $tempOpencodeDir
        if ($originalMainAuthExists) {
            Copy-Item -Path $authPath -Destination $mainAuthBackupPath -Force
        }

        Write-Host "Launching opencode login in isolated temp home for '$accountName'..." -ForegroundColor Cyan

        $env:HOME = $tempRoot
        $env:USERPROFILE = $tempRoot
        $env:APPDATA = Join-Path $tempRoot "AppData\Roaming"
        $env:LOCALAPPDATA = Join-Path $tempRoot "AppData\Local"
        $env:XDG_CONFIG_HOME = Join-Path $tempRoot ".config"
        $env:XDG_DATA_HOME = Join-Path $tempRoot ".local\share"
        $env:HOMEDRIVE = [System.IO.Path]::GetPathRoot($tempRoot).TrimEnd('\')
        $env:HOMEPATH = $tempRoot.Substring([System.IO.Path]::GetPathRoot($tempRoot).Length - 1)

        Ensure-Dir $env:APPDATA
        Ensure-Dir $env:LOCALAPPDATA
        Ensure-Dir $env:XDG_CONFIG_HOME
        Ensure-Dir $env:XDG_DATA_HOME

        $LoginArgs = @($LoginArgs | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($LoginArgs.Count -gt 0) {
            & opencode auth login @LoginArgs
        } else {
            & opencode auth login
        }
        if ($LASTEXITCODE -ne 0) {
            throw "opencode auth login failed with exit code $LASTEXITCODE"
        }

        # EXTRACT CREDS FROM SQLITE IN THE SANDBOX
        # OpenCode now saves the new credential to opencode.db securely.
        # We must manually extract it and forge the legacy auth.json file.
        Write-Host "Extracting secure token from internal SQLite sandbox..." -ForegroundColor Cyan

        # Query the sandbox database (opencode respects the local paths we set earlier)
        $sqliteScript = "SELECT access_token, refresh_token, token_expiry FROM account"
        $sqliteOutput = & opencode db --format json $sqliteScript 2>$null
        
        if ([string]::IsNullOrWhiteSpace($sqliteOutput) -or $sqliteOutput -match "syntax error" -or $sqliteOutput -match "no such table" -or $sqliteOutput -eq "[]") {
            # Try control_account if account was empty or failed
            $sqliteScript2 = "SELECT access_token, refresh_token, token_expiry FROM control_account"
            $sqliteOutput = & opencode db --format json $sqliteScript2 2>$null
        }

        if (-not [string]::IsNullOrWhiteSpace($sqliteOutput) -and $sqliteOutput -ne "[]" -and $sqliteOutput -notmatch "syntax error" -and $sqliteOutput -notmatch "no such table") {
            try {
                $rows = $sqliteOutput | ConvertFrom-Json
                if ($rows -and $rows.Count -gt 0) {
                    $row = $rows[0]
                    
                    # Comprehensive list of known providers categorized by their authentication style
                    $oauthProviders = @('github-copilot', 'google', 'openai', 'azure', 'gitlab-duo', 'codex', 'amazon-bedrock')
                    $apiProviders = @(
                        'anthropic', 'deepseek', 'groq', 'mistral', 'openrouter', 'together', 
                        'fireworks', 'cohere', 'xai', 'perplexity', 'opencode-go', 
                        'zai-coding-plan', 'kimi-for-coding', 'replicate', 'ollama', 'lmstudio',
                        'fireworks', 'deepinfra', 'cloudflare'
                    )

                    # Determine which provider key to update
                    $providerKey = "github-copilot" # Default
                    $providerArgIndex = [Array]::IndexOf($LoginArgs, "--provider")
                    if ($providerArgIndex -ge 0 -and ($providerArgIndex + 1) -lt $LoginArgs.Count) {
                        $providerKey = $LoginArgs[$providerArgIndex + 1]
                    } elseif ($row.url -match 'github') {
                        $providerKey = "github-copilot"
                    } elseif ($row.url -match 'google') {
                        $providerKey = "google"
                    } elseif ($row.url -match 'openai') {
                        $providerKey = "openai"
                    } elseif ($row.url -match 'anthropic') {
                        $providerKey = "anthropic"
                    }

                    # Read the global auth.json to act as the base (so we keep other APIs like Google/DeepSeek)
                    $baseJson = [PSCustomObject]@{}
                    if (Test-Path $authPath) {
                        try {
                            $baseJson = Get-Content $authPath -Raw | ConvertFrom-Json
                        } catch {
                            Write-Warning "Could not parse original auth.json, starting fresh for profile."
                        }
                    }

                    # Ensure the provider block exists
                    if (-not $baseJson.PSObject.Properties.Match($providerKey).Count) {
                        $baseJson | Add-Member -MemberType NoteProperty -Name $providerKey -Value [PSCustomObject]@{}
                    }

                    $target = $baseJson."$providerKey"

                    # Determine if this provider uses OAuth (access/refresh) or API Keys (key)
                    # Heuristic: If it's in the known OAuth list OR it has a refresh token, treat as OAuth
                    $isOAuth = $oauthProviders -contains $providerKey -or (-not [string]::IsNullOrWhiteSpace($row.refresh_token))
                    $isApi = $apiProviders -contains $providerKey -or (-not $isOAuth)

                    if ($isApi -and (-not $isOAuth)) {
                        $target | Add-Member -MemberType NoteProperty -Name "type" -Value "api" -Force
                        if (-not [string]::IsNullOrWhiteSpace($row.access_token)) {
                            $target | Add-Member -MemberType NoteProperty -Name "key" -Value $row.access_token -Force
                        }
                    } else {
                        $target | Add-Member -MemberType NoteProperty -Name "type" -Value "oauth" -Force
                        if (-not [string]::IsNullOrWhiteSpace($row.access_token)) {
                            $target | Add-Member -MemberType NoteProperty -Name "access" -Value $row.access_token -Force
                        }
                        if (-not [string]::IsNullOrWhiteSpace($row.refresh_token)) {
                            $target | Add-Member -MemberType NoteProperty -Name "refresh" -Value $row.refresh_token -Force
                        }
                        $target | Add-Member -MemberType NoteProperty -Name "expires" -Value (if ($row.token_expiry) { $row.token_expiry } else { 0 }) -Force
                        
                        # Handle specific fields like accountId if they exists in SQLite
                        if (-not [string]::IsNullOrWhiteSpace($row.id)) {
                            $target | Add-Member -MemberType NoteProperty -Name "accountId" -Value $row.id -Force
                        }
                    }
                    
                    # Finally, save this carefully stitched profile!
                    $destFile = Get-AccountFilePath $accountName
                    $baseJson | ConvertTo-Json -Depth 10 | Set-Content $destFile
                    Write-Host "Successfully intercepted SQLite token for '$providerKey' and updated '$accountName'!" -ForegroundColor Green
                } else {
                    throw "SQLite array found but was empty."
                }
            } catch {
                Write-Error "Failed to parse JSON extracted from opencode.db: $_"
            }
        } else {
            # Fallback for old behaviour or bug: look for auth.json copies
            $candidateAuthPaths = @(
                Join-Path $tempOpencodeDir "auth.json"
                Join-Path $env:APPDATA "opencode\auth.json"
                Join-Path $env:LOCALAPPDATA "opencode\auth.json"
                Join-Path $env:XDG_CONFIG_HOME "opencode\auth.json"
            ) | Where-Object { Test-Path $_ }

            $discoveredAuthPaths = @(Get-ChildItem -Path $tempRoot -Filter "auth.json" -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match 'opencode' } |
                Select-Object -ExpandProperty FullName -Unique)

            $authCandidates = @( @($candidateAuthPaths) + @($discoveredAuthPaths) | Select-Object -Unique )
            
            if ($authCandidates.Count -gt 0) {
                # Ensure the found auth.json actually has a different token OR it was legitimately just made
                Copy-Item -Path $authCandidates[0] -Destination (Get-AccountFilePath $accountName) -Force
                Write-Host "Imported legacy login as '$accountName'." -ForegroundColor Green
            } else {
                throw "No tokens found in sandbox opencode.db, and no auth.json fallback spotted in $tempRoot."
            }
        }
    } finally {
        if (Test-Path $mainAuthBackupPath) {
            Copy-Item -Path $mainAuthBackupPath -Destination $authPath -Force
        } elseif ((Test-Path $authPath) -and (-not $originalMainAuthExists)) {
            Remove-Item -Path $authPath -Force
        }

        $env:HOME = $oldHome
        $env:USERPROFILE = $oldUserProfile
        $env:APPDATA = $oldAppData
        $env:LOCALAPPDATA = $oldLocalAppData
        $env:XDG_CONFIG_HOME = $oldXdgConfigHome
        if ($null -eq $oldXdgDataHome) { Remove-Item Env:\XDG_DATA_HOME -ErrorAction SilentlyContinue } else { $env:XDG_DATA_HOME = $oldXdgDataHome }
        $env:HOMEDRIVE = $oldHomeDrive
        $env:HOMEPATH = $oldHomePath

        if (Test-Path $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Use-Account {
    param([string]$RawName)

    $accountName = Normalize-AccountName $RawName
    $source = Get-AccountFilePath $accountName
    if (-not (Test-Path $source)) {
        throw "Account '$accountName' not found at $source"
    }

    Ensure-Dir $opencodeDir
    Ensure-Dir $accountsDir
    Sync-CurrentAccountSnapshot

    if ($IsWindows) {
        Copy-Item -Path $source -Destination $authPath -Force
    } else {
        if (Test-Path $authPath) {
            Remove-Item $authPath -Force
        }
        New-Item -ItemType SymbolicLink -Path $authPath -Target ([System.IO.Path]::GetFullPath($source)) -Force | Out-Null
    }

    Set-CurrentAccountName $accountName
    Write-Host "Switched opencode auth to '$accountName'." -ForegroundColor Green
}

function Remove-Account {
    param([string]$RawName)

    $accountName = Normalize-AccountName $RawName
    $source = Get-AccountFilePath $accountName
    if (-not (Test-Path $source)) {
        throw "Account '$accountName' not found at $source"
    }

    $current = Get-CurrentAccountName
    if ($current -eq $accountName) {
        throw "Cannot remove active account '$accountName'. Switch to another account first."
    }

    Remove-Item -Path $source -Force

    if (Test-Path $currentNamePath) {
        $marker = (Get-Content $currentNamePath -Raw).Trim()
        if ($marker -eq $accountName) {
            Clear-CurrentAccountName
        }
    }

    Write-Host "Removed saved opencode account '$accountName'." -ForegroundColor Green
}

function Select-AccountInteractive {
    $accounts = @(Get-AccountNames)
    if ($accounts.Count -eq 0) {
        throw "No saved accounts. Run: oc-switch save <name>"
    }

    $current = Get-CurrentAccountName
    Write-Host "Select account:" -ForegroundColor Cyan

    for ($i = 0; $i -lt $accounts.Count; $i++) {
        $name = $accounts[$i]
        $marker = if ($name -eq $current) { "*" } else { " " }
        Write-Host ("[{0}] {1} {2}" -f ($i + 1), $marker, $name)
    }

    if ([Console]::IsInputRedirected) {
        throw "Interactive selection requires a TTY. Use: oc-switch use <name>"
    }

    $choice = (Read-Host "Enter number or account name").Trim()
    if ([string]::IsNullOrWhiteSpace($choice)) {
        throw "No selection provided."
    }

    $selectedIndex = 0
    if ([int]::TryParse($choice, [ref]$selectedIndex)) {
        if ($selectedIndex -lt 1 -or $selectedIndex -gt $accounts.Count) {
            throw "Selection out of range."
        }
        return $accounts[$selectedIndex - 1]
    }

    if ($accounts -contains $choice) {
        return $choice
    }

    throw "Invalid selection. Enter a number from the list or an exact account name."
}

function Show-Accounts {
    $accounts = @(Get-AccountNames)
    if ($accounts.Count -eq 0) {
        Write-Host "No saved opencode accounts. Run: oc-switch save <name>" -ForegroundColor Yellow
        return
    }

    $current = Get-CurrentAccountName
    foreach ($account in $accounts) {
        $marker = if ($account -eq $current) { "*" } else { " " }
        Write-Host "$marker $account"
    }
}

function Show-Current {
    $current = Get-CurrentAccountName
    if ($current) {
        Write-Host $current
    } else {
        Write-Host "No opencode account is active yet." -ForegroundColor Yellow
    }
}

try {
    switch ($Command) {
        "save" {
            if (-not $Name) { throw "Usage: oc-switch save <name>" }
            Save-Account $Name
        }
        "use" {
            if (-not $Name) {
                $Name = Select-AccountInteractive
            }
            Use-Account $Name
        }
        "login" {
            if (-not $Name) { throw "Usage: oc-switch login <name> [opencode login args...]" }
            Login-Account -RawName $Name -LoginArgs $ExtraArgs
        }
        "rm" {
            if (-not $Name) { throw "Usage: oc-switch rm <name>" }
            Remove-Account $Name
        }
        "list" {
            Show-Accounts
        }
        "current" {
            Show-Current
        }
        default {
            throw "Unknown command '$Command'"
        }
    }
} catch {
    Write-Error $_
    exit 1
}
