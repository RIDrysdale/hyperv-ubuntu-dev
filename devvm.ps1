#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules Hyper-V
<#
.SYNOPSIS
    Build, destroy, and rebuild a disposable Ubuntu Server dev VM on Hyper-V.

.DESCRIPTION
    up       Download the official Ubuntu cloud image (cached, checksum-verified),
             create a Generation 2 VM from it, configure it with cloud-init,
             wait until setup finishes, and take a "fresh-build" checkpoint.
    down     Delete the VM and its disks. Asks for confirmation unless -Force.
    rebuild  down, then up.
    status   Show the VM's state, IP address and how to connect.

    Everything the VM needs is described by the files in this folder, so the
    VM itself is disposable: keep your code in Git, not only inside the VM.
    New to this? docs\walkthrough.md is a step-by-step guide with a glossary.
    To learn how the code works, open this file in an editor and start at
    "HOW TO READ THIS SCRIPT", just below the list of options.

.EXAMPLE
    .\devvm.ps1 up

.EXAMPLE
    .\devvm.ps1 rebuild -Force

.EXAMPLE
    .\devvm.ps1 up -Name scratch -MemoryGB 8 -UbuntuVersion 26.04
#>
[CmdletBinding()]
param(
    # What to do: up, down, rebuild or status. Running the script with no action shows the status.
    [Parameter(Position = 0)]
    [ValidateSet('Up', 'Down', 'Rebuild', 'Status')]
    [string]$Action = 'Status',

    # VM name. Also used as the Linux hostname and the SSH alias.
    [ValidatePattern('^[A-Za-z][A-Za-z0-9-]{0,14}$')]
    [string]$Name = 'devbox',

    # Ubuntu release to install. Both are long-term support (LTS) versions.
    [ValidateSet('24.04', '26.04')]
    [string]$UbuntuVersion = '24.04',

    # Number of virtual processors the VM gets.
    [ValidateRange(1, 64)]
    [int]$CpuCount = 2,

    # Memory for the VM, in GB. It is reserved while the VM runs, so leave enough for Windows.
    [ValidateRange(2, 256)]
    [int]$MemoryGB = 4,

    # Largest size the VM's disk can grow to, in GB. The file starts small and grows as it fills.
    [ValidateRange(20, 2048)]
    [int]$DiskGB = 40,

    # Hyper-V virtual switch (network) to connect to. 'Default Switch' comes with Windows 10/11.
    [string]$SwitchName = 'Default Switch',

    # Linux user name created inside the VM.
    [ValidatePattern('^[a-z_][a-z0-9_-]{0,31}$')]
    [string]$UserName = 'dev',

    # Your SSH public key file (ends in .pub). It is copied into the VM so you can log in
    # without a password. The matching private key never leaves your PC.
    [string]$SshPublicKeyPath = (Join-Path $HOME '.ssh\id_ed25519.pub'),

    # IANA time zone for the VM, e.g. America/New_York, Europe/London, Etc/UTC.
    [string]$TimeZone = 'America/New_York',

    # Where VM folders and the image cache live. Default: Hyper-V's own VM folder.
    [string]$VmRoot,

    # Path to qemu-img.exe if it is not in .\tools\ or on PATH.
    [string]$QemuImgPath,

    # How long to wait for the VM's first-boot setup before giving up. Raise it on a slow connection.
    [ValidateRange(5, 120)]
    [int]$TimeoutMinutes = 20,

    # Skip the confirmation prompt for down/rebuild.
    [switch]$Force
)

