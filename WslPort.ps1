# WslPort.ps1
# Version 1.4.0 - expose TCP ports from NAT-based WSL 2 to the Windows LAN.
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.
# See PRD-WslPort.md for the behavioral contract.

$ErrorActionPreference = "Stop"

# PowerShell 7.3+ can turn a non-zero native exit code into a terminating error.
# netsh returns non-zero for a no-op delete, which is an expected, harmless case,
# so opt out explicitly rather than depending on the host default.
if (Test-Path variable:PSNativeCommandUseErrorActionPreference) {
    $PSNativeCommandUseErrorActionPreference = $false
}

$ScriptVersion    = "1.4.0"
$RulePrefix       = "WSL Port Proxy TCP"
$LegacyRulePrefix = "WSL TCP"

# Commands that change machine-wide networking state and therefore need
# elevation. Kept in one place so the elevation gate and the dispatcher agree.
$ElevatedCommands = @("add", "remove", "clear")


function Invoke-NativeCommand {
    <#
        Runs a native executable and returns its stdout lines plus exit code.

        Windows PowerShell 5.1 converts native stderr into a terminating
        RemoteException while $ErrorActionPreference is "Stop", even when stderr
        is redirected. Dropping to "Continue" for the duration of the call keeps
        expected failures (WSL not running, no such portproxy rule) reportable
        instead of fatal.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [string[]]$Arguments = @(),

        # wsl.exe emits its own messages as UTF-16LE. Without this the output
        # decodes as "W S L   v e r s i o n" with interleaved NUL bytes.
        [switch]$Utf16Output
    )

    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"

    $previousEncoding = $null
    $encodingChanged = $false

    if ($Utf16Output) {
        try {
            $previousEncoding = [Console]::OutputEncoding
            [Console]::OutputEncoding = [System.Text.Encoding]::Unicode
            $encodingChanged = $true
        }
        catch {
            # No console attached (ISE, some hosts). Continue with raw output.
            $encodingChanged = $false
        }
    }

    $output = @()
    $exitCode = -1

    try {
        $global:LASTEXITCODE = 0
        $output = @(& $FilePath @Arguments 2>$null)
        $exitCode = $LASTEXITCODE
    }
    catch {
        # Executable missing, or the host still surfaced stderr as an error.
        $output = @()
        $exitCode = -1
    }
    finally {
        if ($encodingChanged) {
            try {
                [Console]::OutputEncoding = $previousEncoding
            }
            catch {
                # Best effort; nothing actionable if the restore fails.
            }
        }

        $ErrorActionPreference = $previousPreference
    }

    return [pscustomobject]@{
        Output   = $output
        ExitCode = $exitCode
    }
}

function Show-Help {
    @"
WslPort.ps1

Expose TCP ports from NAT-based WSL to your Windows LAN.

USAGE
  WslPort.ps1 list
  WslPort.ps1 add <port>
  WslPort.ps1 remove <port>
  WslPort.ps1 clear
  WslPort.ps1 --help
  WslPort.ps1 --version

COMMANDS
  list           List ports managed by this script.
  add <port>     Add or refresh one TCP port proxy.
  remove <port>  Remove one TCP port proxy.
  clear          Remove every proxy managed by this script.

OPTIONS
  --no-elevate   Never request elevation; fail instead. For automation.

HELP
  --help, -h     Display this help.
  --version, -v  Display script and environment versions.

EXAMPLES
  WslPort.ps1 list
  WslPort.ps1 add 3000
  WslPort.ps1 remove 3000
  WslPort.ps1 clear

NOTES
  add, remove, and clear need administrator rights and will request them.
  Windows UAC decides whether you are prompted for consent or a password.
  Your WSL service must listen on 0.0.0.0:<port>.
  Run add again if the WSL NAT address changes.
  Firewall rules use the Private profile and allow LocalSubnet only.
  If the LAN adapter is classified Public or Domain, the rule will not apply.
  Only TCP is supported; Windows portproxy cannot forward UDP.
"@
}

