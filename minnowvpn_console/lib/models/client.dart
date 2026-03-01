class Client {
  final String id;
  final String name;
  final String? description;
  final String? userId;
  final String? userEmail;
  final String? userName;
  final String assignedIp;
  final String status;
  final String? platform;
  final String? platformVersion;
  final String? clientVersion;
  final String? hostname;
  final String? hardwareId;
  final String? ssoProvider;
  final String? publicKey;
  final List<String> allowedIps;
  final DateTime? keyExpiresAt;
  final int? keyExpiryDays;
  final bool isKeyExpired;
  final String? approvalStatus;
  final String? approvedBy;
  final DateTime? approvedAt;
  final String? dnsName;
  final String? dnsFqdn;
  final DateTime? lastSeenAt;
  final DateTime? lastConfigFetch;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? expiresAt;

  Client({
    required this.id,
    required this.name,
    this.description,
    this.userId,
    this.userEmail,
    this.userName,
    required this.assignedIp,
    required this.status,
    this.platform,
    this.platformVersion,
    this.clientVersion,
    this.hostname,
    this.hardwareId,
    this.ssoProvider,
    this.publicKey,
    this.allowedIps = const [],
    this.keyExpiresAt,
    this.keyExpiryDays,
    this.isKeyExpired = false,
    this.approvalStatus,
    this.approvedBy,
    this.approvedAt,
    this.dnsName,
    this.dnsFqdn,
    this.lastSeenAt,
    this.lastConfigFetch,
    required this.createdAt,
    required this.updatedAt,
    this.expiresAt,
  });

  /// Platform display name: 'macos' → 'macOS', 'windows' → 'Windows', etc.
  String get platformDisplay {
    switch (platform) {
      case 'macos':
        return 'macOS';
      case 'windows':
        return 'Windows';
      case 'linux':
        return 'Linux';
      case 'ios':
        return 'iOS';
      case 'android':
        return 'Android';
      default:
        return platform ?? 'Unknown';
    }
  }

  /// Approval status display: 'pending_approval' → 'Pending Approval'
  String? get approvalStatusDisplay {
    if (approvalStatus == null || approvalStatus!.isEmpty) return null;
    return approvalStatus!
        .split('_')
        .where((w) => w.isNotEmpty)
        .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }

  /// SSO provider display: 'google' → 'Google', 'azure-ad' → 'Azure Ad'
  String? get ssoProviderDisplay {
    if (ssoProvider == null || ssoProvider!.isEmpty) return null;
    return ssoProvider!
        .replaceAll('-', ' ')
        .split(' ')
        .where((w) => w.isNotEmpty)
        .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }

  factory Client.fromJson(Map<String, dynamic> json) {
    return Client(
      id: json['id'] as String,
      name: json['name'] as String,
      description: json['description'] as String?,
      userId: json['user_id'] as String?,
      userEmail: json['user_email'] as String?,
      userName: json['user_name'] as String?,
      assignedIp: json['assigned_ip'] as String,
      status: json['status'] as String,
      platform: json['platform'] as String?,
      platformVersion: json['platform_version'] as String?,
      clientVersion: json['client_version'] as String?,
      hostname: json['hostname'] as String?,
      hardwareId: json['hardware_id'] as String?,
      ssoProvider: json['sso_provider'] as String?,
      publicKey: json['public_key'] as String?,
      allowedIps: json['allowed_ips'] != null
          ? List<String>.from(json['allowed_ips'] as List)
          : const [],
      keyExpiresAt: json['key_expires_at'] != null
          ? DateTime.parse(json['key_expires_at'] as String)
          : null,
      keyExpiryDays: json['key_expiry_days'] as int?,
      isKeyExpired: json['is_key_expired'] as bool? ?? false,
      approvalStatus: json['approval_status'] as String?,
      approvedBy: json['approved_by'] as String?,
      approvedAt: json['approved_at'] != null
          ? DateTime.parse(json['approved_at'] as String)
          : null,
      dnsName: json['dns_name'] as String?,
      dnsFqdn: json['dns_fqdn'] as String?,
      lastSeenAt: json['last_seen_at'] != null
          ? DateTime.parse(json['last_seen_at'] as String)
          : null,
      lastConfigFetch: json['last_config_fetch'] != null
          ? DateTime.parse(json['last_config_fetch'] as String)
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
      'name': name,
      'description': description,
      'user_id': userId,
      'user_email': userEmail,
      'user_name': userName,
      'assigned_ip': assignedIp,
      'status': status,
      'platform': platform,
      'platform_version': platformVersion,
      'client_version': clientVersion,
      'hostname': hostname,
      'hardware_id': hardwareId,
      'sso_provider': ssoProvider,
      'public_key': publicKey,
      'allowed_ips': allowedIps,
      'key_expires_at': keyExpiresAt?.toIso8601String(),
      'key_expiry_days': keyExpiryDays,
      'is_key_expired': isKeyExpired,
      'approval_status': approvalStatus,
      'approved_by': approvedBy,
      'approved_at': approvedAt?.toIso8601String(),
      'dns_name': dnsName,
      'dns_fqdn': dnsFqdn,
      'last_seen_at': lastSeenAt?.toIso8601String(),
      'last_config_fetch': lastConfigFetch?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'expires_at': expiresAt?.toIso8601String(),
    };
  }

  Client copyWith({
    String? id,
    String? name,
    String? description,
    String? userId,
    String? userEmail,
    String? userName,
    String? assignedIp,
    String? status,
    String? platform,
    String? platformVersion,
    String? clientVersion,
    String? hostname,
    String? hardwareId,
    String? ssoProvider,
    String? publicKey,
    List<String>? allowedIps,
    DateTime? keyExpiresAt,
    int? keyExpiryDays,
    bool? isKeyExpired,
    String? approvalStatus,
    String? approvedBy,
    DateTime? approvedAt,
    String? dnsName,
    String? dnsFqdn,
    DateTime? lastSeenAt,
    DateTime? lastConfigFetch,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? expiresAt,
  }) {
    return Client(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      userId: userId ?? this.userId,
      userEmail: userEmail ?? this.userEmail,
      userName: userName ?? this.userName,
      assignedIp: assignedIp ?? this.assignedIp,
      status: status ?? this.status,
      platform: platform ?? this.platform,
      platformVersion: platformVersion ?? this.platformVersion,
      clientVersion: clientVersion ?? this.clientVersion,
      hostname: hostname ?? this.hostname,
      hardwareId: hardwareId ?? this.hardwareId,
      ssoProvider: ssoProvider ?? this.ssoProvider,
      publicKey: publicKey ?? this.publicKey,
      allowedIps: allowedIps ?? this.allowedIps,
      keyExpiresAt: keyExpiresAt ?? this.keyExpiresAt,
      keyExpiryDays: keyExpiryDays ?? this.keyExpiryDays,
      isKeyExpired: isKeyExpired ?? this.isKeyExpired,
      approvalStatus: approvalStatus ?? this.approvalStatus,
      approvedBy: approvedBy ?? this.approvedBy,
      approvedAt: approvedAt ?? this.approvedAt,
      dnsName: dnsName ?? this.dnsName,
      dnsFqdn: dnsFqdn ?? this.dnsFqdn,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      lastConfigFetch: lastConfigFetch ?? this.lastConfigFetch,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      expiresAt: expiresAt ?? this.expiresAt,
    );
  }
}
