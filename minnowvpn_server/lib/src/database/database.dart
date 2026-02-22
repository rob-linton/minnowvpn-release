import 'package:logging/logging.dart';
import 'package:postgres/postgres.dart';

/// Database connection pool manager for PostgreSQL
class Database {
  final String host;
  final int port;
  final String database;
  final String username;
  final String password;
  final bool sslEnabled;

  /// Maximum connections in pool
  final int maxConnections;

  Pool? _pool;
  final _log = Logger('Database');

  Database({
    required this.host,
    required this.port,
    required this.database,
    required this.username,
    required this.password,
    this.sslEnabled = false,
    this.maxConnections = 10,
  });

  /// Get the connection pool, creating it if needed
  Future<Pool> get pool async {
    if (_pool == null) {
      _pool = Pool.withEndpoints(
        [
          Endpoint(
            host: host,
            port: port,
            database: database,
            username: username,
            password: password,
          ),
        ],
        settings: PoolSettings(
          maxConnectionCount: maxConnections,
          // Close idle connections after 30 minutes
          maxConnectionAge: const Duration(minutes: 30),
          sslMode: sslEnabled ? SslMode.require : SslMode.disable,
        ),
      );
      _log.info('Database pool initialized (max connections: $maxConnections)');
    }
    return _pool!;
  }

  /// Execute a query with parameters using a pooled connection
  Future<Result> execute(String sql, [Map<String, dynamic>? parameters]) async {
    final p = await pool;
    return p.execute(Sql.named(sql), parameters: parameters ?? {});
  }

  /// Run a function within a transaction
  Future<T> runTx<T>(Future<T> Function(TxSession tx) fn) async {
    final p = await pool;
    return p.runTx(fn);
  }

  /// Close the connection pool
  Future<void> close() async {
    await _pool?.close();
    _pool = null;
    _log.info('Database pool closed');
  }

  /// Run database migrations
  Future<void> migrate() async {
    final p = await pool;

    // Create migrations table if not exists
    await p.execute('''
      CREATE TABLE IF NOT EXISTS _migrations (
        id SERIAL PRIMARY KEY,
        name VARCHAR(255) NOT NULL UNIQUE,
        applied_at TIMESTAMPTZ DEFAULT NOW()
      )
    ''');

    // Get applied migrations
    final applied = await p.execute('SELECT name FROM _migrations');
    final appliedNames = applied.map((r) => r[0] as String).toSet();

    // Run pending migrations
    for (final migration in _migrations) {
      if (!appliedNames.contains(migration.name)) {
        _log.info('Applying migration: ${migration.name}');

        // Split SQL by semicolons followed by newline (to avoid splitting in strings)
        // and filter out empty statements and pure comment lines
        final rawStatements = migration.sql.split(RegExp(r';\s*\n'));
        for (final raw in rawStatements) {
          // Remove comment-only lines and trim
          final lines = raw
              .split('\n')
              .where((line) => !line.trim().startsWith('--'))
              .join('\n')
              .trim();
          if (lines.isNotEmpty) {
            await p.execute(lines);
          }
        }

        await p.execute(
          Sql.named('INSERT INTO _migrations (name) VALUES (@name)'),
          parameters: {'name': migration.name},
        );
      }
    }
  }
}

class _Migration {
  final String name;
  final String sql;

  const _Migration(this.name, this.sql);
}

