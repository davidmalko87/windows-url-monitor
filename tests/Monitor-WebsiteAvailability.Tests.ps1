#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Runs the real script in a new process, as Task Scheduler does. Only the network is replaced:
# Test-NetConnection and the SMTP client write what they were asked to do into calls.txt.

BeforeAll {
    function Invoke-Monitor {
        param([hashtable]$Settings = @{}, [string]$Arguments = '', [bool]$SiteIsUp = $true, [bool]$MailWorks = $true, [string]$Before = '')
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $null = New-Item -ItemType Directory -Path $folder
        Copy-Item -Path (Join-Path $PSScriptRoot '../Monitor-WebsiteAvailability.ps1') -Destination $folder
        $values = @{
            MONITOR_URL = 'example.test'; MONITOR_SENDER_EMAIL = 'from@example.test'
            MONITOR_RECIPIENT_EMAIL = 'to@example.test'; MONITOR_SENDER_PASSWORD = ''; MONITOR_SMTP_SERVER = 'smtp.example.test'
            MONITOR_SMTP_PORT = ''; MONITOR_SMTP_TLS = ''; MONITOR_PORT = ''
        }
        foreach ($name in $Settings.Keys) { $values[$name] = $Settings[$name] }
        $lines = @($values.Keys | ForEach-Object { "`$env:$_ = '$($values[$_])'" })
        $lines += $Before
        $lines += '$global:calls = Join-Path $PSScriptRoot "calls.txt"'
        $lines += 'function global:Test-NetConnection {'
        $lines += '    [CmdletBinding()] param($ComputerName, $Port, $InformationLevel)'
        $lines += '    Add-Content -Path $global:calls -Value "connect $ComputerName $Port"'
        $lines += "    `$$SiteIsUp"
        $lines += '}'
        $lines += 'function global:New-Object {'
        $lines += '    param([string]$TypeName, [object[]]$ArgumentList)'
        $lines += '    if ($TypeName -ne "System.Net.Mail.SmtpClient") { return Microsoft.PowerShell.Utility\New-Object -TypeName $TypeName -ArgumentList $ArgumentList }'
        $lines += '    $client = [PSCustomObject]@{ EnableSsl = $null; Credentials = $null; Target = $ArgumentList -join ":" }'
        $lines += '    $client | Add-Member -MemberType ScriptMethod -Name Send -PassThru -Value {'
        $lines += '        param($message)'
        # Like the real client: the reason is in the inner exception.
        $lines += "        if (-not `$$MailWorks) { throw [System.Net.Mail.SmtpException]::new('Failure sending mail.', [Exception]::new('relay refused')) }"
        $lines += '        Add-Content -Path $global:calls -Value "mail $($this.Target) tls=$($this.EnableSsl) login=$($null -ne $this.Credentials) $($message.Subject) $($message.Body) $([Net.ServicePointManager]::SecurityProtocol)"'
        $lines += '    }'
        $lines += '}'
        $lines += "& (Join-Path `$PSScriptRoot 'Monitor-WebsiteAvailability.ps1') $Arguments"
        $lines += 'exit $LASTEXITCODE'
        $start = Join-Path $folder 'start.ps1'
        Set-Content -Path $start -Value $lines
        $engine = (Get-Process -Id $PID).Path
        $null = & $engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $start
        $calls = Join-Path $folder 'calls.txt'
        $log = Join-Path $folder 'monitor.log'
        [PSCustomObject]@{
            ExitCode = $LASTEXITCODE
            Calls    = $(if (Test-Path -Path $calls) { (Get-Content -Path $calls) -join "`n" } else { '' })
            Log      = $(if (Test-Path -Path $log) { Get-Content -Path $log -Raw } else { '' })
        }
    }
}

