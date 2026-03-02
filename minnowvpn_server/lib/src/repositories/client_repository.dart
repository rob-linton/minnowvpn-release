import '../database/database.dart';
import '../models/client.dart';

/// Repository for VPN client data access
class ClientRepository {
  final Database db;

  ClientRepository(this.db);

  /// List clients with pagination and filtering
  Future<Map<String, dynamic>> list({
    int page = 1,
    int limit = 50,
    String? status,
    String? search,
  }) async {
    final offset = (page - 1) * limit;

    var whereClauses = <String>[];
    var whereParams = <String, dynamic>{};

    if (status != null) {
      whereClauses.add('c.status = @status');
      whereParams['status'] = status;
    }

    if (search != null && search.isNotEmpty) {
      whereClauses.add('(c.name ILIKE @search OR COALESCE(u.email, c.user_email) ILIKE @search OR COALESCE(u.name, c.user_name) ILIKE @search)');
      whereParams['search'] = '%$search%';
    }

    final whereClause =
        whereClauses.isEmpty ? '' : 'WHERE ${whereClauses.join(' AND ')}';

    // Get total count (only pass where params, not limit/offset)
    final countResult = await db.execute(
      'SELECT COUNT(*) FROM clients c LEFT JOIN users u ON c.user_id = u.id $whereClause',
      whereParams.isEmpty ? null : whereParams,
    );
    final total = countResult.first[0] as int;

    // Get page of clients (include limit and offset)
    final queryParams = <String, dynamic>{
      ...whereParams,
      'limit': limit,
      'offset': offset,
    };

    final result = await db.execute('''
      SELECT c.*,
             COALESCE(u.email, c.user_email) AS user_email,
             COALESCE(u.name, c.user_name) AS user_name
      FROM clients c
      LEFT JOIN users u ON c.user_id = u.id
      $whereClause
      ORDER BY c.created_at DESC
      LIMIT @limit OFFSET @offset
    ''', queryParams);

    final clients = result.map((row) => Client.fromRow(row.toColumnMap())).toList();

    return {
      'clients': clients.map((c) => c.toJson()).toList(),
      'pagination': {
        'page': page,
        'limit': limit,
        'total': total,
        'total_pages': (total / limit).ceil(),
      },
    };
  }