# ---------------------------------------------------------------------------
# HOW TO READ THIS SCRIPT
#
# PowerShell reads a file from top to bottom, but a function only runs when
# something calls it. So start at the BOTTOM: the "switch" block looks at the
# action you typed and calls the matching function.
#
#   up       -> Invoke-Up       builds the VM (the best function to read first)
#   down     -> Invoke-Down     safety checks, then deletes the VM
#   rebuild  -> Test-BuildPrerequisites, then Invoke-Down, then Invoke-Up
#   status   -> Invoke-Status   shows information and changes nothing
#
# The file is laid out in this order:
#   1. Options        the param(...) block above
#   2. Settings       error handling, and the folders and files used
#   3. Helpers        small functions the others share
#   4. Image handling downloads Ubuntu and prepares the VM's disks
#   5. Actions        the functions listed above
#
# Words used below:
#   VHDX          Hyper-V's virtual disk file format.
#   Cloud image   A ready-made Ubuntu disk, so there is no installer to click through.
#   cloud-init    Software inside Ubuntu that configures the VM on its first boot.
#   Seed disk     A tiny extra disk that hands cloud-init its instructions.
#   Generation 2  Hyper-V's modern VM type, which starts up using UEFI.
#   Checkpoint    A saved state of the VM that you can roll back to.
#
# PowerShell symbols you will see often:
#   $name         A variable.
#   A | B         Pipeline: sends the output of A into B.
#   $_            The current item in a pipeline, or the error inside a catch block.
#   | Out-Null    Discards output we don't need.
#   throw "..."   Stops with an error message.
# ---------------------------------------------------------------------------

# Stop on mistakes instead of carrying on: strict mode rejects things like misspelled
# variable names, and 'Stop' makes errors end the script unless the code handles them.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is far faster without the progress bar
# Older Windows PowerShell builds may not offer TLS 1.2 by default.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# $PSScriptRoot is the folder this script is in, so it can find its other files from anywhere.
$RepoRoot   = $PSScriptRoot
# Ubuntu's download site uses release codenames. @{ } is a hashtable: a lookup list of name = value.
$Codenames  = @{ '24.04' = 'noble'; '26.04' = 'resolute' }
# Text encoding without the invisible marker (BOM) Windows may add, which Linux tools can trip over.
$Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)

