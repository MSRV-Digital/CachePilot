# CachePilot - Configuration Reference

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>  
Company: MSRV Digital  
Version: 2.1.2-Beta  
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital

---

The configuration is in `/etc/cachepilot/`. The files in `config/` of the repository are templates: the installer copies them, and neither the installer nor an upgrade replaces a file that exists.

| File | Purpose |
|------|---------|
| `system.yaml` | Paths, network, defaults, organization, certificates, retention |
| `api.yaml` | REST API |
| `monitoring-config.yaml` | Alert thresholds, email and webhook |
| `logging-config.yaml` | Log level and log file of the CLI |
| `api-keys.json` | Hashes of the API keys. Change it only with `cachepilot api key`. |

The CLI reads its files at every call. The API needs `systemctl restart cachepilot-api`.
CachePilot has no command to check these files: after a change run `cachepilot health`.

## system.yaml

Main system configuration file containing all paths, network settings, defaults, and organization information.

See `config/system.yaml` for a complete commented file.

### Configuration Sections

#### paths

Defines all directory paths used by the system.

| Key | Type | Description | Default |
|-----|------|-------------|---------|
| `base_dir` | string | Base installation directory | `/opt/cachepilot` |
| `tenants_dir` | string | Tenant data directory | `/var/cachepilot/tenants` |
| `ca_dir` | string | Certificate authority directory | `/var/cachepilot/ca` |
| `backups_dir` | string | Backup storage directory | `/var/cachepilot/backups` |
| `logs_dir` | string | Log files directory | `/var/log/cachepilot` |
| `cli_dir` | string | CLI scripts directory | `{base_dir}/cli` |
| `api_dir` | string | API application directory | `{base_dir}/api` |
| `frontend_dir` | string | Frontend files directory | `{base_dir}/frontend` |
| `config_dir` | string | Configuration files directory | `/etc/cachepilot` |

All paths must be absolute.

#### network

Network configuration for Redis and RedisInsight services.

| Key | Type | Description | Valid Range |
|-----|------|-------------|-------------|
| `internal_ip` | string | Address of this server that Redis listens on. `127.0.0.1` allows local clients only, `0.0.0.0` listens everywhere. | IP address |
| `public_ip` | string | Used in links for customers | IP address or domain |
| `server_url` | string | Domain in links for customers. Empty: `public_ip` | Domain |
| `redis_port_start` | integer | First Redis TLS port | 1024-65535 |
| `redis_port_end` | integer | Last Plain-Text port | > redis_port_start |
| `redis_tls_port_end` | integer | Last TLS port / Split point | Between start and end |
| `redis_plain_port_start` | integer | First Plain-Text port | > redis_tls_port_end |
| `insight_port_start` | integer | First Insight port | 1024-65535 |
| `insight_port_end` | integer | Last Insight port | > insight_port_start |

**Port Range Strategy (v2.2+):**
CachePilot supports dual-mode operation (TLS + Plain-Text) for up to 300 tenants:

```yaml
network:
  redis_port_start: 7300        # Start of TLS range
  redis_port_end: 7899          # End of entire range
  redis_tls_port_end: 7599      # End of TLS / Split point
  redis_plain_port_start: 7600  # Start of Plain-Text
```

**Port Allocation:**
- TLS Range: 7300-7599 (300 ports)
- Plain-Text Range: 7600-7899 (300 ports)
- Total Capacity: 300 dual-mode tenants OR 600 single-mode tenants
- Port Pairing: TLS port 7300 → Plain-Text port 7600 (+300 offset)

**Security Modes:**
- `tls-only`: Default, requires CA certificate (most secure)
- `dual-mode`: Both TLS and Plain-Text active
- `plain-only`: Password-only, no certificate required

#### defaults

Default values for new tenant creation.

| Key | Type | Description | Min | Max | Recommended |
|-----|------|-------------|-----|-----|-------------|
| `redis_memory_mb` | integer | Redis maxmemory | 64 | 4096 | 256-512 |
| `docker_memory_mb` | integer | Docker container limit | 96 | - | 512-1024 |
| `security_mode` | string | Default security mode | - | - | tls-only |
| `persistence_mode` | string | Default persistence mode | - | - | memory-only |

**Memory Guidelines:**
- `docker_memory_mb` must be at least 1.5x `redis_memory_mb` in the API and web interface. The CLI only requires more than `redis_memory_mb`.
- Leave overhead for Redis overhead and system buffers
- Consider host system total memory

**Security Modes:**
- `tls-only`: Most secure, requires CA certificate (recommended)
- `dual-mode`: Both TLS and Plain-Text available
- `plain-only`: Password-only, no certificate required

