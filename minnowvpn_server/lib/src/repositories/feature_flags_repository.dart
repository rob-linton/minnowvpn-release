import '../database/database.dart';

/// Feature flags model
class FeatureFlags {
  final bool userAuthEnabled;
  final bool keyExpiryEnabled;
  final bool deviceApprovalEnabled;
  final bool magicDnsEnabled;
  final DateTime updatedAt;

  FeatureFlags({
    required this.userAuthEnabled,
    required this.keyExpiryEnabled,
    required this.deviceApprovalEnabled,
    required this.magicDnsEnabled,
    required this.updatedAt,
  });

  factory FeatureFlags.fromRow(Map<String, dynamic> row) {
    return FeatureFlags(
      userAuthEnabled: row['user_auth_enabled'] as bool? ?? false,
      keyExpiryEnabled: row['key_expiry_enabled'] as bool? ?? false,
      deviceApprovalEnabled: row['device_approval_enabled'] as bool? ?? false,
      magicDnsEnabled: row['magic_dns_enabled'] as bool? ?? false,
      updatedAt: row['updated_at'] as DateTime,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'user_auth_enabled': userAuthEnabled,
      'key_expiry_enabled': keyExpiryEnabled,
      'device_approval_enabled': deviceApprovalEnabled,
      'magic_dns_enabled': magicDnsEnabled,
      'updated_at': updatedAt.toIso8601String(),
    };
  }
}

/// Repository for feature flags
class FeatureFlagsRepository {
  final Database db;

  FeatureFlagsRepository(this.db);

  /// Get current feature flags
  Future<FeatureFlags> get() async {
    final result = await db.execute('''
      SELECT user_auth_enabled, key_expiry_enabled, device_approval_enabled,
             magic_dns_enabled, updated_at
      FROM feature_flags WHERE id = 1
    ''');

    if (result.isEmpty) {
      // Return defaults if not initialized
      return FeatureFlags(
        userAuthEnabled: false,
        keyExpiryEnabled: false,
        deviceApprovalEnabled: false,
        magicDnsEnabled: false,
        updatedAt: DateTime.now(),
      );
    }

    return FeatureFlags.fromRow(result.first.toColumnMap());
  }

  /// Update a single feature flag
  Future<FeatureFlags> setFlag(String flagName, bool value) async {
    // Validate flag name to prevent SQL injection
    const validFlags = {
      'user_auth_enabled',
      'key_expiry_enabled',
      'device_approval_enabled',
      'magic_dns_enabled',
    };

    if (!validFlags.contains(flagName)) {
      throw ArgumentError('Invalid feature flag: $flagName');
    }

    // Ensure the row exists first
    await db.execute('''
      INSERT INTO feature_flags (id) VALUES (1) ON CONFLICT DO NOTHING
    ''');

    final result = await db.execute('''
      UPDATE feature_flags
      SET $flagName = @value, updated_at = NOW()
      WHERE id = 1
      RETURNING user_auth_enabled, key_expiry_enabled, device_approval_enabled,
                magic_dns_enabled, updated_at
    ''', {'value': value});

    if (result.isEmpty) {
      throw StateError('Failed to update feature flag: no rows returned');
    }

    return FeatureFlags.fromRow(result.first.toColumnMap());
  }

  /// Update all feature flags at once
  Future<FeatureFlags> updateAll({
    bool? userAuthEnabled,
    bool? keyExpiryEnabled,
    bool? deviceApprovalEnabled,
    bool? magicDnsEnabled,
  }) async {
    final updates = <String>[];
    final params = <String, dynamic>{};

    if (userAuthEnabled != null) {
      updates.add('user_auth_enabled = @user_auth_enabled');
      params['user_auth_enabled'] = userAuthEnabled;
    }
    if (keyExpiryEnabled != null) {
      updates.add('key_expiry_enabled = @key_expiry_enabled');
      params['key_expiry_enabled'] = keyExpiryEnabled;
    }
    if (deviceApprovalEnabled != null) {
      updates.add('device_approval_enabled = @device_approval_enabled');
      params['device_approval_enabled'] = deviceApprovalEnabled;
    }
    if (magicDnsEnabled != null) {
      updates.add('magic_dns_enabled = @magic_dns_enabled');
      params['magic_dns_enabled'] = magicDnsEnabled;
    }

    if (updates.isEmpty) {
      return get();
    }

    // Ensure the row exists first
    await db.execute('''
      INSERT INTO feature_flags (id) VALUES (1) ON CONFLICT DO NOTHING
    ''');

    updates.add('updated_at = NOW()');

    final result = await db.execute('''
      UPDATE feature_flags
      SET ${updates.join(', ')}
      WHERE id = 1
      RETURNING user_auth_enabled, key_expiry_enabled, device_approval_enabled,
                magic_dns_enabled, updated_at
    ''', params);

    if (result.isEmpty) {
      throw StateError('Failed to update feature flags: no rows returned');
    }

    return FeatureFlags.fromRow(result.first.toColumnMap());
  }
}
