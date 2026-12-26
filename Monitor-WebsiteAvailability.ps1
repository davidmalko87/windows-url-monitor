<#
.SYNOPSIS
    Monitors website accessibility and sends an email alert when the site is unreachable.

.DESCRIPTION
    This script checks whether a website accepts TCP connections, using Test-NetConnection.
    If it does not, it sends an email notification via SMTP.

    Credentials are read from environment variables to keep sensitive data out of
    source control. A log file is written so every check is auditable.

.PARAMETER Url
    The hostname or URL to monitor: example.com, example.com:8443 or https://example.com/health.
    Only the host and the port are used. Defaults to the MONITOR_URL environment variable.

.PARAMETER SenderEmail
    The email address used to send the alert. Defaults to MONITOR_SENDER_EMAIL.

.PARAMETER RecipientEmail
    The email address that receives the alert. Defaults to MONITOR_RECIPIENT_EMAIL.

.PARAMETER SenderPassword
    The SMTP password for the sender account. Defaults to MONITOR_SENDER_PASSWORD.

.PARAMETER SmtpServer
    The SMTP server hostname. Defaults to MONITOR_SMTP_SERVER (fallback: localhost).

.PARAMETER SmtpPort
    The SMTP server port. Defaults to MONITOR_SMTP_PORT (fallback: 587).

.PARAMETER LogFile
    Path to the log file. Defaults to 'monitor.log' in the script directory.

.PARAMETER Port
    The TCP port to connect to. Defaults to MONITOR_PORT, then to the port of the URL
    (80 for http://), then to 443.

.PARAMETER SmtpTls
    'true' or 'false': whether the mail connection must be encrypted (STARTTLS).
    Defaults to MONITOR_SMTP_TLS; if that is empty, TLS is used on every port except 25.

.EXAMPLE
    # Run with environment variables pre-set
    .\Monitor-WebsiteAvailability.ps1

.EXAMPLE
    # Run with explicit parameters
    .\Monitor-WebsiteAvailability.ps1 -Url "example.com" -SmtpServer "smtp.example.com"

.EXAMPLE
    # Set required environment variables and run
    $env:MONITOR_URL             = "example.com"
    $env:MONITOR_SENDER_EMAIL    = "alerts@example.com"
    $env:MONITOR_RECIPIENT_EMAIL = "admin@example.com"
    $env:MONITOR_SENDER_PASSWORD = "secret"
    $env:MONITOR_SMTP_SERVER     = "smtp.example.com"
    .\Monitor-WebsiteAvailability.ps1

.NOTES
    Author:  David Malko
    Date:    2026-12-25
    Version: 2.0.0

    Requires PowerShell 5.1 or later on Windows.
    Schedule this script with Windows Task Scheduler to run at regular intervals.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSAvoidUsingPlainTextForPassword', 'SenderPassword',
    Justification = 'Password is sourced from the MONITOR_SENDER_PASSWORD environment variable. No plain-text credential is ever hardcoded in source.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSReviewUnusedParameter', 'LogFile',
    Justification = 'LogFile is consumed inside Write-MonitorLog via $script:LogFile. PSScriptAnalyzer does not track variable usage across nested function scopes.')]
[CmdletBinding()]
param (
    [string]$Url            = $env:MONITOR_URL,
    [string]$SenderEmail    = $env:MONITOR_SENDER_EMAIL,
    [string]$RecipientEmail = $env:MONITOR_RECIPIENT_EMAIL,
    [string]$SenderPassword = $env:MONITOR_SENDER_PASSWORD,
    [string]$SmtpServer     = $(if ($env:MONITOR_SMTP_SERVER) { $env:MONITOR_SMTP_SERVER } else { 'localhost' }),
    # -1 = not a number. That is reported further down; an error here would end the script without a log entry.
    [int]   $SmtpPort       = $(if ($env:MONITOR_SMTP_PORT)   { try { [int]$env:MONITOR_SMTP_PORT } catch { -1 } } else { 587 }),
    [string]$LogFile        = '',
    [int]   $Port           = $(if ($env:MONITOR_PORT)        { try { [int]$env:MONITOR_PORT } catch { -1 } } else { 0 }),
    [string]$SmtpTls        = $env:MONITOR_SMTP_TLS
)

Set-StrictMode -Version Latest

# Not a default value in param(): started with powershell.exe -File, as Task Scheduler does it,
# Windows PowerShell 5.1 has no $PSScriptRoot there yet and the script would end at once.
if (-not $LogFile) { $LogFile = Join-Path $PSScriptRoot 'monitor.log' }

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Write-MonitorLog {
    param([string]$Message, [ValidateSet('INFO','WARN','ERROR')][string]$Level = 'INFO')
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$timestamp] [$Level] $Message"
    Write-Output $line
    Add-Content -LiteralPath $script:LogFile -Value $line
}

function Assert-Required {
    param([string]$Value, [string]$Name)
    if (-not $Value) {
        Write-MonitorLog "Required parameter '$Name' is not set. Set the corresponding environment variable or pass it as a parameter." -Level ERROR
        exit 1
    }
}

