# Product Requirements Document: WslPort PowerShell Utility

## 1. Product Summary

**Product name:** `WslPort.ps1`  
**Current target version:** `1.4.0`  
**Platform:** Windows 10/11 with WSL 2 using NAT networking  
**Shell compatibility:** Windows PowerShell 5.1 and PowerShell 7+  
**Primary user:** A Windows/WSL developer who needs to expose TCP services running inside a NAT-based WSL instance to other devices on the local LAN.

`WslPort.ps1` is a small command-line PowerShell utility that manages Windows TCP port-proxy rules and matching Windows Firewall rules for services running inside WSL 2.

The utility must support adding, listing, removing, and clearing exposed ports. It must also provide built-in help and version diagnostics.

---

## 2. Problem Statement

When WSL 2 uses NAT networking, the Linux instance receives a private virtual IP address that is not directly reachable from other devices on the physical LAN.

A Windows host can expose selected WSL TCP ports by:

1. Creating a Windows `netsh interface portproxy` rule.
2. Listening on the Windows host at `0.0.0.0:<port>`.
3. Forwarding traffic to the current WSL IPv4 address at the same port.
4. Creating a Windows Firewall rule that allows inbound TCP traffic from the local subnet.

Doing this manually is repetitive and error-prone. WSL's NAT IP may also change after Windows or WSL restarts, requiring the proxy rule to be refreshed.

---

## 3. Goals

The utility must:

- Expose a selected WSL TCP port through the Windows host.
- Refresh an existing port rule when the WSL NAT IP changes.
- List all ports managed by the utility.
- Remove one managed port.
- Remove all ports managed by the utility.
- Create and remove corresponding Windows Firewall rules.
- Limit firewall access to the local subnet.
- Support `--help`, `-h`, `--version`, and `-v`.
- Work in Windows PowerShell 5.1 and PowerShell 7+.
- Produce clear success and error messages.
- Avoid modifying unrelated port-proxy or firewall rules.

---

## 4. Non-Goals

The utility will not:

- Support UDP forwarding.
- Configure WSL bridged or mirrored networking.
- Assign WSL a DHCP address from the physical LAN.
- Modify router settings.
- Create public Internet port forwarding.
- Manage Linux firewall rules.
- Start or configure the service inside WSL.
- Automatically run after every reboot in the initial implementation.
- Remove port-proxy rules that were not created or tracked by this utility.

---

## 5. Command-Line Interface

### 5.1 General syntax

```powershell
WslPort.ps1 <command> [arguments]
```

Running the script without arguments must display help and exit successfully.

### 5.2 Supported commands

#### List managed ports

```powershell
WslPort.ps1 list
```

Displays all ports managed by the utility.

Expected columns:

- `Port`
- `Status`
- `Listen`
- `Target`

Example:

```text
Port Status Listen         Target
---- ------ ------         ------
3000 Active 0.0.0.0:3000   172.28.45.10:3000
8080 Active 0.0.0.0:8080   172.28.45.10:8080
```

If the firewall rule exists but the port-proxy rule is missing:

```text
Port Status        Listen Target
---- ------        ------ ------
3000 Missing proxy -      -
```

If no managed ports exist:

```text
No managed WSL ports are exposed.
```

`list` must not require administrator privileges.

---

#### Add or refresh a port

```powershell
WslPort.ps1 add <port>
```

Example:

```powershell
WslPort.ps1 add 3000
```

Behavior:

1. Validate that `<port>` is an integer from `1` through `65535`, then obtain
   administrator privileges, requesting elevation if necessary (see section 8).
2. Determine the current WSL IPv4 address, in the original user's context.
3. Continue as the elevated process.
4. Delete any existing `v4tov4` proxy using:
   - listen address `0.0.0.0`
   - listen port `<port>`
5. Create a new TCP port-proxy rule:
   - listen address: `0.0.0.0`
   - listen port: `<port>`
   - connect address: current WSL IPv4 address
   - connect port: `<port>`
6. Remove any prior firewall rule managed by this utility for that port.
7. Create a Windows Firewall inbound rule:
   - protocol: TCP
   - local port: `<port>`
   - action: Allow
   - profile: Private
   - remote address: `LocalSubnet`
8. Print the mapping.

Example output:

```text
Added TCP 3000: 0.0.0.0:3000 -> 172.28.45.10:3000
The WSL service must listen on 0.0.0.0:3000
```

