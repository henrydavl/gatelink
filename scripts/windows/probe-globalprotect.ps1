<#
Tests whether another app can read and fill GlobalProtect's Windows window.
Nothing here ships. It only answers whether a native Windows GateLink is possible.

Run from a normal PowerShell window, not as administrator:

  powershell -NoProfile -ExecutionPolicy Bypass -File .\probe-globalprotect.ps1 -Mode Read
  powershell -NoProfile -ExecutionPolicy Bypass -File .\probe-globalprotect.ps1 -Mode Fill

-Mode Read   Changes nothing. Run once on each GlobalProtect screen, with its window open.
-Mode Fill   Needs GlobalProtect's login screen open. Puts dummy values in the fields, waits,
             then clears them. Your username will need retyping if GlobalProtect had it saved.
-PressPortalConnect
             With -Mode Fill, presses Connect on the portal screen first. Only use this if
             GlobalProtect always asks for your password, because saved details would be sent.

The script never presses the login Connect button and never sends Enter.
Output is saved next to this script. It can include your username and portal address.
#>
[CmdletBinding()]
param(
    [ValidateSet('Read', 'Fill')][string]$Mode = 'Read',
    [switch]$PressPortalConnect
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Not a real account, so an accidental submit can't count against the user's own login.
$DummyUsername = 'gatelink-probe'
$DummyPassword = 'dummyvalue'
$OutputFile = Join-Path $PSScriptRoot ('probe-output-{0}-{1}.txt' -f $Mode.ToLower(), (Get-Date -Format 'yyyyMMdd-HHmmss'))

function Say([string]$Text = '') {
    Write-Host $Text
    Add-Content -LiteralPath $OutputFile -Value $Text -Encoding UTF8
}

function Stop-Probe([string]$Reason) {
    Say "RESULT: $Reason"
    exit 2
}

function Get-GlobalProtect {
    $session = (Get-Process -Id $PID).SessionId
    $found = @(Get-Process -Name PanGPA -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    if ($found.Count -eq 0) { Stop-Probe 'PanGPA is not running in this Windows session. Start GlobalProtect and run this again.' }
    if ($found.Count -gt 1) { Stop-Probe "Found $($found.Count) PanGPA processes in this session, expected one." }

    $process = $found[0]
    $path = $null
    try { $path = $process.Path } catch { $path = $null }
    if (-not $path) { Stop-Probe 'Windows hides PanGPA from this script. It may be running as administrator, which would block a normal app.' }

    $signature = Get-AuthenticodeSignature -FilePath $path
    $signer = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '<none>' }
    Say "GlobalProtect path:    $path"
    Say "GlobalProtect version: $((Get-Item -LiteralPath $path).VersionInfo.ProductVersion)"
    Say "Signature status:      $($signature.Status)"
    Say "Signer:                $signer"
    if ($signature.Status -ne 'Valid' -or $signer -notmatch '(^|,\s*)O="?Palo Alto Networks') {
        Stop-Probe 'This PanGPA is not validly signed by Palo Alto Networks, so the script will not touch it.'
    }
    return [int]$process.Id
}

function Add-Subtree($Element, [int]$Depth, [int]$WindowIndex, $Into) {
    if ($Into.Count -ge 1000 -or $Depth -gt 30) { return }
    $Into.Add([pscustomobject]@{ Element = $Element; Depth = $Depth; WindowIndex = $WindowIndex })
    $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
    $child = $null
    try { $child = $walker.GetFirstChild($Element) } catch { return }
    while ($null -ne $child) {
        Add-Subtree $child ($Depth + 1) $WindowIndex $Into
        try { $child = $walker.GetNextSibling($child) } catch { $child = $null }
    }
}

function Get-GpItems([int]$GpId) {
    $items = New-Object 'System.Collections.Generic.List[object]'
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $GpId)
    $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)
    $index = 0
    foreach ($window in $windows) {
        Add-Subtree $window 0 $index $items
        $index++
    }
    return , $items
}

