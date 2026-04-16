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
            & opencode login @LoginArgs
        } else {
            & opencode login
        }
        if ($LASTEXITCODE -ne 0) {
            throw "opencode login failed with exit code $LASTEXITCODE"
        }

        $candidateAuthPaths = @(
            Join-Path $tempOpencodeDir "auth.json"
            Join-Path $env:APPDATA "opencode\auth.json"
            Join-Path $env:LOCALAPPDATA "opencode\auth.json"
            Join-Path $env:XDG_CONFIG_HOME "opencode\auth.json"
        ) | Where-Object { Test-Path $_ }

        $discoveredAuthPaths = @(Get-ChildItem -Path $tempRoot -Filter "auth.json" -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match 'opencode' } |
            Select-Object -ExpandProperty FullName -Unique)

        $authCandidates = @($candidateAuthPaths + $discoveredAuthPaths | Select-Object -Unique)
        if ($authCandidates.Count -eq 0 -and (Test-Path $authPath)) {
            $mainAuthChanged = $true
            if ($originalMainAuthExists -and (Test-Path $mainAuthBackupPath)) {
                $mainAuthChanged = (Get-FileHash $authPath -Algorithm SHA256).Hash -ne (Get-FileHash $mainAuthBackupPath -Algorithm SHA256).Hash
            }

            if ($mainAuthChanged) {
                $authCandidates = @($authPath)
            }
        }

        if ($authCandidates.Count -eq 0) {
            throw "Login completed but no auth file was found anywhere under $tempRoot, and the main auth file did not change"
        }

        Copy-Item -Path $authCandidates[0] -Destination (Get-AccountFilePath $accountName) -Force
        Write-Host "Imported login as '$accountName' without changing the active main-home account." -ForegroundColor Green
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
