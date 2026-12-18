# Remote files over Tailscale

In File Explorer on your Mac, open **Tailscale**, select an online machine and choose **Remote files…** from the toolbar or its right-click menu. Enter the SSH account and port, then choose **Connect**. Under **File systems**, select the host folder or a running Docker container. **Browse shares…** opens SMB shares separately.

Before the first connection, follow the setup steps below. Explorer uses the selected peer’s Tailscale IP and requests the `explorer-files` subsystem from its OpenSSH server. The helper runs once per request as the signed-in account. It opens no network listener.

## 1. Prepare access

- Sign in to Tailscale on the Mac and the Linux host. For [WSL 2](#wsl-2-on-windows), use the Windows host as the peer.
- Allow only the intended users or devices to reach that peer’s SSH port. For example, a [Tailscale grant](https://tailscale.com/docs/reference/syntax/grants) can specify `"ip": ["tcp:2222"]` with the appropriate `src` and `dst`. Check broader grants and ACLs too. Allow rules accumulate. Restrict the listener or host firewall to the intended interface and keep the port off the public internet.
- Install and start the OpenSSH server. If [Tailscale SSH](https://tailscale.com/docs/features/tailscale-ssh) is enabled, it intercepts port 22 on the Tailscale IP. Configure [OpenSSH](https://man.openbsd.org/sshd_config#Port) to listen on a separate port such as 2222. Preserve any existing management port. The examples use 2222 throughout. Explorer defaults to 22 for Linux and 2222 for Windows. Enter the port you configured.
- [Authorize the Mac’s public key](https://ubuntu.com/server/docs/how-to/security/openssh-server/) in the Linux account’s `~/.ssh/authorized_keys`. Explorer uses noninteractive key authentication, with a default OpenSSH identity or the Mac’s SSH agent. Load a passphrase-protected key into the agent first. Explorer ignores SSH config files and cannot prompt for passwords.

## 2. Install the Linux helper

On your Mac, run `./scripts/build-remote.sh` from the repository with Go 1.25 or newer. It builds both Linux architectures in `build/remote/`. Run `uname -m` in Linux. Use `explorer-files-linux-amd64` for `x86_64` or `explorer-files-linux-arm64` for `aarch64`. Copy the matching binary to the host or WSL distribution through an existing trusted channel. Compare its SHA-256 with the value in the Mac’s `build/remote/SHA256SUMS` before installing.

```sh
# Example for x86_64, in the directory containing the copied file
sha256sum explorer-files-linux-amd64
sudo install -D -o root -g root -m 0755 explorer-files-linux-amd64 /usr/local/libexec/explorer-files
```

Alternatively, build directly on Linux from the repository with Go 1.25 or newer.

```sh
cd remote
go test ./...
go build -o explorer-files .
sudo install -D -o root -g root -m 0755 explorer-files /usr/local/libexec/explorer-files
```

Add one [Subsystem](https://man.openbsd.org/sshd_config#Subsystem) line to the global section of `/etc/ssh/sshd_config`, before any `Match` blocks. Use an existing directory the account can read.

```text
Subsystem explorer-files /usr/local/libexec/explorer-files -root /srv/projects
```

This starts read-only. Append `-write` to allow changes. For the whole account-accessible machine, use `-root /`. With both options, the account can modify any supported file it has permission to change, including files on mounted volumes. The helper never runs `sudo`. These settings apply to all accounts allowed to invoke the subsystem and do not restrict regular shell sessions.

Keep an existing admin session open. [Validate the configuration](https://man.openbsd.org/sshd#t) before reloading the appropriate service after each change.

```sh
sudo sshd -t && sudo systemctl reload ssh
```

Use `sshd` as the service name on systems that name it that way. On WSL without systemd, use your distribution’s SSH service command.

## 3. Verify the host and test from the Mac

Obtain the SSH host key fingerprint from the server console or another trusted channel. For an Ed25519 host key, run `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the server. Compare the [fingerprint](https://man.openbsd.org/ssh-keygen#l) for the key type shown at the prompt.

On the Mac, substitute the exact IP shown in Explorer, port and Linux account. Accept a new key only after the fingerprint matches.

```sh
printf '%s\n' '{"version":1,"op":"roots"}' | \
  ssh -T -F /dev/null -o StrictHostKeyChecking=ask -o PreferredAuthentications=publickey \
      -p 2222 -l alice -s 100.101.102.103 explorer-files
```

Look for `"ok":true` and `"roots"`. Check `"writable"` and any `"warnings"`. Explorer uses [strict host key checking](https://man.openbsd.org/ssh_config#StrictHostKeyChecking). Repeat with `-o BatchMode=yes -o StrictHostKeyChecking=yes` in place of `-o StrictHostKeyChecking=ask` to test unattended login. If the key changes, verify why before updating the saved key.

## WSL 2 on Windows

Run [Tailscale on Windows only](https://tailscale.com/docs/install/windows/wsl2). Check `wsl -l -v` in PowerShell and start the version 2 distribution. Install the helper and OpenSSH inside that distribution. Configure its [SSH listener](https://man.openbsd.org/sshd_config#ListenAddress) on loopback, for example with `ListenAddress 127.0.0.1:2222`. Start SSH, check the actual listener with `ss -ltn` and keep the distribution running.

Check [Windows localhost access to WSL](https://learn.microsoft.com/en-us/windows/wsl/networking#accessing-linux-networking-apps-from-windows-localhost) from PowerShell.

```powershell
Test-NetConnection 127.0.0.1 -Port 2222
```

Once `TcpTestSucceeded` is true, forward that port to the tailnet with [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve).

```powershell
tailscale serve --bg --tcp=2222 tcp://localhost:2222
tailscale serve status
```

Use the **Windows peer IP**, port **2222**, and the **Linux username and host key** in step 3. Give each additional distribution a distinct port. To remove just this forwarding rule, run `tailscale serve --tcp=2222 tcp://localhost:2222 off`. This integration covers WSL 2 and excludes Hyper-V.

## Optional Docker and Linux guest access

Append the desired flags to the same subsystem line, validate and reload, then reconnect.

| Flag | What appears in Explorer |
| --- | --- |
| `-docker unix:///var/run/docker.sock` | Running containers on that local socket. The account must already have access and the Docker CLI must be in `/usr/bin` or `/usr/local/bin`. |
| `-libvirt` | KVM/QEMU guest inventory from read-only `virsh` on `qemu:///system`. |
| `-proxmox` | Local VM and LXC inventory from `qm list` and `pct list`. |

**Docker.** Enable only for trusted containers and operators. [Docker socket access can confer root privileges](https://docs.docker.com/engine/install/linux-postinstall/). Container roots are independent of the host’s `-root` and may include bind mounts. Operations run as the container’s configured user. Images need `/bin/sh` and standard file tools, including `mktemp`, `mv -T` with `-n` and `-f`, and `find -quit` for folder copies. Container discovery and folder listings time out after 15 seconds. Other Docker file operations time out after five minutes.

**Guests.** Inventory requires the host tools and permission to query them. To browse a running Linux guest, install Tailscale, OpenSSH and the helper inside the guest, then verify its key. Click its name under **Guests**, select its Tailscale peer explicitly and connect with its account. Explorer never infers a guest address from its name or mounts a VM disk.

Choose **Refresh file systems** after starting or stopping a container or VM. The refresh button beside the path reloads just that folder.

## Working with files

- Select a file or folder and choose **Download…**. Use **Open as text** for UTF-8 files up to 4 MiB.
- With `-write`, use **New** to create files or folders, **Upload…** to send them from your Mac, or save changes in the text editor. An interrupted folder upload may leave completed items on the server.
- In **Manage**, choose **Cut** or **Copy**, open a destination where the name is free and click **Paste here**. To transfer between roots, download and then upload.
- **Manage** also offers **Rename…** and **Delete permanently…**. Remote deletion bypasses the Mac’s Trash.

Use regular files and directories with UTF-8 names. Folder transfers include hidden files and stop on links or special files. The helper blocks direct access to `/dev`, `/proc` and `/sys` when serving the system root. Listings support up to 10,000 entries. If a request times out, refresh the destination before retrying.

New host files are private to the account and require a file system that supports hard links. Moves on the host require the same file system. Text saves check for conflicting changes before replacing the original, without taking a lock. Host replacements preserve ordinary mode bits. Ownership, ACLs, extended attributes and hard-link relationships can change. Use the editor only for files where that is appropriate.