function Show-Version {
    Write-Host "WslPort.ps1 $ScriptVersion"

    $scriptPath = $PSCommandPath

    if (-not $scriptPath) {
        $scriptPath = $MyInvocation.MyCommand.Path
    }

    if ($scriptPath) {
        Write-Host "Script: $scriptPath"
    }
    else {
        Write-Host "Script: unavailable"
    }

    try {
        $item = Get-Item -LiteralPath $scriptPath
        Write-Host "Modified: $($item.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))"
    }
    catch {
        Write-Host "Modified: unavailable"
    }

    try {
        $hash = Get-FileHash -LiteralPath $scriptPath -Algorithm SHA256
        Write-Host "SHA256: $($hash.Hash)"
    }
    catch {
        Write-Host "SHA256: unavailable"
    }

    Write-Host "PowerShell: $($PSVersionTable.PSVersion)"

    try {
        $windows = Get-CimInstance Win32_OperatingSystem
        Write-Host "Windows: $($windows.Caption) build $($windows.BuildNumber)"
    }
    catch {
        Write-Host "Windows: unavailable"
    }

    try {
        $wsl = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("--version") -Utf16Output
        $lines = @()

        foreach ($line in $wsl.Output) {
            $text = ([string]$line).Trim([char]0, ' ', "`t", "`r")

            if ($text) {
                $lines += $text
            }
        }

        if ($wsl.ExitCode -eq 0 -and $lines.Count -gt 0) {
            Write-Host "WSL:"

            foreach ($line in $lines) {
                Write-Host "  $line"
            }
        }
        else {
            Write-Host "WSL: version information unavailable"
        }
    }
    catch {
        Write-Host "WSL: unavailable"
    }
}

function Test-Administrator {
    <#
        True only when the current token is actually elevated.

        A split-token administrator carries the Administrators SID marked
        "use for deny only", and IsInRole correctly reports $false for it. That
        is the behavior we want: membership is not elevation.
    #>
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)

    return $principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

function Assert-Administrator {
    if (-not (Test-Administrator)) {
        throw "Run PowerShell as Administrator."
    }
}

function Test-CommandRequiresElevation {
    param([string]$Command)

    return $ElevatedCommands -contains $Command
}

function ConvertTo-ValidPort {
    param([string]$Value)

    $result = 0

    if (
        -not [int]::TryParse($Value, [ref]$result) -or
        $result -lt 1 -or
        $result -gt 65535
    ) {
        throw "Port must be an integer between 1 and 65535."
    }

    return $result
}

function Get-WslIPv4 {
    $wsl = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("hostname", "-I")

    foreach ($token in (($wsl.Output -join " ") -split '\s+')) {
        # Pre-filter to a dotted quad: [ipaddress]::TryParse("3000") succeeds
        # as 0.0.11.184 on .NET Framework, and IPv6 must be ignored entirely.
        if ($token -notmatch '^\d{1,3}(\.\d{1,3}){3}$') {
            continue
        }

        $address = $null

        if (-not [System.Net.IPAddress]::TryParse($token, [ref]$address)) {
            continue
        }

        if ($address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
            continue
        }

        if ($address.ToString().StartsWith("127.")) {
            continue
        }

        return $address.ToString()
    }

    throw "Could not determine the WSL IPv4 address. Start WSL and try again."
}

function Get-PortProxyEntries {
    $entries = @()

    $netsh = Invoke-NativeCommand `
        -FilePath "netsh.exe" `
        -Arguments @("interface", "portproxy", "show", "v4tov4")

    foreach ($line in $netsh.Output) {
        if ($line -match '^\s*(\S+)\s+(\d+)\s+(\S+)\s+(\d+)\s*$') {
            $listenAddress = $Matches[1]

            # netsh renders an all-interfaces listener as "*" in some builds.
            if ($listenAddress -eq "*") {
                $listenAddress = "0.0.0.0"
            }

            $entries += [pscustomobject]@{
                ListenAddress  = $listenAddress
                ListenPort     = [int]$Matches[2]
                ConnectAddress = $Matches[3]
                ConnectPort    = [int]$Matches[4]
            }
        }
    }

    return $entries
}

function Get-ManagedFirewallRules {
    # Two targeted queries; enumerating every firewall rule is far slower.
    $rules = @()
    $failures = 0

    foreach ($prefix in @($RulePrefix, $LegacyRulePrefix)) {
        try {
            $rules += @(
                Get-NetFirewallRule -DisplayName "$prefix *" -ErrorAction Stop
            )
        }
        catch [Microsoft.PowerShell.Cmdletization.Cim.CimJobException] {
            # No rule matched the wildcard. That is an empty result, not a fault.
        }
        catch {
            $failures++
        }
    }

    if ($failures -eq 2) {
        throw "Could not query Windows Firewall rules. Check that the Windows Defender Firewall service is running."
    }

    return $rules
}

function Get-ManagedPorts {
    $ports = @()

    $patterns = @(
        "^$([regex]::Escape($RulePrefix))\s+(\d+)$",
        "^$([regex]::Escape($LegacyRulePrefix))\s+(\d+)$"
    )

    foreach ($rule in (Get-ManagedFirewallRules)) {
        foreach ($pattern in $patterns) {
            if ($rule.DisplayName -match $pattern) {
                $ports += [int]$Matches[1]
                break
            }
        }
    }

    return @($ports | Sort-Object -Unique)
}

