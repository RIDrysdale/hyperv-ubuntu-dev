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

.EXAMPLE
    .\devvm.ps1 up

.EXAMPLE
    .\devvm.ps1 rebuild -Force

.EXAMPLE
    .\devvm.ps1 up -Name scratch -MemoryGB 8 -UbuntuVersion 26.04
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('Up', 'Down', 'Rebuild', 'Status')]
    [string]$Action = 'Status',

    # VM name. Also used as the Linux hostname and the SSH alias.
    [ValidatePattern('^[A-Za-z][A-Za-z0-9-]{0,14}$')]
    [string]$Name = 'devbox',

    [ValidateSet('24.04', '26.04')]
    [string]$UbuntuVersion = '24.04',

    [ValidateRange(1, 64)]
    [int]$CpuCount = 2,

    [ValidateRange(2, 256)]
    [int]$MemoryGB = 4,

    [ValidateRange(20, 2048)]
    [int]$DiskGB = 40,

    [string]$SwitchName = 'Default Switch',

    # Linux user name created inside the VM.
    [ValidatePattern('^[a-z_][a-z0-9_-]{0,31}$')]
    [string]$UserName = 'dev',

    [string]$SshPublicKeyPath = (Join-Path $HOME '.ssh\id_ed25519.pub'),

    # IANA time zone for the VM, e.g. America/New_York, Europe/London, Etc/UTC.
    [string]$TimeZone = 'America/New_York',

    # Where VM folders and the image cache live. Default: Hyper-V's own VM folder.
    [string]$VmRoot,

    # Path to qemu-img.exe if it is not in .\tools\ or on PATH.
    [string]$QemuImgPath,

    [ValidateRange(5, 120)]
    [int]$TimeoutMinutes = 20,

    # Skip the confirmation prompt for down/rebuild.
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is far faster without the progress bar
# Older Windows PowerShell builds may not offer TLS 1.2 by default.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$RepoRoot   = $PSScriptRoot
$Codenames  = @{ '24.04' = 'noble'; '26.04' = 'resolute' }
$Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)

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

function Write-Step([string]$Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Invoke-Native {
    # Runs an external program and captures output and exit code without
    # Windows PowerShell 5.1 turning stderr text into terminating errors.
    param([string]$FilePath, [string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    [pscustomobject]@{ ExitCode = $code; Output = ($output -join "`n") }
}

function Get-SshPublicKey {
    if (-not (Test-Path $SshPublicKeyPath)) {
        throw "SSH public key not found at '$SshPublicKeyPath'. Create one with:  ssh-keygen -t ed25519"
    }
    $key = (Get-Content -Path $SshPublicKeyPath | Where-Object { $_.Trim() } | Select-Object -First 1).Trim()
    if ($key -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-\S+|sk-\S+) [A-Za-z0-9+/=]+') {
        throw "'$SshPublicKeyPath' does not look like an SSH public key."
    }
    return $key
}

function Get-SshPrivateKeyPath {
    $private = $SshPublicKeyPath -replace '\.pub$', ''
    if ($private -ne $SshPublicKeyPath -and (Test-Path $private)) { return $private }
    return $null
}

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

function New-CloudInitSeedDisk {
    param([string]$PublicKey)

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

        $letter = $null
        for ($i = 0; $i -lt 15 -and -not $letter; $i++) {
            $candidate = "$((Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber).DriveLetter)"
            if ($candidate -match '^[A-Za-z]$') { $letter = $candidate } else { Start-Sleep -Seconds 1 }
        }
        if (-not $letter) { throw 'The seed disk did not get a drive letter.' }

        [IO.File]::WriteAllText("${letter}:\user-data", $userData, $Utf8NoBom)
        [IO.File]::WriteAllText("${letter}:\meta-data", $metaData, $Utf8NoBom)
    }
    finally {
        Dismount-VHD -Path $SeedDisk -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

function Wait-ForCloudInit {
    if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) {
        Write-Warning 'ssh.exe not found, so the script cannot tell when setup finishes. Give it about 10 minutes.'
        return
    }
    Write-Step "Waiting for first-boot setup to finish (up to $TimeoutMinutes minutes; it may reboot once)"

    # First connection to a brand-new VM: accept its host key and store it
    # under the alias "$Name", the same alias the SSH config in the README uses.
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

function Test-BuildPrerequisites {
    # Run before rebuild deletes anything, so a bad setting leaves the old VM in place.
    if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
        throw "Hyper-V switch '$SwitchName' not found. Available: $((Get-VMSwitch).Name -join ', ')"
    }
    $null = Get-SshPublicKey
    $null = Get-UbuntuBaseVhdx    # downloads and converts into the cache if needed
}

function Invoke-Up {
    if (Get-VM -Name $Name -ErrorAction SilentlyContinue) {
        throw "VM '$Name' already exists. Use '.\devvm.ps1 rebuild' or '.\devvm.ps1 down' first."
    }
    if (Test-Path $VmDir) {
        throw "Folder '$VmDir' already exists but there is no VM. Run '.\devvm.ps1 down' to clean it up."
    }
    if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
        throw "Hyper-V switch '$SwitchName' not found. Available: $((Get-VMSwitch).Name -join ', ')"
    }

    $publicKey = Get-SshPublicKey
    $baseVhdx  = Get-UbuntuBaseVhdx

    Write-Step "Creating the OS disk ($DiskGB GB)"
    New-Item -ItemType Directory -Force -Path $DiskDir | Out-Null
    [IO.File]::WriteAllText($MarkerFile, "Created by devvm.ps1 on $(Get-Date -Format s)`n", $Utf8NoBom)
    Convert-VHD -Path $baseVhdx -DestinationPath $OsDisk -VHDType Dynamic
    Resize-VHD -Path $OsDisk -SizeBytes ([int64]$DiskGB * 1GB)

    New-CloudInitSeedDisk -PublicKey $publicKey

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

    Write-Step 'Starting the VM'
    Start-VM -Name $Name
    $address = Wait-ForCloudInit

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

switch ($Action) {
    'Up'      { Invoke-Up }
    'Down'    { Invoke-Down }
    'Rebuild' { Test-BuildPrerequisites; Invoke-Down; Invoke-Up }
    'Status'  { Invoke-Status }
}
