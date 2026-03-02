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
class CredentialStorage {
  static const _keyPrefix = 'minnowvpn_';

  // Key names
  static const _deviceTokenKey = '${_keyPrefix}device_token';
  static const _accessTokenKey = '${_keyPrefix}access_token';
  static const _refreshTokenKey = '${_keyPrefix}refresh_token';
  static const _ssoProviderKey = '${_keyPrefix}sso_provider';
  static const _vpnConfigKey = '${_keyPrefix}vpn_config';
  static const _configVersionKey = '${_keyPrefix}config_version';

  // User auth keys (for user login feature)
  static const _userAccessTokenKey = '${_keyPrefix}user_access_token';
  static const _userRefreshTokenKey = '${_keyPrefix}user_refresh_token';
  static const _userProfileKey = '${_keyPrefix}user_profile';
  static const _userDeviceIdKey = '${_keyPrefix}user_device_id';

  // Client-side WireGuard keys (private key never leaves device)
  static const _wgPrivateKeyKey = '${_keyPrefix}wg_private_key';

  // Dynamic server URL (user-entered, persisted across sessions)
  static const _serverUrlKey = '${_keyPrefix}server_url';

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
  // SSO / AUTH TOKENS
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
  // USER AUTHENTICATION (for user login feature)
  // ═══════════════════════════════════════════════════════════════════

  /// Get stored user auth tokens
  Future<UserAuthTokens?> getUserAuthTokens() async {
    final accessToken = await _storage.read(key: _userAccessTokenKey);
    final refreshToken = await _storage.read(key: _userRefreshTokenKey);

    if (accessToken == null) return null;

    return UserAuthTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
    );
  }

  /// Store user auth tokens securely
  Future<void> setUserAuthTokens(UserAuthTokens tokens) async {
    await Future.wait([
      _storage.write(key: _userAccessTokenKey, value: tokens.accessToken),
      if (tokens.refreshToken != null)
        _storage.write(key: _userRefreshTokenKey, value: tokens.refreshToken),
    ]);
  }

  /// Clear user auth tokens (on logout)
  Future<void> clearUserAuthTokens() async {
    await Future.wait([
      _storage.delete(key: _userAccessTokenKey),
      _storage.delete(key: _userRefreshTokenKey),
      _storage.delete(key: _userProfileKey),
      _storage.delete(key: _userDeviceIdKey),
    ]);
  }

  /// Check if user is logged in
  Future<bool> isUserLoggedIn() async {
    final token = await _storage.read(key: _userAccessTokenKey);
    return token != null && token.isNotEmpty;
  }

  /// Get stored user profile
  Future<UserProfile?> getUserProfile() async {
    final profileJson = await _storage.read(key: _userProfileKey);
    if (profileJson == null) return null;

    try {
      final data = jsonDecode(profileJson) as Map<String, dynamic>;
      return UserProfile.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  /// Store user profile
  Future<void> setUserProfile(UserProfile profile) async {
    await _storage.write(key: _userProfileKey, value: jsonEncode(profile.toJson()));
  }

  /// Get stored user device ID (the device created during login)
  Future<String?> getUserDeviceId() async {
    return _storage.read(key: _userDeviceIdKey);
  }

  /// Store user device ID
  Future<void> setUserDeviceId(String deviceId) async {
    await _storage.write(key: _userDeviceIdKey, value: deviceId);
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
  // SERVER URL
  // ═══════════════════════════════════════════════════════════════════

  /// Store the user-entered server URL (SharedPreferences — not sensitive)
  Future<void> setServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_serverUrlKey, url);
    // Remove any legacy entry from the Keychain
    await _storage.delete(key: _serverUrlKey);
  }

  /// Get stored server URL (SharedPreferences — not sensitive)
  Future<String?> getServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_serverUrlKey);
  }

  // ═══════════════════════════════════════════════════════════════════
  // VPN CONFIGURATION
  // ═══════════════════════════════════════════════════════════════════

  /// Get stored VPN config
  Future<StoredVpnConfig?> getVpnConfig() async {
    final config = await _storage.read(key: _vpnConfigKey);
    final version = await _storage.read(key: _configVersionKey);

    if (config == null) return null;

    return StoredVpnConfig(
      config: config,
      version: version ?? '',
    );
  }

  /// Store VPN config securely
  Future<void> setVpnConfig(String config, String version) async {
    await Future.wait([
      _storage.write(key: _vpnConfigKey, value: config),
      _storage.write(key: _configVersionKey, value: version),
    ]);
  }

  /// Get config version for update checking
  Future<String?> getConfigVersion() async {
    return _storage.read(key: _configVersionKey);
  }

  /// Clear VPN config
  Future<void> clearVpnConfig() async {
    await Future.wait([
      _storage.delete(key: _vpnConfigKey),
      _storage.delete(key: _configVersionKey),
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
    await _storage.deleteAll();
  }

  /// Check if storage is accessible
  Future<bool> isAccessible() async {
    try {
      // Try a simple read/write operation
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