function Remove-ManagedFirewallRules {
    param([int]$Port)

    foreach ($name in @("$RulePrefix $Port", "$LegacyRulePrefix $Port")) {
        Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction SilentlyContinue
    }
}

function Remove-PortProxy {
    param([int]$Port)

    # A no-op delete returns exit code 1 ("The system cannot find the file
    # specified."). That is expected, so the result is deliberately ignored.
    Invoke-NativeCommand `
        -FilePath "netsh.exe" `
        -Arguments @(
            "interface", "portproxy", "delete", "v4tov4",
            "listenaddress=0.0.0.0",
            "listenport=$Port"
        ) | Out-Null
}

function Show-WslPorts {
    $ports = @(Get-ManagedPorts)

    if ($ports.Count -eq 0) {
        Write-Host "No managed WSL ports are exposed."
        return
    }

    $proxies = @(Get-PortProxyEntries)
    $rows = @()

    foreach ($port in $ports) {
        $proxy = $null

        foreach ($entry in $proxies) {
            if ($entry.ListenAddress -eq "0.0.0.0" -and $entry.ListenPort -eq $port) {
                $proxy = $entry
                break
            }
        }

        if ($proxy) {
            $status = "Active"
            $listen = "$($proxy.ListenAddress):$($proxy.ListenPort)"
            $target = "$($proxy.ConnectAddress):$($proxy.ConnectPort)"
        }
        else {
            $status = "Missing proxy"
            $listen = "-"
            $target = "-"
        }

        $rows += [pscustomobject]@{
            Port   = $port
            Status = $status
            Listen = $listen
            Target = $target
        }
    }

    $rows | Format-Table -AutoSize
}

