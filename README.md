# hyperv-ubuntu-dev

A disposable Ubuntu Server VM on Hyper-V for learning Python, scripting and automation.

Build it, experiment with it, break it and rebuild it. The VM's configuration lives in this repository; your code lives in Git and, when pushed, outside the VM. Windows remains your desktop while development happens in Linux.

**[Full beginner's walkthrough](docs/walkthrough.md)** — detailed setup instructions, configuration options, Python development examples and troubleshooting.

![Architecture diagram showing a Windows host running a disposable Ubuntu VM on Hyper-V, managed by PowerShell and accessed through VS Code over SSH, with pushed code preserved in GitHub.](assets/architecture.png)

![View the provisioning workflow diagram](assets/overview.png)

## Quick start

Already have Hyper-V, an SSH key and `qemu-img`? Open **PowerShell as Administrator** in the project folder:

```powershell
.\devvm.ps1 up
```

The default VM is **devbox**: Ubuntu 24.04 LTS, 2 vCPUs, 4 GB RAM, a dynamically allocated 40 GB virtual disk, Linux user `dev` and Hyper-V's Default Switch. The first build downloads Ubuntu and installs packages; later builds can reuse the cached image.

## One-time Windows setup

**Requirements:** Windows 10/11 Pro, Enterprise or Education, hardware virtualization enabled, administrator access, Internet access and enough disk space for the VM, image cache and checkpoints. A host with 16 GB RAM is recommended.

1. **Get the project.** Clone or extract it to a local folder such as `C:\dev\hyperv-ubuntu-dev`, outside OneDrive. If Windows blocks a downloaded ZIP, unblock the trusted archive before extracting it.

2. **Enable Hyper-V.** In Administrator PowerShell, run:

   ```powershell
   Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All
   ```

   Restart when prompted.

3. **Create an SSH key.** Ensure Windows OpenSSH Client is installed (`ssh -V`). If you don't already have a suitable key, run:

   ```powershell
   ssh-keygen -t ed25519
   ```

   Accept the default path only if it won't overwrite an existing key. Prefer a passphrase and use `ssh-agent` so the build can authenticate non-interactively. See the walkthrough for agent setup and custom keys.

4. **Get qemu-img.** Choose either distribution:

   - [Cloudbase portable qemu-img](https://cloudbase.it/qemu-img-windows/) — extract to `tools\qemu-img\`.
   - [QEMU for Windows](https://qemu.weilnetz.de/w64/) — extract to `tools\qemu\` or install with `qemu-img` on PATH.

   Place `qemu-img.exe` directly in the chosen folder. If conversion fails with the older Cloudbase build, try the QEMU alternative.

Install [VS Code](https://code.visualstudio.com/) and its **Remote - SSH** extension if you want a graphical development environment.

## Build and customize

In Administrator PowerShell, from the project folder:

```powershell
.\devvm.ps1 up
```

If execution policy blocks the trusted script, run `Set-ExecutionPolicy -Scope Process Bypass` in that window, then retry. This applies only to the current process.

For a customized VM:

```powershell
.\devvm.ps1 up -Name scratch -CpuCount 4 -MemoryGB 8 -DiskGB 60 -UbuntuVersion 26.04
```

Other options include `-UserName`, `-TimeZone`, `-VmRoot`, `-SwitchName`, `-SshPublicKeyPath`, `-QemuImgPath` and `-TimeoutMinutes`. Run `Get-Help .\devvm.ps1 -Full` or see the walkthrough for the complete reference.

## Connect

Copy the SSH configuration entry printed by the build into `C:\Users\<you>\.ssh\config` (not `config.txt`). Run `.\devvm.ps1 status` in Administrator PowerShell to display it again while the VM is running.

In ordinary PowerShell:

```powershell
ssh devbox
```

If the hostname doesn't resolve, use the reported IP address in the SSH configuration. The address can change after a restart.

In VS Code, choose **Remote-SSH: Connect to Host** from the Command Palette, select `devbox` and open `~/projects`. Install the Python and Ruff extensions in the remote environment. Open a terminal; the following commands run inside Ubuntu.

## A first Python project

```bash
mkdir -p ~/projects
cd ~/projects
uv init --no-package hello
cd hello
uv run main.py
ruff check .
ruff format .
```

If `main.py` wasn't generated, create it with `print("Hello, world!")` before running it. Use `uv add requests` to add a dependency. The walkthrough explains uv, Ruff and virtual environments in more detail.

### Save your work

Sign in to GitHub from the VM. Complete browser authentication on Windows:

```bash
gh auth login
gh auth setup-git
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```

From your new project folder, run `git init` if needed. Check `.gitignore` and ensure you're not committing credentials or generated environments before staging:

```bash
git status
git add .
git diff --staged
git commit -m "First commit"
gh repo create hello --private --source=. --push
```

Choose a different repository name if `hello` already exists. Commit and push subsequent changes. A local Git commit alone won't survive VM removal.

**Optional:** Run `claude` or `codex` inside your project if installed. For Codex, try `codex login --device-auth` to sign in on a headless VM. Review changes and keep sandboxing enabled.

## Everyday use

Run in Administrator PowerShell. For custom VMs, use the appropriate name and repeat relevant build parameters.

| Task | Command |
|---|---|
| Inspect the VM | `.\devvm.ps1 status` |
| Stop / start | `Stop-VM -Name devbox` / `Start-VM -Name devbox` |
| Save a checkpoint | `Checkpoint-VM -Name devbox -SnapshotName before-experiment` |
| Restore the initial checkpoint, if available | `Restore-VMCheckpoint -VMName devbox -Name fresh-build` |
| Start over | `.\devvm.ps1 rebuild` |
| Delete the VM | `.\devvm.ps1 down` |

**Before restoring, rebuilding or deleting:** push your code and back up other important files. Rebuild and down delete the VM's local contents and checkpoints. Restore discards changes made after the checkpoint. Removal requires confirmation unless you specify `-Force`. The image cache is kept for future builds.

## How it works

PowerShell checks Canonical's checksum list, verifies new Ubuntu image downloads and caches them. It converts the image to VHDX, creates a Generation 2 VM and configures it through cloud-init. It waits for provisioning over SSH when available and attempts to take a `fresh-build` checkpoint.

| File | Purpose |
|---|---|
| `devvm.ps1` | VM lifecycle automation. |
| `cloud-init/user-data.yaml` | User, SSH public key, packages and first-boot configuration. |
| `cloud-init/meta-data.yaml` | Instance ID and hostname. |
| `scripts/setup.sh` | User tools, including uv, Ruff and optional AI assistants. |

**Preserve the recipe, not the environment.** To keep a manually installed package or tool, add it to the build configuration and commit the change. Keep Python dependencies in `pyproject.toml` and `uv.lock`.

## Troubleshooting

- **Build times out:** run `.\devvm.ps1 status`. If SSH works, check `cloud-init status --long` inside the VM and inspect `/var/log/cloud-init-output.log`.
- **SSH fails:** check the user, address, private key and `ssh-agent`.
- **Windows offers to format a disk during the build:** dismiss the prompt; the script is making the cloud-init seed disk.
- **qemu-img fails:** try the other distribution or pass `-QemuImgPath`.

For detailed troubleshooting, VM customization, cache cleanup and complete removal, see the [full walkthrough](docs/walkthrough.md).