  /// Get client by ID (joins users table for email/name)
  Future<Client?> getById(String id) async {
    final result = await db.execute('''
      SELECT c.*,
             COALESCE(u.email, c.user_email) AS user_email,
             COALESCE(u.name, c.user_name) AS user_name
      FROM clients c
      LEFT JOIN users u ON c.user_id = u.id
      WHERE c.id = @id
    ''', {'id': id});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Get client by public key
  Future<Client?> getByPublicKey(String publicKey) async {
    final result = await db.execute(
      'SELECT * FROM clients WHERE public_key = @key',
      {'key': publicKey},
    );

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Get client by hardware ID
  Future<Client?> getByHardwareId(String hardwareId) async {
    final result = await db.execute(
      'SELECT * FROM clients WHERE hardware_id = @hardware_id',
      {'hardware_id': hardwareId},
    );

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// List all active clients (for loading peers into VPN daemon)
  Future<List<Client>> listActive() async {
    final result = await db.execute(
      "SELECT * FROM clients WHERE status = 'active'",
    );
    return result.map((row) => Client.fromRow(row.toColumnMap())).toList();
  }

  /// Create a new client
  Future<Client> create({
    required String name,
    String? description,
    String? userEmail,
    String? userName,
    required String publicKey,
    required String privateKeyEnc,
    String? presharedKey,
    required String assignedIp,
    List<String>? allowedIps,
    String? platform,
    String? hardwareId,
  }) async {
    final result = await db.execute('''
      INSERT INTO clients (
        name, description, user_email, user_name,
        public_key, private_key_enc, preshared_key,
        assigned_ip, allowed_ips, platform, hardware_id
      ) VALUES (
        @name, @description, @user_email, @user_name,
        @public_key, @private_key_enc, @preshared_key,
        @assigned_ip::inet, @allowed_ips::inet[], @platform, @hardware_id
      )
      RETURNING *
    ''', {
      'name': name,
      'description': description,
      'user_email': userEmail,
      'user_name': userName,
      'public_key': publicKey,
      'private_key_enc': privateKeyEnc,
      'preshared_key': presharedKey,
      'assigned_ip': assignedIp,
      'allowed_ips': allowedIps != null ? '{${allowedIps.join(',')}}' : '{10.0.0.0/24}',
      'platform': platform,
      'hardware_id': hardwareId,
    });

    return Client.fromRow(result.first.toColumnMap());
  }

  /// Update a client
  Future<Client?> update(String id, Map<String, dynamic> data) async {
    final setClauses = <String>[];
    final params = <String, dynamic>{'id': id};

    final allowedFields = [
      'name',
      'description',
      'user_email',
      'user_name',
      'status',
      'platform',
      'platform_version',
      'client_version',
      'hardware_id',
      'hostname',
    ];

    for (final field in allowedFields) {
      if (data.containsKey(field)) {
        setClauses.add('$field = @$field');
        params[field] = data[field];
      }
    }

    if (data.containsKey('allowed_ips')) {
      setClauses.add('allowed_ips = @allowed_ips::inet[]');
      params['allowed_ips'] = '{${(data['allowed_ips'] as List).join(',')}}';
    }

    if (setClauses.isEmpty) return getById(id);

    setClauses.add('updated_at = NOW()');

    final result = await db.execute('''
      UPDATE clients
      SET ${setClauses.join(', ')}
      WHERE id = @id
      RETURNING *
    ''', params);

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Set client status
  Future<Client?> setStatus(String id, String status) async {
    final result = await db.execute('''
      UPDATE clients
      SET status = @status, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'status': status});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Update client keys
  Future<Client?> updateKeys(
    String id, {
    required String publicKey,
    required String privateKeyEnc,
    String? presharedKey,
  }) async {
    final result = await db.execute('''
      UPDATE clients
      SET public_key = @public_key,
          private_key_enc = @private_key_enc,
          preshared_key = @preshared_key,
          updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {
      'id': id,
      'public_key': publicKey,
      'private_key_enc': privateKeyEnc,
      'preshared_key': presharedKey,
    });

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Update last seen timestamp
  Future<void> updateLastSeen(String id) async {
    await db.execute('''
      UPDATE clients SET last_seen_at = NOW() WHERE id = @id
    ''', {'id': id});
  }

  /// Update last config fetch timestamp
  Future<void> updateLastConfigFetch(String id) async {
    await db.execute('''
      UPDATE clients SET last_config_fetch = NOW() WHERE id = @id
    ''', {'id': id});
  }

  /// Update device token hash (for enrollment/authentication)
  Future<void> updateDeviceTokenHash(String id, String tokenHash) async {
    await db.execute('''
      UPDATE clients
      SET device_token_hash = @token_hash, updated_at = NOW()
      WHERE id = @id
    ''', {'id': id, 'token_hash': tokenHash});
  }

  /// Verify device token hash matches stored hash
  Future<bool> verifyDeviceTokenHash(String id, String tokenHash) async {
    final result = await db.execute('''
      SELECT device_token_hash FROM clients WHERE id = @id
    ''', {'id': id});

    if (result.isEmpty) return false;
    final storedHash = result.first[0] as String?;
    return storedHash == tokenHash;
  }

  /// Delete a client and its dependent log records.
  /// connection_log and error_log lack ON DELETE CASCADE so must be cleared first.
  Future<bool> delete(String id) async {
    await db.execute(
      'DELETE FROM connection_log WHERE client_id = @id',
      {'id': id},
    );
    await db.execute(
      'DELETE FROM error_log WHERE client_id = @id',
      {'id': id},
    );
    final result = await db.execute(
      'DELETE FROM clients WHERE id = @id',
      {'id': id},
    );
    return result.affectedRows > 0;
  }

  /// Get the next available IP address in subnet
  Future<String> getNextAvailableIp(String subnet) async {
    // Parse subnet (e.g., "10.0.0.0/24")
    final parts = subnet.split('/');
    final baseIp = parts[0];
    final baseParts = baseIp.split('.').map(int.parse).toList();

    // Find used IPs (cast to text to get plain IP without CIDR suffix)
    final result = await db.execute('''
      SELECT host(assigned_ip) FROM clients
      WHERE assigned_ip << @subnet::inet
      ORDER BY assigned_ip
    ''', {'subnet': subnet});

    final usedIps = result.map((r) => r[0] as String).toSet();

    // Find first available (skip .0 and .1 - usually reserved for gateway)
    for (var i = 2; i < 255; i++) {
      final ip = '${baseParts[0]}.${baseParts[1]}.${baseParts[2]}.$i';
      if (!usedIps.contains(ip)) {
        return ip;
      }
    }

    throw Exception('No available IP addresses in subnet $subnet');
  }

  /// Get active client count
  Future<int> getActiveCount() async {
    final result = await db.execute(
      "SELECT COUNT(*) FROM clients WHERE status = 'active'",
    );
    return result.first[0] as int;
  }

  /// Get total client count
  Future<int> getTotalCount() async {
    final result = await db.execute('SELECT COUNT(*) FROM clients');
    return result.first[0] as int;
  }

  /// Get hostname for a client
  Future<String?> getHostname(String id) async {
    final result = await db.execute(
      'SELECT hostname FROM clients WHERE id = @id',
      {'id': id},
    );
    if (result.isEmpty) return null;
    return result.first[0] as String?;
  }

  /// Set hostname only if currently null (first-connection lock)
  /// Returns true if hostname was set, false if already set
  Future<bool> setHostnameIfEmpty(String id, String hostname) async {
    final result = await db.execute('''
      UPDATE clients
      SET hostname = @hostname, updated_at = NOW()
      WHERE id = @id AND hostname IS NULL
      RETURNING id
    ''', {'id': id, 'hostname': hostname});
    return result.isNotEmpty;
  }

  // ============================================================
  // User-Device Relationship Methods
  // ============================================================

  /// Get client by user ID and hardware ID
  /// Used for device lookup during login (race condition safe)
  Future<Client?> getByUserAndHardwareId(String userId, String hardwareId) async {
    final result = await db.execute('''
      SELECT * FROM clients
      WHERE user_id = @userId AND hardware_id = @hardwareId
    ''', {'userId': userId, 'hardwareId': hardwareId});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Get all devices for a user
  Future<List<Client>> getUserDevices(String userId) async {
    final result = await db.execute('''
      SELECT * FROM clients
      WHERE user_id = @userId
      ORDER BY created_at DESC
    ''', {'userId': userId});

    return result.map((row) => Client.fromRow(row.toColumnMap())).toList();
  }

  /// Get device count for a user
  Future<int> getUserDeviceCount(String userId) async {
    final result = await db.execute(
      'SELECT COUNT(*) FROM clients WHERE user_id = @userId',
      {'userId': userId},
    );
    return result.first[0] as int;
  }

  /// Create a user-owned device with upsert pattern (race condition safe)
  /// If device already exists for user+hardware_id, updates last_seen and returns existing
  /// Otherwise creates new device with generated keys
  Future<({Client client, bool isNew})> upsertUserDevice({
    required String userId,
    required String hardwareId,
    required String name,
    String? platform,
    String? platformVersion,
    String? clientVersion,
    // For new devices only
    String? publicKey,
    String? privateKeyEnc,
    String? presharedKey,
    String? assignedIp,
    List<String>? allowedIps,
    DateTime? keyExpiresAt,
    String approvalStatus = 'auto_approved',
    String? dnsName,
    String? dnsFqdn,
  }) async {
    // Try to update existing device first
    final existing = await db.execute('''
      UPDATE clients
      SET last_seen_at = NOW(),
          platform_version = COALESCE(@platformVersion, platform_version),
          client_version = COALESCE(@clientVersion, client_version),
          updated_at = NOW()
      WHERE user_id = @userId AND hardware_id = @hardwareId
      RETURNING *
    ''', {
      'userId': userId,
      'hardwareId': hardwareId,
      'platformVersion': platformVersion,
      'clientVersion': clientVersion,
    });

    if (existing.isNotEmpty) {
      return (client: Client.fromRow(existing.first.toColumnMap()), isNew: false);
    }

    // Create new device
    final result = await db.execute('''
      INSERT INTO clients (
        user_id, hardware_id, name, platform, platform_version, client_version,
        public_key, private_key_enc, preshared_key,
        assigned_ip, allowed_ips, key_expires_at, approval_status,
        dns_name, dns_fqdn
      ) VALUES (
        @userId, @hardwareId, @name, @platform, @platformVersion, @clientVersion,
        @publicKey, @privateKeyEnc, @presharedKey,
        @assignedIp::inet, @allowedIps::inet[], @keyExpiresAt, @approvalStatus,
        @dnsName, @dnsFqdn
      )
      ON CONFLICT (user_id, hardware_id)
        WHERE user_id IS NOT NULL AND hardware_id IS NOT NULL
      DO UPDATE SET
        last_seen_at = NOW(),
        platform_version = COALESCE(EXCLUDED.platform_version, clients.platform_version),
        client_version = COALESCE(EXCLUDED.client_version, clients.client_version),
        updated_at = NOW()
      RETURNING *, (xmax = 0) AS is_insert
    ''', {
      'userId': userId,
      'hardwareId': hardwareId,
      'name': name,
      'platform': platform,
      'platformVersion': platformVersion,
      'clientVersion': clientVersion,
      'publicKey': publicKey,
      'privateKeyEnc': privateKeyEnc,
      'presharedKey': presharedKey,
      'assignedIp': assignedIp,
      'allowedIps': allowedIps != null ? '{${allowedIps.join(',')}}' : '{10.0.0.0/24}',
      'keyExpiresAt': keyExpiresAt,
      'approvalStatus': approvalStatus,
      'dnsName': dnsName,
      'dnsFqdn': dnsFqdn,
    });

    final row = result.first.toColumnMap();
    final isInsert = row['is_insert'] as bool? ?? true;
    return (client: Client.fromRow(row), isNew: isInsert);
  }

  /// Link an anonymous device to a user
  Future<Client?> linkToUser(String clientId, String userId) async {
    final result = await db.execute('''
      UPDATE clients
      SET user_id = @userId,
          device_token_hash = NULL,
          updated_at = NOW()
      WHERE id = @clientId AND user_id IS NULL
      RETURNING *
    ''', {'clientId': clientId, 'userId': userId});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Reassign a device to a different user (cross-user hardware_id deduplication).
  /// Updates user_id and optionally keys/platform info. Keeps the same assigned IP.
  Future<Client?> reassignDeviceToUser(
    String deviceId, {
    required String newUserId,
    String? hostname,
    String? platform,
    String? platformVersion,
    String? clientVersion,
    String? newPublicKey,
    String? newPrivateKeyEnc,
    String? newPresharedKey,
  }) async {
    final result = await db.execute('''
      UPDATE clients
      SET user_id = @userId,
          user_email = NULL,
          user_name = NULL,
          hostname = COALESCE(@hostname, hostname),
          platform = COALESCE(@platform, platform),
          platform_version = COALESCE(@platformVersion, platform_version),
          client_version = COALESCE(@clientVersion, client_version),
          public_key = COALESCE(@publicKey, public_key),
          private_key_enc = COALESCE(@privateKeyEnc, private_key_enc),
          preshared_key = COALESCE(@presharedKey, preshared_key),
          last_seen_at = NOW(),
          updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {
      'id': deviceId,
      'userId': newUserId,
      'hostname': hostname,
      'platform': platform,
      'platformVersion': platformVersion,
      'clientVersion': clientVersion,
      'publicKey': newPublicKey,
      'privateKeyEnc': newPrivateKeyEnc,
      'presharedKey': newPresharedKey,
    });

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Unlink a device from its user (makes it anonymous)
  Future<Client?> unlinkFromUser(String clientId) async {
    final result = await db.execute('''
      UPDATE clients
      SET user_id = NULL, updated_at = NOW()
      WHERE id = @clientId
      RETURNING *
    ''', {'clientId': clientId});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  // ============================================================
  // Approval Status Methods (Tailscale-inspired)
  // ============================================================

  /// Set device approval status
  Future<Client?> setApprovalStatus(
    String id,
    String status, {
    String? approvedBy,
  }) async {
    final result = await db.execute('''
      UPDATE clients
      SET approval_status = @status,
          approved_by = @approvedBy,
          approved_at = CASE WHEN @status IN ('approved', 'auto_approved') THEN NOW() ELSE NULL END,
          updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'status': status, 'approvedBy': approvedBy});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Get devices pending approval
  Future<List<Client>> getPendingApproval() async {
    final result = await db.execute('''
      SELECT * FROM clients
      WHERE approval_status = 'pending_approval'
      ORDER BY created_at ASC
    ''');

    return result.map((row) => Client.fromRow(row.toColumnMap())).toList();
  }

  /// Get count of devices pending approval
  Future<int> getPendingApprovalCount() async {
    final result = await db.execute(
      "SELECT COUNT(*) FROM clients WHERE approval_status = 'pending_approval'",
    );
    return result.first[0] as int;
  }

  // ============================================================
  // Key Expiry Methods (Tailscale-inspired)
  // ============================================================

  /// Update key expiry date
  Future<Client?> setKeyExpiry(String id, DateTime? expiresAt) async {
    final result = await db.execute('''
      UPDATE clients
      SET key_expires_at = @expires, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'expires': expiresAt});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Update keys and reset expiry (for re-authentication)
  Future<Client?> updateKeysAndResetExpiry(
    String id, {
    required String publicKey,
    required String privateKeyEnc,
    String? presharedKey,
    DateTime? keyExpiresAt,
  }) async {
    final result = await db.execute('''
      UPDATE clients
      SET public_key = @publicKey,
          private_key_enc = @privateKeyEnc,
          preshared_key = @presharedKey,
          key_expires_at = @keyExpiresAt,
          updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {
      'id': id,
      'publicKey': publicKey,
      'privateKeyEnc': privateKeyEnc,
      'presharedKey': presharedKey,
      'keyExpiresAt': keyExpiresAt,
    });

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Get devices with expired keys
  Future<List<Client>> getExpiredKeys() async {
    final result = await db.execute('''
      SELECT * FROM clients
      WHERE key_expires_at IS NOT NULL AND key_expires_at < NOW()
      ORDER BY key_expires_at ASC
    ''');

    return result.map((row) => Client.fromRow(row.toColumnMap())).toList();
  }

  /// Get devices expiring within a given duration
  Future<List<Client>> getExpiringKeys(Duration within) async {
    final result = await db.execute('''
      SELECT * FROM clients
      WHERE key_expires_at IS NOT NULL
        AND key_expires_at > NOW()
        AND key_expires_at < NOW() + @interval::interval
      ORDER BY key_expires_at ASC
    ''', {'interval': '${within.inSeconds} seconds'});

    return result.map((row) => Client.fromRow(row.toColumnMap())).toList();
  }

  // ============================================================
  // MagicDNS Methods (Tailscale-inspired)
  // ============================================================

  /// Update DNS name for a device
  Future<Client?> setDnsName(String id, String dnsName, String dnsFqdn) async {
    final result = await db.execute('''
      UPDATE clients
      SET dns_name = @dnsName, dns_fqdn = @dnsFqdn, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'dnsName': dnsName, 'dnsFqdn': dnsFqdn});

    if (result.isEmpty) return null;
    return Client.fromRow(result.first.toColumnMap());
  }

  /// Check if DNS name is already taken
  Future<bool> isDnsNameTaken(String dnsName, {String? excludeId}) async {
    final result = await db.execute('''
      SELECT EXISTS(
        SELECT 1 FROM clients
        WHERE dns_name = @dnsName
          AND (@excludeId IS NULL OR id != @excludeId)
      )
    ''', {'dnsName': dnsName, 'excludeId': excludeId});

    return result.first[0] as bool;
  }

  /// Get all devices with DNS names (for hosts file generation)
  Future<List<Map<String, String>>> getAllDnsEntries() async {
    final result = await db.execute('''
      SELECT dns_fqdn, host(assigned_ip) as ip
      FROM clients
      WHERE dns_name IS NOT NULL AND dns_fqdn IS NOT NULL
        AND status = 'active'
        AND (approval_status = 'approved' OR approval_status = 'auto_approved')
      ORDER BY dns_name
    ''');

    return result.map((row) => {
      'fqdn': row[0] as String,
      'ip': row[1] as String,
    }).toList();
  }
}
