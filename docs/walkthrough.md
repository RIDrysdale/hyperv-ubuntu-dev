# Build a Disposable Ubuntu Dev VM on Hyper-V: A Beginner's Walkthrough

Robert Drysdale | December 29, 2026

## Introduction
By the end of this guide, you will have an Ubuntu Linux server running inside your Windows PC. You can build it, throw it away and rebuild it with one command, and write code in it from VS Code on your desktop. Your Windows installation stays largely untouched.

This guide assumes you have never set up a virtual machine, used Linux or written a PowerShell command. Each section explains what to type, what to expect and what usually goes wrong. If something on your screen doesn't match, check the "Common issues" notes under that step before moving on.

### What you will end up with
- An Ubuntu Server virtual machine (VM) called `devbox`, running in Hyper-V.
- Python development tools, Git, the GitHub CLI, `uv`, `ruff`, Claude Code and OpenAI Codex, already installed inside the VM.
- VS Code on Windows connected to the Linux VM using SSH. Your project files, terminal and development tools all run inside Linux.
- A checkpoint named `fresh-build` that lets you return to the newly provisioned state, if checkpoint creation succeeds.
- A project folder (`hyperv-ubuntu-dev`) that describes how to reproduce the VM.

This is a **headless server**, not a Linux desktop. You do not need a graphical interface inside the VM.

### How long it takes
| Part | Typical time | Frequency |
|---|---|---|
| One-time Windows setup (Parts 1–5) | 30–60 minutes, including a restart | Once per PC |
| First VM build (Part 6) | 10–15 minutes | Once |
| Connect SSH and VS Code (Parts 7–8) | 15 minutes | Once |
| Later rebuilds | About 5 minutes | As needed |

These are estimates, not deadlines. The first download, Internet connection, package updates and available CPU/RAM all affect the build time.

### What you need
- Windows 10 or 11 Pro, Enterprise or Education, with Hyper-V available. Windows Home does not include the Hyper-V feature.
- A compatible 64-bit PC with hardware virtualization enabled. This project downloads an AMD64 (x86-64) Ubuntu image.
- Preferably 16 GB of host RAM; the VM receives 4 GB of fixed RAM by default. A host with 8 GB may work with a smaller VM.
- At least 20 GB free on the drive used for the VM and its image cache. The VHDX is dynamically allocated, but it can grow to 40 GB by default; checkpoints and cached images consume additional storage.
- Administrator permissions, Internet access for downloading and provisioning, the complete **hyperv-ubuntu-dev** project folder or ZIP, and an SSH client.
- A free GitHub account (for saving your code) and VS Code for the development steps.
- The AI assistants require their own authentication and eligible access.

### How to read this guide
Text in `this style` is something you type type exactly, the name of a command, file or folder. Indented command blocks can be copied into the indicated terminal. Replace example paths, usernames, IP addresses and other placeholders with your own values.

**Admin PowerShell** means Windows PowerShell (5.1 or later) or PowerShell 7 running as administrator. **PowerShell** without that qualification means your ordinary Windows account. **VM terminal** means a shell inside Ubuntu, reached by SSH or VS Code. Linux commands will not work directly in a Windows PowerShell window.

### How it works, in plain language
A short script reads a few text files and builds a fresh Linux computer inside Windows Hyper-V. Five ideas cover everything else, so it's worth a quick side quest.

![Workflow diagram showing how the devvm.ps1 PowerShell script combines an Ubuntu cloud image and project configuration files to provision a Hyper-V development VM, accessed through VS Code over SSH, with source code preserved in GitHub.](/assets/architecture.png)

The script combines Canonical's image with your settings to build the VM. After that you only reach the VM over SSH, and your code leaves it through GitHub. 

**The five ideas**
1. A virtual machine is a computer running in software on your real computer. It has its own disk, memory, network adapter and operating system.
2. Hyper-V is Microsoft's virtualization software. You enable it once on Windows.
3. A cloud image is a preinstalled Ubuntu disk published by Canonical. Instead of going through a graphical installer, the script checks its checksum, downloads it if needed and converts it from qcow2 to Hyper-V's VHDX format.
4. Cloud-init configures the new machine at first boot. The script supplies settings on a small disk labelled `CIDATA`, including your Linux user, public SSH key, packages and setup script.
5. SSH is how you securely connect from Windows to the Linux machine. Your private key stays on Windows; the VM trusts the corresponding public key.

**The disposable mindset**
The main principle is that the VM is replaceable, not that its contents are backed up automatically. Keep code in Git and push it to GitHub or another trusted remote. Keep changes to the VM's configuration in the project files. Back up anything else you need, including untracked files and configuration that cannot be recreated. Never put credentials or private keys in the repo. A Hyper-V checkpoint is convenient, but it is not a backup.

### What's in the project folder
| File | What it does |
|---|---|
| `devvm.ps1` | The PowerShell script that builds, removes, rebuilds and reports on the VM. |
| `cloud-init/user-data.yaml` | First-boot settings: user, SSH key, system packages, and commands. |
| `cloud-init/meta-data.yaml` | Instance ID and hostname template. |
| `scripts/setup.sh` | Installs user development tools: uv, ruff, Claude Code,and OpenAI Codex. Intended to be safe to re-run. |
| `README.md` | The short version of this guide. |
| `.gitignore`, `.gitattributes` | Keep disk images and generated files out of Git and manage line endings. |

## Part 1: Check that your PC is ready
You need four things: a Windows edition that includes Hyper-V, enough RAM, virtualization turned on in the PC's firmware, and free disk space. None of the checks change anything on your PC.

### Step 1.1: Check your Windows edition and RAM
1. Press Windows key + I to open Settings.
2. Go to System > About.
3. Under Device specifications, note Installed RAM.
4. Under Windows specifications, check Edition.

If the edition is Home, you will need a different virtualization approach or an appropriate Windows edition. If you have 8 GB of RAM, consider building with `-MemoryGB 2` or `-MemoryGB 3` and close other applications while working. On a work or school PC, obtain approval before enabling Hyper-V or changing security settings.

### Step 1.2: Check that virtualization is turned on
Press Ctrl + Shift + Esc to open Task Manager. Open Performance > CPU, then look for Virtualization: Enabled.

If it is disabled, save your work, open Settings > System > Recovery (or the corresponding Windows 10 recovery settings), choose Advanced startup > Restart now, then Troubleshoot > Advanced options > UEFI Firmware Settings > Restart. Find Intel Virtualization Technology (VT-x) or AMD SVM Mode (AMD-V), enable it, save and exit. If the firmware option is missing, check your manufacturer's instructions for entering firmware setup.

Change only the virtualization setting. Do not change boot order, Secure Boot or other unrelated firmware options.

### Step 1.3: Check disk space
Open File Explorer > This PC and check free space. The default VM root comes from Hyper-V, not necessarily your C: drive. You can deliberately use another local drive with `-VmRoot D:\HyperV`. Leave space for the downloaded image, converted base disk, working VHDX and checkpoints. A larger `-DiskGB` sets the virtual capacity; it does not reserve all of that host space at creation.

## Part 2: Turn on Hyper-V
Hyper-V ships with Windows but is switched off by default. Turning it on is a one-time change and needs one restart. It's also the only system-level change this guide makes to your PC.

### Step 2.1: Open PowerShell as administrator
Right-click Start, choose Terminal (Admin) on Windows 11 or Windows PowerShell (Admin) on Windows 10, and approve the elevation prompt. If Terminal opens Command Prompt instead, choose a PowerShell profile. Look for a prompt beginning with `PS`.

The prompt may start in `C:\Windows\system32`. That's normal; change into your project folder before running its script.