function Add-WslPort {
    param(
        [int]$Port,

        # Supplied by the elevation relaunch. WSL distributions are per-user, so
        # an elevated child running as a different administrator may have no WSL
        # at all; the unelevated parent resolves the address instead.
        [string]$WslIp = ""
    )

    $wslIp = $WslIp

    if (-not $wslIp) {
        $wslIp = Get-WslIPv4
    }

    Remove-PortProxy -Port $Port

    $netsh = Invoke-NativeCommand `
        -FilePath "netsh.exe" `
        -Arguments @(
            "interface", "portproxy", "add", "v4tov4",
            "listenaddress=0.0.0.0",
            "listenport=$Port",
            "connectaddress=$wslIp",
            "connectport=$Port"
        )

    if ($netsh.ExitCode -ne 0) {
        throw "netsh failed to create the TCP port proxy."
    }

    # netsh can report success and still not register the entry; confirm it.
    $created = $null

    foreach ($entry in (Get-PortProxyEntries)) {
        if ($entry.ListenAddress -eq "0.0.0.0" -and $entry.ListenPort -eq $Port) {
            $created = $entry
            break
        }
    }

    if (-not $created) {
        throw "netsh failed to create the TCP port proxy."
    }

    Remove-ManagedFirewallRules -Port $Port

    New-NetFirewallRule `
        -DisplayName "$RulePrefix $Port" `
        -Direction Inbound `
        -Action Allow `
        -Protocol TCP `
        -LocalPort $Port `
        -Profile Private `
        -RemoteAddress LocalSubnet | Out-Null

    Write-Host "Added TCP ${Port}: 0.0.0.0:$Port -> ${wslIp}:$Port"
    Write-Host "The WSL service must listen on 0.0.0.0:$Port"
}

function Remove-WslPort {
    param([int]$Port)

    Remove-PortProxy -Port $Port
    Remove-ManagedFirewallRules -Port $Port

    Write-Host "Removed TCP port $Port."
}

function Clear-WslPorts {
    # Only ports discovered through this utility's firewall rules are touched,
    # so unrelated portproxy entries survive.
    $ports = @(Get-ManagedPorts)

    foreach ($port in $ports) {
        Remove-PortProxy -Port $port
        Remove-ManagedFirewallRules -Port $port
    }

    Write-Host "Removed $($ports.Count) managed WSL port(s)."
}

function Get-CommandName {
    param([string[]]$Arguments = @())

    if ($Arguments.Count -eq 0) {
        return ""
    }

    return ([string]$Arguments[0]).ToLowerInvariant()
}

function Assert-CommandArguments {
    <#
        Validates argument count and port syntax for one command.

        The elevation gate calls this before requesting elevation so that
        "WslPort.ps1 add" or "add 70000" fails immediately instead of raising a
        UAC prompt for a command that cannot succeed.
    #>
    param(
        [string]$Command,
        [string[]]$Arguments = @()
    )

    switch ($Command) {
        "list" {
            if ($Arguments.Count -ne 1) {
                throw "Usage: WslPort.ps1 list"
            }
        }

        "clear" {
            if ($Arguments.Count -ne 1) {
                throw "Usage: WslPort.ps1 clear"
            }
        }

        "add" {
            if ($Arguments.Count -ne 2) {
                throw "Usage: WslPort.ps1 add <port>"
            }

            ConvertTo-ValidPort ([string]$Arguments[1]) | Out-Null
        }

        "remove" {
            if ($Arguments.Count -ne 2) {
                throw "Usage: WslPort.ps1 remove <port>"
            }

            ConvertTo-ValidPort ([string]$Arguments[1]) | Out-Null
        }

        default {
            throw "Unknown command '$Command'. Run WslPort.ps1 --help."
        }
    }
}

function Invoke-WslPortCommand {
    param(
        [string[]]$Arguments = @(),
        [string]$WslIp = ""
    )

    if ($Arguments.Count -eq 0) {
        Show-Help
        return
    }

    $command = Get-CommandName -Arguments $Arguments

    if ($command -in @("--help", "-h", "help", "/?")) {
        Show-Help
        return
    }

    if ($command -in @("--version", "-v", "version")) {
        Show-Version
        return
    }

    if ($command -notin $ElevatedCommands -and $command -ne "list") {
        throw "Unknown command '$($Arguments[0])'. Run WslPort.ps1 --help."
    }

    Assert-CommandArguments -Command $command -Arguments $Arguments

    switch ($command) {
        "list" {
            Show-WslPorts
        }

        "add" {
            Assert-Administrator
            Add-WslPort -Port (ConvertTo-ValidPort ([string]$Arguments[1])) -WslIp $WslIp
        }

        "remove" {
            Assert-Administrator
            Remove-WslPort -Port (ConvertTo-ValidPort ([string]$Arguments[1]))
        }

        "clear" {
            Assert-Administrator
            Clear-WslPorts
        }
    }
}

function Write-ErrorLine {
    param([string]$Message)

    try {
        # One line on stderr in every host. Write-Error would append three lines
        # of CategoryInfo detail under Windows PowerShell 5.1.
        $Host.UI.WriteErrorLine($Message)
    }
    catch {
        # -ErrorAction Continue matters: under $ErrorActionPreference = "Stop"
        # a bare Write-Error is itself terminating.
        Write-Error $Message -ErrorAction Continue
    }
}

function Write-CapturedOutput {
    <#
        Writes the elevated child's output where the parent can read it.

        The encoding is pinned because Windows PowerShell 5.1's bare redirection
        operators default to UTF-16LE while PowerShell 7 uses UTF-8.
    #>
    param(
        [object[]]$Lines = @(),
        [string]$Path
    )

    $text = @()

    foreach ($line in $Lines) {
        $text += [string]$line
    }

    Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
}

function Split-InternalArguments {
    <#
        Separates the user's arguments from the flags the elevation relaunch
        adds. Returns a hashtable so callers can read each piece by name.

        --no-elevate     public; suppresses self-elevation (automation) and acts
                         as the recursion guard on the relaunched child
        --output-file    internal; where the elevated child writes its output
        --wsl-ip         internal; WSL address resolved by the unelevated parent
    #>
    param([string[]]$Arguments = @())

    $remaining = @()
    $noElevate = $false
    $outputFile = ""
    $wslIp = ""
    $index = 0

    while ($index -lt $Arguments.Count) {
        $argument = [string]$Arguments[$index]

        switch ($argument.ToLowerInvariant()) {
            "--no-elevate" {
                $noElevate = $true
            }

            "--output-file" {
                if ($index + 1 -ge $Arguments.Count) {
                    throw "--output-file requires a path."
                }

                $index++
                $outputFile = [string]$Arguments[$index]
            }

            "--wsl-ip" {
                if ($index + 1 -ge $Arguments.Count) {
                    throw "--wsl-ip requires an address."
                }

                $index++
                $wslIp = [string]$Arguments[$index]
            }

            default {
                $remaining += $argument
            }
        }

        $index++
    }

    return @{
        Arguments  = $remaining
        NoElevate  = $noElevate
        OutputFile = $outputFile
        WslIp      = $wslIp
    }
}

function Start-ElevatedSelf {
    <#
        Relaunches this script elevated and returns the child's exit code.

        Start-Process -Verb RunAs is the only supported way to elevate. UAC owns
        the prompt: a split-token administrator may be elevated silently, while a
        standard user is asked for administrator credentials. The script cannot
        and should not influence that choice.

        -Verb belongs to the UseShellExecute parameter set, which excludes
        -RedirectStandardOutput, so the child's output cannot be piped back
        directly. It writes to a temp file that this function replays into the
        caller's console instead.
    #>
    param(
        [string[]]$Arguments = @(),
        [string]$Command = ""
    )

    $scriptPath = $PSCommandPath

    if (-not $scriptPath) {
        $scriptPath = $MyInvocation.MyCommand.Path
    }

    $hostExe = (Get-Process -Id $PID).Path

    if (-not $hostExe) {
        throw "Could not determine the PowerShell host to relaunch. Run PowerShell as Administrator instead."
    }

    $outputFile = Join-Path $env:TEMP "WslPort-$([guid]::NewGuid().ToString('N')).log"

    $childArgs = @(
        "-NoProfile"
        "-ExecutionPolicy", "Bypass"
        "-File", "`"$scriptPath`""
    )

    $childArgs += $Arguments

    # --no-elevate guarantees the child never relaunches itself, even if UAC is
    # disabled and RunAs silently returns an unelevated process.
    $childArgs += @("--no-elevate", "--output-file", "`"$outputFile`"")

    if ($Command -eq "add") {
        # Resolved here, in the original user's context, because WSL is per-user.
        $childArgs += @("--wsl-ip", (Get-WslIPv4))
    }

    Write-Host "Requesting administrator privileges..."

    $exitCode = 1

    try {
        $process = Start-Process `
            -FilePath $hostExe `
            -ArgumentList $childArgs `
            -Verb RunAs `
            -WindowStyle Hidden `
            -Wait `
            -PassThru `
            -WorkingDirectory (Split-Path -Parent $scriptPath)

        $exitCode = $process.ExitCode
    }
    catch {
        # 1223 is ERROR_CANCELLED: the consent or credential prompt was
        # dismissed. Anything else here means UAC could not prompt at all, for
        # example over SSH or from a scheduled task.
        $native = -1

        if ($_.Exception -is [System.ComponentModel.Win32Exception]) {
            $native = $_.Exception.NativeErrorCode
        }

        if ($native -eq 1223) {
            throw "Elevation was declined. Run PowerShell as Administrator instead."
        }

        throw "Could not request elevation. Run PowerShell as Administrator instead."
    }
    finally {
        if (Test-Path -LiteralPath $outputFile) {
            $captured = @()

            try {
                $captured = @(Get-Content -LiteralPath $outputFile -Encoding UTF8)
            }
            catch {
                $captured = @()
            }

            foreach ($line in $captured) {
                if ($exitCode -eq 0) {
                    Write-Host $line
                }
                else {
                    Write-ErrorLine $line
                }
            }

            Remove-Item -LiteralPath $outputFile -Force -ErrorAction SilentlyContinue
        }
    }

    return $exitCode
}