Running `add` for an already-managed port must refresh the mapping instead of failing.

---

#### Remove one port

```powershell
WslPort.ps1 remove <port>
```

Example:

```powershell
WslPort.ps1 remove 3000
```

Behavior:

1. Require administrator privileges.
2. Validate the port.
3. Delete the matching Windows port-proxy rule.
4. Delete the matching managed Windows Firewall rule.
5. Do not fail if either rule is already absent.
6. Print a success message.

Example output:

```text
Removed TCP port 3000.
```

---

#### Clear all managed ports

```powershell
WslPort.ps1 clear
```

Behavior:

1. Require administrator privileges.
2. Discover all ports managed by the utility.
3. Remove the matching Windows port-proxy rule for each port.
4. Remove the matching Windows Firewall rule for each port.
5. Do not remove unrelated port-proxy rules.
6. Print the number of managed ports removed.

Example output:

```text
Removed 3 managed WSL port(s).
```

If none exist:

```text
Removed 0 managed WSL port(s).
```

---

#### Help

```powershell
WslPort.ps1 --help
WslPort.ps1 -h
WslPort.ps1 help
WslPort.ps1 /?
```

Behavior:

- Display usage, commands, options, examples, and notes.
- Exit with code `0`.
- Must work without administrator privileges.
- Must not attempt to initialize WSL or inspect firewall rules.

---

#### Version diagnostics

```powershell
WslPort.ps1 --version
WslPort.ps1 -v
WslPort.ps1 version
```

Minimum output:

```text
WslPort.ps1 1.3.0
Script: C:\opt\WslPort.ps1
Modified: <timestamp>
SHA256: <hash>
PowerShell: <version>
Windows: <edition and build>
WSL:
  <output from wsl.exe --version>
```

Requirements:

- Must work without administrator privileges.
- If Windows version details cannot be retrieved, print `Windows: unavailable`.
- If WSL version details cannot be retrieved, print `WSL: unavailable` or `WSL: version information unavailable`.
- Failures in diagnostic collection must not terminate the command.

---

## 6. Managed Resource Naming

Windows Firewall rules created by the utility must use this exact naming pattern:

```text
WSL Port Proxy TCP <port>
```

Example:

```text
WSL Port Proxy TCP 3000
```

For backward compatibility, cleanup and discovery should also recognize legacy firewall rules named:

```text
WSL TCP <port>
```

The new utility must not create new legacy-name rules.

---

## 7. WSL IP Detection

The utility must determine the current WSL IPv4 address by executing:

```powershell
wsl.exe hostname -I
```

The command may return multiple addresses.

The utility must:

- Select the first valid IPv4 address.
- Ignore IPv6 addresses.
- Ignore extra whitespace.
- Return a clear error if no IPv4 address is found.

Error message:

```text
Could not determine the WSL IPv4 address. Start WSL and try again.
```

The initial version may use the default WSL distribution.

Optional future enhancement:

```powershell
WslPort.ps1 add 3000 --distro Ubuntu
```

This is not required for version `1.3.0`.

---

## 8. Administrator Requirements

The following commands require elevation:

- `add`
- `remove`
- `clear`

The following commands must not require elevation:

- `list`
- `--help`
- `--version`

### 8.1 Automatic elevation (version 1.4.0)

Version `1.3.0` required the user to relaunch PowerShell themselves. As of
`1.4.0` the utility must request elevation on their behalf.

When an elevation-requiring command is run from an unelevated shell, the utility
must relaunch itself elevated using:

```powershell
Start-Process -Verb RunAs -WindowStyle Hidden -Wait -PassThru
```

Requirements:

- `Start-Process -Verb RunAs` is the only permitted mechanism. The utility must
  not collect a password itself, and must not attempt to bypass or reconfigure
  UAC.
- `-Credential` must not be used for elevation. It is in a parameter set that is
  mutually exclusive with `-Verb`, and a process launched with `-Credential`
  still receives a filtered token under UAC.
- What the user sees is determined by UAC policy, not by the utility. A
  split-token administrator with `ConsentPromptBehaviorAdmin = 0` is elevated
  silently; a standard user with `ConsentPromptBehaviorUser = 3` is prompted for
  administrator credentials. Both outcomes are correct.
- The relaunch must use the same PowerShell host that is currently running,
  resolved via `(Get-Process -Id $PID).Path`.

### 8.2 Argument validation precedes elevation

