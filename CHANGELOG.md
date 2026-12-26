# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.0.0] - 2026-12-26

### Changed
- **The script now checks what the README always promised: a TCP connection to the web port.** Until now
  it only sent a ping. A site whose web server had crashed counted as up, and a site that does not answer
  pings counted as down. The port is 443, or 80 for `http://`. If your host listens on another port, set
  `MONITOR_PORT` or `-Port`, otherwise you will get alerts.

### Fixed
- **The script did not run from Task Scheduler.** Started with `powershell.exe -File`, as the README says, it ended
  before the first check, with no log entry and no alert. From a PowerShell prompt it worked. If you have such a
  task, nothing has been monitored so far.
- A complete URL such as `https://example.com/health` works in `MONITOR_URL`. It used to be taken for a
  host name that does not exist, so every run sent an alert. A password or a query string in the URL is left
  out of the log and the mail.
- SMTP port 465 could never work. The script now says so on the first run instead of failing when the site is down.
- The log warns when the SMTP password would be sent unencrypted (port 25).
- When the alert cannot be sent, the log gives the reason. It used to say only `Failure sending mail.`
- An SMTP port that is not a number is reported on every run. It used to come to light only when the site was
  down and the alert could not be sent.

### Added
- `-Port` / `MONITOR_PORT`
- `-SmtpTls` / `MONITOR_SMTP_TLS` to switch encryption of the mail connection on or off
- Pester tests, which CI runs on Windows PowerShell 5.1 and PowerShell 7
- `.gitignore`, so that `monitor.log` with host names and addresses is not committed by accident

### Removed
- Dependabot entry for NuGet: this repository has no such dependencies

## [1.1.1] - 2026-03-27

### Added
- `windows-url-monitor.psd1` manifest as the single canonical source of the version number
- `CHANGELOG.md`, `CONTRIBUTING.md`, and `LICENSE` files
- GitHub Actions CI workflow (PSScriptAnalyzer lint + syntax check on Ubuntu and Windows)
- Dependabot configuration for automatic GitHub Actions and NuGet/PSGallery updates
- GitHub Issue templates (bug report, feature request) and Pull Request template
- `PSScriptAnalyzerSettings.psd1` to suppress the cross-platform-incompatible BOM rule

### Changed
- Improved README with Shields.io badges, Features table, Why? section, Quick Start,
  project structure tree, and known limitations
- Renamed `Write-Log` to `Write-MonitorLog` to avoid conflict with a cmdlet exported
  by pre-installed modules on the CI runner (`PSAvoidOverwritingBuiltInCmdlets`)
- Used `$script:LogFile` inside `Write-MonitorLog` so PSScriptAnalyzer tracks the
  parameter as used across scopes (`PSReviewUnusedParameter`)
- `New-Object` calls updated to use explicit `-TypeName` / `-ArgumentList` parameters
  (`PSAvoidUsingPositionalParameters`)
- Added `[Diagnostics.CodeAnalysis.SuppressMessageAttribute]` for `PSAvoidUsingPlainTextForPassword`
  with a justification comment

## [1.1.0] - 2026-03-20

### Added
- Comprehensive comment-based help (`.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER`, `.EXAMPLE`, `.NOTES`)
- Environment variable fallback defaults for `SmtpServer` (`localhost`) and `SmtpPort` (`587`)
- Graceful error handling with descriptive exit codes (`0` = success, `1` = configuration or send failure)
- TLS auto-detection: SSL is enabled automatically for all non-legacy SMTP ports

### Changed
- Refactored script into clearly separated sections: helpers, validation, connectivity check, alert
- Improved log format with `[INFO]`, `[WARN]`, `[ERROR]` severity levels
- `Write-Log` now writes to both stdout and the log file simultaneously

## [1.0.0] - 2023-03-30

### Added
- Initial release: monitors a hostname using `Test-NetConnection`
- Sends an SMTP email alert when the target is unreachable
- Writes timestamped entries to `monitor.log`
- Reads all credentials from environment variables
