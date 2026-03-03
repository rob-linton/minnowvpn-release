import '../database/postgres_utils.dart';

/// VPN client model
class Client {
  final String id;
  final String name;
  final String? description;
  final String? userEmail; // DEPRECATED: Use userId instead (kept for anonymous devices)
  final String? userName; // DEPRECATED: Use userId instead (kept for anonymous devices)
  final String? ssoProvider;
  final String? ssoSubject;

  // User association (for user-owned devices)
  final String? userId; // FK to users table, null for anonymous/code-enrolled devices

  // WireGuard keys (base64 encoded for JSON)
  final String publicKey;
  final String privateKeyEnc; // Encrypted at rest
  final String? presharedKey;

  // Network
  final String assignedIp;
  final List<String> allowedIps;

  // Device info
  final String? platform;
  final String? platformVersion;
  final String? clientVersion;
  final String? hardwareId;
  final String? hostname; // Locked on first connection

  // Key Expiry (Tailscale-inspired)
  final DateTime? keyExpiresAt; // When WireGuard keys expire, null = never
  final int? keyExpiryDays; // Per-device override, null = use global

  // Device Approval (Tailscale-inspired)
  final String approvalStatus; // 'pending_approval', 'approved', 'auto_approved', 'rejected'
  final String? approvedBy; // Admin ID who approved
  final DateTime? approvedAt;

  // MagicDNS (Tailscale-inspired)
  final String? dnsName; // e.g., 'johns-macbook'
  final String? dnsFqdn; // e.g., 'johns-macbook.vpn.company.com'

  // Status
  final String status; // active, disabled, pending
  final DateTime? lastSeenAt;
  final DateTime? lastConfigFetch;

  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? expiresAt;

  Client({
    required this.id,
    required this.name,
    this.description,
    this.userEmail,
    this.userName,
    this.ssoProvider,
    this.ssoSubject,
    this.userId,
    required this.publicKey,
    required this.privateKeyEnc,
    this.presharedKey,
    required this.assignedIp,
    required this.allowedIps,
    this.platform,
    this.platformVersion,
    this.clientVersion,
    this.hardwareId,
    this.hostname,
    this.keyExpiresAt,
    this.keyExpiryDays,
    this.approvalStatus = 'auto_approved',
    this.approvedBy,
    this.approvedAt,
    this.dnsName,
    this.dnsFqdn,
    required this.status,
    this.lastSeenAt,
    this.lastConfigFetch,
    required this.createdAt,
    required this.updatedAt,
    this.expiresAt,
  });

  /// Check if device keys have expired
  bool get isKeyExpired =>
      keyExpiresAt != null && keyExpiresAt!.isBefore(DateTime.now());

  /// Check if device is pending approval
  bool get isPendingApproval => approvalStatus == 'pending_approval';

  /// Check if device is approved (including auto-approved)
  bool get isApproved =>
      approvalStatus == 'approved' || approvalStatus == 'auto_approved';

  /// Check if device is rejected
  bool get isRejected => approvalStatus == 'rejected';

  /// Check if device is user-owned (vs anonymous/code-enrolled)
  bool get isUserOwned => userId != null;