Argument count and port validity must be checked **before** elevation is
requested, so that an unsatisfiable command never raises a prompt:

```text
WslPort.ps1 add          -> Usage: WslPort.ps1 add <port>
WslPort.ps1 add 70000    -> Port must be an integer between 1 and 65535.
```

Unknown commands must likewise never trigger elevation.

### 8.3 Output and exit codes

Because `-Verb` excludes `-RedirectStandardOutput`, the elevated child cannot
stream back directly. The utility must therefore:

- Pass the child an internal `--output-file <path>` argument.
- Have the child write all of its output to that file with an explicit UTF-8
  encoding. Windows PowerShell 5.1's bare redirection operators default to
  UTF-16LE, so the encoding must not be left implicit.
- Have the parent replay that file into the original console, so output appears
  where the user typed the command rather than in a transient window.
- Delete the file afterward, even on failure.
- Return the child's real exit code via `-PassThru`.

The parent must print a short notice such as `Requesting administrator
privileges...` before relaunching.

### 8.4 WSL address resolution across accounts

WSL distributions are per-user. When a standard user elevates, the child runs
under the administrator's account, which may have no WSL installation.

For `add`, the unelevated parent must therefore resolve the WSL IPv4 address in
its own context and pass it to the child as an internal `--wsl-ip <address>`
argument. A failure to resolve the address must be reported before any elevation
prompt is raised.

### 8.5 Suppressing elevation

The utility must support a public `--no-elevate` flag which disables
self-elevation and restores the `1.3.0` behavior:

```text
Run PowerShell as Administrator.
```

`--no-elevate` serves two purposes:

- It lets automation opt out of an interactive prompt.
- It is passed to every relaunched child as a recursion guard, so that a host
  where `EnableLUA = 0` makes `RunAs` a no-op fails once instead of looping.

Elevation must also be skipped, with the same message, when
`[Environment]::UserInteractive` is false, because UAC cannot prompt in a
headless session.

### 8.6 Elevation failures

A declined or cancelled prompt surfaces as a `Win32Exception` with
`NativeErrorCode 1223`. It must be reported as:

```text
Elevation was declined. Run PowerShell as Administrator instead.
```

Any other failure to launch the elevated process must be reported as:

```text
Could not request elevation. Run PowerShell as Administrator instead.
```

Raw COM or shell-execute errors must not reach the user. Both cases exit
non-zero.

---

## 9. Input Validation

Valid ports:

```text
1 through 65535
```

Invalid inputs include:

- Missing port
- Port `0`
- Port greater than `65535`
- Negative values
- Decimal values
- Non-numeric strings
- Multiple port values

Expected error:

```text
Port must be an integer between 1 and 65535.
```

Command-specific usage errors:

```text
Usage: WslPort.ps1 add <port>
Usage: WslPort.ps1 remove <port>
Usage: WslPort.ps1 list
Usage: WslPort.ps1 clear
```

Unknown command error:

```text
Unknown command '<command>'. Run WslPort.ps1 --help.
```

---

## 10. Compatibility Requirements

The script must parse and run in:

- Windows PowerShell 5.1
- PowerShell 7.x

Avoid syntax or APIs that are unavailable in Windows PowerShell 5.1.

The implementation must not use:

- PowerShell classes that require newer language versions.
- Ternary expressions.
- Null-coalescing operators.
- Pipeline chaining operators.
- Direct piping from a `foreach (...) {}` language statement.

This syntax is invalid and must never appear:

```powershell
foreach ($item in $items) {
    $item
} | Format-Table
```

Instead:

```powershell
$rows = @()

foreach ($item in $items) {
    $rows += $item
}

$rows | Format-Table
```

---

## 11. Security Requirements

- Firewall rules must use `RemoteAddress LocalSubnet`.
- Firewall rules must use the `Private` profile.
- The utility must not create an `Any`-source firewall rule.
- The utility must not configure router or Internet exposure.
- The script must state that the Linux service must listen on `0.0.0.0:<port>`.
- Only TCP is supported because Windows `portproxy` does not provide UDP forwarding.
- `clear` must only remove resources identified as managed by this utility.

---

## 12. Port-Proxy Behavior

The utility must use:

```powershell
netsh.exe interface portproxy
```

Add format:

```powershell
netsh.exe interface portproxy add v4tov4 `
    listenaddress=0.0.0.0 `
    listenport=<port> `
    connectaddress=<wsl-ip> `
    connectport=<port>
```