function Invoke-WslPort {
    <#
        Entry point. Returns the process exit code and writes all command output
        to the host, so the return value stays a clean integer.
    #>
    param([string[]]$Arguments = @())

    $parsed = Split-InternalArguments -Arguments $Arguments
    $command = Get-CommandName -Arguments $parsed.Arguments

    # Elevated child: every stream goes to the file the parent replays.
    if ($parsed.OutputFile) {
        try {
            $captured = Invoke-WslPortCommand `
                -Arguments $parsed.Arguments `
                -WslIp $parsed.WslIp *>&1

            Write-CapturedOutput -Lines $captured -Path $parsed.OutputFile
            return 0
        }
        catch {
            Write-CapturedOutput -Lines @($_.Exception.Message) -Path $parsed.OutputFile
            return 1
        }
    }

    if ((Test-CommandRequiresElevation -Command $command) -and -not (Test-Administrator)) {
        # Reject bad input before raising a prompt the user cannot benefit from.
        Assert-CommandArguments -Command $command -Arguments $parsed.Arguments

        if ($parsed.NoElevate -or -not [Environment]::UserInteractive) {
            Assert-Administrator
        }

        return (Start-ElevatedSelf -Arguments $parsed.Arguments -Command $command)
    }

    Invoke-WslPortCommand -Arguments $parsed.Arguments -WslIp $parsed.WslIp | Out-Host
    return 0
}

# Dot-sourcing loads the functions without dispatching, which is how the Pester
# tests exercise them.
if ($MyInvocation.InvocationName -ne ".") {
    try {
        exit (Invoke-WslPort -Arguments $args)
    }
    catch {
        Write-ErrorLine $_.Exception.Message
        exit 1
    }
}