# Work out where everything lives. Join-Path combines folder and file names safely.
if (-not $VmRoot) { $VmRoot = (Get-VMHost).VirtualMachinePath }
# Resolve against PowerShell's current location: .NET calls and Hyper-V disk paths need a full path.
$VmRoot     = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VmRoot)
$VmDir      = Join-Path $VmRoot $Name
$DiskDir    = Join-Path $VmDir 'Disks'
$MarkerFile = Join-Path $VmDir '.devvm'                 # proves this folder was created by this script
$CacheDir   = Join-Path $VmRoot '_ubuntu-image-cache'
$OsDisk     = Join-Path $DiskDir "$Name-os.vhdx"
$SeedDisk   = Join-Path $DiskDir "$Name-cidata.vhdx"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# Prints a blue heading so you can follow the build's progress.
function Write-Step([string]$Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Invoke-Native {
    # Runs an external program and captures output and exit code without
    # Windows PowerShell 5.1 turning stderr text into terminating errors.
    # Returns an object with two properties: ExitCode (0 normally means success) and Output.
    param([string]$FilePath, [string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # &  runs the program whose path is in the variable.
        # @Arguments  passes each item in the list as a separate argument.
        # 2>&1  captures error messages together with normal output.
        $output = & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    [pscustomobject]@{ ExitCode = $code; Output = ($output -join "`n") }
}

# Reads your SSH public key and checks it, so a wrong file is caught before the VM is built.
function Get-SshPublicKey {
    if (-not (Test-Path $SshPublicKeyPath)) {
        throw "SSH public key not found at '$SshPublicKeyPath'. Create one with:  ssh-keygen -t ed25519"
    }
    $key = (Get-Content -Path $SshPublicKeyPath | Where-Object { $_.Trim() } | Select-Object -First 1).Trim()
    # The pattern means: a known key type, a space, then the key's encoded text.
    if ($key -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-\S+|sk-\S+) [A-Za-z0-9+/=]+') {
        throw "'$SshPublicKeyPath' does not look like an SSH public key."
    }
    return $key
}

# Finds the private key beside the public one (same name without .pub). Returns nothing if absent.
function Get-SshPrivateKeyPath {
    $private = $SshPublicKeyPath -replace '\.pub$', ''
    if ($private -ne $SshPublicKeyPath -and (Test-Path $private)) { return $private }
    return $null
}

# Finds qemu-img.exe, the tool that converts Ubuntu's disk image to Hyper-V's format.
# Looks at -QemuImgPath first, then the tools folder, then programs on PATH.
function Find-QemuImg {
    $candidates = @()
    if ($QemuImgPath) { $candidates += $QemuImgPath }
    $candidates += (Join-Path $RepoRoot 'tools\qemu-img\qemu-img.exe')
    $candidates += (Join-Path $RepoRoot 'tools\qemu\qemu-img.exe')
    foreach ($c in $candidates) {
        if (Test-Path $c) { return (Resolve-Path $c).Path }
    }
    $cmd = Get-Command qemu-img -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "qemu-img.exe not found. Put it in '$RepoRoot\tools\qemu-img\' (see README, 'Get qemu-img') or pass -QemuImgPath."
}

# Reads a template file and replaces placeholders such as __HOSTNAME__ with real values.
# Returns the finished text and does not change the template file. Stops if a placeholder
# is left over, and uses Linux line endings because the result is read inside Ubuntu.
function Expand-Template {
    param([string]$Path, [hashtable]$Values)
    $text = [IO.File]::ReadAllText($Path)
    foreach ($key in $Values.Keys) {
        $text = $text.Replace("__${key}__", [string]$Values[$key])
    }
    if ($text -match '__[A-Z][A-Z0-9_]*__') {
        throw "Unfilled placeholder $($Matches[0]) in $Path"
    }
    return ($text -replace "`r`n", "`n")
}

# Asks Hyper-V for the VM's IPv4 address (like 172.20.1.5). Returns nothing if not known yet.
function Get-VmIPv4 {
    $adapter = Get-VMNetworkAdapter -VMName $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $adapter -or -not $adapter.IPAddresses) { return $null }
    return ($adapter.IPAddresses | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -First 1)
}

function Get-VmAddress {
    # Prefer the IP Hyper-V reports (needs the guest services from linux-cloud-tools).
    # Fall back to the name the Default Switch registers: <hostname>.mshome.net
    $ip = Get-VmIPv4
    if ($ip) { return $ip }
    if ($SwitchName -eq 'Default Switch') {
        $dns = Resolve-DnsName -Name "$Name.mshome.net" -Type A -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties['IPAddress'] } | Select-Object -First 1
        if ($dns) { return $dns.IPAddress }
    }
    return $null
}