Delete format:

```powershell
netsh.exe interface portproxy delete v4tov4 `
    listenaddress=0.0.0.0 `
    listenport=<port>
```

List format:

```powershell
netsh.exe interface portproxy show v4tov4
```

The utility must check the exit code after adding a proxy rule.

On failure:

```text
netsh failed to create the TCP port proxy.
```

---

## 13. Error Handling

The script should use:

```powershell
$ErrorActionPreference = "Stop"
```

Expected failures should produce concise, actionable messages.

The script must avoid emitting large raw stack traces for normal validation errors where practical.

Recommended top-level structure:

```powershell
try {
    # dispatch command
}
catch {
    Write-Error $_.Exception.Message
    exit 1
}
```

Successful commands must exit with code `0`.

Failed commands must exit with a nonzero code.

---

## 14. Required Functions

Recommended functions:

```text
Show-Help
Show-Version
Assert-Administrator
ConvertTo-ValidPort
Get-WslIPv4
Get-ManagedPorts
Get-PortProxyEntries
Remove-ManagedFirewallRules
Show-WslPorts
Add-WslPort
Remove-WslPort
Clear-WslPorts
```

Functions should have one clear responsibility.

---

## 15. Acceptance Criteria

### Help

- [ ] `WslPort.ps1 --help` displays help.
- [ ] `WslPort.ps1 -h` displays help.
- [ ] Running without arguments displays help.
- [ ] Help exits successfully.
- [ ] Help does not require elevation.

### Version

- [ ] `WslPort.ps1 --version` displays script version.
- [ ] `WslPort.ps1 -v` displays script version.
- [ ] Output includes script path.
- [ ] Output includes PowerShell version.
- [ ] Output includes Windows version or an unavailable message.
- [ ] Output includes WSL version or an unavailable message.
- [ ] Version diagnostics do not require elevation.

### Add

- [ ] `add 3000` creates a `v4tov4` port-proxy rule.
- [ ] The listener is `0.0.0.0:3000`.
- [ ] The target is the current WSL IPv4 address on port `3000`.
- [ ] A Private-profile TCP firewall rule is created.
- [ ] The firewall rule is limited to `LocalSubnet`.
- [ ] Running `add 3000` again refreshes the target IP.
- [ ] Invalid ports fail with a clear message.
- [ ] Running without elevation requests elevation and then succeeds.

### Elevation

- [ ] `add`, `remove`, and `clear` self-elevate from an unelevated shell.
- [ ] Elevated output appears in the original console, not a separate window.
- [ ] The child's exit code reaches the calling shell.
- [ ] The temporary capture file is deleted afterward.
- [ ] `list`, `--help`, and `--version` never request elevation.
- [ ] Invalid arguments fail before any elevation prompt.
- [ ] An unknown command never requests elevation.
- [ ] `--no-elevate` restores the `Run PowerShell as Administrator.` behavior.
- [ ] A relaunched child never attempts to elevate again.
- [ ] `add` resolves the WSL address before elevating and passes it to the child.
- [ ] A declined prompt reports `Elevation was declined.` and exits non-zero.
- [ ] Running from an already-elevated shell does not spawn a second process.

### List

- [ ] `list` displays managed ports.
- [ ] Active rules show listener and target.
- [ ] Missing proxy rules show `Missing proxy`.
- [ ] An empty state prints a friendly message.
- [ ] `list` does not require elevation.
- [ ] Unrelated firewall rules are not displayed.

### Remove

- [ ] `remove 3000` deletes the matching proxy.
- [ ] `remove 3000` deletes the matching firewall rule.
- [ ] Removing an already-absent port does not crash.
- [ ] Removing one port does not affect other ports.

### Clear

- [ ] `clear` removes all managed proxy rules.
- [ ] `clear` removes all managed firewall rules.
- [ ] `clear` preserves unrelated proxy rules.
- [ ] `clear` preserves unrelated firewall rules.
- [ ] `clear` reports how many ports were removed.

### Compatibility

- [ ] Script parses in Windows PowerShell 5.1.
- [ ] Script parses in PowerShell 7+.
- [ ] No empty-pipeline parser errors occur.
- [ ] No commands rely on PowerShell 7-only syntax.

---

## 16. Manual Test Plan

Run PowerShell as Administrator unless the test says otherwise.

### Syntax validation

