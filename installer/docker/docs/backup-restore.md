# Backup and Restore Guide

This guide covers backup and restore procedures for MinnowVPN Docker deployments.

## What Gets Backed Up

The backup script creates a complete snapshot of:

| Component | File | Description |
|-----------|------|-------------|
| PostgreSQL | `postgres.dump` | Binary database dump (pg_dump -Fc) |
| PostgreSQL | `postgres.sql.gz` | SQL dump for readability |
| Redis | `redis.rdb` | Redis snapshot |
| Environment | `.env` | Domain, ports, feature flags |
| Secrets | `secrets/` | JWT secret, encryption key, passwords |
| Caddyfile | `Caddyfile` | Reverse proxy configuration |
| Config | `config/` | Prometheus, Grafana, etc. |
| Certificates | `caddy_data/` | Let's Encrypt certificates |

## Running Backups

### Manual Backup

```bash
cd /path/to/minnowvpn

# Backup to default location (./backups/)
./scripts/backup.sh

# Backup to custom location
./scripts/backup.sh /mnt/backup/minnowvpn
```

Output: `minnowvpn_YYYYMMDD_HHMMSS.tar.gz`

### Scheduled Backups (Cron)

Add to crontab (`crontab -e`):

```bash
# Daily backup at 3:00 AM
0 3 * * * /opt/minnowvpn/scripts/backup.sh /mnt/backups >> /var/log/minnowvpn-backup.log 2>&1

# Weekly backup (Sunday 2:00 AM) to remote storage
0 2 * * 0 /opt/minnowvpn/scripts/backup.sh /tmp && rclone copy /tmp/minnowvpn_*.tar.gz remote:backups/
```

### Remote Backup Example

```bash
# Backup and upload to S3
./scripts/backup.sh /tmp
aws s3 cp /tmp/minnowvpn_*.tar.gz s3://my-bucket/backups/

# Backup and upload via rclone (supports many providers)
./scripts/backup.sh /tmp
rclone copy /tmp/minnowvpn_*.tar.gz gdrive:MinnowVPN/backups/
```

## Restore Procedure

### Pre-Restore Checklist

1. Stop any running MinnowVPN instance
2. Note the current domain in `.env` (may need to update if restoring to different server)
3. Ensure Docker and Docker Compose are installed
4. Verify you have the backup archive

### Restore Steps

```bash
cd /path/to/minnowvpn

# From backup directory
./scripts/restore.sh ./backups/minnowvpn_20240101_120000

# From archive
./scripts/restore.sh ./backups/minnowvpn_20240101_120000.tar.gz
```

The restore script will:
1. Extract the archive (if needed)
2. Show what will be restored
3. Ask for confirmation
4. Stop all containers
5. Restore configuration files
6. Start PostgreSQL and Redis
7. Restore database
8. Restore Redis data
9. Start all containers
10. Restore SSL certificates

### Post-Restore Verification

```bash
# Check container status
docker compose ps

# Check logs for errors
docker compose logs --tail=100

# Verify database connection
docker compose exec postgres psql -U minnowvpn -c "SELECT COUNT(*) FROM clients;"

# Test web access
curl -k https://your-domain.com/api/v1/health
```

## Backup Retention

The backup script automatically keeps the **last 7 backups** and removes older ones.

To customize retention:
```bash
# Edit backup.sh and change the number in cleanup_old_backups()
ls -1t minnowvpn_*.tar.gz | tail -n +8 | xargs rm -f  # Keep 7
ls -1t minnowvpn_*.tar.gz | tail -n +31 | xargs rm -f # Keep 30
```

### Storage Requirements

| Deployment Size | Typical Backup Size | 7-Day Retention |
|-----------------|---------------------|-----------------|
| Small (<100 clients) | ~5-10 MB | ~70 MB |
| Medium (100-1000 clients) | ~50-100 MB | ~700 MB |
| Large (1000+ clients) | ~200-500 MB | ~3.5 GB |

## Disaster Recovery

### Complete System Recovery

If the server is lost, restore to a new server:

1. **Provision new server** with Docker installed

2. **Clone MinnowVPN**:
   ```bash
   git clone https://github.com/rob-linton/minnowvpn-release.git
   cd minnowvpn-release/installer/docker
   ```

3. **Restore from backup**:
   ```bash
   ./scripts/restore.sh /path/to/backup.tar.gz
   ```

4. **Update DNS** to point to new server IP

5. **Verify certificates** (may need to reissue if DNS changed):
   ```bash
   docker compose restart caddy
   docker compose logs caddy
   ```

### Recovery Time Objectives (RTO)

| Scenario | Estimated RTO |
|----------|---------------|
| Container restart | 1-2 minutes |
| Full restore (same server) | 5-10 minutes |
| Full restore (new server) | 30-60 minutes |

### Recovery Point Objectives (RPO)

| Backup Frequency | Maximum Data Loss |
|------------------|-------------------|
| Daily | Up to 24 hours |
| Every 6 hours | Up to 6 hours |
| Hourly | Up to 1 hour |

## Troubleshooting

### Backup Fails

**PostgreSQL not running**:
```bash
docker compose up -d postgres
./scripts/backup.sh
```

**Permission denied**:
```bash
sudo ./scripts/backup.sh
# Or fix permissions
sudo chown -R $USER:$USER ./backups
```

### Restore Fails

**Database restore error**:
```bash
# Try SQL dump instead of binary
gunzip -c backup/postgres.sql.gz | docker compose exec -T postgres psql -U minnowvpn -d minnowvpn
```

**Certificates not working after restore**:
```bash
# Request new certificates
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile
```

### Verify Backup Integrity

```bash
# Test extraction
tar -tzf minnowvpn_*.tar.gz

# Check PostgreSQL dump
pg_restore -l backup/postgres.dump | head -20
```

## Best Practices

1. **Test restores regularly** - Don't wait for a disaster to discover backup issues
2. **Store backups off-site** - Use cloud storage or a different physical location
3. **Encrypt sensitive backups** - Especially if storing off-site
4. **Monitor backup jobs** - Set up alerts for failed backups
5. **Document your backup location** - Ensure team members know where backups are stored