### Step 2.2: Enable the feature
In Admin PowerShell:

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All
```

Restart when asked. Alternatively, open Turn Windows features on or off, enable Hyper-V including the platform and management tools, and restart.

### Step 2.3: Verify Hyper-V
After restarting, open Admin PowerShell again:

```powershell
Get-VMHost
Get-VMSwitch
```

On Windows client editions, look for a switch named `Default Switch` with type Internal. It provides virtual networking and typically Internet access for guests through the host. You can also open Hyper-V Manager from Start.

**Common issues**
- If the feature name is unknown, check the Windows edition. If virtualization support is disabled, revisit Step 1.2.
- If `Get-VMSwitch` is unrecognized, ensure Hyper-V Management Tools are installed and Windows has restarted.
- If Default Switch is absent, restart and check again. Windows Server and customized environments may differ. You can select an existing suitable switch with `-SwitchName` (Part 6).
- Other virtualization software may need compatible versions or configuration. Do not disable security features simply to make another hypervisor work.

## Part 3: Create an SSH key
SSH uses a key pair: the public key is safe to copy to a server and ends in `.pub`; the private key is confidential and remains on your Windows account. The script uses the public key when provisioning the VM and the matching private key for its readiness check.

| File | What it is | Share it? |
| --- | --- | --- |
| `id_ed25519` | Private key: proves you are you. | **Never.** Don't email it, paste it anywhere or commit it to Git.|
| `id_ed25519.pub` | Public key: tells a server which private key to trust. | **Yes, it's safe to share.** Copy it to any server or service you want to log in to, such as your VM or GitHub.|

### Step 3.1: Check the SSH client
In ordinary PowerShell:

```powershell
ssh -V
```

If SSH is missing, install **OpenSSH Client** via Windows Settings > Optional features. Close and reopen PowerShell. For this guide, prefer Windows' OpenSSH client, particularly when using its authentication agent.

### Step 3.2: Check for an existing key

```powershell
Get-ChildItem  $HOME\.ssh
```

If both `id_ed25519` and `id_ed25519.pub` exist, you may reuse them. If the key has a passphrase, use the agent in Step 3.4, or create a separate key for the VM. If you have only the public key, locate the matching private key before proceeding.

### Step 3.3: Create a key

```powershell
ssh-keygen -t ed25519 -C "you@example.com"
```

Accept the default path (normally `C:\Users\<you>\.ssh\id_ed25519`) unless you already have a key there. Do not overwrite an existing key. Prefer protecting a key with a passphrase and loading it into ssh-agent, especially if it can access anything else.

The build script uses non-interactive SSH (`BatchMode=yes`). It cannot type a passphrase. A dedicated unencrypted key can simplify a local test VM, but protect the private file and restrict that key's use to disposable environments you control.

To make a separate key:

```powershell
ssh-keygen -t ed25519 -f  "$HOME\.ssh\devbox_ed25519" -C "devbox"
```

**NOTE:** If you create a separate key, you will need to specify it during VM creation, use a passphrase (and Step 3.4) or decide whether the dedicated local key needs one. In either case, pass its **public** key to the build:

```powershell
.\devvm.ps1 up -SshPublicKeyPath "$HOME\.ssh\devbox_ed25519.pub"
```

When connecting manually, `-i` or `IdentityFile` refers to the **private** file without `.pub`.

### Step 3.4: Use a passphrase with ssh-agent
With a passphrase, a copied key file is useless to whoever copied it. ssh-agent is a Windows service that holds your unlocked key, so you type the passphrase once and SSH, VS Code and the build script use the key without asking.

In Admin PowerShell, enable and start the Windows OpenSSH agent:

```powershell
Get-Service ssh-agent | Set-Service -StartupType Automatic
Start-Service ssh-agent
Get-Service ssh-agent
```

The last command should report Running. In ordinary PowerShell under your usual Windows account:

```powershell
ssh-add "$HOME\.ssh\id_ed25519"
ssh-add -l
```

Enter the passphrase once when asked. Use the dedicated key's path if you created a separate key. The agent lists loaded identities; check that your key is present. An existing key without a passphrase can be protected with `ssh-keygen -p -f "$HOME\.ssh\id_ed25519"`.

Before building, repeat `ssh-add -l` in the elevated window you will use for the build. Elevation under the same Windows account is normally fine; signing in as another administrator can change the home directory and agent identities. Both windows must use the intended key.

**Common issues**
- Agent service disabled: run the service commands in order as administrator.
- The agent has no identities: load the intended private key. Check which `ssh.exe` and `ssh-add.exe` PowerShell finds with `Get-Command ssh, ssh-add`.
- The build times out despite the agent: ensure the build account can use the private key, the correct public key was passed and SSH can authenticate non-interactively.
- Lost passphrase: create a new key and rebuild only after saving your work. Never share the private key or remove the passphrase from a key used elsewhere merely to make this build work.

## Part 4: Put the project files in a local folder

### Step 4.1: Show file extensions
In Windows 11 File Explorer, choose View > Show > File name extensions. In Windows 10, use the View tab. This avoids mistakes such as creating `config.txt` rather than `config`.

### Step 4.2: Unblock the downloaded project
If you obtained the project in a ZIP archive, right-click it, choose Properties and select Unblock on the General tab if present. Only unblock files from a source you trust. Click OK, then extract the archive.

### Step 4.3: Extract the project
Create a local folder such as `C:\dev`, and extract so the script sits at:

```text
C:\dev\hyperv-ubuntu-dev\
assets\
cloud-init\
docs\
scripts\
.gitattributes
.gitignore
devvm.ps1
README.md
```

Do not run the script from within a ZIP file. Avoid OneDrive-synced folders for the project and VM storage. If you already extracted the trusted project before unblocking its ZIP, use ordinary PowerShell:

```powershell
Get-ChildItem C:\dev\hyperv-ubuntu-dev -Recurse -File |
Unblock-File
```

Check that you did not accidentally create a nested project folder. The directory containing `devvm.ps1` must also contain `cloud-init` and `scripts`.

## Part 5: Get qemu-img, the disk converter
Ubuntu's cloud image uses qcow2, and Hyper-V needs VHDX. The script uses `qemu-img.exe` to convert the image once per cached image version. It then copies the base VHDX for each fresh VM.

You have two options. Use a trusted download source, keep the executable with any accompanying DLLs, and verify any checksum provided by the distributor.

### Option A: Portable Cloudbase build
From [cloudbase.it/qemu-img-windows](https://cloudbase.it/qemu-img-windows/), download the portable package and extract it into:

```text
C:\dev\hyperv-ubuntu-dev\tools\qemu-img\qemu-img.exe
```

This is an older converter. If conversion of the current Ubuntu cloud image fails, use Option B rather than repeatedly trying the same converter.

### Option B: QEMU for Windows
Download a suitable Windows QEMU package from [qemu.weilnetz.de/w64/](https://qemu.weilnetz.de/w64/). Install it, or extract its files into `tools\qemu\` with a suitable archive tool. If installed at the usual location, give its path explicitly during the build:

```powershell
.\devvm.ps1 up -QemuImgPath "C:\Program Files\qemu\qemu-img.exe"
```

The script looks for a usable explicit path first, then `tools\qemu-img\qemu-img.exe`, then `tools\qemu\qemu-img.exe`, and finally the `qemu-img` command on PATH. If an explicit path doesn't exist, it continues searching. An older portable converter in the first tools folder takes priority over the second folder or PATH: use the explicit path to select a specific converter.

### Step 5.1: Verify the converter
Run the appropriate command:

```powershell
& "C:\dev\hyperv-ubuntu-dev\tools\qemu-img\qemu-img.exe" --version
& "C:\Program Files\qemu\qemu-img.exe" --version
```

Run only the line for your selected location. Expect a version number. The ampersand tells PowerShell to execute the quoted path.

An unrecognized path often means an extra directory was created when extracting. Missing-DLL errors usually mean only the executable was copied. If security software blocks the download, verify the source and follow your normal security process; don't disable security protection to run it.

Keep a functioning converter available for future rebuilds: a newer Ubuntu image will need converting even if today's build uses the cache.

## Part 6: Build and customize the VM

### Step 6.1: Open Admin PowerShell in the project folder

```powershell
cd C:\dev\hyperv-ubuntu-dev
```

The script requires elevation and the Hyper-V PowerShell module. Before any disk changes, review the code and confirm you're working in the expected folder.

### Step 6.2: Allow the script in this window
If your execution policy blocks this trusted script, run:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

This is scoped to the current PowerShell process and disappears when it closes. It does not override a more restrictive Group Policy. Repeat it in a new window only if needed.

### Step 6.3: Start the build

```powershell
.\devvm.ps1 up
```

The default build creates `devbox`, running Ubuntu 24.04 with two virtual processors, 4 GB fixed RAM and a 40 GB dynamically expanding disk. It attaches to Default Switch and sets the Linux username to `dev`.

If you created a separate SSH key or installed QEMU outside the project, put the options together on the same command:

```powershell
.\devvm.ps1 up `
-SshPublicKeyPath "$HOME\.ssh\devbox_ed25519.pub" `
-QemuImgPath "C:\Program Files\qemu\qemu-img.exe"
```

The single line version:

```powershell
.\devvm.ps1 up -SshPublicKeyPath "$HOME\.ssh\devbox_ed25519.pub" -QemuImgPath "C:\Program Files\qemu\qemu-img.exe"
```

The backtick at the end of a PowerShell line continues the command. There must be no spaces after it. You can use a single line instead.

### Step 6.4: What happens during a build
| Stage | What to expect | First build | Later builds |
|---|---|---|---|
| Checking for the latest Ubuntu cloud image | Downloads Canonical's SHA-256 list. If a check fails, an existing cached image and checksum can be used. | Seconds | Seconds |
| Downloading the image | The first download or an image update may take several minutes; the progress bar is intentionally hidden. The downloaded file's hash is verified. | 2 to 10 minutes | Skipped unless a newer image is out |
| Converting to VHDX | Runs the converter if the current cached base VHDX doesn't already exist. | 1 to 2 minutes | Skipped |
| Creating OS disk and seed disk | Creates a VM-specific VHDX, resizes it, and writes cloud-init settings to a small FAT disk labelled CIDATA. | Under a minute | Under a minute |
| Creating and starting the VM | Creates a Generation 2 VM, fixed memory, configured processor count and the Linux-compatible Secure Boot template. | Seconds | Seconds |
| Waiting for first-boot setup | Discovers an IPv4 address or, on Default Switch, tries the hostname; then checks cloud-init over SSH. | 4 to 10 minutes | 4 to 10 minutes |
| Taking checkpoint fresh-build | Attempts to save a clean checkpoint. A checkpoint warning does not necessarily mean the VM build failed. | Seconds | Seconds |

While the VM boots, the script may report that it is waiting for an IP or waiting for SSH. A slow download or provisioning run doesn't necessarily mean the script has hung.

A temporary drive or Windows format prompt can appear when the CIDATA seed disk is mounted. Cancel or ignore the prompt. **Never format the disk yourself.**

During the wait, you'll see one of these lines at a time. They're normal:

- `waiting for the VM to get an IP address...`: the VM is booting.
- `VM is at 172.x.x.x; waiting for SSH (normal during boot and the,reboot)...`: the VM is on the network but still setting up.

A healthy completion reports `Setup finished.`, then that the VM is ready, along with its IP address and a suggested SSH configuration. If you see `Setup finished with warnings`, inspect cloud-init status and validate installed tools before relying on the checkpoint. If no SSH client was available, the script cannot verify provisioning; confirm manually rather than assuming readiness.

### Step 6.5: Inspect the VM (optional)

Open Hyper-V Manager, select your PC and locate the VM. It should be Running. If checkpoint creation succeeded, the Checkpoints pane shows `fresh-build`. You can also run:

```powershell
.\devvm.ps1 status
Get-VM -Name devbox
```

The console may look blank or stop at boot messages; cloud images often use a serial console. This VM is meant to be administered using SSH. A blank console, by itself, doesn't prove the guest failed.

### Step 6.6: Understand the four actions
| Action | Meaning |
|---|---|
| `up` | Creates a new VM. Refuses to overwrite an existing VM or VM folder. |
| `status` | Reports name, state, uptime, CPU/RAM, expected folder, checkpoints and connection information when running. It does not start or repair the VM. |
| `down` | Permanently removes the named VM and its managed directory after confirmation. Keeps the image cache. It is not a normal shutdown. |
| `rebuild` | Runs down followed by up, using the options passed on this invocation. Deletes the current VM before creating its replacement. |

The action is case-insensitive and positional. With no action the script defaults to `Status`.

```powershell
.\devvm.ps1 up
.\devvm.ps1 status
.\devvm.ps1 down
.\devvm.ps1 rebuild -Force
```

**Destructive actions:** before running down or rebuild, push all code and copy other important files somewhere outside the VM. The confirmation prompt asks you to type the VM's name. `-Force` skips that prompt; it does not preserve data, override all errors, or bypass the folder-marker safeguard. It is appropriate only when you're certain the target is yours and disposable.

### Step 6.7: Complete command-line reference

Use `.\devvm.ps1 up` or `.\devvm.ps1 rebuild`, followed by whichever parameters you want to change. The following values and validation rules come from the supplied script.

| Parameter | Default | Accepted values and purpose |
|---|---|---|
| `-Action` | Status | Up, Down, Rebuild, Status. May be given without the flag as the first argument. |
| `-Name` | devbox | 1–15 characters; starts with a letter, then letters, digits or hyphens. Used for the VM, SSH alias, directory and lowercased Linux hostname. |
| `-UbuntuVersion` | 24.04 | 24.04 (noble) or 26.04 (resolute). Selects the Canonical AMD64 cloud image. |
| `-CpuCount` | 2 | Integer 1–64. Number of virtual processors. Choose a sensible amount for the host. |
| `-MemoryGB` | 4 | Integer 2–256. Fixed VM RAM in GiB (the PowerShell 1GB multiplier). |
| `-DiskGB` | 40 | Integer 20–2048. Virtual capacity in GiB. The VHDX grows as data is written. |
| `-SwitchName` | Default Switch | Name of an existing Hyper-V virtual switch. Quote names containing spaces. |
| `-UserName` | dev | 1–32 characters; use a lowercase letter or underscore first, then lowercase letters, digits, underscores or hyphens. Creates the Linux login account. |
| `-SshPublicKeyPath` | `$HOME\.ssh\id_ed25519.pub` | Path to the public key installed inside the VM. For unattended login, have the matching private file beside it (same name without .pub) or an available SSH agent identity. |
| `-TimeZone` | America/New_York | IANA timezone for the guest, e.g. Europe/London or Etc/UTC. Use a valid timezone name. |
| `-VmRoot` | Hyper-V host's VirtualMachinePath | Local root for VM folders and the shared image cache. Repeat consistently for the same VM on later commands. |
| `-QemuImgPath` | Auto-discovery | Path to qemu-img.exe. Useful when several versions are installed or one isn't on PATH. |
| `-TimeoutMinutes` | 20 | Integer 5–120. Readiness polling time, beginning after VM startup; not the entire build or a hard cutoff for one blocking SSH command. |
| `-Force` | Off | Switch, no value required. Skips down/rebuild confirmation; does not change up or status. |

The valid ranges are script-level validation, not a guarantee that your hardware, disks, image availability or guest configuration can support every value. The default release is explicit: selecting 26.04 is optional, not automatic.

To inspect PowerShell syntax and the available examples for your local script:

```powershell
Get-Help .\devvm.ps1 -Full