Describe 'Task Scheduler' {

    # An error in param() ends the script without a trace only when it is started like this, not from another script.
    # None of these settings gets as far as a connection.
    It 'can start the script with -File, as the README says: a wrong <Name> is in the log' -TestCases @(
        @{ Name = 'MONITOR_URL';       Value = '';      Expected = "'Url \(MONITOR_URL\)' is not set" }
        @{ Name = 'MONITOR_PORT';      Value = 'https'; Expected = 'ERROR\] Port \(MONITOR_PORT\) must be a number' }
        @{ Name = 'MONITOR_SMTP_PORT'; Value = 'smtp';  Expected = 'ERROR\] SmtpPort \(MONITOR_SMTP_PORT\) must be a number' }
    ) {
        param($Name, $Value, $Expected)
        $folder = Join-Path $TestDrive "scheduled $Name"
        $null = New-Item -ItemType Directory -Path $folder
        Copy-Item -Path (Join-Path $PSScriptRoot '../Monitor-WebsiteAvailability.ps1') -Destination $folder
        $settings = @{ MONITOR_URL = 'example.test'; MONITOR_SENDER_EMAIL = 'from@example.test'; MONITOR_RECIPIENT_EMAIL = 'to@example.test' }
        $settings[$Name] = $Value
        $saved = @{}
        foreach ($key in $settings.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key) }
        $engine = (Get-Process -Id $PID).Path
        try {
            foreach ($key in $settings.Keys) { [Environment]::SetEnvironmentVariable($key, $settings[$key]) }
            $null = & $engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $folder 'Monitor-WebsiteAvailability.ps1')
            $LASTEXITCODE | Should -Be 1
        }
        finally { foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) } }
        Get-Content -Path (Join-Path $folder 'monitor.log') -Raw | Should -Match $Expected
    }
}

Describe 'What is checked' {

    It 'connects to the web port instead of sending a ping' {
        $run = Invoke-Monitor
        $run.Calls    | Should -Be 'connect example.test 443'
        $run.ExitCode | Should -Be 0
        $run.Log      | Should -Match "'example.test' is accessible"
    }

    It 'understands <Url>' -TestCases @(
        @{ Url = 'https://example.test/health?x=1'; Expected = 'connect example.test 443' }
        @{ Url = 'http://example.test';             Expected = 'connect example.test 80' }
        @{ Url = 'https://example.test:9443/x';     Expected = 'connect example.test 9443' }
        @{ Url = 'example.test:8443';               Expected = 'connect example.test 8443' }
        @{ Url = 'example.test/path';               Expected = 'connect example.test 443' }
        @{ Url = '192.0.2.10';                      Expected = 'connect 192.0.2.10 443' }
        @{ Url = '2001:db8::10';                    Expected = 'connect 2001:db8::10 443' }
    ) {
        param($Url, $Expected)
        (Invoke-Monitor -Settings @{ MONITOR_URL = $Url }).Calls | Should -Be $Expected
    }

    It 'lets MONITOR_PORT and -Port decide' {
        (Invoke-Monitor -Settings @{ MONITOR_URL = 'http://example.test'; MONITOR_PORT = '8080' }).Calls | Should -Be 'connect example.test 8080'
        (Invoke-Monitor -Settings @{ MONITOR_PORT = '8080' } -Arguments '-Port 22').Calls | Should -Be 'connect example.test 22'
    }

    It 'refuses <Url>' -TestCases @(
        @{ Url = 'not a host' }, @{ Url = 'https://' }, @{ Url = 'example.test:70000' }, @{ Url = 'example.test:0' }, @{ Url = '' }
    ) {
        param($Url)
        $run = Invoke-Monitor -Settings @{ MONITOR_URL = $Url }
        $run.ExitCode | Should -Be 1
        $run.Calls    | Should -Be ''
        $run.Log      | Should -Match 'ERROR'
    }
}