# Lists labels and capabilities only. It never asks a field for its value.
function Describe-Element($Element, [int]$Depth) {
    $indent = '  ' * $Depth
    try {
        $info = $Element.Current
        $actions = @($Element.GetSupportedPatterns() | ForEach-Object { $_.ProgrammaticName -replace 'PatternIdentifiers\.Pattern$', '' }) -join ','
        return ('{0}{1} name="{2}" id="{3}" class="{4}" password={5} enabled={6} offscreen={7} actions=[{8}]' -f
            $indent, ($info.ControlType.ProgrammaticName -replace '^ControlType\.', ''), $info.Name, $info.AutomationId,
            $info.ClassName, $info.IsPassword, $info.IsEnabled, $info.IsOffscreen, $actions)
    } catch {
        return "$indent<element went away>"
    }
}

function Test-IsPassword($Element) { try { return [bool]$Element.Current.IsPassword } catch { return $false } }
function Test-IsEdit($Element) { try { return $Element.Current.ControlType.ProgrammaticName -eq 'ControlType.Edit' } catch { return $false } }
function Test-IsButtonNamed($Element, [string]$Pattern) {
    try { return $Element.Current.ControlType.ProgrammaticName -eq 'ControlType.Button' -and $Element.Current.Name -match $Pattern } catch { return $false }
}

# The comma keeps a one-item result an array; PowerShell 5.1 would flatten it and strict mode then fails.
function Get-PasswordItems($Items) { return , @($Items | Where-Object { Test-IsPassword $_.Element }) }

# The only press in this script, and it refuses while any password field is on screen.
function Press-PortalConnect([int]$GpId) {
    $items = Get-GpItems $GpId
    if ((Get-PasswordItems $items).Count -gt 0) { Stop-Probe 'Refused to press anything: a password field is on screen.' }
    $buttons = @($items | Where-Object { Test-IsButtonNamed $_.Element '^Connect$' })
    if ($buttons.Count -ne 1) { Stop-Probe "Expected one Connect button on the portal screen, found $($buttons.Count). Open the portal screen and try again." }

    $invoke = $null
    if (-not $buttons[0].Element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) {
        Stop-Probe 'The portal Connect button cannot be pressed from another app.'
    }
    $invoke.Invoke()
    Say 'Pressed portal Connect. Waiting up to 20 seconds for the login screen.'
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        if ((Get-PasswordItems (Get-GpItems $GpId)).Count -gt 0) { return }
    }
    Stop-Probe 'The login screen did not appear within 20 seconds.'
}

# Types only after confirming GlobalProtect's field really has the focus, so a dummy value
# can't land in another window.
function Send-Keystrokes($Element, [string]$Keys, [int]$GpId) {
    try {
        $Element.SetFocus()
        Start-Sleep -Milliseconds 200
        $focused = [System.Windows.Automation.AutomationElement]::FocusedElement
        if ($null -eq $focused -or $focused.Current.ProcessId -ne $GpId -or -not [System.Windows.Automation.Automation]::Compare($focused, $Element)) {
            Say '  Did not type: the field did not get the focus.'
            return $false
        }
        [System.Windows.Forms.SendKeys]::SendWait($Keys)
        return $true
    } catch {
        Say "  Typing failed: $($_.Exception.GetType().Name)"
        return $false
    }
}

function Set-ByValue($Element, [string]$Text) {
    $pattern = $null
    try {
        if (-not $Element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
            Say '  This field offers no way to set a value.'
            return $false
        }
        if ($pattern.Current.IsReadOnly) {
            Say '  This field says it is read only.'
            return $false
        }
        $pattern.SetValue($Text)
        return $true
    } catch {
        Say "  Setting the value was refused: $($_.Exception.GetType().Name)"
        return $false
    }
}

# Answers yes or no and never prints the value. Only used on the username field.
function Test-UsernameValue($Element, [string]$Expected) {
    $pattern = $null
    try {
        if (-not $Element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) { return $false }
        return $pattern.Current.Value -ceq $Expected
    } catch {
        return $false
    }
}

# A field that ignored a set value would also ignore clearing it, so typed text is cleared by typing.
function Clear-Field($Element, [string]$Method, [int]$GpId) {
    if ($Method -ne 'keystrokes' -and (Set-ByValue $Element '')) { return $true }
    return Send-Keystrokes $Element '^a{DEL}' $GpId
}

