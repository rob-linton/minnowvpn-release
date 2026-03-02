import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Secure credential storage service
///
/// Provides platform-specific secure storage:
/// - macOS: Keychain
/// - Windows: Windows Credential Store (WinCrypt)
/// - Linux: libsecret (GNOME Keyring/KWallet)
///
/// ## Keychain prompt minimization
/// To avoid prompting the user multiple times at startup, related secrets are
/// combined into single JSON Keychain entries instead of storing each field
/// separately.  Non-sensitive data (profile, device ID, server URL) is kept
/// in SharedPreferences so it never triggers a Keychain prompt at all.
///
/// Startup Keychain reads (maximum):
///   • user_auth     – combined access + refresh token (user login)
///   • device_token  – device enrollment token
///   • vpn_state     – combined WireGuard config + config version
///   • wg_private_key – client-generated WireGuard private key
class CredentialStorage {
  static const _keyPrefix = 'minnowvpn_';

  // ── Keychain keys ────────────────────────────────────────────────────
  static const _deviceTokenKey = '${_keyPrefix}device_token';

  // SSO device-enrollment auth (separate from user login)
  static const _accessTokenKey = '${_keyPrefix}access_token';
  static const _refreshTokenKey = '${_keyPrefix}refresh_token';
  static const _ssoProviderKey = '${_keyPrefix}sso_provider';

  // User login – ONE combined JSON entry (access_token + refresh_token)
  static const _userAuthKey = '${_keyPrefix}user_auth';

  // VPN config – ONE combined JSON entry (config + version)
  static const _vpnStateKey = '${_keyPrefix}vpn_state';

  // Client-side WireGuard private key (never sent to server)
  static const _wgPrivateKeyKey = '${_keyPrefix}wg_private_key';

  // ── SharedPreferences keys (non-sensitive) ───────────────────────────
  static const _serverUrlKey = '${_keyPrefix}server_url';
  static const _userProfilePrefKey = '${_keyPrefix}user_profile';
  static const _userDeviceIdPrefKey = '${_keyPrefix}user_device_id';

  final FlutterSecureStorage _storage;

  static final CredentialStorage _instance = CredentialStorage._();
  static CredentialStorage get instance => _instance;

  CredentialStorage._()
      : _storage = FlutterSecureStorage(
          aOptions: const AndroidOptions(
            encryptedSharedPreferences: true,
          ),
          iOptions: const IOSOptions(
            accessibility: KeychainAccessibility.first_unlock_this_device,
          ),
          mOptions: kReleaseMode
              ? const MacOsOptions()
              : const MacOsOptions(useDataProtectionKeyChain: false),
          lOptions: const LinuxOptions(),
          wOptions: const WindowsOptions(),
        );

  // ═══════════════════════════════════════════════════════════════════
  // DEVICE CREDENTIALS
  // ═══════════════════════════════════════════════════════════════════

  /// Get stored device token
  Future<String?> getDeviceToken() async {
    return _storage.read(key: _deviceTokenKey);
  }

  /// Store device token securely
  Future<void> setDeviceToken(String token) async {
    await _storage.write(key: _deviceTokenKey, value: token);
  }

  /// Check if device is enrolled (has device token)
  Future<bool> isDeviceEnrolled() async {
    final token = await getDeviceToken();
    return token != null && token.isNotEmpty;
  }

  // ═══════════════════════════════════════════════════════════════════
  // SSO / AUTH TOKENS  (device-enrollment flow)
  // ═══════════════════════════════════════════════════════════════════

