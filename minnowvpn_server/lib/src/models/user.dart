/// User account model for VPN client authentication
class User {
  final String id;
  final String email;
  final DateTime? emailVerifiedAt;
  final String? passwordHash;
  final String? name;
  final String? ssoProvider;
  final String? ssoSubject;
  final String status; // 'pending', 'active', 'disabled'
  final int deviceLimit;
  final int failedLoginAttempts;
  final DateTime? lockedUntil;
  final DateTime? lastLoginAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? expiresAt;

  User({
    required this.id,
    required this.email,
    this.emailVerifiedAt,
    this.passwordHash,
    this.name,
    this.ssoProvider,
    this.ssoSubject,
    required this.status,
    required this.deviceLimit,
    required this.failedLoginAttempts,
    this.lockedUntil,
    this.lastLoginAt,
    required this.createdAt,
    required this.updatedAt,
    this.expiresAt,
  });

  factory User.fromRow(Map<String, dynamic> row) {
    return User(
      id: row['id'] as String,
      email: row['email'] as String,
      emailVerifiedAt: row['email_verified_at'] as DateTime?,
      passwordHash: row['password_hash'] as String?,
      name: row['name'] as String?,
      ssoProvider: row['sso_provider'] as String?,
      ssoSubject: row['sso_subject'] as String?,
      status: row['status'] as String,
      deviceLimit: row['device_limit'] as int,
      failedLoginAttempts: row['failed_login_attempts'] as int,
      lockedUntil: row['locked_until'] as DateTime?,
      lastLoginAt: row['last_login_at'] as DateTime?,
      createdAt: row['created_at'] as DateTime,
      updatedAt: row['updated_at'] as DateTime,
      expiresAt: row['expires_at'] as DateTime?,
    );
  }

  /// Check if user account is locked
  bool get isLocked =>
      lockedUntil != null && lockedUntil!.isAfter(DateTime.now());

  /// Check if user account has expired
  bool get isExpired =>
      expiresAt != null && expiresAt!.isBefore(DateTime.now());

  /// Check if user can authenticate (active, not locked, not expired)
  bool get canAuthenticate =>
      status == 'active' && !isLocked && !isExpired;

  /// Check if email is verified
  bool get isEmailVerified => emailVerifiedAt != null;

  /// Check if user has password authentication
  bool get hasPassword => passwordHash != null;

  /// Check if user has SSO authentication
  bool get hasSso => ssoProvider != null && ssoSubject != null;

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'email': email,
      'email_verified': isEmailVerified,
      'name': name,
      'sso_provider': ssoProvider,
      'status': status,
      'device_limit': deviceLimit,
      'is_locked': isLocked,
      'last_login_at': lastLoginAt?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
      'expires_at': expiresAt?.toIso8601String(),
    };
  }

  /// Detailed JSON for admin views (includes more fields)
  Map<String, dynamic> toAdminJson() {
    return {
      'id': id,
      'email': email,
      'email_verified_at': emailVerifiedAt?.toIso8601String(),
      'name': name,
      'sso_provider': ssoProvider,
      'sso_subject': ssoSubject,
      'status': status,
      'device_limit': deviceLimit,
      'failed_login_attempts': failedLoginAttempts,
      'locked_until': lockedUntil?.toIso8601String(),
      'is_locked': isLocked,
      'last_login_at': lastLoginAt?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'expires_at': expiresAt?.toIso8601String(),
    };
  }
}

/// User status constants
class UserStatus {
  static const pending = 'pending';
  static const active = 'active';
  static const disabled = 'disabled';

  static const validStatuses = [pending, active, disabled];

  static bool isValid(String status) => validStatuses.contains(status);
}
