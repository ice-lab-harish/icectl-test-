# icectl — InfraCloudEdge Operations CLI
[![CI](https://github.com/ice-lab-harish/icectl-test-/actions/workflows/ci.yml/badge.svg)](https://github.com/ice-lab-harish/icectl-test-/actions/workflows/ci.yml)

`icectl` is a Bash-based operations CLI that brings common infrastructure and DevOps tasks together under one command.

## Features

- Automated CSV user provisioning, onboarding, and safe account removal
- Web access-log analysis with text, JSON, and HTML reports
- Application deployment, release listing, and rollback
- Parallel command execution across SSH host groups
- GitHub repository and stale-branch auditing
- Host health checks and HTML reporting
- Shared logging, configuration, and alert handling

## Project structure

```text
icectl/
├── bin/icectl
├── commands/
├── lib/
├── etc/
├── tests/
├── Makefile
├── VERSION
├── README.md
└── CHANGELOG.md
```

## Installation

Install to `/usr/local`:

```bash
sudo make install
```

Install to a custom prefix for testing:

```bash
make install PREFIX=/tmp/icectl-test
```

Check the installed version:

```bash
icectl version
```

Uninstall from the selected prefix:

```bash
sudo make uninstall
```

For a custom prefix:

```bash
make uninstall PREFIX=/tmp/icectl-test
```

## Commands

### User onboarding

Create or remove users using a CSV file:

```bash
sudo icectl users onboard -f users.csv
```

Preview changes without modifying the system:

```bash
icectl users onboard -f users.csv -n
```

CSV columns:

```text
username,full_name,team,shell,action
```

Actions are `create` or `remove`.

### Log analysis

Analyze an access log:

```bash
icectl logs analyze -f access.log
```

Analyze a particular date and output JSON:

```bash
icectl logs analyze -f access.log -d 2026-10-20 -o json
```

Supported formats: `text`, `json`, and `html`.

The 5xx alert threshold is configurable with `-t`. When the rate exceeds the threshold, the tool can send an alert using `WEBHOOK_URL`.

### Application deployment

List releases:

```bash
icectl deploy --list
```

Preview a deployment:

```bash
icectl --dry-run deploy 1.3
```

Deploy a release:

```bash
sudo icectl deploy 1.3
```

Roll back to the previous release:

```bash
sudo icectl deploy --rollback
```

### Fleet operations

Run a command against an inventory group:

```bash
icectl fleet run -g web -c 'uptime -p'
```

Run a local script on hosts:

```bash
icectl fleet run -g db -s ./healthcheck.sh
```

Preview the hosts and command:

```bash
icectl --dry-run fleet run -g all -c 'df -h /'
```

The inventory uses INI-style group headers with one host per line. See `etc/inventory.example`.

### GitHub audit

Audit repositories belonging to a user or organization:

```bash
icectl gh audit -o my-org
```

Choose the report format:

```bash
icectl gh audit -o my-org -d 60 -f md
```

Supported formats: `csv`, `md`, and `json`.

The GitHub token is read from `GITHUB_TOKEN` or `~/.config/ice/github.env`.

### Host health

Run health checks:

```bash
icectl health
```

Output JSON:

```bash
icectl health --json
```

Generate an HTML report:

```bash
icectl health --report /tmp/health.html
```

The checks cover disk, memory, load, services, TCP ports, local URL, and security updates.

### Version

```bash
icectl version
```

## Global options

| Option | Description |
|---|---|
| `--quiet` | Show only WARN and ERROR messages |
| `--debug` | Show DEBUG messages |
| `--dry-run` | Preview changes without applying them |
| `--log-level LEVEL` | Set DEBUG, INFO, WARN, or ERROR |
| `-h`, `--help` | Display help |
| `--version` | Print the version |

Command-specific options are available with:

```bash
icectl COMMAND --help
```

## Configuration

Configuration is loaded in this order, from lowest to highest precedence:

1. Built-in defaults
2. `/etc/icectl.conf`
3. `~/.config/icectl.conf`
4. `ICECTL_*` environment variables
5. Command-line flags

The example system configuration is provided at `etc/icectl.conf`.

Common logging settings include:

- `ICECTL_LOG_LEVEL`
- `ICECTL_QUIET`
- `ICECTL_DEBUG`
- `ICECTL_DRY_RUN`

Other command-specific environment settings are documented in the relevant command help.

## Testing and linting

Run the test suite:

```bash
make test
```

Run ShellCheck and shfmt:

```bash
make lint
```

Run both checks:

```bash
make check
```

The Bats test suite uses test helpers and mocked external commands to test command behavior without requiring real infrastructure changes.

## Requirements

- Bash
- Standard Linux command-line utilities
- Bats, ShellCheck, and shfmt for development checks
- SSH access and an inventory for fleet operations
- A GitHub token for GitHub auditing
- `WEBHOOK_URL` for webhook alert delivery

Some commands require appropriate system privileges to perform their operations.