Get-Help .\devvm.ps1 -Examples
```

### Step 6.8: Customized builds, with examples
These are alternative builds, not steps to run in sequence. Each name must be unused when you run up.

**A smaller VM for a constrained host:**

```powershell
.\devvm.ps1 up -MemoryGB 2 -CpuCount 2
```

**A second VM running a different Ubuntu release:**

```powershell
.\devvm.ps1 up -Name scratch -MemoryGB 8 -UbuntuVersion 26.04
```

The VM, hostname and SSH alias are now `scratch`, not `devbox`. To inspect it or build its SSH entry:

```powershell
.\devvm.ps1 status -Name scratch
```

**A larger dev VM with the disks and cache on another drive:**

```powershell
.\devvm.ps1 up -Name devbox -CpuCount 4 -MemoryGB 8 -DiskGB 80 -VmRoot "D:\HyperV" -TimeoutMinutes 40
```

Check that the drive exists, is local and has enough free space. Keep VM names unique across Hyper-V, even when using different root folders.

**A different Linux user, timezone and dedicated key:**

```powershell
.\devvm.ps1 up -Name lab -UserName rob `
-TimeZone Europe/London `
-SshPublicKeyPath "$HOME\.ssh\devbox_ed25519.pub"
```

**Choose a specific Hyper-V switch:**

```powershell
Get-VMSwitch | Select-Object Name, SwitchType
.\devvm.ps1 up -Name lab -SwitchName "My Lab Switch"
```

Replace My Lab Switch with a real switch that provides connectivity between Windows and the guest, DHCP or another appropriate IP configuration, and Internet access for provisioning. The script does not create a switch, configure a DHCP server or set a static IP. On an isolated or network-restricted switch, provisioning may fail. On an external switch, consider the effect of making your VM directly reachable on the network.

### Step 6.9: Keep the recipe consistent

The script **does not store the custom command-line parameters for future invocations**. If you rebuild with no flags, it uses the defaults again. For a named VM, use the same `-Name`; for one stored outside the default root, use the same `-VmRoot`. Repeat your switch, username and public key when obtaining connection information, because status prints settings from the current invocation rather than recovering them from cloud-init.

For example, if you built the larger devbox above:

```powershell
.\devvm.ps1 status -Name devbox -VmRoot "D:\HyperV"
.\devvm.ps1 rebuild -Name devbox -CpuCount 4 -MemoryGB 8 -DiskGB 80 -VmRoot "D:\HyperV" -TimeoutMinutes 40
.\devvm.ps1 down -Name devbox -VmRoot "D:\HyperV"
```

These are alternatives for different points in the VM's life, not commands to run in sequence. Rebuild destroys and recreates it; down deletes it. Using the wrong root risks leaving the old disk directory behind or targeting the wrong folder. Never assume `status`'s Folder field is a discovered storage path.

A simple PowerShell hashtable makes repeatable builds easier. Save non-secret settings in a local wrapper or your own notes; do not store a private key or credentials in it:

```powershell
$vm = @{
Name = 'scratch'
UbuntuVersion = '26.04'
CpuCount = 4
MemoryGB = 8
DiskGB = 80
VmRoot = 'D:\HyperV'
TimeoutMinutes = 40
}

.\devvm.ps1 up @vm
# Later, recreate the same configuration:
# .\devvm.ps1 rebuild @vm
# Inspect or remove that VM using the same parameters:
# .\devvm.ps1 status @vm
# .\devvm.ps1 down @vm
```

This PowerShell feature is called splatting: the keys in the hashtable become named parameters. Each example is independent; use one action as needed. Keep separate parameter sets for different VMs.

### Common build issues
- Missing administrator rights, execution policy or Hyper-V module: repeat Parts 2 and 6.1–6.2.
- Unknown switch: run `Get-VMSwitch` and use an exact existing name.
- Key not found: use an existing .pub file and check the account's home directory.
- Converter not found or failed: verify the path and version (Part 5).
- Existing VM: check what it is before deleting anything. Use a new unique name for a separate VM, or rebuild only your known disposable VM.
- Leftover managed folder: a failed or interrupted build can leave a directory behind. Verify the root and name, check for its .devvm marker, then use down to clean it up if you no longer need the contents.
- Timeout: a VM may already be running. Inspect it using the troubleshooting procedure before deleting or rebuilding it.

## Part 7: Connect with SSH
First prove the VM works using the reported address, then create a persistent short alias for SSH and VS Code.

### Step 7.1: First login using the IP
In ordinary PowerShell, copy the Quick test line printed by the build or status command. This address is just an example:

```powershell
ssh -o HostKeyAlias=devbox dev@172.25.144.10
```

If you used a dedicated key, explicitly select its matching private file:

```powershell
ssh -i "$HOME\.ssh\devbox_ed25519" -o HostKeyAlias=devbox dev@172.25.144.10
```

Replace the alias, Linux user and IP with your own. The build-side SSH readiness check stores a trusted-on-first-use host key using the VM's name as the alias. If prompted to trust an unfamiliar key, confirm you are connecting to the intended newly created VM first.

You should reach a prompt such as `dev@devbox:~$`. Commands now run inside Linux:

```bash
hostnamectl
cloud-init  status  --long
ls  ~
exit
```

Expect the correct hostname and a completed setup. Look for the `projects` directory. A warning or error requires investigation (Troubleshooting).

### Step 7.2: Create the SSH config
Run in ordinary Windows PowerShell:

```powershell
notepad "$HOME\.ssh\config"
```

The file must be named exactly `config`, not `config.txt`. Add this block, or copy the one printed by the script:

```sshconfig
Host devbox
    HostName devbox.mshome.net
    User dev
    IdentityFile ~/.ssh/id_ed25519
    HostKeyAlias devbox
    StrictHostKeyChecking accept-new