  /// Get all stored auth tokens
  Future<AuthTokens?> getAuthTokens() async {
    final accessToken = await _storage.read(key: _accessTokenKey);
    final refreshToken = await _storage.read(key: _refreshTokenKey);
    final provider = await _storage.read(key: _ssoProviderKey);

    if (accessToken == null) return null;

    return AuthTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
      provider: provider,
    );
  }

  /// Store auth tokens securely
  Future<void> setAuthTokens(AuthTokens tokens) async {
    await Future.wait([
      _storage.write(key: _accessTokenKey, value: tokens.accessToken),
      if (tokens.refreshToken != null)
        _storage.write(key: _refreshTokenKey, value: tokens.refreshToken),
      if (tokens.provider != null)
        _storage.write(key: _ssoProviderKey, value: tokens.provider),
    ]);
  }

  /// Clear auth tokens (on logout)
  Future<void> clearAuthTokens() async {
    await Future.wait([
      _storage.delete(key: _accessTokenKey),
      _storage.delete(key: _refreshTokenKey),
      _storage.delete(key: _ssoProviderKey),
    ]);
  }

  /// Check if user has valid auth tokens
  Future<bool> hasAuthTokens() async {
    final token = await _storage.read(key: _accessTokenKey);
    return token != null && token.isNotEmpty;
  }

  // ═══════════════════════════════════════════════════════════════════
  // USER AUTHENTICATION  (user login feature)
  //
  // Stored as ONE Keychain entry (_userAuthKey) containing a JSON blob
  // with {access_token, refresh_token} — one prompt covers both fields.
  // Profile and device ID live in SharedPreferences (non-sensitive).
  // ═══════════════════════════════════════════════════════════════════

  /// Get stored user auth tokens (single Keychain read).
  /// Migrates from old separate keys on first read.
  Future<UserAuthTokens?> getUserAuthTokens() async {
    final raw = await _storage.read(key: _userAuthKey);
    if (raw != null) {
      try {
        return UserAuthTokens.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {}
    }
    // One-time migration from old separate keys
    final accessToken = await _storage.read(key: '${_keyPrefix}user_access_token');
    if (accessToken == null) return null;
    final refreshToken = await _storage.read(key: '${_keyPrefix}user_refresh_token');
    final tokens = UserAuthTokens(accessToken: accessToken, refreshToken: refreshToken);
    await setUserAuthTokens(tokens);
    await Future.wait([
      _storage.delete(key: '${_keyPrefix}user_access_token'),
      _storage.delete(key: '${_keyPrefix}user_refresh_token'),
    ]);
    return tokens;
  }

  /// Store user auth tokens securely (single Keychain write)
  Future<void> setUserAuthTokens(UserAuthTokens tokens) async {
    await _storage.write(key: _userAuthKey, value: jsonEncode(tokens.toJson()));
  }

  /// Clear user auth tokens, profile, and device ID on logout
  Future<void> clearUserAuthTokens() async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      _storage.delete(key: _userAuthKey),
      // Also clear old keys in case they were never migrated
      _storage.delete(key: '${_keyPrefix}user_access_token'),
      _storage.delete(key: '${_keyPrefix}user_refresh_token'),
      _storage.delete(key: '${_keyPrefix}user_profile'),
      _storage.delete(key: '${_keyPrefix}user_device_id'),
      prefs.remove(_userProfilePrefKey),
      prefs.remove(_userDeviceIdPrefKey),
    ]);
  }

  /// Check if user is logged in (single Keychain read).
  /// Falls back to old key for migration compatibility.
  Future<bool> isUserLoggedIn() async {
    final raw = await _storage.read(key: _userAuthKey);
    if (raw != null) {
      try {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final token = json['access_token'] as String?;
        if (token != null && token.isNotEmpty) return true;
      } catch (_) {}
    }
    // Check old key (migration not yet run)
    final oldToken = await _storage.read(key: '${_keyPrefix}user_access_token');
    return oldToken != null && oldToken.isNotEmpty;
  }

  /// Get stored user profile (SharedPreferences — not sensitive).
  /// Migrates from old Keychain key on first read.
  Future<UserProfile?> getUserProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final profileJson = prefs.getString(_userProfilePrefKey);
    if (profileJson != null) {
      try {
        return UserProfile.fromJson(jsonDecode(profileJson) as Map<String, dynamic>);
      } catch (_) {}
    }
    // One-time migration from old Keychain key
    final oldJson = await _storage.read(key: '${_keyPrefix}user_profile');
    if (oldJson == null) return null;
    try {
      final profile = UserProfile.fromJson(jsonDecode(oldJson) as Map<String, dynamic>);
      await setUserProfile(profile);
      await _storage.delete(key: '${_keyPrefix}user_profile');
      return profile;
    } catch (_) {
      return null;
    }
  }

  /// Store user profile (SharedPreferences — not sensitive)
  Future<void> setUserProfile(UserProfile profile) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userProfilePrefKey, jsonEncode(profile.toJson()));
  }

  /// Get stored user device ID (SharedPreferences — not sensitive).
  /// Migrates from old Keychain key on first read.
  Future<String?> getUserDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(_userDeviceIdPrefKey);
    if (id != null) return id;
    // One-time migration from old Keychain key
    final oldId = await _storage.read(key: '${_keyPrefix}user_device_id');
    if (oldId != null) {
      await setUserDeviceId(oldId);
      await _storage.delete(key: '${_keyPrefix}user_device_id');
    }
    return oldId;
  }

  /// Store user device ID (SharedPreferences — not sensitive)
  Future<void> setUserDeviceId(String deviceId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userDeviceIdPrefKey, deviceId);
  }

  // ═══════════════════════════════════════════════════════════════════
  // CLIENT-SIDE WIREGUARD KEYS
  // ═══════════════════════════════════════════════════════════════════

  /// Store client-generated WireGuard private key (never sent to server)
  Future<void> setWgPrivateKey(String key) async {
    await _storage.write(key: _wgPrivateKeyKey, value: key);
  }

  /// Get stored WireGuard private key
  Future<String?> getWgPrivateKey() async {
    return _storage.read(key: _wgPrivateKeyKey);
  }

  /// Clear stored WireGuard private key
  Future<void> clearWgPrivateKey() async {
    await _storage.delete(key: _wgPrivateKeyKey);
  }

  // ═══════════════════════════════════════════════════════════════════
  // SERVER URL  (SharedPreferences — not sensitive)
  // ═══════════════════════════════════════════════════════════════════

  /// Store the user-entered server URL
  Future<void> setServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_serverUrlKey, url);
    // Remove any legacy entry from the Keychain
    await _storage.delete(key: _serverUrlKey);
  }

  /// Get stored server URL.
  /// Migrates from old Keychain entry on first read.
  Future<String?> getServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString(_serverUrlKey);
    if (url != null) return url;
    // One-time migration from old Keychain key
    final oldUrl = await _storage.read(key: _serverUrlKey);
    if (oldUrl != null) {
      await prefs.setString(_serverUrlKey, oldUrl);
      await _storage.delete(key: _serverUrlKey);
    }
    return oldUrl;
  }

  // ═══════════════════════════════════════════════════════════════════
  // VPN CONFIGURATION
  //
  // Stored as ONE Keychain entry (_vpnStateKey) containing a JSON blob
  // with {config, version} — one prompt covers both fields.
  // ═══════════════════════════════════════════════════════════════════

  /// Get stored VPN config (single Keychain read).
  /// Migrates from old separate keys on first read.
  Future<StoredVpnConfig?> getVpnConfig() async {
    final raw = await _storage.read(key: _vpnStateKey);
    if (raw != null) {
      try {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final config = json['config'] as String?;
        if (config == null) return null;
        return StoredVpnConfig(
          config: config,
          version: json['version'] as String? ?? '',
        );
      } catch (_) {}
    }
    // One-time migration from old separate keys
    final oldConfig = await _storage.read(key: '${_keyPrefix}vpn_config');
    if (oldConfig == null) return null;
    final oldVersion = await _storage.read(key: '${_keyPrefix}config_version') ?? '';
    await setVpnConfig(oldConfig, oldVersion);
    await Future.wait([
      _storage.delete(key: '${_keyPrefix}vpn_config'),
      _storage.delete(key: '${_keyPrefix}config_version'),
    ]);
    return StoredVpnConfig(config: oldConfig, version: oldVersion);
  }

  /// Store VPN config securely (single Keychain write)
  Future<void> setVpnConfig(String config, String version) async {
    await _storage.write(
      key: _vpnStateKey,
      value: jsonEncode({'config': config, 'version': version}),
    );
  }

  /// Get config version for update checking (single Keychain read).
  /// Falls back to old key if migration hasn't run yet.
  Future<String?> getConfigVersion() async {
    final raw = await _storage.read(key: _vpnStateKey);
    if (raw != null) {
      try {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        return json['version'] as String?;
      } catch (_) {}
    }
    // Check old key (migration not yet run via getVpnConfig)
    return _storage.read(key: '${_keyPrefix}config_version');
  }

  /// Clear VPN config (also clears old keys)
  Future<void> clearVpnConfig() async {
    await Future.wait([
      _storage.delete(key: _vpnStateKey),
      _storage.delete(key: '${_keyPrefix}vpn_config'),
      _storage.delete(key: '${_keyPrefix}config_version'),
    ]);
  }

  // ═══════════════════════════════════════════════════════════════════
  // CUSTOM KEY-VALUE STORAGE
  // ═══════════════════════════════════════════════════════════════════

  /// Store a custom value securely
  Future<void> setSecure(String key, String value) async {
    await _storage.write(key: '$_keyPrefix$key', value: value);
  }

  /// Get a custom secure value
  Future<String?> getSecure(String key) async {
    return _storage.read(key: '$_keyPrefix$key');
  }

  /// Delete a custom secure value
  Future<void> deleteSecure(String key) async {
    await _storage.delete(key: '$_keyPrefix$key');
  }

  /// Store JSON data securely
  Future<void> setSecureJson(String key, Map<String, dynamic> data) async {
    await setSecure(key, jsonEncode(data));
  }

  /// Get JSON data from secure storage
  Future<Map<String, dynamic>?> getSecureJson(String key) async {
    final value = await getSecure(key);
    if (value == null) return null;
    try {
      return jsonDecode(value) as Map<String, dynamic>;
    } catch (e) {
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════════════
  // CLEANUP
  // ═══════════════════════════════════════════════════════════════════

  /// Clear all stored credentials (complete logout/reset)
  Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      _storage.deleteAll(),
      prefs.remove(_serverUrlKey),
      prefs.remove(_userProfilePrefKey),
      prefs.remove(_userDeviceIdPrefKey),
    ]);
  }

  /// Check if storage is accessible
  Future<bool> isAccessible() async {
    try {
      const testKey = '${_keyPrefix}_test';
      await _storage.write(key: testKey, value: 'test');
      await _storage.delete(key: testKey);
      return true;
    } catch (e) {
      return false;
    }
  }
}

