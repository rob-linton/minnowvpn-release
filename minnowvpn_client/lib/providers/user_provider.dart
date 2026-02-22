import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../services/credential_storage.dart';

/// User authentication state
class UserState {
  final bool isLoading;
  final bool isLoggedIn;
  final UserProfile? profile;
  final String? deviceId;
  final String? wireguardConfig;
  final String? error;
  final bool userAuthEnabled;

  const UserState({
    this.isLoading = false,
    this.isLoggedIn = false,
    this.profile,
    this.deviceId,
    this.wireguardConfig,
    this.error,
    this.userAuthEnabled = false,
  });

  UserState copyWith({
    bool? isLoading,
    bool? isLoggedIn,
    UserProfile? profile,
    String? deviceId,
    String? wireguardConfig,
    String? error,
    bool? userAuthEnabled,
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
      userAuthEnabled: userAuthEnabled ?? this.userAuthEnabled,
    );
  }
}

/// Notifier for user authentication state
class UserNotifier extends StateNotifier<UserState> {
  final CredentialStorage _storage;
  final String _serverBaseUrl;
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
  }

  /// Log in with email and password
  Future<bool> login({
    required String email,
    required String password,
    String? hardwareId,
    String? platform,
    String? hostname,
  }) async {
    state = state.copyWith(isLoading: true, clearError: true);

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
          'hostname': hostname,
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
        final deviceData = data['device'] as Map<String, dynamic>?;
        if (deviceData != null) {
          deviceId = deviceData['id'] as String?;
          config = deviceData['config'] as String?;
          if (deviceId != null) {
            await _storage.setUserDeviceId(deviceId);
          }
        }

        state = state.copyWith(
          isLoading: false,
          isLoggedIn: true,
          profile: profile,
          deviceId: deviceId,
          wireguardConfig: config,
        );

        // Start token refresh timer
        _startRefreshTimer();

        return true;
      } else {
        final errorMessage = data['error'] as String? ?? 'Login failed';
        state = state.copyWith(
          isLoading: false,
          error: errorMessage,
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

    // Clear stored credentials
    await _storage.clearUserAuthTokens();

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