function Get-ButtonState($Button) {
    if ($null -eq $Button) { return 'not found' }
    try { if ($Button.Current.IsEnabled) { return 'enabled' } else { return 'disabled' } } catch { return 'went away' }
}

function Show-TrayIcon {
    Say ''
    Say '--- Tray icon (not pressed)'
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $count = 0
    foreach ($class in 'Shell_TrayWnd', 'NotifyIconOverflowWindow', 'TopLevelWindowForOverflowXamlIsland') {
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ClassNameProperty, $class)
        foreach ($host_ in $root.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)) {
            foreach ($element in $host_.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)) {
                try { $name = $element.Current.Name } catch { continue }
                if ($name -match 'GlobalProtect') {
                    Say "[$class] $(Describe-Element $element 0)"
                    $count++
                }
            }
        }
    }
    if ($count -eq 0) { Say 'Not found. If the icon is in the hidden icons flyout, open the flyout and run this again.' }
}

function Show-Logs([string]$InstallFolder) {
    Say ''
    Say '--- Logs'
    $wanted = 'tunnel creation finished|Tunnel is restored|Tunnel is down|logged out of Gateway|session has ended|due to disconnection|due to idle timeout|login finished|User Authentication failure|Connected|Disconnected'
    $unsafe = 'passw|pwd|otp|token|cookie|secret'
    $folders = @($InstallFolder, (Join-Path $env:LOCALAPPDATA 'Palo Alto Networks\GlobalProtect'), (Join-Path $env:LOCALAPPDATA 'Paloaltonetworks\GlobalProtect'))
    foreach ($folder in $folders) {
        if (-not (Test-Path -LiteralPath $folder)) {
            Say "Folder not found: $folder"
            continue
        }
        $files = @()
        try {
            $files = @(Get-ChildItem -LiteralPath $folder -Filter '*.log' -File)
        } catch {
            Say "$folder`: NOT readable ($($_.Exception.GetType().Name))"
            continue
        }
        foreach ($file in $files) {
            try {
                $lines = @(Get-Content -LiteralPath $file.FullName -Tail 2000 | Where-Object { $_ -match $wanted -and $_ -notmatch $unsafe } | Select-Object -Last 15)
                Say "$($file.FullName) ($($file.Length) bytes): readable, $($lines.Count) matching lines shown"
                foreach ($line in $lines) { Say ('  ' + $line.Substring(0, [Math]::Min(200, $line.Length))) }
            } catch {
                Say "$($file.FullName): NOT readable ($($_.Exception.GetType().Name))"
            }
        }
    }
}

function Invoke-Read([int]$GpId, [string]$InstallFolder) {
    $items = Get-GpItems $GpId
    Say ''
    Say '--- GlobalProtect window'
    if ($items.Count -eq 0) {
        Say 'No window visible. Open GlobalProtect from the tray and run this again.'
    }
    foreach ($item in $items) { Say (Describe-Element $item.Element $item.Depth) }
    Show-TrayIcon
    Show-Logs $InstallFolder
    Say ''
    if ($items.Count -eq 0) {
        Say 'RESULT: GlobalProtect has no visible window. Open it and run again before drawing a conclusion.'
    } elseif ($items.Count -eq 1) {
        Say 'RESULT: The window is visible, but its contents are hidden from other apps. Check it again with the window open on the login screen.'
    } else {
        Say "RESULT: Read $($items.Count) elements. Password field on this screen: $(if ((Get-PasswordItems $items).Count -gt 0) { 'yes' } else { 'no' })."
    }
}

