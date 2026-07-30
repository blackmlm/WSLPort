# WslPort.ps1

Expose TCP ports from a NAT-based WSL 2 instance to other devices on your local
network.

Version **1.4.0**.

---

## Purpose

When WSL 2 uses NAT networking, the Linux instance gets a private virtual IP
that other machines on your LAN cannot reach. `WslPort.ps1` bridges the gap by
managing two Windows resources per port:

1. A `netsh interface portproxy` rule that listens on `0.0.0.0:<port>` on the
   Windows host and forwards to the current WSL IPv4 address.
2. A Windows Firewall inbound rule that allows TCP on that port from the local
   subnet only.

Doing this by hand is repetitive, and WSL's NAT address changes after a reboot
or `wsl --shutdown`, so the proxy needs refreshing. This script handles both.

---

## Requirements

- Windows 10 or 11 with WSL 2 using NAT networking
- Windows PowerShell 5.1 or PowerShell 7+
- Administrator rights for `add`, `remove`, and `clear` — the script requests
  these for you, see [Elevation](#elevation)
- No third-party modules

---

## Installation

```powershell
New-Item -ItemType Directory -Path "C:\opt" -Force | Out-Null
Copy-Item ".\WslPort.ps1" "C:\opt\WslPort.ps1" -Force
Unblock-File "C:\opt\WslPort.ps1"
```

Add `C:\opt` to your `PATH` separately if you want to call it by name.

Confirm which copy is on your `PATH`:

```powershell
Get-Command WslPort.ps1 | Select-Object Source
```

Confirm the installed version:

```powershell
WslPort.ps1 --version
```

### Execution policy

Windows blocks unsigned scripts by default. If you see
*"cannot be loaded because running scripts is disabled on this system"*, allow
local scripts for your account:

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned
```

`Unblock-File` (above) clears the mark-of-the-web that Windows adds to files
downloaded from the internet. Run it after copying, or `RemoteSigned` will still
refuse the script.

---

## Commands

| Command | Elevation | Description |
| --- | --- | --- |
| `WslPort.ps1 list` | No | List ports managed by this script. |
| `WslPort.ps1 add <port>` | Requested | Add or refresh one TCP port proxy. |
| `WslPort.ps1 remove <port>` | Requested | Remove one TCP port proxy. |
| `WslPort.ps1 clear` | Requested | Remove every proxy managed by this script. |
| `WslPort.ps1 --help`, `-h`, `help`, `/?` | No | Show help. |
| `WslPort.ps1 --version`, `-v`, `version` | No | Show script and environment versions. |

Running with no arguments shows help and exits successfully.

Global option:

| Option | Description |
| --- | --- |
| `--no-elevate` | Never request elevation. Fail with `Run PowerShell as Administrator.` instead. Intended for automation. |

Ports must be integers from 1 through 65535. Anything else fails with:

```text
Port must be an integer between 1 and 65535.
```

Successful commands exit with code `0`; failures exit non-zero with a single
line of explanation.

---

## Examples

Expose a dev server running inside WSL:

```powershell
# Inside WSL
python3 -m http.server 3000 --bind 0.0.0.0

# In an elevated Windows PowerShell
WslPort.ps1 add 3000
```

```text
Added TCP 3000: 0.0.0.0:3000 -> 172.28.45.10:3000
The WSL service must listen on 0.0.0.0:3000
```

See what is exposed:

```powershell
WslPort.ps1 list
```

```text
Port Status Listen       Target
---- ------ ------       ------
3000 Active 0.0.0.0:3000 172.28.45.10:3000
8080 Active 0.0.0.0:8080 172.28.45.10:8080
```

If the firewall rule exists but the port-proxy rule is gone, usually because
Windows restarted:

```text
Port Status        Listen Target
---- ------        ------ ------
3000 Missing proxy -      -
```

Tear down:

```powershell
WslPort.ps1 remove 3000
WslPort.ps1 clear
```

---

## Elevation

`add`, `remove`, and `clear` change machine-wide networking state and need
administrator rights. You do not have to relaunch PowerShell yourself — run the
command from a normal shell and the script requests elevation for you:

```text
PS C:\opt> .\WslPort.ps1 add 3000
Requesting administrator privileges...
Added TCP 3000: 0.0.0.0:3000 -> 172.28.190.186:3000
The WSL service must listen on 0.0.0.0:3000
```

Output appears in the console you typed into, not in a window that flashes
closed, and the real exit code reaches your shell.

### What you will be asked for

This is decided by Windows UAC policy, not by the script:

| Your account | Typical prompt |
| --- | --- |
| Administrator, `ConsentPromptBehaviorAdmin = 0` | Nothing. Elevation is silent. |
| Administrator, `ConsentPromptBehaviorAdmin = 2` (Windows default) | A Yes/No consent dialog. |
| Administrator, `ConsentPromptBehaviorAdmin = 1` | Username and password. |
| Standard user, `ConsentPromptBehaviorUser = 3` | Administrator username and password. |

Check your current setting:

```powershell
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' |
    Select-Object EnableLUA, ConsentPromptBehaviorAdmin, ConsentPromptBehaviorUser
```

The script uses `Start-Process -Verb RunAs`, which is the only supported way for
a program to elevate on Windows. It deliberately does **not** collect your
password: `Start-Process -Credential` cannot elevate (UAC still hands the new
process a filtered token, and `-Credential` is mutually exclusive with `-Verb`),
and anything that did work that way would be a UAC bypass.

### Making Windows always ask for a password

If you want a credential prompt every time rather than silent elevation, that is
a machine-wide UAC setting. The script does not change it for you, because it
affects every application on the system:

```powershell
# Run elevated. Affects ALL applications, not just WslPort.ps1.
Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
    -Name ConsentPromptBehaviorAdmin -Value 1
```

Value `1` is "Prompt for credentials"; `2` is the Windows default "Prompt for
consent"; `0` is "Elevate without prompting". No reboot is required.

### Automation

Use `--no-elevate` where an interactive prompt would hang, such as a scheduled
task or a CI step. The command then fails immediately with
`Run PowerShell as Administrator.` instead of waiting on UAC. Elevation is also
skipped automatically when the session is not interactive.

To run unattended, schedule the task itself to run with highest privileges and
pass `--no-elevate`, rather than relying on a prompt nobody can answer.

## Security behavior

- Firewall rules are created on the **Private** profile only.
- Firewall rules are scoped to **`RemoteAddress LocalSubnet`**. The script never
  creates an `Any`-source rule, so the port is not reachable from outside your
  local subnet.
- The script does not touch your router and does not create internet-facing port
  forwarding. Reaching the service from the internet would require deliberate
  router configuration that this script neither performs nor recommends.
- `clear` only removes resources it can identify as its own. Port-proxy entries
  and firewall rules created by anything else are left alone.

Managed firewall rules are named:

```text
WSL Port Proxy TCP <port>
```

Rules named `WSL TCP <port>` from older versions are still recognized by `list`,
`remove`, and `clear`, but new rules are never created with that name.

---

## NAT IP refresh

WSL's NAT address changes after `wsl --shutdown`, a Windows restart, or some WSL
updates. The port-proxy rule still points at the old address, so connections
fail even though `list` shows the port.

Re-run `add` for the same port to repoint it:

```powershell
WslPort.ps1 add 3000
```

`add` is idempotent: running it for an already-managed port refreshes the target
rather than failing. Compare the `Target` column in `WslPort.ps1 list` against
`wsl.exe hostname -I` if you are unsure whether a refresh is needed.

The script does not install a scheduled task or service to do this
automatically.

---

## TCP only

Only TCP is supported. Windows `netsh interface portproxy` has no UDP
forwarding, so there is nothing for the script to configure. Exposing UDP from
NAT-based WSL requires a different approach entirely, such as mirrored
networking mode.

---

## Troubleshooting

**The service is unreachable from another machine.**

Work through these in order:

1. **Is the Linux service bound to `0.0.0.0`?** A service listening on
   `127.0.0.1` inside WSL is unreachable from Windows. Check with
   `ss -tlnp` inside WSL — the address must be `0.0.0.0` or `*`, not `127.0.0.1`.
2. **Is the network profile Private?** The firewall rule uses the Private
   profile. If the adapter is classified Public or Domain, the rule does not
   apply. Check with `Get-NetConnectionProfile`.
3. **Has the WSL IP changed?** Compare `WslPort.ps1 list` against
   `wsl.exe hostname -I`, then re-run `add`. See *NAT IP refresh* above.
4. **Test locally first.** `Test-NetConnection localhost -Port 3000` from
   Windows isolates the port proxy from the firewall. If that succeeds but a
   remote test fails, the problem is the firewall or the network profile.

**`Could not determine the WSL IPv4 address. Start WSL and try again.`**

WSL is not running or has no IPv4 address. Start it with `wsl` and retry.

**`Run PowerShell as Administrator.`**

You passed `--no-elevate`, or the session is not interactive so UAC cannot
prompt. Either drop the flag, or reopen PowerShell as Administrator.

**`Elevation was declined. Run PowerShell as Administrator instead.`**

The UAC prompt was cancelled, or the wrong credentials were supplied. Nothing was
changed. Retry and approve the prompt, or start an elevated shell yourself.

**`Could not request elevation. Run PowerShell as Administrator instead.`**

Windows could not display a UAC prompt at all. This happens over SSH, in a
container, or from a service. Run the command from an elevated interactive shell,
or schedule it to run with highest privileges and pass `--no-elevate`.

**`netsh failed to create the TCP port proxy.`**

Usually the IP Helper service (`iphlpsvc`) is stopped; `portproxy` depends on it.
Check with `Get-Service iphlpsvc`.

**`list` shows `Missing proxy`.**

The firewall rule survived but the port-proxy rule did not, which typically
happens after a restart. Re-run `add <port>`.

**Changes appear to have no effect.**

You may be running a stale copy. `WslPort.ps1 --version` prints the resolved
script path, its last-modified time, and its SHA256 hash. Compare that against
the file you edited.

---

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck
Invoke-Pester C:\opt\tests\WslPort.Tests.ps1 -Output Detailed
```

The suite mocks `wsl.exe`, `netsh.exe`, and the firewall cmdlets, so it makes no
system changes and needs no elevation.

Windows PowerShell 5.1 and PowerShell 7 read different module paths, so install
Pester separately in each host you want to test under.
