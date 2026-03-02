import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../services/api_client.dart';
import '../services/credential_storage.dart';
import '../version.dart';

/// SSO provider info returned from the server
class SsoProvider {
  final String id;
  final String name;

  const SsoProvider({required this.id, required this.name});

  factory SsoProvider.fromJson(Map<String, dynamic> json) {
    return SsoProvider(
      id: json['id'] as String,
      name: json['name'] as String,
    );
  }
}

/// Device authorization info for SSO device code flow
class SsoDeviceAuthInfo {
  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final String? verificationUriComplete;
  final int expiresIn;
  final int interval;

  const SsoDeviceAuthInfo({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    this.verificationUriComplete,
    required this.expiresIn,
    required this.interval,
  });

  factory SsoDeviceAuthInfo.fromJson(Map<String, dynamic> json) {
    return SsoDeviceAuthInfo(
      deviceCode: json['device_code'] as String,
      userCode: json['user_code'] as String,
      verificationUri: json['verification_uri'] as String,
      verificationUriComplete: json['verification_uri_complete'] as String?,
      expiresIn: json['expires_in'] as int? ?? 600,
      interval: json['interval'] as int? ?? 5,
    );
  }
}

/// User authentication state
class UserState {
  final bool isLoading;
  final bool isLoggedIn;
  final UserProfile? profile;
  final String? deviceId;
  final String? wireguardConfig;
  final String? error;
  final String? errorCode;
  final bool userAuthEnabled;
  final List<SsoProvider> ssoProviders;
  final bool isSsoPolling;

  const UserState({
    this.isLoading = false,
    this.isLoggedIn = false,
    this.profile,
    this.deviceId,
    this.wireguardConfig,
    this.error,
    this.errorCode,
    this.userAuthEnabled = false,
    this.ssoProviders = const [],
    this.isSsoPolling = false,
  });

  UserState copyWith({
    bool? isLoading,
    bool? isLoggedIn,
    UserProfile? profile,
    String? deviceId,
    String? wireguardConfig,
    String? error,
    String? errorCode,
    bool? userAuthEnabled,
    List<SsoProvider>? ssoProviders,
    bool? isSsoPolling,
    bool clearError = false,
    bool clearProfile = false,
  }) {
    return UserState(
      isLoading: isLoading ?? this.isLoading,
      isLoggedIn: isLoggedIn ?? this.isLoggedIn,
      profile: clearProfile ? null : (profile ?? this.profile),
      deviceId: deviceId ?? this.deviceId,
      wireguardConfig: wireguardConfig ?? this.wireguardConfig,
      error: clearError ? null : (error ?? this.error),
      errorCode: clearError ? null : (errorCode ?? this.errorCode),
      userAuthEnabled: userAuthEnabled ?? this.userAuthEnabled,
      ssoProviders: ssoProviders ?? this.ssoProviders,
      isSsoPolling: isSsoPolling ?? this.isSsoPolling,
    );
  }
}

/// Notifier for user authentication state
class UserNotifier extends StateNotifier<UserState> {
  final CredentialStorage _storage;
  String _serverBaseUrl; // Mutable — updated when user enters server URL
  Timer? _refreshTimer;

  UserNotifier({
    required CredentialStorage storage,
    required String serverBaseUrl,
  })  : _storage = storage,
        _serverBaseUrl = serverBaseUrl,
        super(const UserState()) {
    _init();
  }

  Future<void> _init() async {
    try {
      // Load persisted server URL if available (overrides compile-time default)
      final storedUrl = await _storage.getServerUrl();
      if (storedUrl != null && storedUrl.isNotEmpty) {
        _serverBaseUrl = storedUrl;
      }
    } on PlatformException catch (e) {
      debugPrint('Keychain access failed reading server URL: ${e.message}');
    }

    // Check if user auth is enabled on the server
    await _checkUserAuthEnabled();

    // Load stored tokens and profile
    await _loadStoredAuth();
  }

