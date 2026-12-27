# CachePilot - Security Policy & Guide

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>  
Company: MSRV Digital  
Version: 2.1.2-Beta  
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital

---

**BETA SOFTWARE NOTICE**

This is beta software under active development. Read this entire document before production deployment. While core functionality is stable and tested, some features may have limitations. Maintain regular backups and test thoroughly in staging environments first.

---

## Reporting Security Vulnerabilities

**DO NOT** create public GitHub issues for security vulnerabilities.

**Email:** cachepilot@msrv-digital.de

Include:
- Clear description of the vulnerability
- Steps to reproduce
- Potential impact
- CachePilot version and OS
- Suggested fix (optional)

**Response time:** Within 48 hours

## Security Overview

CachePilot implements defense-in-depth security:

- **Authentication:** API key-based authentication required
- **Encryption:** TLS for Redis by default. The modes `dual-mode` and `plain-only` also send data unencrypted, use them only in a private network
- **Input Validation:** Strict validation and sanitization
- **Rate Limiting:** Protection against abuse and DoS
- **Audit Logging:** Comprehensive security event logging
- **Secure Defaults:** Security-first default configuration

## Critical Installation Notes

CachePilot makes significant system modifications:
- Installs and configures Nginx
- Manages Docker containers
- Configures SSL/TLS certificates
- Modifies system networking

**Before Installation:**
1. Create full system backup
2. Review installation script
3. Use Ubuntu 22.04+ or Debian 12+ only
4. Plan rollback procedure

### ⚠️ CRITICAL: Installation Security

**NEVER share installation logs, screenshots, or terminal output publicly!**

During installation, sensitive information is displayed that could compromise your system:
- API keys are generated and saved to `/root/.cachepilot-api-key`
- System configuration details are shown
- Network information may be exposed

**After Installation:**
1. **Immediately copy** your API key to a secure password manager
2. **Delete the temporary key file:** `rm /root/.cachepilot-api-key`
3. **Clear your shell history** if you viewed the key: `history -c`
4. **Never commit** the key file to version control
5. **Consider rotating** the key after initial setup for additional security

**If you accidentally exposed your API key:**
1. Generate a new key: `cachepilot api key generate production`
2. Update your applications with the new key
3. Revoke the old key: `cachepilot api key revoke admin`
4. Restart the API: `systemctl restart cachepilot-api`

## Essential Security Configuration

### 1. API Security

**API Keys Location:** `/etc/cachepilot/api-keys.json`

```bash
# Secure API keys file (must be 600)
sudo chmod 600 /etc/cachepilot/api-keys.json

# Rotate default key immediately after installation
cachepilot api key generate production
cachepilot api key revoke admin
cachepilot api restart
```

**CORS Configuration** (`/etc/cachepilot/api.yaml`):
```yaml
security:
  cors_origins:
    - "https://your-domain.com"  # NEVER use "*"
```

**Rate Limiting** (enabled by default): 600 requests per minute for each API key, and for each client address and path.

**Every API key has full access.** The `permissions` field is stored but not checked. Give a key only to people and systems that may manage and delete all tenants.

### 2. Firewall Configuration

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp    # SSH
sudo ufw allow 80/tcp    # HTTP (redirects to HTTPS)
sudo ufw allow 443/tcp   # HTTPS
sudo ufw enable
```

**Never expose:**
- API port 8000 to public internet
- Redis tenant ports directly

### 3. File Permissions

Critical files must have correct permissions:

```bash
# Verify and fix if needed
sudo chmod 600 /etc/cachepilot/api-keys.json
sudo chmod 700 /var/cachepilot/ca
sudo chmod 600 /var/cachepilot/ca/ca.key
```

Do not change `redis.key` in the folders of the tenants: Redis runs as another user in the container and could not read it. The parent folder is closed to other users of the server.

### 4. TLS/SSL

**For nginx (Let's Encrypt):**
```bash
sudo bash /opt/cachepilot/install/scripts/setup-nginx.sh your-domain.com y
```

**Certificate Monitoring:**
```bash
cachepilot check-certs  # Check expiry
# Auto-renewal via cron is configured automatically
```

## Security Checklist

### Pre-Production
- System backup created
- Firewall configured and enabled
- HTTPS with valid certificate
- Default API key rotated
- CORS configured (no wildcards)
- File permissions verified
- Audit logging enabled

### Ongoing Maintenance
- **Daily:** Review critical alerts
- **Weekly:** Check audit logs, verify backups
- **Monthly:** Review firewall rules, test backup restoration
- **Quarterly:** Rotate API keys (recommended every 90 days)
- **Annually:** Security audit, disaster recovery drill

## Common Security Tasks

### Rotate API Key
```bash
cachepilot api key generate new-production-key
# Update applications with new key
cachepilot api key revoke old-key
cachepilot api restart
```

### Check for Suspicious Activity
```bash
# Failed authentication attempts
journalctl -u cachepilot-api | grep auth_failure

# Unusual tenant operations
grep tenant_delete /var/log/cachepilot/audit.log
```

### Block Malicious IP
```bash
sudo ufw deny from <malicious-ip>
```

## Incident Response

If a security incident occurs:

1. **Isolate:** Stop affected services
   ```bash
   sudo systemctl stop cachepilot-api
   ```

2. **Assess:** Review logs for extent of breach
   ```bash
   tail -n 1000 /var/log/cachepilot/audit.log
   ```

3. **Contain:** Block IPs, revoke compromised keys
4. **Recover:** Restore from backup if needed
5. **Document:** Record incident and response actions

## Input Validation

All inputs are validated:
- **Tenant names:** 3-63 lowercase letters, digits and single hyphens, starting with a letter
- **Memory limits:** 64 MB - 4096 MB, Docker limit at least 1.5 times that
- **Ports:** 1024-65535
- **Paths:** Canonicalized, within allowed directories

## Audit Logging

`/var/log/cachepilot/audit.log` has one JSON line for each change to a tenant, backup or API key. Changes by API name the key as `api:<name>`. Reading data is not logged. Requests and failed logins are in `journalctl -u cachepilot-api`.

Logs are rotated daily and kept for 30 days (`/etc/logrotate.d/cachepilot`).

## Additional Security Measures

### For Sensitive Data
- Use full disk encryption
- Implement additional network isolation
- Consider external HSM for key storage
- Enable SELinux/AppArmor policies
- Implement intrusion detection (IDS/IPS)

### Compliance
If subject to compliance requirements (GDPR, HIPAA, PCI-DSS):
- Consult with compliance officer
- Implement additional controls as required
- Document security measures
- Regular security audits

## Support

For security questions:
- **Email:** cachepilot@msrv-digital.de
- **Response time:** Within 48 hours
- **GPG Key:** Available on request

For detailed deployment guidance, see [DEPLOYMENT.md](DEPLOYMENT.md).

---

Last Updated: 2025-11-04 | Version: 2.1.2-Beta