```powershell
$tokens = $null
$errors = $null

[System.Management.Automation.Language.Parser]::ParseFile(
    "C:\opt\WslPort.ps1",
    [ref]$tokens,
    [ref]$errors
) | Out-Null

$errors
```

Expected: no output.

### Help tests

```powershell
WslPort.ps1
WslPort.ps1 --help
WslPort.ps1 -h
```

Expected: help text, no error.

### Version tests

```powershell
WslPort.ps1 --version
WslPort.ps1 -v
```

Expected: version and environment diagnostics.

### Start a test service inside WSL

```bash
python3 -m http.server 3000 --bind 0.0.0.0
```

### Add test

```powershell
WslPort.ps1 add 3000
netsh interface portproxy show v4tov4
Get-NetFirewallRule -DisplayName "WSL Port Proxy TCP 3000"
```

Expected:

- Proxy listens on `0.0.0.0:3000`.
- Target is the WSL IPv4 address.
- Firewall rule exists.

### Connectivity test

From Windows:

```powershell
Test-NetConnection localhost -Port 3000
```

From another LAN computer:

```powershell
Test-NetConnection <windows-lan-ip> -Port 3000
```

Expected: TCP test succeeds.

### List test

```powershell
WslPort.ps1 list
```

Expected: port `3000` appears as active.

### Refresh test

```powershell
wsl --shutdown
wsl
WslPort.ps1 add 3000
WslPort.ps1 list
```

Expected: target updates to the new WSL address.

### Remove test

```powershell
WslPort.ps1 remove 3000
WslPort.ps1 list
```

Expected: port no longer appears.

### Clear test

```powershell
WslPort.ps1 add 3000
WslPort.ps1 add 8080
WslPort.ps1 clear
WslPort.ps1 list
```

Expected: no managed ports remain.

---

## 17. Automated Test Recommendations

Use Pester where possible.

Mock:

- `wsl.exe`
- `netsh.exe`
- `Get-NetFirewallRule`
- `New-NetFirewallRule`
- `Remove-NetFirewallRule`
- `Get-CimInstance`

Recommended test files:

```text
tests/
  WslPort.Help.Tests.ps1
  WslPort.Version.Tests.ps1
  WslPort.Validation.Tests.ps1
  WslPort.List.Tests.ps1
  WslPort.Add.Tests.ps1
  WslPort.Remove.Tests.ps1
  WslPort.Clear.Tests.ps1
```

Key automated scenarios:

- No arguments.
- Help aliases.
- Version aliases.
- Unknown commands.
- Missing port argument.
- Invalid ports.
- WSL returns one IPv4 address.
- WSL returns multiple addresses.
- WSL returns only IPv6.
- Existing proxy refresh.
- Legacy firewall-rule discovery.
- Missing proxy with existing managed firewall rule.
- Clear preserves unrelated resources.
- Administrator check failure.

---

## 18. Deliverables

Codex should produce:

```text
WslPort.ps1
README.md
tests/
  WslPort.Tests.ps1
```

### `WslPort.ps1`

The production script implementing this PRD.

### `README.md`

Must include:

- Purpose
- Requirements
- Installation
- Execution-policy note
- Commands
- Examples
- Security behavior
- NAT IP refresh behavior
- TCP-only limitation
- Troubleshooting

### Tests

Pester tests for command parsing, validation, and resource-management behavior.

---

## 19. Installation Instructions for README

Recommended installation:

```powershell
New-Item -ItemType Directory -Path "C:\opt" -Force | Out-Null
Copy-Item ".\WslPort.ps1" "C:\opt\WslPort.ps1" -Force
Unblock-File "C:\opt\WslPort.ps1"
```

Add `C:\opt` to `PATH` separately if desired.

Confirm the command source:

```powershell
Get-Command WslPort.ps1 | Select-Object Source
```

Confirm the installed version:

```powershell
WslPort.ps1 --version
```

The script must include the source path in `--version` output to make stale-copy troubleshooting easier.

---

## 20. Implementation Notes for Codex

- Treat this PRD as the source of truth.
- Produce a complete replacement script, not a patch fragment.
- Validate the script with the PowerShell parser before finalizing.
- Avoid the invalid `foreach { } | ...` construct.
- Preserve Windows PowerShell 5.1 compatibility.
- Keep functions small and readable.
- Use explicit exit codes.
- Do not change unrelated system networking configuration.
- Do not add automatic scheduled tasks or services in version `1.3.0`.
- Do not expose UDP.
- Do not use third-party dependencies.