function Remove-KnownHost {
    # Each build gets new SSH host keys. Forget the old ones (stored under the alias = VM name).
    $knownHosts = Join-Path $HOME '.ssh\known_hosts'
    if ((Test-Path $knownHosts) -and (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        Invoke-Native ssh-keygen @('-R', $Name, '-f', $knownHosts) | Out-Null
    }
}

# Makes you type the VM's name before anything is deleted. -Force skips the question.
function Confirm-Destroy {
    if ($Force) { return }
    Write-Host ''
    Write-Host "This permanently deletes VM '$Name', its disks and checkpoints in:" -ForegroundColor Yellow
    Write-Host "    $VmDir" -ForegroundColor Yellow
    Write-Host 'Anything not pushed to GitHub (or copied off the VM) will be lost.' -ForegroundColor Yellow
    $answer = Read-Host "Type the VM name ($Name) to confirm"
    if ($answer -ne $Name) { throw 'Cancelled. Nothing was deleted.' }
}

# ---------------------------------------------------------------------------
# Image handling
# ---------------------------------------------------------------------------

# Gets a clean Ubuntu disk, ready for Hyper-V, and returns the path to it.
#   1. Get Ubuntu's list of checksums. A checksum is a fingerprint of a file's contents.
#   2. Reuse the saved image if its checksum is still current; otherwise download it.
#   3. Check the download's checksum, which detects a damaged or incomplete file.
#   4. Convert the image to VHDX, unless that was already done for this version.
function Get-UbuntuBaseVhdx {
    $codename = $Codenames[$UbuntuVersion]
    $fileName = "ubuntu-$UbuntuVersion-server-cloudimg-amd64.img"
    $baseUrl  = "https://cloud-images.ubuntu.com/releases/$codename/release"
    $imgPath  = Join-Path $CacheDir $fileName
    $hashFile = "$imgPath.sha256"
    $sumsPath = Join-Path $CacheDir "SHA256SUMS-$codename"
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null

    Write-Step "Checking for the latest Ubuntu $UbuntuVersion cloud image"
    $expected = $null
    try {
        Invoke-WebRequest -Uri "$baseUrl/SHA256SUMS" -OutFile $sumsPath -UseBasicParsing
        # Each line is a 64-character checksum followed by a file name. Find the line for our file.
        $pattern = '^([0-9a-fA-F]{64})\s+\*?' + [regex]::Escape($fileName) + '\s*$'
        foreach ($line in Get-Content $sumsPath) {
            if ($line -match $pattern) { $expected = $Matches[1].ToLower(); break }
        }
        if (-not $expected) { throw "$fileName is not listed in SHA256SUMS" }
    }
    catch {
        if ((Test-Path $imgPath) -and (Test-Path $hashFile)) {
            Write-Warning "Could not check for a newer image ($($_.Exception.Message)). Using the cached one."
            $expected = (Get-Content $hashFile -Raw).Trim()
        }
        else {
            throw "Could not get the Ubuntu image checksum list from $baseUrl : $($_.Exception.Message)"
        }
    }

    $cachedHash = $null
    if ((Test-Path $imgPath) -and (Test-Path $hashFile)) { $cachedHash = (Get-Content $hashFile -Raw).Trim() }

    if ($cachedHash -eq $expected) {
        Write-Host "Using cached image (sha256 $($expected.Substring(0,12))...)"
    }
    else {
        Write-Host "Downloading $fileName (about 600 MB; this takes a few minutes)..."
        # Download under a temporary name; it only gets the real name after passing the check.
        $partial = "$imgPath.partial"
        Invoke-WebRequest -Uri "$baseUrl/$fileName" -OutFile $partial -UseBasicParsing
        $actual = (Get-FileHash -Path $partial -Algorithm SHA256).Hash.ToLower()
        if ($actual -ne $expected) {
            Remove-Item $partial -Force
            throw "Checksum mismatch for $fileName (expected $expected, got $actual). Try again."
        }
        Move-Item -Path $partial -Destination $imgPath -Force
        [IO.File]::WriteAllText($hashFile, $expected, $Utf8NoBom)
        Write-Host 'Download verified.'
    }

    # Convert once per image version; every VM build copies from this.
    $basePath = Join-Path $CacheDir ("ubuntu-$UbuntuVersion-" + $expected.Substring(0, 12) + '.vhdx')
    if (-not (Test-Path $basePath)) {
        Write-Step 'Converting the image to Hyper-V format (VHDX)'
        $qemu = Find-QemuImg
        # Convert under a temporary name, so an interrupted run is never mistaken for a finished image.
        $partialVhdx = "$basePath.partial"
        if (Test-Path -LiteralPath $partialVhdx) { Remove-Item -LiteralPath $partialVhdx -Force }
        $result = Invoke-Native $qemu @('convert', '-p', '-f', 'qcow2', '-O', 'vhdx', '-o', 'subformat=dynamic', $imgPath, $partialVhdx)
        if ($result.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $partialVhdx)) {
            if (Test-Path -LiteralPath $partialVhdx) { Remove-Item -LiteralPath $partialVhdx -Force }
            throw "qemu-img failed (exit $($result.ExitCode)):`n$($result.Output)"
        }
        Move-Item -LiteralPath $partialVhdx -Destination $basePath -Force
        # Remove base disks from older image versions.
        Get-ChildItem -Path $CacheDir -Filter "ubuntu-$UbuntuVersion-*.vhdx" |
            Where-Object { $_.FullName -ne $basePath } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
    return $basePath
}

# Creates the seed disk, which holds two files that cloud-init reads on first boot:
#   user-data  the user account, SSH key, packages and setup commands
#   meta-data  the VM's identity (instance ID and hostname)
# To change what gets installed, edit cloud-init\user-data.yaml or scripts\setup.sh, not this.
function New-CloudInitSeedDisk {
    param([string]$PublicKey)

    # Base64 turns setup.sh into one line of plain characters, so its quotes and line breaks
    # can't break the YAML file it is placed in. cloud-init decodes it. This is not encryption.
    $setupText  = ([IO.File]::ReadAllText((Join-Path $RepoRoot 'scripts\setup.sh'))) -replace "`r`n", "`n"
    $setupB64   = [Convert]::ToBase64String($Utf8NoBom.GetBytes($setupText))
    $instanceId = "$Name-" + (Get-Date -Format 'yyyyMMddHHmmss')

    $values = @{
        HOSTNAME       = $Name.ToLower()
        USERNAME       = $UserName
        TIMEZONE       = $TimeZone
        SSH_PUBLIC_KEY = $PublicKey.Replace("'", "''")   # escaped for a single-quoted YAML string
        SETUP_SH_B64   = $setupB64
        INSTANCE_ID    = $instanceId
    }
    $userData = Expand-Template -Path (Join-Path $RepoRoot 'cloud-init\user-data.yaml') -Values $values
    $metaData = Expand-Template -Path (Join-Path $RepoRoot 'cloud-init\meta-data.yaml') -Values $values

    # A tiny FAT disk labelled CIDATA is one of the places cloud-init's
    # "NoCloud" data source looks for its configuration.
    Write-Step 'Creating the cloud-init seed disk'
    New-VHD -Path $SeedDisk -SizeBytes 64MB -Dynamic | Out-Null
    try {
        $disk = Mount-VHD -Path $SeedDisk -Passthru | Get-Disk
        Initialize-Disk -Number $disk.Number -PartitionStyle MBR
        $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize
        $part | Format-Volume -FileSystem FAT -NewFileSystemLabel 'CIDATA' -Confirm:$false | Out-Null
        $part | Add-PartitionAccessPath -AssignDriveLetter

        # Windows can take a moment to assign a drive letter, so check for up to 15 seconds.
        $letter = $null
        for ($i = 0; $i -lt 15 -and -not $letter; $i++) {
            $candidate = "$((Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber).DriveLetter)"
            if ($candidate -match '^[A-Za-z]$') { $letter = $candidate } else { Start-Sleep -Seconds 1 }
        }
        if (-not $letter) { throw 'The seed disk did not get a drive letter.' }

        [IO.File]::WriteAllText("${letter}:\user-data", $userData, $Utf8NoBom)
        [IO.File]::WriteAllText("${letter}:\meta-data", $metaData, $Utf8NoBom)
    }
    # 'finally' runs even if something above failed, so the disk is never left attached to Windows.
    finally {
        Dismount-VHD -Path $SeedDisk -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

# Waits until Ubuntu has finished setting itself up, then returns the VM's address.
# Every 10 seconds it tries to connect with SSH and ask cloud-init whether it is done.
# Failed attempts are normal at first, because the VM is still starting.
function Wait-ForCloudInit {
    if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) {
        Write-Warning 'ssh.exe not found, so the script cannot tell when setup finishes. Give it about 10 minutes.'
        return
    }
    Write-Step "Waiting for first-boot setup to finish (up to $TimeoutMinutes minutes; it may reboot once)"

    # First connection to a brand-new VM: accept its host key and store it
    # under the alias "$Name", the same alias the SSH config in the README uses.
    # BatchMode stops ssh from asking questions, which would leave the script stuck waiting.
    $sshArgs = @(
        '-o', 'BatchMode=yes',
        '-o', 'ConnectTimeout=5',
        '-o', 'StrictHostKeyChecking=accept-new',
        '-o', "HostKeyAlias=$Name",
        '-o', 'LogLevel=ERROR'
    )
    $privateKey = Get-SshPrivateKeyPath
    if ($privateKey) { $sshArgs += @('-i', $privateKey) }

    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $lastNote = ''
    $lastError = ''
    $denied = 0    # consecutive "Permission denied" replies
    while ((Get-Date) -lt $deadline) {
        $address = Get-VmAddress
        if (-not $address) {
            $note = 'waiting for the VM to get an IP address...'
        }
        else {
            $result = Invoke-Native ssh ($sshArgs + @("$UserName@$address", 'cloud-init status --wait'))
            # ssh passes back the exit code of the command it ran inside the VM:
            #   0 = setup succeeded, 2 = finished with warnings, 1 = setup failed.
            # Anything else usually means ssh itself could not connect yet (255).
            switch ($result.ExitCode) {
                0 { Write-Host 'Setup finished.' -ForegroundColor Green; return $address }
                2 {
                    Write-Warning "Setup finished with warnings. Inside the VM, check:  cloud-init status --long"
                    return $address
                }
                1 {
                    throw "cloud-init reported an error. SSH in and check: sudo cat /var/log/cloud-init-output.log`n$($result.Output)"
                }
                default {
                    $lastError = $result.Output.Trim()
                    if ($lastError -match 'Permission denied') { $denied++ } else { $denied = 0 }
                    # A few refusals can happen while the VM boots; a long run of them will not fix itself.
                    if ($denied -ge 12) {
                        throw "SSH login to $UserName@$address keeps being refused: $lastError`nCheck that '$SshPublicKeyPath' matches your private key. If the key has a passphrase, load it first with ssh-add. Then run '.\devvm.ps1 rebuild'."
                    }
                    $note = "VM is at $address; waiting for SSH (normal during boot and the reboot)... $lastError"
                }
            }
        }
        if ($note -ne $lastNote) { Write-Host $note; $lastNote = $note }
        Start-Sleep -Seconds 10
    }
    throw "Timed out after $TimeoutMinutes minutes. Open the VM in Hyper-V Manager, or run '.\devvm.ps1 status'. Last SSH error: $lastError"
}

# Prints how to connect, including the text to paste into your SSH config file.
function Show-ConnectionInfo([string]$Address) {
    Write-Host ''
    if ($Address) {
        Write-Host "IP address : $Address"
        Write-Host "Quick test : ssh -o HostKeyAlias=$Name $UserName@$Address"
    }
    else {
        Write-Host 'IP address : not reported yet'
    }
    $hostName = "$Name.mshome.net"
    if ($SwitchName -ne 'Default Switch') { $hostName = if ($Address) { $Address } else { '<VM IP address>' } }
    Write-Host ''
    Write-Host 'SSH config entry (add once to ~/.ssh/config; VS Code Remote-SSH uses it too):'
    Write-Host "    Host $Name"
    Write-Host "        HostName $hostName"
    Write-Host "        User $UserName"
    Write-Host "        IdentityFile $($SshPublicKeyPath -replace '\.pub$', '')"
    Write-Host "        HostKeyAlias $Name"
    Write-Host '        StrictHostKeyChecking accept-new'
    Write-Host ''
    Write-Host "Then connect with:  ssh $Name"
}

# Checks that a new VM can be built: the network switch, your SSH key and the Ubuntu image.
function Test-BuildPrerequisites {
    # Run before rebuild deletes anything, so a bad setting leaves the old VM in place.
    if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
        throw "Hyper-V switch '$SwitchName' not found. Available: $((Get-VMSwitch).Name -join ', ')"
    }
    $null = Get-SshPublicKey
    $null = Get-UbuntuBaseVhdx    # downloads and converts into the cache if needed
}

# Builds the VM from start to finish. This is the main part of the script.
#   1. Stop if the VM or its folder already exists, or the network switch is missing.
#   2. Read your SSH key and get the Ubuntu base disk.
#   3. Make this VM's own copy of that disk and enlarge it.
#   4. Create the seed disk with the first-boot instructions.
#   5. Create the VM, set its options and attach both disks.
#   6. Start it and wait for Ubuntu to finish setting itself up.
#   7. Take the 'fresh-build' checkpoint and show how to connect.
function Invoke-Up {
    # Step 1: check that nothing is in the way.
    if (Get-VM -Name $Name -ErrorAction SilentlyContinue) {
        throw "VM '$Name' already exists. Use '.\devvm.ps1 rebuild' or '.\devvm.ps1 down' first."
    }
    if (Test-Path $VmDir) {
        throw "Folder '$VmDir' already exists but there is no VM. Run '.\devvm.ps1 down' to clean it up."
    }
    if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
        throw "Hyper-V switch '$SwitchName' not found. Available: $((Get-VMSwitch).Name -join ', ')"
    }

    # Step 2: SSH key and Ubuntu base disk.
    $publicKey = Get-SshPublicKey
    $baseVhdx  = Get-UbuntuBaseVhdx

    # Step 3: this VM's own disk. The marker file lets 'down' know the folder is safe to delete.
    Write-Step "Creating the OS disk ($DiskGB GB)"
    New-Item -ItemType Directory -Force -Path $DiskDir | Out-Null
    [IO.File]::WriteAllText($MarkerFile, "Created by devvm.ps1 on $(Get-Date -Format s)`n", $Utf8NoBom)
    Convert-VHD -Path $baseVhdx -DestinationPath $OsDisk -VHDType Dynamic
    Resize-VHD -Path $OsDisk -SizeBytes ([int64]$DiskGB * 1GB)

    # Step 4: first-boot instructions.
    New-CloudInitSeedDisk -PublicKey $publicKey

    # Step 5: the VM itself. A backtick (`) at the end of a line continues the command on the next.
    Write-Step "Creating VM '$Name' ($CpuCount CPU, $MemoryGB GB RAM, switch '$SwitchName')"
    New-VM -Name $Name -Generation 2 -MemoryStartupBytes ([int64]$MemoryGB * 1GB) `
        -VHDPath $OsDisk -SwitchName $SwitchName -Path $VmRoot | Out-Null
    Set-VM -Name $Name -ProcessorCount $CpuCount -StaticMemory `
        -AutomaticCheckpointsEnabled $false -AutomaticStartAction Nothing -AutomaticStopAction ShutDown `
        -Notes "Ubuntu $UbuntuVersion dev VM. Managed by devvm.ps1 - rebuild instead of hand-editing."
    # Linux needs the "Microsoft UEFI Certificate Authority" Secure Boot template, not the Windows one.
    Set-VMFirmware -VMName $Name -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority'
    Add-VMHardDiskDrive -VMName $Name -Path $SeedDisk
    $bootDisk = Get-VMHardDiskDrive -VMName $Name | Where-Object { $_.Path -eq $OsDisk }
    Set-VMFirmware -VMName $Name -FirstBootDevice $bootDisk

    Remove-KnownHost

    # Step 6: first boot.
    Write-Step 'Starting the VM'
    Start-VM -Name $Name
    $address = Wait-ForCloudInit

    # Step 7: checkpoint and connection details. A failed checkpoint is only a warning; the VM still works.
    Write-Step "Taking checkpoint 'fresh-build'"
    try {
        Checkpoint-VM -Name $Name -SnapshotName 'fresh-build'
        Write-Host "Roll back later with:  Restore-VMCheckpoint -VMName $Name -Name fresh-build -Confirm:`$false"
    }
    catch {
        Write-Warning "Checkpoint not taken: $($_.Exception.Message)"
    }

    Write-Host ''
    Write-Host "VM '$Name' is ready." -ForegroundColor Green
    if (-not $address) { $address = Get-VmAddress }
    Show-ConnectionInfo $address
}

