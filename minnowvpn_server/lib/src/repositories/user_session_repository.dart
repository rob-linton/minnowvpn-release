import '../database/database.dart';
import '../models/user_session.dart';

/// Repository for user session data access
class UserSessionRepository {
  final Database db;

  UserSessionRepository(this.db);

  /// Create a new session
  Future<UserSession> create({
    required String userId,
    required String tokenJti,
    required DateTime expiresAt,
    String? deviceId,
    String? ipAddress,
    String? userAgent,
  }) async {
    final result = await db.execute('''
      INSERT INTO user_sessions (
        user_id, device_id, token_jti, expires_at, ip_address, user_agent
      )
      VALUES (
        @userId, @deviceId, @tokenJti, @expiresAt, @ipAddress::inet, @userAgent
      )
      RETURNING *
    ''', {
      'userId': userId,
      'deviceId': deviceId,
      'tokenJti': tokenJti,
      'expiresAt': expiresAt,
      'ipAddress': ipAddress,
      'userAgent': userAgent,
    });

    return UserSession.fromRow(result.first.toColumnMap());
  }

  /// Get session by ID
  Future<UserSession?> getById(String id) async {
    final result = await db.execute(
      'SELECT * FROM user_sessions WHERE id = @id',
      {'id': id},
    );

    if (result.isEmpty) return null;
    return UserSession.fromRow(result.first.toColumnMap());
  }

  /// Get session by token JTI
  Future<UserSession?> getByJti(String jti) async {
    final result = await db.execute(
      'SELECT * FROM user_sessions WHERE token_jti = @jti',
      {'jti': jti},
    );

    if (result.isEmpty) return null;
    return UserSession.fromRow(result.first.toColumnMap());
  }

  /// Get all sessions for a user
  Future<List<UserSession>> getUserSessions(String userId) async {
    final result = await db.execute('''
      SELECT * FROM user_sessions
      WHERE user_id = @userId AND expires_at > NOW()
      ORDER BY created_at DESC
    ''', {'userId': userId});

    return result.map((row) => UserSession.fromRow(row.toColumnMap())).toList();
  }

  /// Get all sessions for a device
  Future<List<UserSession>> getDeviceSessions(String deviceId) async {
    final result = await db.execute('''
      SELECT * FROM user_sessions
      WHERE device_id = @deviceId AND expires_at > NOW()
      ORDER BY created_at DESC
    ''', {'deviceId': deviceId});

    return result.map((row) => UserSession.fromRow(row.toColumnMap())).toList();
  }

  /// Update last activity timestamp
  Future<void> updateLastActivity(String id) async {
    await db.execute('''
      UPDATE user_sessions
      SET last_activity_at = NOW()
      WHERE id = @id
    ''', {'id': id});
  }

  /// Update last activity by JTI (for token refresh)
  Future<void> updateLastActivityByJti(String jti) async {
    await db.execute('''
      UPDATE user_sessions
      SET last_activity_at = NOW()
      WHERE token_jti = @jti
    ''', {'jti': jti});
  }

  /// Associate a device with an existing session
  Future<UserSession?> setDevice(String sessionId, String deviceId) async {
    final result = await db.execute('''
      UPDATE user_sessions
      SET device_id = @deviceId
      WHERE id = @sessionId
      RETURNING *
    ''', {'sessionId': sessionId, 'deviceId': deviceId});

    if (result.isEmpty) return null;
    return UserSession.fromRow(result.first.toColumnMap());
  }

  /// Delete a session by ID
  Future<bool> delete(String id) async {
    final result = await db.execute(
      'DELETE FROM user_sessions WHERE id = @id',
      {'id': id},
    );
    return result.affectedRows > 0;
  }

  /// Delete a session by token JTI
  Future<bool> deleteByJti(String jti) async {
    final result = await db.execute(
      'DELETE FROM user_sessions WHERE token_jti = @jti',
      {'jti': jti},
    );
    return result.affectedRows > 0;
  }

  /// Delete all sessions for a user (logout all)
  Future<int> deleteAllForUser(String userId) async {
    final result = await db.execute(
      'DELETE FROM user_sessions WHERE user_id = @userId',
      {'userId': userId},
    );
    return result.affectedRows;
  }

  /// Delete all sessions for a device
  Future<int> deleteAllForDevice(String deviceId) async {
    final result = await db.execute(
      'DELETE FROM user_sessions WHERE device_id = @deviceId',
      {'deviceId': deviceId},
    );
    return result.affectedRows;
  }

  /// Get all JTIs for a user (for bulk blacklisting)
  Future<List<String>> getUserJtis(String userId) async {
    final result = await db.execute('''
      SELECT token_jti FROM user_sessions
      WHERE user_id = @userId AND expires_at > NOW()
    ''', {'userId': userId});

    return result.map((row) => row[0] as String).toList();
  }

  /// Clean up expired sessions
  Future<int> deleteExpired() async {
    final result = await db.execute(
      'DELETE FROM user_sessions WHERE expires_at < NOW()',
    );
    return result.affectedRows;
  }

  /// Get active session count for a user
  Future<int> getActiveCount(String userId) async {
    final result = await db.execute('''
      SELECT COUNT(*) FROM user_sessions
      WHERE user_id = @userId AND expires_at > NOW()
    ''', {'userId': userId});

    return result.first[0] as int;
  }

  /// Check if a session exists and is valid
  Future<bool> isSessionValid(String jti) async {
    final result = await db.execute('''
      SELECT EXISTS(
        SELECT 1 FROM user_sessions
        WHERE token_jti = @jti AND expires_at > NOW()
      )
    ''', {'jti': jti});

    return result.first[0] as bool;
  }
}