```

Save it as plain text. 

If the file does not exist and you prefer PowerShell, create it `config` with a script. This example deliberately refuses to overwrite a file already present:

```powershell
$path = Join-Path  $HOME  '.ssh\config'
if (-not (Test-Path  $path)) {
$cfg = @"
Host devbox
    HostName devbox.mshome.net
    User dev
    IdentityFile ~/.ssh/id_ed25519
    HostKeyAlias devbox
    StrictHostKeyChecking accept-new
"@

[IO.File]::WriteAllText(
    $path,  $cfg  + [Environment]::NewLine,
    (New-Object System.Text.UTF8Encoding($false))
    )
    } else {
        Write-Host  "Config already exists; edit its Host block instead."
        }
```

What each line means:

| Setting | Meaning |
|---|---|
| Host | Short alias you type in SSH and select in VS Code. |
| HostName | DNS name or current IP of the guest. Default Switch may register a name ending in .mshome.net, but resolution is not guaranteed. |
| User | Linux account from UserName; not necessarily your Windows username. |
| IdentityFile | Private SSH key on Windows, not the public .pub file. |
| HostKeyAlias | Stable name under which Windows remembers the VM's host identity. |
| StrictHostKeyChecking accept-new | Accepts a previously unknown host key automatically but rejects an unexpected change. |

For `scratch`, the block might start with `Host scratch`, use `scratch.mshome.net` and `HostKeyAlias scratch`. If you used a custom switch or the DNS name does not resolve, put the current IP in HostName. It may change after reboot. If you used a separate public key or Linux user, update IdentityFile and User accordingly. Quote a private-key path containing spaces in the SSH config.

### Step 7.3: Test the alias

```powershell
Get-ChildItem  "$HOME\.ssh"
ssh -G devbox | Select-String  '^(hostname|user|identityfile|hostkeyalias) '
ssh devbox
```

The first command confirms the filename; the second shows effective settings without connecting. Check the hostname, user, key and alias before trying the actual login.

**Common issues**
- Could not resolve hostname devbox: SSH is not using the expected Host entry. Check the config filename, spelling and effective settings.
- Could not resolve hostname devbox.mshome.net: query DNS and obtain the guest's current IP (Troubleshooting). Substitute that address in HostName.
- Permission denied (publickey): check the Linux username, the matching private key, and agent identities. Try the direct IP with `-v`.
- Bad configuration option on the first line: confirm the file is plain-text UTF-8 without a BOM, and that you pasted settings rather than Markdown fences.
- Bad permissions or unprotected private key: run `whoami` and `icacls "$HOME\.ssh\config"` or the private key path. Make sure only the intended Windows user and permitted administrative/system principals can modify the file. If necessary, adjust permissions on that file only, using the actual account and verified file path. See the ACL example below.
- REMOTE HOST IDENTIFICATION HAS CHANGED: first verify this is the VM you knowingly rebuilt or restored. The script clears the alias in the build account's known_hosts. If you used another account or connection alias, remove only the confirmed obsolete entry with `ssh-keygen -R devbox`, substituting its real alias. Do not disable host-key checking.
- Connection refused or timed out: check the VM state, IP, network and port 22. A VPN may affect the host-to-guest network; follow the applicable network/security policy when troubleshooting.

### Fixing an SSH configuration file's Windows permissions
If OpenSSH specifically rejects your own config file's permissions, identify the actual account and file in a normal PowerShell window:

```powershell
whoami
$f = Join-Path  $HOME  '.ssh\config'
icacls $f
```

If you are using a different administrator account, do not apply that account's username or home directory automatically. Run the following only after checking the file path, and replace the example account and path with the intended ordinary user's values. In Admin PowerShell:

```powershell
$me = "PCNAME\you"
$f = "C:\Users\you\.ssh\config"
icacls $f /grant:r "${me}:F"  "NT AUTHORITY\SYSTEM:F"  "BUILTIN\Administrators:F"
icacls $f /inheritance:r
icacls $f /setowner $me
icacls $f
```

Inspect the result. If a specific unexpected account still has explicit write access, remove only that verified unwanted grant (for example, `icacls $f /remove:g "PCNAME\unexpected"` with the actual account). Do not recursively modify your .ssh folder or home directory. If the private key itself triggers an unprotected-key error, inspect and secure that exact file instead; never copy the public-key permissions to an unrelated file. Test SSH again as your normal Windows user.

## Part 8: Connect VS Code to the VM

### Step 8.1: Install VS Code
If needed, download the Windows installer from [code.visualstudio.com](https://code.visualstudio.com/). Install it using the usual options.

### Step 8.2: Install Remote - SSH
Open VS Code, press Ctrl + Shift + X, search for Remote - SSH, select the extension published by Microsoft and install it.

### Step 8.3: Connect
1. Press F1 or Ctrl + Shift + P to open the Command Palette.
2. Choose Remote-SSH: Connect to Host, then the alias created in Part 7.
3. If asked for a platform, choose Linux. VS Code installs its server on the VM on the first connection.
4. Look for SSH: devbox (or your custom alias) in the lower-left status bar.

### Step 8.4: Open your project folder
Use File > Open Folder and choose `/home/dev/projects/` (substitute the configured user), or a project inside that directory. Trust only workspaces you recognize and control.

### Step 8.5: Open a terminal
Choose Terminal > New Terminal. The shell prompt is now the Linux prompt. Verify it with `pwd` and `hostname`. You are editing and running files in the guest, not directly on Windows.

### Step 8.6: Install extensions on the guest
In the remote Extensions view, install Python (Microsoft) and Ruff (Astral) in the SSH environment, not just on the Windows host.

To reinstall those extensions automatically on a rebuilt VM, consider adding this key to your existing **Windows user settings JSON**, preserving its other settings and JSON commas:

```json
{
    "remote.SSH.defaultExtensions": [
        "ms-python.python",
        "charliermarsh.ruff"
    ]
}
```

**Common issues**
- VS Code cannot connect: first get direct Windows SSH working; Remote - SSH uses that connection.
- VS Code keeps asking for a password: check User, IdentityFile and agent status. This guest is designed for key-based login.
- Server download stalls: check network access inside the guest with `curl -I https://update.code.visualstudio.com` and check the Remote - SSH output log. If the SSH command works but VS Code doesn't, troubleshoot the extension separately.
- No interpreter or unresolved imports: open a Python project and select its `.venv/bin/python` interpreter after creating the environment (Part 9).

## Part 9: First steps inside the VM
The VM is built, SSH works and VS Code is connected. Now it's time to put the environment to use.

In this part, you'll sign in to GitHub so your work can survive a rebuild, create and run your first Python project, and learn how to use uv and Ruff. You'll also have the option of trying Claude Code and OpenAI Codex, two AI coding assistants that run in the terminal.

Run everything in this part in the **VM terminal**, either through VS Code (Step 8.5) or an SSH session. Unless otherwise indicated, the commands run as your normal Linux user, not as root.

### Before you begin: Verify the installed tools
The build is designed to install the tools below, but it's worth checking that provisioning finished successfully before relying on them.

```bash
cloud-init  status  --long
python3  --version
git  --version
gh  --version
uv  --version
ruff  --version
```

Cloud-init should have finished without unresolved errors, and each of the other commands should report a version. If you want to use either of the optional coding assistants, check those too:

```bash
claude  --version
codex  --version
```

If a tool is missing, check the common issues at the end of this part and the provisioning troubleshooting section later in the guide. You do not need either AI assistant to complete the Python and GitHub exercises.

The PowerShell script supplies configuration files and the setup script to cloud-init. Exactly which packages and tools are installed depends on the versions of those files in your project.

### Step 9.1: Sign in to GitHub

Git and GitHub serve different purposes. Git records changes to your files in a local repository. GitHub hosts a copy of that repository outside the VM. Together they let you preserve your work and retrieve it after a rebuild.

The GitHub CLI (`gh`) provides a convenient way to authenticate from a headless machine. You can sign in through the browser on Windows rather than putting credentials in your project files.

```bash
gh  auth  login
```

Use the arrow keys and Enter to answer the prompts. The wording may vary between versions, but for this walkthrough choose:

1. Where do you use GitHub? **GitHub.com**
2. Preferred protocol for Git operations? **HTTPS**
3. Authenticate Git with your GitHub credentials? **Yes**, if asked.
4. How would you like to authenticate? **Login with a web browser**

The CLI may display a one-time code and offer to open a browser. Since the VM has no graphical browser, open the displayed sign-in URL (typically [github.com/login/device](https://github.com/login/device)) in your browser on Windows. Sign in to GitHub, enter the code and approve the request. Return to the VM terminal to confirm that authentication succeeded.

Treat one-time codes, access tokens and other authentication details as credentials. Do not include them in screenshots, logs you share or project files.

Verify authentication and configure Git to use the GitHub CLI's credentials:

```bash
gh  auth  status
gh  auth  setup-git
```

Next, tell Git your name and email address. These identify you as the author of your commits and are separate from your GitHub login.

```bash
git  config  --global  user.name  "Your Name"
git  config  --global  user.email  "you@example.com"
```

**Privacy tip:** Your configured email address is stored in your commits. If you prefer not to expose your personal address, use the GitHub-provided noreply address listed under Settings > Emails in your GitHub account.

You'll need to repeat authentication and Git configuration after a clean rebuild, or after restoring a checkpoint that predates your sign-in. Your GitHub repositories themselves are not affected.

### Step 9.2: Create your first Python project

`uv` manages Python versions, project dependencies and virtual environments (isolated environments that keep each project's packages separate). Ruff checks Python code for common mistakes and formats it consistently. Together they reduce the amount of environment management needed to start writing code.

Create a small project called `hello`. If you already have a project by that name, choose a different folder and use that name for the rest of this exercise rather than overwriting existing work.

Run these commands one at a time:

```bash
mkdir  -p  ~/projects
cd  ~/projects
uv  init  --no-package  hello
cd  hello
uv  add  requests
```

Here's what just happened:

-  `uv init --no-package hello` creates a simple application project intended for scripts rather than an installable Python package. You should have a project folder containing `pyproject.toml` (the project's configuration and dependency list) and, in a typical new project, a `main.py` file and Git repository.
-  `uv add requests` adds the Requests HTTP library to the project's dependencies. uv resolves the dependencies, writes or updates `uv.lock` and creates a virtual environment in `.venv/` as needed.
- The virtual environment belongs to this project. Installing Requests here does not require modifying Ubuntu's system Python or installing the library globally.

In the remote VS Code window, open the `~/projects/hello` folder (for the default user, that's `/home/dev/projects/hello`). Open `main.py`, or create it if it does not exist, and replace its contents with:

```python
import requests


def  main():
    response = requests.get("https://api.github.com/zen", timeout=10)
    response.raise_for_status()
    print(response.text)


if  __name__ == "__main__":
    main()
```

This small program makes an HTTP request to GitHub's Zen endpoint and prints the short saying it returns. The timeout prevents it from waiting indefinitely, and `raise_for_status()` reports an unsuccessful HTTP response instead of treating it as a successful one.

Save the file. If opening the folder created a new VS Code terminal, check that it is inside the `hello` directory before running the following commands:

```bash
uv  run  main.py
ruff  check  .
ruff  format  .
```

-  `uv run main.py` runs the script using the project's Python environment and its dependencies. You should see a short saying returned by GitHub.
-  `ruff check .` checks the project's Python files for common mistakes. If no issues are found, it reports that the checks passed.
-  `ruff format .` reformats the Python files to use a consistent style. It may report that the file is already formatted.

If the HTTP request fails, check the error message. A DNS, connectivity, timeout or HTTP error is not necessarily a problem with Python or uv.

You now have a working Python project. You can create more projects under `~/projects`, and uv will manage a separate environment for each one.

### Step 9.3: Save the project to GitHub

Remember the purpose of a disposable VM: the machine can be destroyed and recreated, but your work should not be tied to its virtual disk. A local Git commit records your work inside the VM. Pushing that commit to GitHub preserves a copy outside it.

Make sure you are in the project directory:

```bash
cd  ~/projects/hello
git  status
```

If Git reports that this is not a Git repository, initialize one with `git init`. If you are already inside a repository, confirm you are working in the intended project rather than an unrelated parent repository:

```bash
git  rev-parse  --show-toplevel
```

The path should be your `hello` project folder.

Before making your first commit, check the project's `.gitignore` file. It should exclude `.venv/`, Python cache files such as `__pycache__/` and any local secret-bearing files you create, such as `.env`. Add missing exclusions as appropriate. Never commit credentials, even to a private repository.

Stage your files, review what will be committed and create the commit:

```bash
git  add  .
git  status
git  diff  --staged
git  commit  -m  "First commit"
```
If you staged a new file unintentionally before your first commit, use `git rm --cached -- <file>`, replacing `<file>` with the actual filename. This removes the file from Git's staging area, not your working folder. For later commits, use `git restore --staged <file>` to unstage a change. Review the result with `git status`.

Now create a private repository on GitHub and push your commit:

```bash
gh  repo  create  hello  --private  --source=.  --push
```

The command creates the repository, connects the local Git repository to it and uploads the commit. Open GitHub in your Windows browser and verify that the repository and files are visible. If a repository with the same name already exists, choose another name or deliberately connect to the existing repository instead.

Your everyday routine will look something like this:

```bash
git  status
git  diff
git  add  .
git  diff  --staged
git  commit  -m  "Describe what changed"
git  push
```

Use `git status` to identify changed or untracked files, `git diff` to review unstaged changes to tracked files, and `git diff --staged` to review staged changes before you commit. When you only want to commit particular files, name those files with `git add` rather than staging everything.

A commit only on the VM is still at risk when the VM is rebuilt. Push the commits you want to keep and back up other important files separately. Untracked or ignored files are not automatically included in a GitHub repository.

### Step 9.4: Start Claude Code (optional)
Claude Code is an AI coding assistant that works through the terminal. It can help you explore unfamiliar code, understand errors, write tests and make changes to projects. You'll need an eligible Claude account or another supported authentication method.

If Claude Code was installed during provisioning, start it from inside your project:

```bash
cd  ~/projects/hello
claude
```

Follow the initial authentication prompts. If the CLI displays a link rather than opening a browser, open the full link in your Windows browser and complete the sign-in. Return to the VM terminal and provide any verification code the CLI specifically requests.

Once you're signed in, try asking a question about the Python program you just created:

> Explain what main.py does, line by line. Do not make any changes to the file.

The assistant's explanations are a useful starting point for learning, but verify them against the code and your own tests.

### Step 9.5: Start OpenAI Codex (optional)

OpenAI Codex is another terminal-based AI coding assistant. You can use Claude Code, Codex, both or neither. Each has its own authentication and configuration, and installing one does not require that you use the other.

If Codex was installed during provisioning, sign in using an eligible account and start it inside your project:

```bash
codex  login  --device-auth
cd  ~/projects/hello
codex
```

Device authentication is particularly useful for a headless VM. Follow the CLI's instructions, open the displayed URL in your Windows browser, sign in and enter the one-time code if requested. Wait for the CLI to confirm that authentication succeeded.

If device authentication is unavailable in your environment, run `codex login --help` and review the supported sign-in methods for your account. Keep credentials out of project files and repositories.

You can try the same prompt used with Claude Code, or ask it to suggest an improvement to your program and explain why the change would be useful before making it.

If you do not want Codex included in future builds, inspect `scripts/setup.sh` on Windows. If your copy contains the following setting:

```bash
INSTALL_CODEX="${INSTALL_CODEX:-1}"
```

Changing the default to the following disables installation on future builds, unless another setting overrides it:

```bash
INSTALL_CODEX="${INSTALL_CODEX:-0}"
```

Confirm that your version of the setup script implements this option before changing it. Changing the build recipe does not uninstall Codex from an existing VM. The same principle applies to other optional tools: make your preferred configuration part of the recipe rather than repeating manual changes after each rebuild.

### Working with AI coding assistants

A few habits make these assistants more useful, whether you're learning Python or working on an established project:

-  **Start inside the project folder.** This gives the assistant the relevant working context. It is not, by itself, a restriction on what files the tool can access.
-  **Establish a known-good state.** Commit your work before asking for substantial changes. If you need to preserve that state outside the VM, push it as well.
-  **Review changes and approvals.** Use `git status`, `git diff` and `git diff --staged` as appropriate. Inspect commands before approving them and keep sandboxing and approval controls enabled.
-  **Test before committing.** Run your Python code, lint it and add tests as your projects grow. A convincing explanation is not a substitute for a working program.
-  **Ask for explanations.** When learning, ask why a change is needed, what an error means or how two approaches differ. Try making small changes yourself.
-  **Separate work when switching assistants.** Commit or otherwise deliberately preserve the first assistant's changes before asking the other to modify the same files. Avoid having both edit the same project simultaneously.
-  **Protect sensitive information.** Do not expose private keys, credentials, sensitive files or information you are not authorized to share with a service.

The VM helps separate your development work from your Windows installation, but it is not an absolute security boundary. An assistant may act on files, credentials, network services and other resources available to it in the guest, and a sandbox is not a substitute for reviewing its actions. Checkpoints can help recover the guest's state, but they cannot undo a remote GitHub change or the disclosure of sensitive data.

### uv and ruff in five minutes

The commands in Step 9.2 are enough to get started, but understanding what the tools do will make it easier to follow tutorials and manage larger projects later.

**uv** handles Python versions, project dependencies, lockfiles and virtual environments. **ruff** is a linter and formatter: linting identifies potential mistakes and other code-quality issues without executing the program, while formatting makes its layout consistent. Both are developed by Astral.

**What they replace**
You may encounter some of these traditional Python tools in tutorials. They remain useful in other workflows; this environment simply consolidates several of their common tasks into uv and Ruff.

| Task | Traditional tools or approaches | In this environment |
|---|---|---|
| Install and manage Python versions | pyenv | `uv python install` |
| Isolate each project's dependencies | venv, virtualenv | uv-managed virtual environment |
| Add project dependencies | pip | `uv add` |
| Lock dependency versions | pip-tools, Poetry lockfiles, pinned requirements | `uv.lock` |
| Install standalone command-line tools | pipx | `uv tool install` |
| Find likely mistakes and lint code | Flake8, Pylint | `ruff check` |
| Format Python code | Black | `ruff format` |
| Sort imports | isort | Ruff's import-sorting lint rules, when enabled |

**Why not plain pip?**
On Ubuntu, a global installation using the system Python's pip may fail with an `externally-managed-environment` error. This is an intentional protection against breaking Python packages the operating system manages.

Rather than overriding that protection, let uv create and manage an isolated environment for each project. Each project can have its own dependencies and, where needed, a different Python version. There is no need to install your project libraries with `sudo pip`.

**uv: The commands you'll use**

| Command | What it does |
|---|---|
| `uv init --no-package myproject` | Creates a simple application project for scripts. |
| `uv add requests` | Adds a package to the project and updates its dependency records. |
| `uv add --dev pytest` | Adds a development dependency, such as a test tool. |
| `uv remove requests` | Removes the package from the project dependencies. |
| `uv run main.py` | Runs the script using the project's Python environment. |
| `uv run pytest` | Runs a tool available in the project environment. |
| `uv sync` | Synchronizes the environment with the project's dependencies and lockfile. |
| `uv sync --locked` | Synchronizes without allowing an outdated lockfile to be updated. |
| `uv lock --upgrade`, then `uv sync` | Updates dependencies to newer versions allowed by the project's requirements. |
| `uv python install 3.13` | Installs a Python version for use with uv. |
| `uv python list` | Lists Python versions uv knows about. |
| `uv tool install httpie` | Installs a standalone CLI tool in an isolated environment outside the project. |
| `uv add -r requirements.txt` | Imports dependencies from an existing requirements file. |

Run project-specific commands from the directory containing `pyproject.toml`. Python-version management and standalone tool installation do not require a project directory.

Installing a Python version with uv does not change the operating system's Python. The project's Python requirements and version selection determine which interpreter uv uses.

**What's in a uv project folder?**

One of the reasons uv fits this project so well is that the files required to describe a development environment are small and easy to preserve in Git. The installed environment itself is replaceable.

| File or folder | What it is | Commit it to Git? |
|---|---|---|
| `main.py` and other source files | Your application code. | Yes |
| `pyproject.toml` | Project metadata, Python requirements and dependency declarations. | Yes |
| `uv.lock` | The resolved dependency versions and related information. Managed by uv rather than edited by hand. | Yes |
| `.python-version` | The Python version preference, if present. | Yes |
| `.gitignore` | Rules identifying local or generated files to exclude from Git. | Yes |
| `.venv/` | The project's isolated environment, including installed packages. | No |
| `__pycache__/` | Generated Python bytecode caches. | No |
| Secret-bearing files such as `.env` | Local configuration that may contain credentials. | No |

The `.gitignore` generated when creating a project commonly excludes the virtual environment and other Python-generated files. Check it before committing instead of assuming that every unwanted or sensitive file is already covered.

After a VM rebuild, clone your repository and run `uv sync` to recreate the project environment. If you want uv to reject an out-of-date lockfile rather than updating it, use `uv sync --locked`. Part 10 walks through this recovery process.

The distinction is important: **preserve the recipe, not the environment**. You do not need to commit or copy the entire virtual environment to recreate the project.

**Translating tutorials that use pip**
Most Python tutorials were not written specifically for uv. For a conventional uv-managed application project, you can often translate their commands as follows:

| Tutorial says | You type |
|---|---|
| `python -m venv .venv`, then `source .venv/bin/activate` | No separate activation is required when using uv's project commands. |
| `pip install requests` | `uv add requests` |
| `pip install -r requirements.txt` | `uv add -r requirements.txt` to import the dependencies into your uv project. |
| `python script.py` | `uv run script.py` |
| `pip install --upgrade requests` | `uv lock --upgrade-package requests`, then `uv sync` (subject to the project's constraints). |
| `pip freeze > requirements.txt` | Commit `pyproject.toml` and `uv.lock` instead for this workflow. |

These are practical equivalents for the workflow in this guide, not universal replacements for every pip command. Some projects use different dependency-management conventions or explicitly require a requirements file for compatibility with other tools.

**Ruff: The commands you'll use**

| Command | What it does |
|---|---|
| `ruff check .` | Checks Python files in the current project for configured lint violations. |
| `ruff check --fix .` | Applies available safe lint fixes, such as removing ordinary unused imports. |
| `ruff format .` | Reformats Python files according to a consistent style. |
| `ruff format --check .` | Reports files that would need formatting without changing them. |
| `ruff rule F401` | Explains an individual lint rule, including examples. |

Each finding from `ruff check` identifies the location of the problem, a rule code such as `F401` and a description. Ruff can fix some issues automatically, but others require you to understand the code and decide what to change. The default fixes are intended to preserve behavior; review them regardless.

Linting and formatting are not the same task. A beautifully formatted program can still contain bugs, and a program that passes lint checks can still behave incorrectly.

**Try it: A two-minute exercise**

1. In your `hello` project, create a file named `messy.py` with the following deliberately flawed code (keep the indentation inside the function):

```python
import os, sys
import requests
def greet( name ):


    message='Hello '+name
    print(mesage)
```

2. Run the linter:

```bash
ruff check messy.py
```

With Ruff's usual default rules, you should see findings similar to these. The exact output depends on your configuration.

| Rule | What Ruff found |
|---|---|
| F401 | The imported modules are never used. |
| E401 | Multiple imports appear on the same line. |
| F841 | The variable `message` is assigned but never used. |
| F821 | The name `mesage` is undefined. |

The last two findings are related: the variable was assigned correctly, but its name was misspelled when passed to `print()`. The typo would cause a runtime error if the function were called, and Ruff identified it without running the program.

3. Apply the safe automatic fixes:

```bash
ruff check --fix messy.py
```

Ruff should clean up the unused imports. The typo requires your attention because Ruff cannot reliably infer which variable name you intended. It may also continue reporting the unused variable.

4. Change `mesage` to `message`, save the file, and format it:

```bash
ruff format messy.py
ruff check messy.py
```

Open the file and look at the difference. You should now have a consistently formatted function and no remaining lint findings under the example's default rules.

5. Look up a rule to see a longer explanation:

```bash
ruff rule F821
```

The exercise demonstrates the distinction between finding mistakes, fixing safe mechanical problems and making decisions that require understanding the code.

**Make VS Code use Ruff automatically**
The Python and Ruff extensions installed in Part 8 can help you work with the project's environment and identify problems as you edit.

First, verify that VS Code is using the correct Python interpreter:

1. Open a Python file in the remote VS Code window.
2. Open the Command Palette with Ctrl + Shift + P.
3. Run **Python: Select Interpreter**.
4. Select the interpreter inside your project's virtual environment, typically `/home/dev/projects/hello/.venv/bin/python` for the default user. If it is not listed, enter that interpreter path manually.

To enable formatting on save, open **Preferences: Open User Settings (JSON)** in the appropriate settings scope, or set it in the project's workspace settings. Merge the following setting into the existing JSON object, preserving any other settings and the necessary commas:

```json
{
    "[python]": {
        "editor.defaultFormatter": "charliermarsh.ruff",
        "editor.formatOnSave": true
    }
}
```

With the Ruff extension installed and enabled in the remote SSH environment, Python files can be formatted when you save them, and lint findings can appear directly in the editor.

Guest-specific settings may need to be recreated after a rebuild. Keep any intentionally shared, non-sensitive project settings in version control, and use the remote extension installation settings described in Part 8 where appropriate.

### Common issues

**Missing tools or setup problems**

-  **`uv`, `ruff`, `claude` or `codex`: command not found.** Open a new terminal first; the installation may have changed your PATH. Use `command -v` followed by the missing command to see whether it is now available. If the tool is still missing, review cloud-init and setup logs before attempting a repair. If your build includes `/opt/devvm/setup.sh`, and re-running it is appropriate, run `bash /opt/devvm/setup.sh` as your normal Linux user and read any warnings.
-  **`gh: command not found`.** Check whether the system-package installation completed successfully. If your guest's package repositories provide the GitHub CLI and network access works, use `sudo apt update` followed by `sudo apt install gh`. If other packages are also missing, investigate the provisioning failure rather than fixing each symptom in isolation.

**Git and authentication**

-  **Git prompts for a username and password.** Run `gh auth status` and `gh auth setup-git`, then use `git remote -v` to verify that the remote uses HTTPS as described in Step 9.1. If authentication expired or was rolled back, sign in again.
-  **Git reports "Author identity unknown".** Set both `user.name` and `user.email` using the commands in Step 9.1.
-  **A commit is missing from GitHub.** Check `git status`, verify the correct remote and push the commit. Remember that untracked or ignored files are not part of a commit.
-  **The Claude Code or Codex sign-in page does not load.** Copy the complete URL, including any characters wrapped across terminal lines. Open it in your Windows browser and follow the CLI's current authentication instructions. Do not share verification codes or tokens.

**Python, uv and Ruff**

-  **There is no top-level `main.py`, only a package directory such as `src/hello/`.** Your project may have been created with a package layout. For this exercise, create a top-level script in the project or create a new application project with `uv init --no-package` and a different name. Do not delete a folder containing existing work just to change its layout.
-  **`ModuleNotFoundError: No module named 'requests'` after running `python3 main.py`.** You may be using the system interpreter rather than your project environment. Run `uv run main.py` from the project folder and check that Requests is recorded in `pyproject.toml`.
-  **VS Code underlines imports in red, but `uv run` works.** Select the project's `.venv/bin/python` interpreter as described above. If the environment has not been created yet, run `uv sync` from the project directory.
-  **No `pyproject.toml` found.** Check your working directory with `pwd` and the files in it with `ls -a`. Change to the intended project folder; initialize a new project only if that's what you intended.
-  **Ruff reports problems in unexpected files.** Verify that you ran it from the project folder rather than your home directory. Check the project's Ruff configuration and exclusion settings. Virtual environments and ignored files are normally excluded from ordinary project-wide discovery, though explicit file arguments or customized settings can affect this.

**AI coding assistants**

-  **Codex warns that bubblewrap is missing.** Bubblewrap is one component used for sandboxing on Linux. Check whether it is available with `command -v bwrap`. If it is absent and Ubuntu's package repositories are working, install it using `sudo apt update && sudo apt install bubblewrap`. Keep sandboxing enabled and investigate any remaining sandbox errors.
-  **Codex displays "Running without the shared background server: GCP sign-in requires embedded mode".** If the warning appears but your normal sign-in and coding workflow succeeds, it may not require action. If it accompanies an authentication or integration failure, review the CLI's current help and the relevant configuration. Do not change sandboxing or other security controls merely to silence a warning.

At this point, you have a Python project running inside the VM, a copy of your work on GitHub, and the tools you need to develop and maintain it. In Part 10, you'll learn how to stop, start, restore and rebuild the VM without treating any particular installation as irreplaceable.

## Part 10: Everyday use

### Quick command reference
Run Hyper-V and script commands in Admin PowerShell. Script commands are shown for the default VM; use your actual `-Name`, `-VmRoot` and appropriate options. Linux commands run inside the VM.

| You want to... | Where | Command |
|---|---|---|
| See the VM's state | Windows | `.\devvm.ps1 status` |
| Start an existing VM | Windows | `Start-VM -Name devbox` |
| Shut down cleanly | Windows | `Stop-VM -Name devbox` |
| Shut down from Linux | VM | `sudo shutdown now` |
| Update the OS | VM | `sudo apt update && sudo apt upgrade -y` |
| Save a checkpoint | Windows | `Checkpoint-VM -Name devbox -SnapshotName before-experiment` |
| List checkpoints | Windows | `Get-VMSnapshot -VMName devbox` |
| Restore clean checkpoint | Windows | `Restore-VMCheckpoint -VMName devbox -Name fresh-build` |
| Remove a checkpoint | Windows | `Remove-VMCheckpoint -VMName devbox -Name before-experiment` |
| Create a replacement VM | Windows | `.\devvm.ps1 rebuild` |
| Remove the VM permanently | Windows | `.\devvm.ps1 down` |
| Re-run user tools setup | VM | `bash /opt/devvm/setup.sh` |

### Starting and stopping
The script sets AutomaticStartAction to Nothing and AutomaticStopAction to ShutDown. After Windows restarts, start the VM manually, wait for it to boot, then connect. Unlike down, Stop-VM preserves your virtual disk, installed applications and projects.

If you used an IP address in SSH config, check it again after restarting. Network addresses can change.

### Checkpoints: quick undo
A checkpoint lets you revert the guest to a previous state. Take one before significant system or configuration changes. The script attempts to create `fresh-build` automatically. Verify it exists:

```powershell
Get-VMSnapshot -VMName devbox
```

Restore only after saving work elsewhere, since changes since the checkpoint can be lost:

```powershell
Restore-VMCheckpoint -VMName devbox -Name fresh-build
```

If the VM is off afterwards, start it. This is not the same as downloading a current base image and building again. A checkpoint can also roll back sign-ins and data. It lives alongside the VM and is deleted if the VM is destroyed. Keep a small number of useful checkpoints to avoid unnecessary disk consumption.

### Rebuilding
Use rebuild when you need a fresh VM, want changed provisioned packages, or deliberately want a new Ubuntu image. Make sure a replacement build has what it needs (network, keys, scripts and converter), because rebuild deletes the old VM first.

1. Push code and copy any untracked work, local data or useful configuration off the guest. Check `git status` for each project, not just the most recent one.
2. In Admin PowerShell in the project folder, run `.\devvm.ps1 rebuild`, repeating all required customized parameters from Part 6.
3. Type the VM's name when asked to confirm. Only use `-Force` after checking the target and knowing that the local contents may be lost.
4. Wait for provisioning and check for warnings. If the replacement fails, inspect it before removing it.
5. Reconnect, repeat your GitHub and other per-VM authentication, clone saved repositories and use `uv sync` inside each uv project.

For example:

```bash
gh  repo  clone  YOUR-USERNAME/hello  ~/projects/hello
cd  ~/projects/hello
uv  sync
```

The existing SSH configuration can normally be reused if the VM name, user, key and connection address remain appropriate. Update the HostName if you used a changing IP address. The build script removes the old host key entry for the VM alias in the Windows account that runs it.

### Changing what the VM comes with
Edit the recipe on Windows, not just the running guest. Add system packages in `cloud-init/user-data.yaml` under its existing package list, matching indentation:

```yaml
packages:
- build-essential
- git
- sqlite3
```

This is an illustrative excerpt; retain the project's other existing packages and keys. Add per-user tools to `scripts/setup.sh` in the appropriate section, for example an additional uv tool:

```bash
uv  tool  install  httpie || uv  tool  upgrade  httpie
```

Try the install manually first if you need to understand it, then reproduce the working change in the recipe. YAML needs spaces, not tabs; preserve indentation, and leave the script's __PLACEHOLDER__ template markers intact. Edit one thing at a time to make diagnosis easier.

Keep the project folder itself in Git. Use a private repository or other appropriate version control for the configuration. Verify that ignored tools, VM disks and cached images are excluded before committing. Never put the private SSH key, tokens, or credentials into the project.

## Troubleshooting: diagnose before rebuilding
A failed build is often recoverable. The script's timeout or warning tells you that a stage did not report success; it does not necessarily tell you why. Read its last message, determine which layer is failing and preserve useful logs before destroying the VM.

### 1. Determine whether the VM exists
In Admin PowerShell from the project folder:

```powershell
.\devvm.ps1 status
Get-VM -Name devbox
Get-VMNetworkAdapter -VMName devbox |
Select-Object SwitchName, IPAddresses
```

Use the VM's actual name and include its custom root in status if applicable. If it is Off, start it if appropriate. If it does not exist but a managed folder does, the build may have stopped while creating disks. See cleanup guidance below.

### 2. If the VM exists, check its address and reachability
In Admin PowerShell:

```powershell
Get-VMSwitch
Get-VMNetworkAdapter -VMName devbox |
Select-Object SwitchName, IPAddresses
Resolve-DnsName devbox.mshome.net -Type A
```

The script first uses the first IPv4 address reported by Hyper-V. If no address is reported and the selected switch is Default Switch, it attempts the .mshome.net name. These are discovery mechanisms, not guarantees: DNS may fail, IP reporting may be delayed or unavailable, or the assigned network may not be reachable.

If you have an actual IP, check port 22 from Windows in ordinary PowerShell (replace the example):

```powershell
Test-NetConnection  172.25.144.10 -Port 22
```

- If TcpTestSucceeded is False, check the VM's switch attachment, state, boot progress, and whether the selected network can route traffic between host and guest. If allowed, compare with a non-VPN network configuration. A stuck Default Switch may require a Windows restart.
- If the port is reachable, continue to SSH authentication instead of changing the whole network.
- If only the .mshome.net name fails, use the reported IP as HostName in SSH config. Update it after it changes.

If you can already access the VM, `ip -4 addr`, `ip route` and `getent hosts ubuntu.com` help check guest networking. Do not assume a ping failure means all Internet access is blocked; ICMP may be filtered.

### 3. Separate SSH from cloud-init
In ordinary Windows PowerShell, using the actual username, alias and address:

```powershell
ssh -v -o HostKeyAlias=devbox dev@172.25.144.10
```

For a dedicated key, add `-i "$HOME\.ssh\devbox_ed25519"`. Check the Windows username and home directory (especially if the VM was built by another administrator):

```powershell
whoami
Get-Command ssh
ssh-add -l
ssh -G devbox | Select-String  '^(hostname|user|identityfile)'
```

The build uses BatchMode SSH, so an interactive login that only works by typing a key passphrase can still fail the build's readiness check. Load the intended key into the agent, then test noninteractive SSH directly. For example:

```powershell
ssh -o BatchMode=yes -o HostKeyAlias=devbox dev@172.25.144.10  "cloud-init status --long"
```

A non-default key can require an explicit -i option here too. Check the specific error: host-key mismatch, refused connection or denied public key represent different failure layers. Confirm any host-key change before clearing an entry.

If SSH works but VS Code fails, focus on its remote connection/output logs and effective SSH settings, not recreating the VM.

### 4. Check provisioning inside the VM
From the VM terminal:

```bash
cloud-init  status  --long
sudo  tail  -n  100  /var/log/cloud-init-output.log
sudo  tail  -n  100  /var/log/cloud-init.log
df  -h  /
```

If it is still provisioning, give it time. You can watch progress with:

```bash
sudo  tail  -f  /var/log/cloud-init-output.log
```

Press Ctrl + C to stop following the log. If setup has completed with warnings, read them and verify the tools, user and packages you need. If the build reported a cloud-init error, find the first relevant error in the logs; later errors may just be consequences.

The script uses `cloud-init status --wait` over SSH. Exit code 0 is treated as successful setup, 2 as completion with warnings, and 1 as an error. Other SSH exit codes lead to continued polling. The polling deadline starts after the VM starts, so a long download is separate, and an active cloud-init wait may outlast the nominal deadline.

### 5. Choose a fix based on the symptom

| Symptom | What to try |
|---|---|
| Waiting for the VM to get an IP address | Inspect VM state and boot, switch attachment, Hyper-V-reported IPv4 and Default Switch DNS. A Secure Boot error indicates a boot problem, not an SSH problem. |
| VM is at an IP; waiting for SSH | Test port 22, then SSH authentication with correct user/key and host alias. Allow normal boot and any provisioning reboot to finish. |
| Timed out after 20 minutes | Check status first. If the guest is still configuring, wait and inspect it rather than issuing up again. For the next fresh build, use -TimeoutMinutes 40 or another valid value. |
| cloud-init reported an error | Connect if possible, read the logs, identify the failed operation, and correct the project recipe before rebuilding. |
| Setup finished with warnings | Inspect cloud-init status --long and the logs; check expected tools. Do not ignore every warning. |
| No or failed fresh-build checkpoint | Inspect Get-VMSnapshot. If setup is healthy, optionally create fresh-build manually; never assume the checkpoint exists. |
| No IPv4 reported by Hyper-V | Check .mshome.net on Default Switch. The guest integration packages may not be ready, even though it has network access. |
| VM fails Secure Boot | Verify VM Settings > Security uses the Microsoft UEFI Certificate Authority template. The script sets this for Generation 2 Linux. |
| Download failed or checksum mismatch | Check connectivity to cloud-images.ubuntu.com and proxy policy. Retry after resolving the failure. Do not skip the checksum check. |
| qemu-img not found or conversion failed | Check --version and DLLs, and select the intended converter with -QemuImgPath. A newer build may resolve incompatibilities. |
| Seed disk did not get a drive letter | The script mounts a small VHDX, formats FAT and waits for Windows to assign a letter. Check disk/volume status and host policy; never format a drive manually based only on a pop-up. |
| sudo asks for a password or user doesn't exist | Check cloud-init template integrity and user settings; provisioning may not have applied as intended. |
| No space left on device | In Linux, check df -h; on Windows, check space at the VM root and cache. Back up work before rebuilding with a larger DiskGB. |
| Windows slows down | Stop unused VMs and reduce fixed MemoryGB or CpuCount on a subsequent build. |
| Wrong timezone | Check timedatectl in the guest. Set the correct timezone in the enduring recipe using -TimeZone next time. |

### 6. Clean up an interrupted build safely
If `up` reports that the VM already exists, or that the expected folder exists without a VM, do not blindly delete files. Check the target first:

```powershell
Get-VM -Name devbox -ErrorAction SilentlyContinue
(Get-VMHost).VirtualMachinePath
```

For a VM stored at `D:\HyperV`, inspect its directory and marker:

```powershell
Get-ChildItem -Force "D:\HyperV\devbox"
Test-Path  "D:\HyperV\devbox\.devvm"
```

If you confirm the VM and folder belong to this project and that no data needs saving, remove them with the same name and root:

```powershell
.\devvm.ps1 down -Name devbox -VmRoot "D:\HyperV"
```

A managed folder contains a `.devvm` marker. If the folder exists without it, the script refuses to delete that folder. Do not create the marker artificially to bypass this protection. Review any unexpected directory and remove it separately only when you can verify exactly what it contains.

The marker safeguard applies to an existing directory; it does not prove the Hyper-V VM of the selected name is safe to delete. Never point down or rebuild at an unrelated VM. Also, if you omit a custom root, the script can remove the VM registration but fail to remove disks in the original directory.

If a file remains locked, close any related Hyper-V console windows, let Hyper-V release it, and verify whether the VM was removed. The script retries directory deletion briefly. Re-run down with the exact same name and root if cleanup is still necessary and safe. If a seed VHDX remains mounted after a failure, inspect it in Windows first and dismount only that known VHDX; do not operate on unknown disks.

### 7. Locked out?
The primary login in this design is SSH, not a console password. If you can no longer access the guest, first check network, SSH key and identity. If the VM is genuinely disposable and you have saved the work outside it, restore the known-good checkpoint or rebuild. Rebuild is a last resort for important unpushed data, not a recovery method for it.

### Asking for help
Include the exact command, last build stage, full error text, VM name, Ubuntu version, switch type and Windows edition. Add relevant command output or excerpts from the cloud-init logs, redacting any private information and secrets. Never share private keys, tokens or device authentication codes.

## Removing everything
Push or copy your work off the VM before removing it.

1. In Admin PowerShell in the project folder, run down for the correct name and root:
```powershell
.\devvm.ps1 down
# Or for a custom VM:
.\devvm.ps1 down -Name scratch -VmRoot "D:\HyperV"
```
2. The cache remains so other VMs and later builds can reuse it. If you are removing the project completely and no build is using it, inspect the default cache location, then optionally remove it:

```powershell
$cache = Join-Path (Get-VMHost).VirtualMachinePath '_ubuntu-image-cache'
Get-ChildItem -LiteralPath $cache
# Only after verifying this is the intended cache:
Remove-Item -LiteralPath $cache -Recurse
```

For a custom root, inspect `D:\HyperV\_ubuntu-image-cache` (or your actual root) instead. Avoid deleting the entire Hyper-V root; it may contain unrelated VMs. Removing the cache requires a new download/conversion for later builds.

3. Delete the project folder if you no longer need its recipe; uninstall QEMU if separately installed and no other workflow uses it.
4. Remove only this VM's Host entry from the Windows SSH config. Keep keys used elsewhere; remove a dedicated key from the agent with `ssh-add -d <private-key-path>` if intended.
5. Optionally uninstall the Remote - SSH extension or VS Code, and revoke any unneeded GitHub or assistant access using the corresponding account's security settings.
6. If no other workflow needs Hyper-V, you can disable the optional feature. This affects other virtualization users, so check WSL 2, Docker Desktop and other VMs before doing so. In Admin PowerShell:

```powershell
Disable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
```

Restart if asked.

## Glossary

| Term | Meaning |
|---|---|
| Admin PowerShell | PowerShell started with elevated administrator rights. |
| apt | Ubuntu system-package manager. |
| Checkpoint | A point-in-time guest state to which you can return; not an external backup. |
| CIDATA | The volume label used by the NoCloud cloud-init seed disk. |
| Cloud image | A preinstalled OS disk intended for automated deployment. |
| cloud-init | First-boot configuration program for cloud-style Linux machines. |
| Default Switch | Hyper-V's built-in virtual network on supported Windows clients. |
| Execution policy | A PowerShell control governing when scripts can run. |
| Git / GitHub | Version control and a remote hosting service for repositories. |
| Host key | The identity a server presents to an SSH client. |
| Hyper-V | Microsoft virtualization platform. |
| IANA timezone | A region/city or other standard identifier for time zone rules. |
| Public / private key | Public key can be distributed; private key proves identity and must remain secret. |
| qcow2 / VHDX | Virtual disk formats used by the supplied Ubuntu image and Hyper-V respectively. |
| Remote - SSH | VS Code extension for working on a remote system over SSH. |
| SSH | Secure Shell, for remote connections. |
| ssh-agent | Keeps an unlocked key available to SSH without repeatedly typing its passphrase. |
| sudo | Runs a Linux command with elevated privileges when authorized. |
| uv | Python project, environment and dependency management tool. |
| VM | Virtual machine, a software-defined computer. |
| VHDX | Hyper-V virtual disk file. |
| YAML | Text configuration format in which indentation matters. |

## Next steps
Once building and rebuilding feels routine:

1. Add a devcontainer configuration so a project's own toolchain is described in code.
2. Add a GitHub Actions workflow that checks formatting and linting on each push.
3. Explore using cloud-init with Terraform to provision a cloud VM, setting appropriate cost and access controls first.
4. Use Packer or other image-building tools to preinstall common dependencies into a reusable base.

The point is not to spend the rest of your life rebuilding VMs. It is to spend less time worrying about breaking one, and more time learning what you built it for.