/// Container for auth tokens
class AuthTokens {
  final String accessToken;
  final String? refreshToken;
  final String? provider;

  AuthTokens({
    required this.accessToken,
    this.refreshToken,
    this.provider,
  });

  /// Check if refresh token is available
  bool get canRefresh => refreshToken != null && refreshToken!.isNotEmpty;

  /// Create from JSON map
  factory AuthTokens.fromJson(Map<String, dynamic> json) {
    return AuthTokens(
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String?,
      provider: json['provider'] as String?,
    );
  }

  /// Convert to JSON map
  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'provider': provider,
      };
}

/// Container for stored VPN config
class StoredVpnConfig {
  final String config;
  final String version;

  StoredVpnConfig({
    required this.config,
    required this.version,
  });
}

/// Container for user auth tokens (for user login feature)
class UserAuthTokens {
  final String accessToken;
  final String? refreshToken;

  UserAuthTokens({
    required this.accessToken,
    this.refreshToken,
  });

  /// Check if refresh token is available
  bool get canRefresh => refreshToken != null && refreshToken!.isNotEmpty;

  /// Create from JSON map (from login response)
  factory UserAuthTokens.fromJson(Map<String, dynamic> json) {
    return UserAuthTokens(
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String?,
    );
  }

  /// Convert to JSON map
  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
      };
}

/// Container for user profile data
class UserProfile {
  final String id;
  final String email;
  final String? name;
  final String status;
  final int deviceLimit;

  UserProfile({
    required this.id,
    required this.email,
    this.name,
    required this.status,
    required this.deviceLimit,
  });

  /// Create from JSON map (from login response)
  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] as String,
      email: json['email'] as String,
      name: json['name'] as String?,
      status: json['status'] as String? ?? 'active',
      deviceLimit: json['device_limit'] as int? ?? 5,
    );
  }

  /// Convert to JSON map
  Map<String, dynamic> toJson() => {
        'id': id,
        'email': email,
        'name': name,
        'status': status,
        'device_limit': deviceLimit,
      };

  /// Display name (name or email)
  String get displayName => name ?? email;
}