# Permanently deletes the VM and its folder. The safety checks come first: it refuses to
# touch a VM or folder that does not look like one this script made, then asks you to confirm.
# The downloaded Ubuntu image is kept, so the next build is faster.
function Invoke-Down {
    # Destructive action: match the name literally, then act only on the object found.
    $found = @(Get-VM | Where-Object { $_.Name -eq $Name })
    if ($found.Count -gt 1) {
        throw "More than one VM is named '$Name'. Remove the right one in Hyper-V Manager."
    }
    $vm = if ($found.Count -eq 1) { $found[0] } else { $null }

    if (-not $vm -and -not (Test-Path -LiteralPath $VmDir)) {
        Write-Host "No VM or folder named '$Name'. Nothing to remove."
        return
    }
    if ((Test-Path -LiteralPath $VmDir) -and -not (Test-Path -LiteralPath $MarkerFile)) {
        throw "Refusing to delete '$VmDir': it was not created by this script (no .devvm marker). Remove it by hand if you are sure."
    }
    if ($vm) {
        # A matching name is not enough: the VM must have a disk inside the marked folder.
        $prefix = $VmDir.TrimEnd('\') + '\'    # so devbox doesn't match devbox2
        $ownDisks = @(Get-VMHardDiskDrive -VM $vm | Where-Object {
            $_.Path -and $_.Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
        })
        if (-not (Test-Path -LiteralPath $MarkerFile) -or $ownDisks.Count -eq 0) {
            throw "Refusing to remove VM '$Name': it doesn't look like one this script created in '$VmDir'. Check -Name and -VmRoot, or remove it in Hyper-V Manager."
        }
    }

    Confirm-Destroy

    if ($vm) {
        Write-Step "Removing VM '$Name'"
        if ($vm.State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
        Remove-VM -VM $vm -Force
    }

    if (Test-Path -LiteralPath $VmDir) {
        Write-Step "Deleting $VmDir"
        for ($i = 1; $i -le 5; $i++) {
            try { Remove-Item -LiteralPath $VmDir -Recurse -Force; break }
            catch {
                if ($i -eq 5) { throw }
                Start-Sleep -Seconds 3   # Hyper-V can hold file locks for a moment after removal
            }
        }
    }

    Remove-KnownHost
    Write-Host "VM '$Name' removed. The cached Ubuntu image in '$CacheDir' was kept for fast rebuilds."
}

# Shows the VM's state, size, checkpoints and how to connect. Changes nothing.
function Invoke-Status {
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-Host "No VM named '$Name'. Create it with:  .\devvm.ps1 up"
        return
    }
    Write-Host "Name        : $($vm.Name)"
    Write-Host "State       : $($vm.State)"
    Write-Host "Uptime      : $($vm.Uptime)"
    Write-Host "CPUs / RAM  : $($vm.ProcessorCount) / $([math]::Round($vm.MemoryStartup / 1GB)) GB"
    Write-Host "Folder      : $VmDir"
    $checkpoints = @(Get-VMSnapshot -VMName $Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $cpText = 'none'
    if ($checkpoints.Count -gt 0) { $cpText = $checkpoints -join ', ' }
    Write-Host "Checkpoints : $cpText"
    if ($vm.State -eq 'Running') {
        Show-ConnectionInfo (Get-VmAddress)
    }
    else {
        Write-Host ''
        Write-Host "Start it with:  Start-VM -Name $Name"
    }
}

# ---------------------------------------------------------------------------
# START HERE: everything above only defines settings and functions.
# This runs the function for the action you typed (upper or lower case both work).
# ---------------------------------------------------------------------------
switch ($Action) {
    'Up'      { Invoke-Up }
    'Down'    { Invoke-Down }
    'Rebuild' { Test-BuildPrerequisites; Invoke-Down; Invoke-Up }
    'Status'  { Invoke-Status }
}