function Invoke-Fill([int]$GpId) {
    if ($PressPortalConnect) { Press-PortalConnect $GpId }

    # Check everything before changing anything.
    $items = Get-GpItems $GpId
    $passwords = Get-PasswordItems $items
    if ($passwords.Count -ne 1) { Stop-Probe "Expected one password field, found $($passwords.Count). Open GlobalProtect's login screen and run this again." }
    $windowItems = @($items | Where-Object { $_.WindowIndex -eq $passwords[0].WindowIndex })
    $edits = @($windowItems | Where-Object { (Test-IsEdit $_.Element) -and -not (Test-IsPassword $_.Element) })
    if ($edits.Count -ne 1) { Stop-Probe "Expected one username field beside the password field, found $($edits.Count). Nothing was changed. Send the -Mode Read output for this screen." }
    $buttons = @($windowItems | Where-Object { Test-IsButtonNamed $_.Element '^(Connect|Sign In|Log ?in)$' })
    $button = if ($buttons.Count -eq 1) { $buttons[0].Element } else { $null }

    $username = $edits[0].Element
    $password = $passwords[0].Element
    Say ''
    Say "Username field: $(Describe-Element $username 0)"
    Say "Password field: $(Describe-Element $password 0)"
    $before = Get-ButtonState $button
    Say "Login button before filling: $before"
    Say ''
    Say 'DO NOT touch the keyboard or mouse until this finishes. Filling now.'

    $usernameMethod = 'failed'
    $passwordMethod = 'failed'
    $usernameMatched = $false
    $filled = 'not reached'
    try {
        if (Set-ByValue $username $DummyUsername) { $usernameMethod = 'value' }
        $usernameMatched = Test-UsernameValue $username $DummyUsername

        # A field can accept a value and silently ignore it, so fall back to typing.
        $typeOnly = -not $usernameMatched
        if ($typeOnly) {
            if (Send-Keystrokes $username ('^a{DEL}' + $DummyUsername) $GpId) { $usernameMethod = 'keystrokes' } else { $usernameMethod = 'failed' }
            $usernameMatched = Test-UsernameValue $username $DummyUsername
        }

        if (-not $typeOnly -and (Set-ByValue $password $DummyPassword)) {
            $passwordMethod = 'value'
        } elseif (Send-Keystrokes $password $DummyPassword $GpId) {
            $passwordMethod = 'keystrokes'
        }

        Start-Sleep -Milliseconds 500
        $filled = Get-ButtonState $button
        Say 'Look at GlobalProtect now: did dots appear in the password field? Clearing in 10 seconds.'
        Start-Sleep -Seconds 10
    } finally {
        $passwordCleared = Clear-Field $password $passwordMethod $GpId
        $usernameCleared = Clear-Field $username $usernameMethod $GpId
        $usernameEmpty = Test-UsernameValue $username ''
        Start-Sleep -Milliseconds 500
        $after = Get-ButtonState $button

        Say ''
        Say "RESULT: username set by:     $usernameMethod (read back correctly: $usernameMatched)"
        Say "RESULT: password set by:     $passwordMethod (cannot be read back, so report whether dots appeared)"
        Say "RESULT: login button:        before=$before, filled=$filled, cleared=$after"
        Say "RESULT: clear requested:     username=$usernameCleared, password=$passwordCleared; username now empty: $usernameEmpty"
        Say 'Check GlobalProtect: both fields should be empty, and no login attempt should have been made.'
    }
}

# --- Start

Say "GateLink GlobalProtect probe, mode $Mode, $(Get-Date -Format 's')"
Say "Execution policy: $(Get-ExecutionPolicy)  Language mode: $($ExecutionContext.SessionState.LanguageMode)"

# Checked first: a restricted PowerShell can't run most of what follows.
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    Stop-Probe 'This PC restricts PowerShell, so the test cannot run. That is a company rule, so do not try to get around it.'
}
Say "Windows: $([Environment]::OSVersion.VersionString)  PowerShell: $($PSVersionTable.PSVersion)"
$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-Probe 'Running as administrator. Run from a normal PowerShell window, because GateLink would not have those rights.'
}

try {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
} catch {
    Stop-Probe "Could not load Windows UI Automation: $($_.Exception.GetType().Name)"
}

$gpId = Get-GlobalProtect
$installFolder = Split-Path -Parent (Get-Process -Id $gpId).Path

if ($Mode -eq 'Read') {
    Invoke-Read $gpId $installFolder
} else {
    Invoke-Fill $gpId
}

Say ''
Say "Saved to $OutputFile"
