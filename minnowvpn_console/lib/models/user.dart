class User {
  final String id;
  final String email;
  final String? name;
  final String status; // pending, active, disabled
  final String? ssoProvider;
  final int deviceLimit;
  final int deviceCount;
  final int failedLoginAttempts;
  final bool isLocked;
  final DateTime? lockedUntil;
  final DateTime? lastLoginAt;
  final DateTime? emailVerifiedAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? expiresAt;

  User({
    required this.id,
    required this.email,
    this.name,
    required this.status,
    this.ssoProvider,
    this.deviceLimit = 5,
    this.deviceCount = 0,
    this.failedLoginAttempts = 0,
    this.isLocked = false,
    this.lockedUntil,
    this.lastLoginAt,
    this.emailVerifiedAt,
    required this.createdAt,
    required this.updatedAt,
    this.expiresAt,
  });

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: json['id'] as String,
      email: json['email'] as String,
      name: json['name'] as String?,
      status: json['status'] as String,
      ssoProvider: json['sso_provider'] as String?,
      deviceLimit: json['device_limit'] as int? ?? 5,
      deviceCount: json['device_count'] as int? ?? 0,
      failedLoginAttempts: json['failed_login_attempts'] as int? ?? 0,
      isLocked: json['is_locked'] as bool? ?? false,
      lockedUntil: json['locked_until'] != null
          ? DateTime.parse(json['locked_until'] as String)
          : null,
      lastLoginAt: json['last_login_at'] != null
          ? DateTime.parse(json['last_login_at'] as String)
          : null,
      emailVerifiedAt: json['email_verified_at'] != null
          ? DateTime.parse(json['email_verified_at'] as String)
          : null,
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
      expiresAt: json['expires_at'] != null
          ? DateTime.parse(json['expires_at'] as String)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'email': email,
      'name': name,
      'status': status,
      'sso_provider': ssoProvider,
      'device_limit': deviceLimit,
      'device_count': deviceCount,
      'failed_login_attempts': failedLoginAttempts,
      'is_locked': isLocked,
      'locked_until': lockedUntil?.toIso8601String(),
      'last_login_at': lastLoginAt?.toIso8601String(),
      'email_verified_at': emailVerifiedAt?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'expires_at': expiresAt?.toIso8601String(),
    };
  }

  User copyWith({
    String? id,
    String? email,
    String? name,
    String? status,
    String? ssoProvider,
    int? deviceLimit,
    int? deviceCount,
    int? failedLoginAttempts,
    bool? isLocked,
    DateTime? lockedUntil,
    DateTime? lastLoginAt,
    DateTime? emailVerifiedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? expiresAt,
  }) {
    return User(
      id: id ?? this.id,
      email: email ?? this.email,
      name: name ?? this.name,
      status: status ?? this.status,
      ssoProvider: ssoProvider ?? this.ssoProvider,
      deviceLimit: deviceLimit ?? this.deviceLimit,
      deviceCount: deviceCount ?? this.deviceCount,
      failedLoginAttempts: failedLoginAttempts ?? this.failedLoginAttempts,
      isLocked: isLocked ?? this.isLocked,
      lockedUntil: lockedUntil ?? this.lockedUntil,
      lastLoginAt: lastLoginAt ?? this.lastLoginAt,
      emailVerifiedAt: emailVerifiedAt ?? this.emailVerifiedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      expiresAt: expiresAt ?? this.expiresAt,
    );
  }

  /// Display name (falls back to email if name is not set)
  String get displayName => name?.isNotEmpty == true ? name! : email;

  /// Whether the account is expired
  bool get isExpired =>
      expiresAt != null && expiresAt!.isBefore(DateTime.now());

  /// Whether the account can authenticate (active, not locked, not expired)
  bool get canAuthenticate =>
      status == 'active' && !isLocked && !isExpired;
}
