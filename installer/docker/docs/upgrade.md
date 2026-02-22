# Upgrade Guide

This guide covers upgrade procedures for MinnowVPN Docker deployments.

## Upgrade Methods

### Automatic Updates (Watchtower)

MinnowVPN uses [Watchtower](https://containrrr.dev/watchtower/) for automatic container updates.

**Default schedule**: Daily at 4:00 AM UTC

Watchtower automatically:
- Checks for new images on Docker Hub
- Pulls updated images
- Restarts containers with new images
- Cleans up old images

**To disable automatic updates**:
```bash
docker compose stop watchtower
```

### Manual Update

For immediate updates or when Watchtower is disabled:

```bash
cd /path/to/minnowvpn

# Pull latest images
docker compose pull

# Restart with new images
docker compose up -d

# Verify update
docker compose ps
```

### Source Update (Building from Source)

If you're building images from source:

```bash
cd /path/to/minnowvpn

# Pull latest code
git pull

# Rebuild all images
docker compose build --no-cache

# Restart with new images
docker compose down
docker compose up -d
```

## Pre-Upgrade Checklist

Before any upgrade, complete this checklist:

- [ ] **Create backup**: `./scripts/backup.sh`
- [ ] **Check disk space**: `df -h` (need ~2GB free for images)
- [ ] **Review changelog**: Check for breaking changes
- [ ] **Schedule maintenance window** (if major upgrade)
- [ ] **Notify users** (if downtime expected)
- [ ] **Verify backup**: Test backup extraction

```bash
# Quick pre-upgrade check
./scripts/backup.sh
df -h /var/lib/docker
docker compose ps
```

## Version Compatibility

### Database Migrations

MinnowVPN handles database migrations automatically on startup. The Dart server:
1. Checks current schema version
2. Applies any pending migrations
3. Logs migration status

**Migration logs**:
```bash
docker compose logs dart-server | grep -i migrat
```

### Breaking Changes

| Version | Breaking Change | Action Required |
|---------|-----------------|-----------------|
| 1.0 → 1.1 | None | Standard upgrade |
| 0.x → 1.0 | Config format change | Review `.env` file |

Check the [CHANGELOG.md](../CHANGELOG.md) for detailed version notes.

## Upgrade Procedures by Type

### Patch Update (1.0.0 → 1.0.1)

**Risk**: Low
**Downtime**: ~30 seconds

```bash
docker compose pull
docker compose up -d
```

### Minor Update (1.0.x → 1.1.0)

**Risk**: Low to Medium
**Downtime**: 1-2 minutes

```bash
# Backup first
./scripts/backup.sh

# Update
docker compose pull
docker compose up -d

# Verify
docker compose ps
docker compose logs --tail=50
```

### Major Update (1.x → 2.0)

**Risk**: Medium to High
**Downtime**: 5-15 minutes

```bash
# Full backup
./scripts/backup.sh

# Review breaking changes in changelog
cat CHANGELOG.md

# Stop services
docker compose down

# Update configuration if needed
nano .env

# Pull new images
docker compose pull

# Start services
docker compose up -d

# Monitor startup
docker compose logs -f
```

## Rollback Procedure

If an upgrade causes issues, rollback to the previous version:

### Quick Rollback (Within 24 Hours)

Docker keeps old images locally for a short time:

```bash
# List available images
docker images minnowvpn/api

# Rollback to specific version
docker compose down

# Edit docker-compose.yml or use image tag
# image: minnowvpn/api:1.0.0

docker compose up -d
```

### Full Rollback (From Backup)

```bash
# Stop current deployment
docker compose down

# Restore from backup
./scripts/restore.sh ./backups/minnowvpn_YYYYMMDD_HHMMSS.tar.gz

# Verify
docker compose ps
```

## Zero-Downtime Upgrades

For high-availability deployments, consider:

### Blue-Green Deployment

1. Deploy new version alongside existing
2. Test new deployment
3. Switch traffic (update DNS/load balancer)
4. Decommission old deployment

### Rolling Updates

For Kubernetes/Swarm deployments:
- Use `replicas: 2` or more
- Configure rolling update strategy
- Set health checks for readiness

## Post-Upgrade Verification

After any upgrade, verify:

```bash
# 1. Check all containers are running
docker compose ps

# 2. Check logs for errors
docker compose logs --tail=100 | grep -i error

# 3. Test health endpoint
curl -s http://localhost:8080/api/v1/health | jq .

# 4. Test web console
curl -sk https://your-domain.com/api/v1/health

# 5. Verify database connectivity
docker compose exec postgres psql -U minnowvpn -c "SELECT 1;"

# 6. Check metrics (if monitoring enabled)
curl -s http://localhost:8080/metrics | head -20
```

## Troubleshooting

### Container Won't Start After Upgrade

```bash
# Check logs
docker compose logs dart-server

# Check for migration errors
docker compose logs dart-server | grep -i "migration\|error"

# Restart with clean state
docker compose down
docker compose up -d
```

### Database Migration Failed

```bash
# Check migration status
docker compose logs dart-server | grep -i migration

# If stuck, try manual migration
docker compose exec dart-server dart run bin/migrate.dart

# As last resort, restore from backup
./scripts/restore.sh ./backups/latest
```

### Port Conflicts

```bash
# Check what's using the port
sudo lsof -i :443
sudo lsof -i :80

# Stop conflicting service or change ports in .env
```

### Image Pull Failed

```bash
# Check Docker Hub status
curl -s https://status.docker.com/

# Try pulling individually
docker pull minnowvpn/api:latest
docker pull minnowvpn/console:latest

# Check disk space
df -h /var/lib/docker
```

## Monitoring During Upgrades

### Health Checks

```bash
# Watch container health
watch docker compose ps

# Monitor logs in real-time
docker compose logs -f
```

### Prometheus Alerts

If using the monitoring stack, these alerts indicate upgrade issues:

| Alert | Meaning |
|-------|---------|
| `ContainerDown` | Container failed to start |
| `HighErrorRate` | Application errors after upgrade |
| `DatabaseConnectionFailed` | Database connectivity issues |

## Best Practices

1. **Always backup before upgrading** - Even for minor updates
2. **Test in staging first** - If you have a staging environment
3. **Schedule maintenance windows** - For major upgrades
4. **Monitor after upgrades** - Watch logs and metrics for 24 hours
5. **Document custom changes** - Note any modifications to configs
6. **Keep upgrade history** - Log what was upgraded and when