  factory Client.fromRow(Map<String, dynamic> row) {
    return Client(
      id: row['id'] as String,
      name: row['name'] as String,
      description: row['description'] as String?,
      userEmail: row['user_email'] as String?,
      userName: row['user_name'] as String?,
      ssoProvider: row['sso_provider'] as String?,
      ssoSubject: row['sso_subject'] as String?,
      userId: row['user_id'] as String?,
      publicKey: bytesToBase64(row['public_key']),
      privateKeyEnc: bytesToBase64(row['private_key_enc']),
      presharedKey: row['preshared_key'] != null
          ? bytesToBase64(row['preshared_key'])
          : null,
      assignedIp: pgToString(row['assigned_ip']),
      allowedIps: _parseAllowedIps(row['allowed_ips']),
      platform: row['platform'] as String?,
      platformVersion: row['platform_version'] as String?,
      clientVersion: row['client_version'] as String?,
      hardwareId: row['hardware_id'] as String?,
      hostname: row['hostname'] as String?,
      keyExpiresAt: row['key_expires_at'] as DateTime?,
      keyExpiryDays: row['key_expiry_days'] as int?,
      approvalStatus: (row['approval_status'] as String?) ?? 'auto_approved',
      approvedBy: row['approved_by'] as String?,
      approvedAt: row['approved_at'] as DateTime?,
      dnsName: row['dns_name'] as String?,
      dnsFqdn: row['dns_fqdn'] as String?,
      status: row['status'] as String,
      lastSeenAt: row['last_seen_at'] as DateTime?,
      lastConfigFetch: row['last_config_fetch'] as DateTime?,
      createdAt: row['created_at'] as DateTime,
      updatedAt: row['updated_at'] as DateTime,
      expiresAt: row['expires_at'] as DateTime?,
    );
  }

  /// Parse allowed_ips from database, handling postgres v3 driver's inet[] encoding.
  /// Falls back to default full-tunnel routes if parsing fails.
  static List<String> _parseAllowedIps(dynamic value) {
    const defaultRoutes = ['0.0.0.0/0', '::/0'];
    final parsed = parseInetArray(value);
    if (parsed.isEmpty) return defaultRoutes;
    // Detect binary garbage from driver (contains null bytes or non-printable chars)
    if (parsed.first.codeUnits.any((c) => c < 32)) return defaultRoutes;
    return parsed;
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'description': description,
      'user_email': userEmail,
      'user_name': userName,
      'user_id': userId,
      'sso_provider': ssoProvider,
      'public_key': publicKey,
      'assigned_ip': assignedIp,
      'allowed_ips': allowedIps,
      'platform': platform,
      'platform_version': platformVersion,
      'client_version': clientVersion,
      'hardware_id': hardwareId,
      'hostname': hostname,
      'key_expires_at': keyExpiresAt?.toIso8601String(),
      'key_expiry_days': keyExpiryDays,
      'is_key_expired': isKeyExpired,
      'approval_status': approvalStatus,
      'approved_by': approvedBy,
      'approved_at': approvedAt?.toIso8601String(),
      'dns_name': dnsName,
      'dns_fqdn': dnsFqdn,
      'status': status,
      'last_seen_at': lastSeenAt?.toIso8601String(),
      'last_config_fetch': lastConfigFetch?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'expires_at': expiresAt?.toIso8601String(),
    };
  }

  /// Full JSON including private key (for config generation)
  Map<String, dynamic> toJsonWithPrivateKey() {
    final json = toJson();
    json['private_key'] = privateKeyEnc;
    json['preshared_key'] = presharedKey;
    return json;
  }

  /// JSON for user device list (limited fields for self-service)
  Map<String, dynamic> toUserDeviceJson({bool isCurrent = false}) {
    return {
      'id': id,
      'name': name,
      'platform': platform,
      'status': status,
      'vpn_ip': assignedIp,
      'dns_name': dnsName,
      'dns_fqdn': dnsFqdn,
      'is_current': isCurrent,
      'key_expires_at': keyExpiresAt?.toIso8601String(),
      'is_key_expired': isKeyExpired,
      'approval_status': approvalStatus,
      'last_seen_at': lastSeenAt?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
    };
  }
}

/// Client approval status constants
class ApprovalStatus {
  static const pendingApproval = 'pending_approval';
  static const approved = 'approved';
  static const autoApproved = 'auto_approved';
  static const rejected = 'rejected';

  static const validStatuses = [pendingApproval, approved, autoApproved, rejected];

  static bool isValid(String status) => validStatuses.contains(status);

  /// Check if status allows VPN connection
  static bool allowsConnection(String status) =>
      status == approved || status == autoApproved;
}