Describe 'The alert' {

    It 'is sent when the connection fails, encrypted by default' {
        $run = Invoke-Monitor -SiteIsUp $false -Settings @{ MONITOR_SENDER_PASSWORD = 'secret' }
        $run.ExitCode | Should -Be 0
        $run.Calls    | Should -Match 'mail smtp.example.test:587 tls=True login=True ALERT: example.test is unreachable'
        $run.Log      | Should -Not -Match 'secret'
    }

    It 'makes the exit code 1 when it cannot be sent' {
        $run = Invoke-Monitor -SiteIsUp $false -MailWorks $false
        $run.ExitCode | Should -Be 1
        $run.Log      | Should -Match 'Failed to send alert email: relay refused'
    }

    It 'shows no password and no token of the URL, and neither does the log' {
        $run = Invoke-Monitor -SiteIsUp $false -Settings @{ MONITOR_URL = 'https://user:pw1@example.test/health?token=t0k3n' }
        $run.Calls | Should -Match 'ALERT: https://example.test/health is unreachable'
        $run.Calls | Should -Not -Match 'pw1|t0k3n'
        $run.Log   | Should -Not -Match 'pw1|t0k3n'
    }

    It 'uses TLS <Tls> on port <Port> when MONITOR_SMTP_TLS is "<Setting>"' -TestCases @(
        @{ Port = '25';   Setting = '';      Tls = 'False' }
        @{ Port = '25';   Setting = 'true';  Tls = 'True' }
        @{ Port = '2525'; Setting = '';      Tls = 'True' }
        @{ Port = '2525'; Setting = 'false'; Tls = 'False' }
    ) {
        param($Port, $Setting, $Tls)
        $run = Invoke-Monitor -SiteIsUp $false -Settings @{ MONITOR_SMTP_PORT = $Port; MONITOR_SMTP_TLS = $Setting }
        $run.Calls | Should -Match "mail smtp.example.test:$Port tls=$Tls"
    }

    It 'is sent with TLS 1.2 even if .NET Framework would not offer it' -Skip:($PSVersionTable.PSEdition -ne 'Desktop') {
        $run = Invoke-Monitor -SiteIsUp $false -Before '[Net.ServicePointManager]::SecurityProtocol = "Tls"'
        $run.Calls | Should -Match 'Tls, Tls12'
    }

    It 'warns when a password would travel unencrypted' {
        $run = Invoke-Monitor -Settings @{ MONITOR_SMTP_PORT = '25'; MONITOR_SENDER_PASSWORD = 'secret' }
        $run.Log | Should -Match 'WARN.*unencrypted'
        (Invoke-Monitor -Settings @{ MONITOR_SENDER_PASSWORD = 'secret' }).Log | Should -Not -Match 'WARN'
    }

    It 'reports settings that can never work before the site is down' {
        foreach ($settings in @{ MONITOR_SMTP_PORT = '465' }, @{ MONITOR_SMTP_TLS = 'maybe' }, @{ MONITOR_PORT = '70000' }) {
            $run = Invoke-Monitor -Settings $settings
            $run.ExitCode | Should -Be 1
            $run.Calls    | Should -Be ''
            $run.Log      | Should -Match 'ERROR'
        }
    }
}

Describe 'The log' {

    It 'is written when its name contains brackets' {
        $log = Join-Path $TestDrive 'site [1].log'
        $null = Invoke-Monitor -Arguments "-LogFile '$log'"
        Get-Content -LiteralPath $log -Raw | Should -Match "'example.test' is accessible"
    }
}

Describe 'Version' {

    It 'is the same in the manifest, the script and the changelog' {
        $root    = Join-Path $PSScriptRoot '..'
        $version = [regex]::Escape((Import-PowerShellDataFile -Path (Join-Path $root 'windows-url-monitor.psd1')).ModuleVersion)
        Get-Content -Path (Join-Path $root 'Monitor-WebsiteAvailability.ps1') -Raw | Should -Match "Version:\s+$version"
        Get-Content -Path (Join-Path $root 'CHANGELOG.md') -Raw | Should -Match "## \[$version\]"
    }
}