  /// Check if user auth feature is enabled on server
  Future<void> _checkUserAuthEnabled() async {
    try {
      final response = await http.get(
        Uri.parse('$_serverBaseUrl/features'),
      ).timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final features = data['features'] as Map<String, dynamic>?;
        final enabled = features?['user_auth_enabled'] as bool? ?? false;
        state = state.copyWith(userAuthEnabled: enabled);
      }
    } catch (e) {
      // If we can't check, assume disabled
      state = state.copyWith(userAuthEnabled: false);
    }
  }

  /// Load stored authentication from secure storage
  Future<void> _loadStoredAuth() async {
    try {
      final tokens = await _storage.getUserAuthTokens();
      final profile = await _storage.getUserProfile();
      final deviceId = await _storage.getUserDeviceId();

      if (tokens != null && profile != null) {
        state = state.copyWith(
          isLoggedIn: true,
          profile: profile,
          deviceId: deviceId,
        );

        // Start token refresh timer
        _startRefreshTimer();
      }
    } on PlatformException catch (e) {
      // Keychain access failed (e.g. errSecUserCanceled -128 on macOS when the
      // keychain prompt is dismissed, or the app's code signing changed).
      // Treat as no stored auth — the user will need to log in again.
      debugPrint('Keychain access failed, treating as logged out: ${e.message}');
    }
  }

  /// Log in with email and password
  Future<bool> login({
    required String serverUrl,
    required String email,
    required String password,
    String? hardwareId,
    String? platform,
    String? hostname,
    String? publicKey,
  }) async {
    state = state.copyWith(isLoading: true, clearError: true);

    // Update and persist server URL
    _serverBaseUrl = serverUrl;
    await _storage.setServerUrl(serverUrl);

    // Set server URL on ApiClient for heartbeat/enrollment API access.
    // Strip /api/v1 suffix since service paths already include it.
    final apiBaseUrl = serverUrl.replaceAll(RegExp(r'/api/v1/?$'), '');
    await ApiClient.instance.setServerUrl(apiBaseUrl);

    try {
      final body = <String, dynamic>{
        'email': email,
        'password': password,
      };

      // Add device info for auto-provisioning
      if (hardwareId != null) {
        body['device'] = {
          'hardware_id': hardwareId,
          'platform': platform ?? Platform.operatingSystem,
          'platform_version': Platform.operatingSystemVersion,
          'client_version': AppVersion.version,
          'hostname': hostname,
          if (publicKey != null) 'public_key': publicKey,
        };
      }

      final response = await http.post(
        Uri.parse('$_serverBaseUrl/user/auth/login'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );

      final data = jsonDecode(response.body) as Map<String, dynamic>;

      if (response.statusCode == 200) {
        // Parse tokens
        final tokens = UserAuthTokens.fromJson(data);
        await _storage.setUserAuthTokens(tokens);

        // Parse user profile
        final userData = data['user'] as Map<String, dynamic>;
        final profile = UserProfile.fromJson(userData);
        await _storage.setUserProfile(profile);

        // Parse device info if provided
        String? deviceId;
        String? config;
        String? deviceError;
        String? deviceErrorCode;
        final deviceData = data['device'] as Map<String, dynamic>?;
        if (deviceData != null) {
          deviceId = deviceData['id'] as String?;
          config = deviceData['config'] as String?;
          if (deviceId != null) {
            await _storage.setUserDeviceId(deviceId);
          }
          // Store device token for heartbeat/enrollment API access
          final deviceToken = deviceData['device_token'] as String?;
          if (deviceToken != null) {
            await _storage.setDeviceToken(deviceToken);
            await ApiClient.instance.setDeviceToken(deviceToken);
          }
        }

        // Check for device provisioning errors (login succeeds but device failed)
        final deviceErrorData = data['device_error'] as Map<String, dynamic>?;
        if (deviceErrorData != null) {
          deviceErrorCode = deviceErrorData['error_code'] as String?;
          deviceError = deviceErrorData['error'] as String?;
        }

        state = state.copyWith(
          isLoading: false,
          isLoggedIn: true,
          profile: profile,
          deviceId: deviceId,
          wireguardConfig: config,
          error: deviceError,
          errorCode: deviceErrorCode,
        );

        // Start token refresh timer
        _startRefreshTimer();

        return true;
      } else {
        final errorMessage = data['error'] as String? ?? 'Login failed';
        final errorCode = data['error_code'] as String?;
        state = state.copyWith(
          isLoading: false,
          error: errorMessage,
          errorCode: errorCode,
        );
        return false;
      }
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Connection error: ${e.toString()}',
      );
      return false;
    }
  }

  /// Log out and clear stored credentials
  Future<void> logout() async {
    state = state.copyWith(isLoading: true);

    try {
      final tokens = await _storage.getUserAuthTokens();
      if (tokens != null) {
        // Notify server of logout
        await http.post(
          Uri.parse('$_serverBaseUrl/user/auth/logout'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'access_token': tokens.accessToken,
            'refresh_token': tokens.refreshToken,
          }),
        );
      }
    } catch (e) {
      // Ignore logout errors - clear local state anyway
    }

    // Stop refresh timer
    _stopRefreshTimer();

    // Clear stored credentials and local private key
    await _storage.clearUserAuthTokens();
    await _storage.clearWgPrivateKey();

    state = const UserState();

    // Re-check if user auth is enabled
    await _checkUserAuthEnabled();
  }

  /// Refresh access token
  Future<bool> refreshToken() async {
    final tokens = await _storage.getUserAuthTokens();
    if (tokens == null || !tokens.canRefresh) {
      return false;
    }

    try {
      final response = await http.post(
        Uri.parse('$_serverBaseUrl/user/auth/refresh'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'refresh_token': tokens.refreshToken,
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final newTokens = UserAuthTokens.fromJson(data);
        await _storage.setUserAuthTokens(newTokens);
        return true;
      } else {
        // Token refresh failed - log out
        await logout();
        return false;
      }
    } catch (e) {
      return false;
    }
  }

  /// Fetch available SSO providers from a server URL.
  ///
  /// Accepts [serverUrl] parameter because [_serverBaseUrl] may not be set
  /// yet for first-time users entering a server URL.
  Future<void> fetchSsoProviders(String serverUrl) async {
    try {
      final response = await http.get(
        Uri.parse('$serverUrl/user/auth/sso/providers'),
      ).timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final providersList = data['providers'] as List<dynamic>? ?? [];
        final providers = providersList
            .map((p) => SsoProvider.fromJson(p as Map<String, dynamic>))
            .toList();
        state = state.copyWith(ssoProviders: providers);
      } else {
        state = state.copyWith(ssoProviders: []);
      }
    } catch (e) {
      // Server unreachable or SSO not configured — hide SSO section
      state = state.copyWith(ssoProviders: []);
    }
  }

  /// Start SSO device code flow for the given provider.
  ///
  /// Returns device auth info for the UI to display, or null on failure.
  Future<SsoDeviceAuthInfo?> startSsoDeviceFlow({
    required String serverUrl,
    required String providerId,
  }) async {
    state = state.copyWith(clearError: true);

    try {
      final response = await http.post(
        Uri.parse('$serverUrl/user/auth/sso/$providerId/device'),
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        return SsoDeviceAuthInfo.fromJson(data);
      } else {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        state = state.copyWith(
          error: data['error'] as String? ?? 'Failed to start SSO',
        );
        return null;
      }
    } catch (e) {
      state = state.copyWith(error: 'Connection error: $e');
      return null;
    }
  }

  /// Poll SSO device code for completion.
  ///
  /// Returns true on successful login, false on error/pending.
  /// Throws specific error codes: 'authorization_pending', 'slow_down', 'expired_token'.
  Future<String> pollSsoDeviceFlow({
    required String serverUrl,
    required String providerId,
    required String deviceCode,
    String? hardwareId,
    String? platform,
    String? hostname,
    String? publicKey,
  }) async {
    try {
      final body = <String, dynamic>{
        'device_code': deviceCode,
      };

      // Add device info for auto-provisioning
      if (hardwareId != null) {
        body['device'] = {
          'hardware_id': hardwareId,
          'platform': platform ?? Platform.operatingSystem,
          'platform_version': Platform.operatingSystemVersion,
          'client_version': AppVersion.version,
          'hostname': hostname,
          if (publicKey != null) 'public_key': publicKey,
        };
      }

      final response = await http.post(
        Uri.parse('$serverUrl/user/auth/sso/$providerId/device/poll'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      ).timeout(const Duration(seconds: 10));

      final data = jsonDecode(response.body) as Map<String, dynamic>;

      if (response.statusCode == 200) {
        // Success — save tokens, profile, device info (same as email/password login)
        _serverBaseUrl = serverUrl;
        await _storage.setServerUrl(serverUrl);

        // Set server URL on ApiClient for heartbeat/enrollment API access
        final apiBaseUrl = serverUrl.replaceAll(RegExp(r'/api/v1/?$'), '');
        await ApiClient.instance.setServerUrl(apiBaseUrl);

        final tokens = UserAuthTokens.fromJson(data);
        await _storage.setUserAuthTokens(tokens);

        final userData = data['user'] as Map<String, dynamic>;
        final profile = UserProfile.fromJson(userData);
        await _storage.setUserProfile(profile);

        String? deviceId;
        String? config;
        String? deviceError;
        String? deviceErrorCode;
        final deviceData = data['device'] as Map<String, dynamic>?;
        if (deviceData != null) {
          deviceId = deviceData['id'] as String?;
          config = deviceData['config'] as String?;
          if (deviceId != null) {
            await _storage.setUserDeviceId(deviceId);
          }
          // Store device token for heartbeat/enrollment API access
          final deviceToken = deviceData['device_token'] as String?;
          if (deviceToken != null) {
            await _storage.setDeviceToken(deviceToken);
            await ApiClient.instance.setDeviceToken(deviceToken);
          }
        }

        final deviceErrorData = data['device_error'] as Map<String, dynamic>?;
        if (deviceErrorData != null) {
          deviceErrorCode = deviceErrorData['error_code'] as String?;
          deviceError = deviceErrorData['error'] as String?;
        }

        state = state.copyWith(
          isLoading: false,
          isLoggedIn: true,
          isSsoPolling: false,
          profile: profile,
          deviceId: deviceId,
          wireguardConfig: config,
          error: deviceError,
          errorCode: deviceErrorCode,
        );

        _startRefreshTimer();
        return 'success';
      } else {
        // Check for pending/slow_down/expired error codes
        final error = data['error'] as String? ?? '';
        if (error == 'authorization_pending') return 'authorization_pending';
        if (error == 'slow_down') return 'slow_down';
        if (error == 'expired_token') return 'expired_token';

        // Other error
        state = state.copyWith(
          error: data['error_description'] as String? ?? error,
          isSsoPolling: false,
        );
        return 'error';
      }
    } catch (e) {
      state = state.copyWith(
        error: 'Connection error: $e',
        isSsoPolling: false,
      );
      return 'error';
    }
  }

  /// Start periodic token refresh (every 10 minutes)
  void _startRefreshTimer() {
    _stopRefreshTimer();
    _refreshTimer = Timer.periodic(
      const Duration(minutes: 10),
      (_) => refreshToken(),
    );
  }

  /// Stop token refresh timer
  void _stopRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  /// Get current access token (for authenticated requests)
  Future<String?> getAccessToken() async {
    final tokens = await _storage.getUserAuthTokens();
    return tokens?.accessToken;
  }

  /// Clear error message
  void clearError() {
    state = state.copyWith(clearError: true);
  }

  @override
  void dispose() {
    _stopRefreshTimer();
    super.dispose();
  }
}

/// Provider for user authentication state
final userProvider = StateNotifierProvider<UserNotifier, UserState>((ref) {
  // Get server URL from environment or use default
  const serverUrl = String.fromEnvironment(
    'API_URL',
    defaultValue: 'http://localhost:8080/api/v1',
  );

  return UserNotifier(
    storage: CredentialStorage.instance,
    serverBaseUrl: serverUrl,
  );
});

/// Provider to check if user is logged in
final isUserLoggedInProvider = Provider<bool>((ref) {
  return ref.watch(userProvider).isLoggedIn;
});

/// Provider to check if user auth feature is enabled
final userAuthEnabledProvider = Provider<bool>((ref) {
  return ref.watch(userProvider).userAuthEnabled;
});