const _migrations = <_Migration>[
  _Migration('001_initial_schema', '''
    -- Server config (singleton)
    CREATE TABLE IF NOT EXISTS server_config (
      id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
      private_key_enc TEXT NOT NULL,
      public_key TEXT NOT NULL,
      endpoint VARCHAR(255) NOT NULL,
      listen_port INTEGER DEFAULT 51820,
      ip_subnet CIDR NOT NULL,
      dns_servers INET[],
      mtu INTEGER DEFAULT 1420,
      updated_at TIMESTAMPTZ DEFAULT NOW()
    );

    -- Admin users
    CREATE TABLE IF NOT EXISTS admins (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      email VARCHAR(255) UNIQUE NOT NULL,
      password_hash VARCHAR(255),
      role VARCHAR(50) DEFAULT 'admin',
      sso_provider VARCHAR(50),
      sso_subject VARCHAR(255),
      is_active BOOLEAN DEFAULT true,
      last_login_at TIMESTAMPTZ,
      created_at TIMESTAMPTZ DEFAULT NOW()
    );

    -- Clients (VPN devices)
    CREATE TABLE IF NOT EXISTS clients (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      name VARCHAR(255) NOT NULL,
      description TEXT,
      user_email VARCHAR(255),
      user_name VARCHAR(255),
      sso_provider VARCHAR(50),
      sso_subject VARCHAR(255),

      -- WireGuard keys (base64 encoded)
      public_key TEXT NOT NULL UNIQUE,
      private_key_enc TEXT NOT NULL,
      preshared_key TEXT,

      -- Network
      assigned_ip INET NOT NULL UNIQUE,
      allowed_ips INET[] DEFAULT ARRAY['10.0.0.0/24'::INET],

      -- Device info
      platform VARCHAR(50),
      platform_version VARCHAR(50),
      client_version VARCHAR(50),
      hardware_id VARCHAR(255),

      -- Status
      status VARCHAR(20) DEFAULT 'active',
      last_seen_at TIMESTAMPTZ,
      last_config_fetch TIMESTAMPTZ,

      created_at TIMESTAMPTZ DEFAULT NOW(),
      updated_at TIMESTAMPTZ DEFAULT NOW(),
      expires_at TIMESTAMPTZ
    );

    -- Audit log (append-only)
    CREATE TABLE IF NOT EXISTS audit_log (
      id BIGSERIAL PRIMARY KEY,
      timestamp TIMESTAMPTZ DEFAULT NOW(),
      actor_type VARCHAR(50) NOT NULL,
      actor_id UUID,
      actor_name VARCHAR(255),
      event_type VARCHAR(100) NOT NULL,
      resource_type VARCHAR(50),
      resource_id UUID,
      resource_name VARCHAR(255),
      details JSONB,
      ip_address INET,
      user_agent TEXT
    );

    -- Error log
    CREATE TABLE IF NOT EXISTS error_log (
      id BIGSERIAL PRIMARY KEY,
      timestamp TIMESTAMPTZ DEFAULT NOW(),
      severity VARCHAR(20) NOT NULL,
      component VARCHAR(100) NOT NULL,
      client_id UUID REFERENCES clients(id),
      message TEXT NOT NULL,
      stack_trace TEXT,
      details JSONB
    );

    -- Connection log
    CREATE TABLE IF NOT EXISTS connection_log (
      id BIGSERIAL PRIMARY KEY,
      client_id UUID NOT NULL REFERENCES clients(id),
      connected_at TIMESTAMPTZ NOT NULL,
      disconnected_at TIMESTAMPTZ,
      duration_secs INTEGER,
      source_ip INET,
      bytes_sent BIGINT DEFAULT 0,
      bytes_received BIGINT DEFAULT 0,
      disconnect_reason VARCHAR(100)
    );

    -- Client releases (for auto-update)
    CREATE TABLE IF NOT EXISTS client_releases (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      version VARCHAR(50) NOT NULL,
      platform VARCHAR(50) NOT NULL,
      architecture VARCHAR(20) NOT NULL,
      download_url TEXT NOT NULL,
      signature TEXT NOT NULL,
      sha256_hash VARCHAR(64) NOT NULL,
      file_size BIGINT NOT NULL,
      release_notes TEXT,
      is_mandatory BOOLEAN DEFAULT false,
      published_at TIMESTAMPTZ DEFAULT NOW(),
      UNIQUE(version, platform, architecture)
    );

    -- Indexes
    CREATE INDEX IF NOT EXISTS idx_clients_status ON clients(status);
    CREATE INDEX IF NOT EXISTS idx_clients_hardware_id ON clients(hardware_id);
    CREATE INDEX IF NOT EXISTS idx_audit_log_timestamp ON audit_log(timestamp DESC);
    CREATE INDEX IF NOT EXISTS idx_audit_log_event_type ON audit_log(event_type);
    CREATE INDEX IF NOT EXISTS idx_error_log_timestamp ON error_log(timestamp DESC);
    CREATE INDEX IF NOT EXISTS idx_connection_log_client ON connection_log(client_id);
  '''),

  _Migration('002_sso_configs', '''
    -- SSO provider configurations
    CREATE TABLE IF NOT EXISTS sso_configs (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      provider_id VARCHAR(50) UNIQUE NOT NULL,
      client_id VARCHAR(255) NOT NULL,
      client_secret VARCHAR(255),
      tenant_id VARCHAR(255),
      domain VARCHAR(255),
      scopes TEXT[] DEFAULT ARRAY['openid', 'profile', 'email'],
      enabled BOOLEAN DEFAULT true,
      metadata JSONB,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      updated_at TIMESTAMPTZ DEFAULT NOW()
    );

    -- Add updated_at column to admins if not exists
    ALTER TABLE admins ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT NOW();

    -- Index for enabled providers
    CREATE INDEX IF NOT EXISTS idx_sso_configs_enabled ON sso_configs(enabled) WHERE enabled = true;
  '''),

  _Migration('003_enrollment_codes', '''
    -- Enrollment codes for seamless device onboarding
    CREATE TABLE IF NOT EXISTS enrollment_codes (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      client_id UUID NOT NULL REFERENCES clients(id) ON DELETE CASCADE,
      code VARCHAR(8) NOT NULL UNIQUE,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      expires_at TIMESTAMPTZ NOT NULL,
      redeemed_at TIMESTAMPTZ,
      redeemed_by_hardware_id VARCHAR(255)
    );

    -- Add device_token_hash to clients for token validation
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS device_token_hash VARCHAR(64);

    -- Indexes for enrollment_codes
    CREATE INDEX IF NOT EXISTS idx_enrollment_codes_code ON enrollment_codes(code);
    CREATE INDEX IF NOT EXISTS idx_enrollment_codes_client ON enrollment_codes(client_id);
    CREATE INDEX IF NOT EXISTS idx_enrollment_codes_expires ON enrollment_codes(expires_at) WHERE redeemed_at IS NULL;
  '''),

  _Migration('004_email_settings', '''
    -- Email/SMTP settings (singleton)
    CREATE TABLE IF NOT EXISTS email_settings (
      id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
      enabled BOOLEAN DEFAULT false,
      smtp_host VARCHAR(255),
      smtp_port INTEGER DEFAULT 587,
      smtp_username VARCHAR(255),
      smtp_password_enc TEXT,
      use_ssl BOOLEAN DEFAULT false,
      use_starttls BOOLEAN DEFAULT true,
      from_email VARCHAR(255),
      from_name VARCHAR(255) DEFAULT 'MinnowVPN',
      last_test_at TIMESTAMPTZ,
      last_test_success BOOLEAN,
      updated_at TIMESTAMPTZ DEFAULT NOW()
    );
  '''),

  _Migration('005_api_keys', '''
    -- API keys for programmatic access
    CREATE TABLE IF NOT EXISTS api_keys (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      name VARCHAR(255) NOT NULL,
      key_hash VARCHAR(64) NOT NULL UNIQUE,
      key_prefix VARCHAR(12) NOT NULL,
      permissions VARCHAR(50) DEFAULT 'read',
      created_by UUID REFERENCES admins(id),
      created_at TIMESTAMPTZ DEFAULT NOW(),
      last_used_at TIMESTAMPTZ,
      expires_at TIMESTAMPTZ,
      is_active BOOLEAN DEFAULT true
    );

    CREATE INDEX idx_api_keys_hash ON api_keys(key_hash);
    CREATE INDEX idx_api_keys_active ON api_keys(is_active) WHERE is_active = true;
  '''),

  _Migration('006_api_keys_permissions_constraint', '''
    -- Add CHECK constraint to validate permissions values
    ALTER TABLE api_keys ADD CONSTRAINT chk_api_keys_permissions
      CHECK (permissions IN ('read', 'write', 'admin'));
  '''),

  _Migration('007_client_hostname', '''
    -- Add hostname column for device identity locking
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS hostname VARCHAR(255);

    -- Index for hostname lookups
    CREATE INDEX IF NOT EXISTS idx_clients_hostname ON clients(hostname);
  '''),

  _Migration('008_audit_log_severity', '''
    -- Add severity column to audit_log for event classification
    ALTER TABLE audit_log ADD COLUMN IF NOT EXISTS severity VARCHAR(20) NOT NULL DEFAULT 'INFO';

    -- Backfill existing events based on event_type
    UPDATE audit_log SET severity = CASE
      WHEN event_type IN ('HOSTNAME_MISMATCH', 'ENROLLMENT_RATE_LIMITED', 'CLIENT_DELETED',
                          'ADMIN_DELETED', 'API_KEY_REVOKED', 'VPN_SETTINGS_UPDATED',
                          'SSO_CONFIG_SAVED', 'SSO_CONFIG_DELETED') THEN 'ALERT'
      WHEN event_type IN ('LOGIN_FAILED', 'EMAIL_TEST_FAILED', 'CLIENT_DISABLED',
                          'CLIENT_KEYS_REGENERATED', 'ENROLLMENT_CODE_REVOKED') THEN 'WARNING'
      ELSE 'INFO'
    END WHERE severity = 'INFO';

    -- Add index for severity filtering
    CREATE INDEX IF NOT EXISTS idx_audit_log_severity ON audit_log(severity);
    CREATE INDEX IF NOT EXISTS idx_audit_log_severity_timestamp ON audit_log(severity, timestamp DESC);
  '''),

  _Migration('009_sso_encrypt_client_secret', '''
    -- Add encrypted client secret column
    -- The plaintext client_secret column is kept temporarily for migration
    -- but new secrets will only be stored in client_secret_enc
    ALTER TABLE sso_configs ADD COLUMN IF NOT EXISTS client_secret_enc TEXT;

    -- Note: Migration of existing plaintext secrets to encrypted format
    -- must be done at application startup with access to the encryption key.
    -- The application will read client_secret if client_secret_enc is null,
    -- and will encrypt and store to client_secret_enc on next config save.
  '''),

  _Migration('010_add_performance_indexes', '''
    -- Performance indexes for common query patterns
    -- NOTE: For large production databases, run these manually with CONCURRENTLY:
    --   CREATE INDEX CONCURRENTLY idx_name ON table(columns);
    -- CONCURRENTLY cannot be used inside a transaction block.

    -- Audit log: queries by actor and timestamp
    CREATE INDEX IF NOT EXISTS idx_audit_log_actor_timestamp
      ON audit_log(actor_id, timestamp DESC);

    -- Audit log: queries by resource
    CREATE INDEX IF NOT EXISTS idx_audit_log_resource
      ON audit_log(resource_type, resource_id);

    -- Enrollment codes: lookup by client with expiry filtering
    CREATE INDEX IF NOT EXISTS idx_enrollment_codes_client_expires
      ON enrollment_codes(client_id, expires_at)
      WHERE redeemed_at IS NULL;

    -- Connection log: queries by client and connection time
    CREATE INDEX IF NOT EXISTS idx_connection_log_client_connected
      ON connection_log(client_id, connected_at DESC);

    -- Clients: filtering by status with creation date ordering
    CREATE INDEX IF NOT EXISTS idx_clients_status_created
      ON clients(status, created_at DESC);

    -- Clients: lookups by user email for SSO
    CREATE INDEX IF NOT EXISTS idx_clients_user_email
      ON clients(user_email)
      WHERE user_email IS NOT NULL;

    -- API keys: active key lookups by expiry
    CREATE INDEX IF NOT EXISTS idx_api_keys_active_expires
      ON api_keys(is_active, expires_at)
      WHERE is_active = true;
  '''),

  _Migration('011_user_authentication', '''
    -- Users table (VPN end-users, separate from admins)
    CREATE TABLE IF NOT EXISTS users (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      email VARCHAR(255) UNIQUE NOT NULL,
      email_verified_at TIMESTAMPTZ,
      password_hash VARCHAR(255),
      name VARCHAR(255),

      -- SSO linking (same pattern as admins)
      sso_provider VARCHAR(50),
      sso_subject VARCHAR(255),

      -- Status & limits
      status VARCHAR(20) DEFAULT 'pending',
      device_limit INT DEFAULT 5,

      -- Security
      failed_login_attempts INT DEFAULT 0,
      locked_until TIMESTAMPTZ,

      -- Metadata
      last_login_at TIMESTAMPTZ,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      updated_at TIMESTAMPTZ DEFAULT NOW(),
      expires_at TIMESTAMPTZ,

      -- Allow pending state (neither password nor SSO yet)
      CONSTRAINT users_active_auth_check CHECK (
        status = 'pending' OR password_hash IS NOT NULL OR sso_subject IS NOT NULL
      )
    );

    CREATE INDEX IF NOT EXISTS idx_users_email ON users(email);
    CREATE INDEX IF NOT EXISTS idx_users_sso ON users(sso_provider, sso_subject);
    CREATE INDEX IF NOT EXISTS idx_users_status ON users(status);

    -- User sessions for session management
    CREATE TABLE IF NOT EXISTS user_sessions (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      device_id UUID REFERENCES clients(id) ON DELETE SET NULL,
      token_jti VARCHAR(64) UNIQUE NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      expires_at TIMESTAMPTZ NOT NULL,
      last_activity_at TIMESTAMPTZ DEFAULT NOW(),
      ip_address INET,
      user_agent TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_user_sessions_user ON user_sessions(user_id);
    CREATE INDEX IF NOT EXISTS idx_user_sessions_jti ON user_sessions(token_jti);
    CREATE INDEX IF NOT EXISTS idx_user_sessions_expires ON user_sessions(expires_at);

    -- Password reset tokens
    CREATE TABLE IF NOT EXISTS password_reset_tokens (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      token_hash VARCHAR(64) NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      expires_at TIMESTAMPTZ NOT NULL,
      used_at TIMESTAMPTZ
    );

    CREATE INDEX IF NOT EXISTS idx_password_reset_user ON password_reset_tokens(user_id);

    -- Device settings (singleton for global device management settings)
    CREATE TABLE IF NOT EXISTS device_settings (
      id INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
      key_expiry_enabled BOOLEAN DEFAULT false,
      key_expiry_days INT DEFAULT 180,
      key_expiry_warning_days INT DEFAULT 7,
      device_approval_required BOOLEAN DEFAULT false,
      auto_approve_sso_users BOOLEAN DEFAULT true,
      magic_dns_enabled BOOLEAN DEFAULT false,
      magic_dns_suffix VARCHAR(255),
      updated_at TIMESTAMPTZ DEFAULT NOW()
    );

    -- Insert default device settings
    INSERT INTO device_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;

    -- Add user_id to clients table for linking devices to users
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS user_id UUID REFERENCES users(id) ON DELETE SET NULL;

    -- Add key expiry fields
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS key_expires_at TIMESTAMPTZ;
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS key_expiry_days INT;

    -- Add device approval fields
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS approval_status VARCHAR(20) DEFAULT 'auto_approved';
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS approved_by UUID REFERENCES admins(id);
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;

    -- Add MagicDNS fields
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS dns_name VARCHAR(63);
    ALTER TABLE clients ADD COLUMN IF NOT EXISTS dns_fqdn VARCHAR(255);

    -- Indexes for new client columns
    CREATE INDEX IF NOT EXISTS idx_clients_user_id ON clients(user_id);
    CREATE INDEX IF NOT EXISTS idx_clients_key_expires ON clients(key_expires_at) WHERE key_expires_at IS NOT NULL;
    CREATE INDEX IF NOT EXISTS idx_clients_approval ON clients(approval_status);
    CREATE INDEX IF NOT EXISTS idx_clients_dns_name ON clients(dns_name);

    -- Prevent same hardware_id for multiple devices owned by same user
    CREATE UNIQUE INDEX IF NOT EXISTS idx_clients_user_hardware
      ON clients(user_id, hardware_id)
      WHERE user_id IS NOT NULL AND hardware_id IS NOT NULL;

    -- Unique DNS names within the network
    CREATE UNIQUE INDEX IF NOT EXISTS idx_clients_dns_name_unique
      ON clients(dns_name)
      WHERE dns_name IS NOT NULL;

    -- Add comments to deprecate orphaned user fields
    COMMENT ON COLUMN clients.user_email IS 'DEPRECATED: Use user_id FK instead. Retained for anonymous device metadata only.';
    COMMENT ON COLUMN clients.user_name IS 'DEPRECATED: Use user_id FK instead. Retained for anonymous device metadata only.';
  '''),

  _Migration('012_scim_tables', '''
    -- SCIM API tokens (same pattern as API keys)
    CREATE TABLE IF NOT EXISTS scim_tokens (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      name VARCHAR(255) NOT NULL,
      token_hash VARCHAR(64) NOT NULL,
      token_prefix VARCHAR(12) NOT NULL,
      provider VARCHAR(50),
      created_by UUID REFERENCES admins(id),
      created_at TIMESTAMPTZ DEFAULT NOW(),
      last_used_at TIMESTAMPTZ,
      is_active BOOLEAN DEFAULT true
    );

    CREATE INDEX IF NOT EXISTS idx_scim_tokens_hash ON scim_tokens(token_hash);
    CREATE INDEX IF NOT EXISTS idx_scim_tokens_active ON scim_tokens(is_active);

    -- SCIM sync log for debugging (30-day retention)
    CREATE TABLE IF NOT EXISTS scim_sync_log (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      provider VARCHAR(50) NOT NULL,
      operation VARCHAR(20) NOT NULL,
      resource_type VARCHAR(20) NOT NULL,
      resource_id VARCHAR(255),
      user_id UUID REFERENCES users(id),
      request_body JSONB,
      response_status INT,
      error_message TEXT,
      created_at TIMESTAMPTZ DEFAULT NOW()
    );

    CREATE INDEX IF NOT EXISTS idx_scim_sync_created ON scim_sync_log(created_at);
    CREATE INDEX IF NOT EXISTS idx_scim_sync_user ON scim_sync_log(user_id);
  '''),

  _Migration('013_feature_flags', '''
    -- Feature flags (singleton row, like server_config)
    CREATE TABLE IF NOT EXISTS feature_flags (
      id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
      user_auth_enabled BOOLEAN DEFAULT false,
      key_expiry_enabled BOOLEAN DEFAULT false,
      device_approval_enabled BOOLEAN DEFAULT false,
      magic_dns_enabled BOOLEAN DEFAULT false,
      updated_at TIMESTAMPTZ DEFAULT NOW()
    );

    -- Insert default row
    INSERT INTO feature_flags (id) VALUES (1) ON CONFLICT DO NOTHING;
  '''),
];
