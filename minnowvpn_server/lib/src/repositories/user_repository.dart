import '../database/database.dart';
import '../models/user.dart';

/// Repository for user account data access
class UserRepository {
  final Database db;

  UserRepository(this.db);

  /// Get user by ID
  Future<User?> getById(String id) async {
    final result = await db.execute(
      'SELECT * FROM users WHERE id = @id',
      {'id': id},
    );

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Get user by email
  Future<User?> getByEmail(String email) async {
    final result = await db.execute(
      'SELECT * FROM users WHERE email = @email',
      {'email': email.toLowerCase()},
    );

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Get user by SSO subject
  Future<User?> getBySsoSubject(String provider, String subject) async {
    final result = await db.execute(
      'SELECT * FROM users WHERE sso_provider = @provider AND sso_subject = @subject',
      {'provider': provider, 'subject': subject},
    );

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Create a new user (admin-created or SSO auto-provision)
  Future<User> create({
    required String email,
    String? passwordHash,
    String? name,
    String? ssoProvider,
    String? ssoSubject,
    String status = 'pending',
    int deviceLimit = 5,
    DateTime? expiresAt,
  }) async {
    final result = await db.execute('''
      INSERT INTO users (
        email, password_hash, name, sso_provider, sso_subject,
        status, device_limit, expires_at
      )
      VALUES (
        @email, @password_hash, @name, @sso_provider, @sso_subject,
        @status, @device_limit, @expires_at
      )
      RETURNING *
    ''', {
      'email': email.toLowerCase(),
      'password_hash': passwordHash,
      'name': name,
      'sso_provider': ssoProvider,
      'sso_subject': ssoSubject,
      'status': status,
      'device_limit': deviceLimit,
      'expires_at': expiresAt,
    });

    return User.fromRow(result.first.toColumnMap());
  }

  /// Create user from SSO authentication (auto-provisioning)
  Future<User> createFromSSO({
    required String email,
    required String ssoProvider,
    required String ssoSubject,
    String? name,
    String status = 'active', // SSO users are typically active immediately
    int deviceLimit = 5,
  }) async {
    final result = await db.execute('''
      INSERT INTO users (
        email, sso_provider, sso_subject, name, status,
        device_limit, email_verified_at
      )
      VALUES (
        @email, @sso_provider, @sso_subject, @name, @status,
        @device_limit, NOW()
      )
      RETURNING *
    ''', {
      'email': email.toLowerCase(),
      'sso_provider': ssoProvider,
      'sso_subject': ssoSubject,
      'name': name,
      'status': status,
      'device_limit': deviceLimit,
    });

    return User.fromRow(result.first.toColumnMap());
  }

  /// Update user profile (name only - email changes not supported)
  Future<User?> updateProfile(String id, {String? name}) async {
    final result = await db.execute('''
      UPDATE users
      SET name = COALESCE(@name, name), updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'name': name});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Update user password
  Future<User?> updatePassword(String id, String passwordHash) async {
    final result = await db.execute('''
      UPDATE users
      SET password_hash = @hash, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'hash': passwordHash});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Update last login timestamp and reset failed attempts
  Future<void> updateLastLogin(String id) async {
    await db.execute('''
      UPDATE users
      SET last_login_at = NOW(), failed_login_attempts = 0, updated_at = NOW()
      WHERE id = @id
    ''', {'id': id});
  }

  /// Increment failed login attempts
  /// Returns the new count of failed attempts
  Future<int> incrementFailedAttempts(String id) async {
    final result = await db.execute('''
      UPDATE users
      SET failed_login_attempts = failed_login_attempts + 1, updated_at = NOW()
      WHERE id = @id
      RETURNING failed_login_attempts
    ''', {'id': id});

    if (result.isEmpty) return 0;
    return result.first[0] as int;
  }

  /// Lock user account until specified time
  Future<User?> lockAccount(String id, DateTime until) async {
    final result = await db.execute('''
      UPDATE users
      SET locked_until = @until, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'until': until});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Unlock user account
  Future<User?> unlockAccount(String id) async {
    final result = await db.execute('''
      UPDATE users
      SET locked_until = NULL, failed_login_attempts = 0, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Set user status (pending, active, disabled)
  Future<User?> setStatus(String id, String status) async {
    final result = await db.execute('''
      UPDATE users
      SET status = @status, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'status': status});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Verify user email
  Future<User?> verifyEmail(String id) async {
    final result = await db.execute('''
      UPDATE users
      SET email_verified_at = NOW(), updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Update device limit for a user
  Future<User?> updateDeviceLimit(String id, int limit) async {
    final result = await db.execute('''
      UPDATE users
      SET device_limit = @limit, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'limit': limit});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Link SSO provider to existing user
  Future<User?> linkSSO(String id, String provider, String subject) async {
    final result = await db.execute('''
      UPDATE users
      SET sso_provider = @provider, sso_subject = @subject, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {
      'id': id,
      'provider': provider,
      'subject': subject,
    });

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Unlink SSO provider from user
  Future<User?> unlinkSSO(String id) async {
    final result = await db.execute('''
      UPDATE users
      SET sso_provider = NULL, sso_subject = NULL, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Update user expiration date
  Future<User?> setExpiration(String id, DateTime? expiresAt) async {
    final result = await db.execute('''
      UPDATE users
      SET expires_at = @expires, updated_at = NOW()
      WHERE id = @id
      RETURNING *
    ''', {'id': id, 'expires': expiresAt});

    if (result.isEmpty) return null;
    return User.fromRow(result.first.toColumnMap());
  }

  /// Delete a user
  Future<bool> delete(String id) async {
    final result = await db.execute(
      'DELETE FROM users WHERE id = @id',
      {'id': id},
    );
    return result.affectedRows > 0;
  }

  /// List users with pagination and filtering
  Future<Map<String, dynamic>> list({
    int page = 1,
    int limit = 50,
    String? status,
    String? search,
    bool? locked,
  }) async {
    final offset = (page - 1) * limit;

    var whereClauses = <String>[];
    var whereParams = <String, dynamic>{};

    if (status != null) {
      whereClauses.add('status = @status');
      whereParams['status'] = status;
    }

    if (search != null && search.isNotEmpty) {
      whereClauses.add('(email ILIKE @search OR name ILIKE @search)');
      whereParams['search'] = '%$search%';
    }

    // Filter by locked state (derived from locked_until timestamp)
    if (locked == true) {
      whereClauses.add('locked_until > NOW()');
    }

    final whereClause =
        whereClauses.isEmpty ? '' : 'WHERE ${whereClauses.join(' AND ')}';

    // Get total count
    final countResult = await db.execute(
      'SELECT COUNT(*) FROM users $whereClause',
      whereParams.isEmpty ? null : whereParams,
    );
    final total = countResult.first[0] as int;

    // Get page of users with device count
    final queryParams = <String, dynamic>{
      ...whereParams,
      'limit': limit,
      'offset': offset,
    };

    final result = await db.execute('''
      SELECT u.*,
             (SELECT COUNT(*) FROM clients WHERE user_id = u.id) as device_count
      FROM users u
      $whereClause
      ORDER BY u.created_at DESC
      LIMIT @limit OFFSET @offset
    ''', queryParams);

    // Build response with device_count included
    final users = result.map((row) {
      final columnMap = row.toColumnMap();
      final deviceCount = columnMap['device_count'] as int;
      final user = User.fromRow(columnMap);
      return {
        ...user.toAdminJson(),
        'device_count': deviceCount,
      };
    }).toList();

    return {
      'users': users,
      'pagination': {
        'page': page,
        'limit': limit,
        'total': total,
        'total_pages': (total / limit).ceil(),
      },
    };
  }

  /// Get count of user's devices
  Future<int> getDeviceCount(String userId) async {
    final result = await db.execute(
      'SELECT COUNT(*) FROM clients WHERE user_id = @userId',
      {'userId': userId},
    );
    return result.first[0] as int;
  }

  /// Check if user has reached device limit
  Future<bool> hasReachedDeviceLimit(String userId) async {
    final result = await db.execute('''
      SELECT
        (SELECT device_limit FROM users WHERE id = @userId) AS device_limit,
        COUNT(*) AS device_count
      FROM clients
      WHERE user_id = @userId
    ''', {'userId': userId});

    if (result.isEmpty) return false;

    final row = result.first;
    final limit = row[0] as int?;
    final count = row[1] as int;

    if (limit == null) return false;
    return count >= limit;
  }

  /// Get total user count
  Future<int> getTotalCount() async {
    final result = await db.execute('SELECT COUNT(*) FROM users');
    return result.first[0] as int;
  }

  /// Get active user count
  Future<int> getActiveCount() async {
    final result = await db.execute(
      "SELECT COUNT(*) FROM users WHERE status = 'active'",
    );
    return result.first[0] as int;
  }

  /// Get users with expiring accounts (for notification jobs)
  Future<List<User>> getExpiringUsers(Duration within) async {
    final result = await db.execute('''
      SELECT * FROM users
      WHERE expires_at IS NOT NULL
        AND expires_at > NOW()
        AND expires_at < NOW() + @interval::interval
        AND status = 'active'
      ORDER BY expires_at ASC
    ''', {'interval': '${within.inSeconds} seconds'});

    return result.map((row) => User.fromRow(row.toColumnMap())).toList();
  }

  /// Get locked users (for admin monitoring)
  Future<List<User>> getLockedUsers() async {
    final result = await db.execute('''
      SELECT * FROM users
      WHERE locked_until IS NOT NULL AND locked_until > NOW()
      ORDER BY locked_until DESC
    ''');

    return result.map((row) => User.fromRow(row.toColumnMap())).toList();
  }
}