**Persistence Modes (v2.2+):**
- `memory-only`: Pure in-memory, no disk writes, 1-5ms latency (recommended, default)
  - Data is lost on restart
  - Use on-demand backups if needed
  - Best for caches and ephemeral data
- `persistent`: Traditional RDB + AOF persistence, 100-200ms latency
  - Data survives container restarts
  - Automatic disk snapshots and append-only file
  - Use for data that must persist

#### organization

Organization information used in certificates and handover documents.

| Key | Type | Description | Required |
|-----|------|-------------|----------|
| `name` | string | Company/organization name | Yes |
| `contact_name` | string | Primary contact name | Yes |
| `contact_email` | string | Contact email address | Yes |
| `contact_phone` | string | Contact phone number | No |
| `contact_web` | string | Website URL | No |

#### certificates

TLS certificate generation settings.

| Key | Type | Description | Valid Values |
|-----|------|-------------|--------------|
| `country` | string | Two-letter country code | ISO 3166-1 alpha-2 |
| `state` | string | State/province name | Any string |
| `city` | string | City name | Any string |
| `validity_days` | integer | Certificate validity period | 1-3650 |

**Certificate Notes:**
- Certificates are signed by CachePilot's own CA in `/var/cachepilot/ca`
- They are renewed automatically 30 days before they expire

#### monitoring and backup

| Key | Description | Default |
|-----|-------------|---------|
| `monitoring.alert_retention_days` | Resolved alerts are deleted after this time | `30` |
| `monitoring.metrics_retention_days` | Metrics are deleted after this time | `90` |
| `backup.retention_days` | Age at which backups are deleted. All backups are kept for 7 days, after that only the newest of each day. | `30` |
| `backup.verify_after_backup` | Check each archive after writing it | `true` |

## api.yaml

```yaml
server:
  host: 127.0.0.1
  port: 8000

security:
  api_key_file: /etc/cachepilot/api-keys.json
  rate_limit_requests: 600
  rate_limit_window: 60
  cors_origins:
    - "https://your-domain.com"

paths:
  redis_mgr_cli: /opt/cachepilot/cli/cachepilot

environment:
  type: production
  debug: false
```

| Key | Description | Default |
|-----|-------------|---------|
| `server.host`, `server.port` | Shown for reference. The address is set in the systemd unit `cachepilot-api.service`. Keep it local: nginx serves the API on HTTPS and on `<internal_ip>:8000` for the private network. | `127.0.0.1`, `8000` |
| `security.rate_limit_requests` | Requests per window for each API key, and for each client address and path. One open browser tab needs about 30 per minute. | `600` |
| `security.rate_limit_window` | Window in seconds | `60` |
| `security.cors_origins` | Other websites whose browser code may call the API. The web interface itself needs no entry. Never use `*`. | none |
| `environment.debug` | Turns on the interactive API documentation | `false` |

## monitoring-config.yaml

```yaml
disk_space:
  warning_percent: 80
  critical_percent: 90

certificates:
  warning_days: 30
  critical_days: 7

memory:
  warning_percent: 85
  critical_percent: 95

redis:
  max_clients_warning: 900
  max_clients_critical: 950

email:
  enabled: false
  from: "cachepilot@localhost"
  to: ""

webhook:
  enabled: false
  url: ""
```

Maintenance checks these values every 6 hours. An alert is sent once, stays open while the problem lasts, and closes by itself when it is gone. Email needs a working `mail` command (`apt install mailutils`, plus a configured mail server). The webhook gets the alert as JSON by HTTP POST. Only warning and critical alerts are sent.

## logging-config.yaml

| Key | Description | Default |
|-----|-------------|---------|
| `logging.default_level` | `DEBUG`, `INFO`, `WARN` or `ERROR` | `INFO` |
| `logging.colored_console` | Colors in the terminal | `true` |
| `outputs.file.path` | Main log, one JSON object per line | `/var/log/cachepilot/cachepilot.log` |

Passwords, tokens and keys are removed from all logs. Logs are rotated daily and kept for 30 days.

## Troubleshooting

- **"Configuration file not found"**: copy the file from `/opt/cachepilot/config/` to `/etc/cachepilot/`.
- **A setting has no effect**: YAML needs spaces, not tabs, and the same indentation as the template.
- **"No available ports"**: extend the ranges in `network`, or remove tenants that are not used.

## See Also

- [API Documentation](API.md) - REST API reference
- [Deployment Guide](DEPLOYMENT.md) - Installation and deployment
- [Frontend Guide](FRONTEND.md) - Frontend development
- [README](../README.md) - Project overview