function Resolve-MonitorTarget {
    # Splits a hostname, host:port or URL into host and port. An explicit port wins.
    param([string]$Value, [int]$ExplicitPort)
    $name = ''
    $foundPort = 443
    $uri = $null
    $address = $null
    if ($Value -match '^[a-z][a-z0-9+.-]*://') {
        if ([uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$uri)) {
            $name = $uri.DnsSafeHost
            if ($uri.Port -gt 0) { $foundPort = $uri.Port }
        }
    } elseif ($Value -notmatch '\[' -and [System.Net.IPAddress]::TryParse($Value, [ref]$address)) {
        $name = $Value   # the colons of an IPv6 address do not start a port
    } elseif ($Value -match '^(?<name>[^\s/:]+)(:(?<port>\d{1,5}))?(/.*)?$') {
        $name = $Matches['name']
        if ($Matches.ContainsKey('port')) { $foundPort = [int]$Matches['port'] }
    }
    if ($ExplicitPort -gt 0) { $foundPort = $ExplicitPort }
    [PSCustomObject]@{ Name = $name; Port = $foundPort }
}

# ---------------------------------------------------------------------------
# Validate required inputs
# ---------------------------------------------------------------------------

Assert-Required $Url            'Url (MONITOR_URL)'
Assert-Required $SenderEmail    'SenderEmail (MONITOR_SENDER_EMAIL)'
Assert-Required $RecipientEmail 'RecipientEmail (MONITOR_RECIPIENT_EMAIL)'

if ($Port -lt 0 -or $Port -gt 65535) {
    Write-MonitorLog 'Port (MONITOR_PORT) must be a number from 1 to 65535.' -Level ERROR
    exit 1
}
if ($SmtpPort -lt 1 -or $SmtpPort -gt 65535) {
    Write-MonitorLog 'SmtpPort (MONITOR_SMTP_PORT) must be a number from 1 to 65535.' -Level ERROR
    exit 1
}

# What the log and the mail show: a URL can contain a password or a token.
$site = $Url -replace '^([a-z][a-z0-9+.-]*://)[^/?#]*@', '$1' -replace '[?#].*$'

$target = Resolve-MonitorTarget -Value $Url -ExplicitPort $Port
if (-not $target.Name -or $target.Port -lt 1 -or $target.Port -gt 65535) {
    Write-MonitorLog "Url (MONITOR_URL) '$site' or its port is not valid. Use example.com, example.com:8443 or https://example.com." -Level ERROR
    exit 1
}

switch ($SmtpTls) {
    'true'  { $useTls = $true }
    'false' { $useTls = $false }
    ''      { $useTls = ($SmtpPort -ne 25) }
    default {
        Write-MonitorLog "SmtpTls (MONITOR_SMTP_TLS) must be 'true' or 'false', not '$SmtpTls'." -Level ERROR
        exit 1
    }
}
if ($SmtpPort -eq 465) {
    # Found out now, not on the day the site is down.
    Write-MonitorLog 'SMTP port 465 is not supported: System.Net.Mail can only start TLS after connecting. Use port 587.' -Level ERROR
    exit 1
}
if ($SenderPassword -and -not $useTls) {
    Write-MonitorLog "The SMTP password would be sent to '$SmtpServer' unencrypted. Use port 587 or set MONITOR_SMTP_TLS to true." -Level WARN
}

# ---------------------------------------------------------------------------
# Check connectivity
# ---------------------------------------------------------------------------

Write-MonitorLog "Checking the TCP connection to '$($target.Name)' port $($target.Port)..."

$isReachable = $false
try {
    # Without -Port this would only be a ping, which says nothing about the web server.
    $result = Test-NetConnection -ComputerName $target.Name -Port $target.Port -InformationLevel Quiet `
        -WarningAction SilentlyContinue -ErrorAction Stop
    $isReachable = [bool]$result
} catch {
    Write-MonitorLog "Test-NetConnection threw an exception: $_" -Level WARN
    $isReachable = $false
}

if ($isReachable) {
    Write-MonitorLog "'$site' is accessible. No action needed."
    exit 0
}

# ---------------------------------------------------------------------------
# Site is down - send alert email
# ---------------------------------------------------------------------------

Write-MonitorLog "'$site' is NOT accessible. Sending alert email to '$RecipientEmail'..." -Level WARN

$subject = "ALERT: $site is unreachable"
$body    = @"
This is an automated monitoring alert.

Website : $site
Status  : No connection to $($target.Name) on TCP port $($target.Port)
Time    : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')

Please investigate as soon as possible.
"@

try {
    # Older .NET Framework versions offer nothing newer than TLS 1.0 unless told to.
    if ([Net.ServicePointManager]::SecurityProtocol -ne 0) {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }

    $message         = New-Object -TypeName System.Net.Mail.MailMessage -ArgumentList $SenderEmail, $RecipientEmail
    $message.Subject = $subject
    $message.Body    = $body

    $smtp            = New-Object -TypeName System.Net.Mail.SmtpClient -ArgumentList $SmtpServer, $SmtpPort
    $smtp.EnableSsl  = $useTls

    if ($SenderPassword) {
        $smtp.Credentials = New-Object -TypeName System.Net.NetworkCredential -ArgumentList $SenderEmail, $SenderPassword
    }

    $smtp.Send($message)
    Write-MonitorLog "Alert email sent successfully."
} catch {
    # The outer message is only "Failure sending mail."; the innermost one has the reason.
    Write-MonitorLog "Failed to send alert email: $($_.Exception.GetBaseException().Message)" -Level ERROR
    exit 1
}
