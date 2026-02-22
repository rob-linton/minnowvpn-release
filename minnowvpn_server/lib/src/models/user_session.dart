import '../database/postgres_utils.dart';

/// User session model for tracking active sessions
class UserSession {
  final String id;
  final String userId;
  final String? deviceId;
  final String tokenJti;
  final DateTime createdAt;
  final DateTime expiresAt;
  final DateTime lastActivityAt;
  final String? ipAddress;
  final String? userAgent;

  UserSession({
    required this.id,
    required this.userId,
    this.deviceId,
    required this.tokenJti,
    required this.createdAt,
    required this.expiresAt,
    required this.lastActivityAt,
    this.ipAddress,
    this.userAgent,
  });

  factory UserSession.fromRow(Map<String, dynamic> row) {
    return UserSession(
      id: row['id'] as String,
      userId: row['user_id'] as String,
      deviceId: row['device_id'] as String?,
      tokenJti: row['token_jti'] as String,
      createdAt: row['created_at'] as DateTime,
      expiresAt: row['expires_at'] as DateTime,
      lastActivityAt: row['last_activity_at'] as DateTime,
      ipAddress: row['ip_address'] != null
          ? pgToString(row['ip_address'])
          : null,
      userAgent: row['user_agent'] as String?,
    );
  }

  /// Check if session is expired
  bool get isExpired => expiresAt.isBefore(DateTime.now());

  /// Check if session is still valid
  bool get isValid => !isExpired;

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'user_id': userId,
      'device_id': deviceId,
      'created_at': createdAt.toIso8601String(),
      'expires_at': expiresAt.toIso8601String(),
      'last_activity_at': lastActivityAt.toIso8601String(),
      'ip_address': ipAddress,
      'user_agent': userAgent,
      'is_expired': isExpired,
    };
  }
}
