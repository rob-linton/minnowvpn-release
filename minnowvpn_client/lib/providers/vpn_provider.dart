import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_client.dart';
import '../services/credential_storage.dart';
import '../services/crypto_service.dart';
import '../services/ipc_client.dart';
import '../services/update_service.dart';
import '../services/enrollment_service.dart';

/// Provider for the IPC client singleton
final ipcClientProvider = Provider<IpcClient>((ref) {
  final client = IpcClient();
  ref.onDispose(() => client.dispose());
  return client;
});

/// Provider for daemon connection state
final daemonConnectedProvider = StreamProvider<bool>((ref) {
  final client = ref.watch(ipcClientProvider);
  return client.connectionStream;
});

/// Provider for VPN status updates from daemon
final vpnStatusStreamProvider = StreamProvider<VpnStatus>((ref) {
  final client = ref.watch(ipcClientProvider);
  return client.statusStream;
});

/// State for the VPN connection
class VpnState {
  final bool isDaemonConnected;
  final VpnStatus status;
  final bool isLoading;
  final String? error;
  final String? savedConfig;
  final bool userDisconnected;

  const VpnState({
    this.isDaemonConnected = false,
    VpnStatus? status,
    this.isLoading = false,
    this.error,
    this.savedConfig,
    this.userDisconnected = false,
  }) : status = status ?? const _DefaultVpnStatus();

  VpnState copyWith({
    bool? isDaemonConnected,
    VpnStatus? status,
    bool? isLoading,
    String? error,
    String? savedConfig,
    bool? userDisconnected,
    bool clearError = false,
  }) {
    return VpnState(
      isDaemonConnected: isDaemonConnected ?? this.isDaemonConnected,
      status: status ?? this.status,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      savedConfig: savedConfig ?? this.savedConfig,
      userDisconnected: userDisconnected ?? this.userDisconnected,
    );
  }
}

/// Default VPN status when not available
class _DefaultVpnStatus implements VpnStatus {
  const _DefaultVpnStatus();

  @override
  VpnConnectionState get state => VpnConnectionState.disconnected;
  @override
  String? get vpnIp => null;
  @override
  String? get serverEndpoint => null;
  @override
  String? get connectedAt => null;
  @override
  int get bytesSent => 0;
  @override
  int get bytesReceived => 0;
  @override
  String? get lastHandshake => null;
  @override
  String? get errorMessage => null;
  @override
  bool get isConnected => false;
  @override
  bool get isDisconnected => true;
  @override
  bool get isTransitioning => false;
}

/// Notifier for VPN state management
class VpnNotifier extends StateNotifier<VpnState> {
  static const _configKey = 'vpn_saved_config';
  static const _userDisconnectedKey = 'vpn_user_disconnected';

  final IpcClient _client;
  final EnrollmentService? _enrollment;
  StreamSubscription<bool>? _connectionSub;
  StreamSubscription<VpnStatus>? _statusSub;
  StreamSubscription<Map<String, dynamic>>? _autoConnectRetrySub;
  Timer? _reconnectTimer;
  Timer? _heartbeatTimer;
  Timer? _handshakeWatchdog;
  VpnConnectionState? _previousState;
  int _daemonReconnectAttempts = 0;

  VpnNotifier(this._client, {EnrollmentService? enrollment})
      : _enrollment = enrollment,
        super(const VpnState()) {
    _init();
  }

  Future<void> _init() async {
    // Load saved config and user-disconnected flag from SharedPreferences
    final prefs = await SharedPreferences.getInstance();
    final savedConfig = prefs.getString(_configKey);
    final userDisconnected = prefs.getBool(_userDisconnectedKey) ?? false;
    if (savedConfig != null && savedConfig.isNotEmpty) {
      state = state.copyWith(savedConfig: savedConfig, userDisconnected: userDisconnected);
    } else {
      state = state.copyWith(userDisconnected: userDisconnected);
    }

    // Listen to daemon connection state
    _connectionSub = _client.connectionStream.listen((connected) {
      state = state.copyWith(isDaemonConnected: connected);
      if (connected) {
        _daemonReconnectAttempts = 0;
      } else {
        _scheduleReconnect();
      }
    });

    // Listen to VPN status updates
    _statusSub = _client.statusStream.listen((status) {
      _handleStatusChange(status);
      state = state.copyWith(status: status, clearError: true);
    });

    // Listen to auto-connect retry events (separate from status to avoid heartbeat side effects)
    _autoConnectRetrySub = _client.autoConnectRetryStream.listen((params) {
      final attempt = params['attempt'] ?? 0;
      final nextRetrySecs = params['next_retry_secs'] ?? 0;
      final error = params['error'] ?? 'Unknown error';
      debugPrint('Auto-connect retry #$attempt (next in ${nextRetrySecs}s): $error');
      state = state.copyWith(error: 'Reconnecting (attempt #$attempt)...');
    });

    // Listen to config updates from update service
    UpdateService.instance.onConfigUpdated = _onConfigUpdated;

    // Try initial connection
    await connectToDaemon();
  }

  /// Handle VPN status changes and report to server
  void _handleStatusChange(VpnStatus status) {
    final currentState = status.state;
    final previousState = _previousState;
    _previousState = currentState;

    // Skip if no change or no enrollment service
    if (_enrollment == null || currentState == previousState) return;

    // Report connection events to server
    if (currentState == VpnConnectionState.connected &&
        previousState != VpnConnectionState.connected) {
      // Connected - report to server, start heartbeat + handshake watchdog
      _reportConnected(status);
      _startHeartbeat();
      _startHandshakeWatchdog();
    } else if (currentState == VpnConnectionState.disconnected &&
        previousState == VpnConnectionState.connected) {
      // Disconnected - report to server and stop heartbeat
      _reportDisconnected(status);
      _stopHeartbeat();
      _handshakeWatchdog?.cancel();
    } else if (currentState == VpnConnectionState.error) {
      // Error - report to server and stop heartbeat
      _reportDisconnected(status, errorMessage: status.errorMessage);
      _stopHeartbeat();
      _handshakeWatchdog?.cancel();
    }

    // Clear watchdog warning once data starts flowing
    if (currentState == VpnConnectionState.connected && status.bytesReceived > 0) {
      _handshakeWatchdog?.cancel();
    }
  }

  /// Report connected event to server
  Future<void> _reportConnected(VpnStatus status) async {
    try {
      await _enrollment?.reportConnected(vpnIp: status.vpnIp);
    } catch (e) {
      // Don't fail VPN connection if server reporting fails
    }
  }

  /// Report disconnected event to server
  Future<void> _reportDisconnected(VpnStatus status, {String? errorMessage}) async {
    try {
      await _enrollment?.reportDisconnected(
        bytesSent: status.bytesSent,
        bytesReceived: status.bytesReceived,
        errorMessage: errorMessage,
      );
    } catch (e) {
      // Don't fail if server reporting fails
    }
  }

  /// Start periodic heartbeat when connected
  void _startHeartbeat() {
    _stopHeartbeat();
    // Send heartbeat every 60 seconds
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      _sendHeartbeat();
    });
  }

  /// Stop heartbeat timer
  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  /// Start watchdog that detects failed handshakes (connected but no data flowing).
  /// If bytesReceived is still 0 after 15 seconds, the connection is likely dead
  /// (e.g., server was reset and no longer recognizes our keys).
  void _startHandshakeWatchdog() {
    _handshakeWatchdog?.cancel();
    _handshakeWatchdog = Timer(const Duration(seconds: 15), () async {
      if (!state.status.isConnected) return;
      if (state.status.bytesReceived > 0) return;

      debugPrint('Handshake watchdog: 0 bytes after 15s — connection appears dead');
      state = state.copyWith(
        error: 'Not connected',
      );

      // Disconnect the dead tunnel and try to validate with server
      try {
        await _client.disconnectVpn();
      } catch (_) {}

      // Validate device with server — if rejected, clear stale config
      await _validateDeviceOrClearConfig();
    });
  }

  /// Validate our device token with the server. If it's rejected (401/403/404),
  /// clear cached config so the user is forced to re-login with fresh keys.
  Future<bool> _validateDeviceOrClearConfig() async {
    if (_enrollment == null) return true;

    try {
      // Try a lightweight server call that requires valid device auth
      await _enrollment.sendHeartbeat(vpnIp: state.status.vpnIp);
      return true; // Device is valid
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('401') || msg.contains('403') || msg.contains('404') ||
          msg.contains('Unauthorized') || msg.contains('device')) {
        debugPrint('Device rejected by server — clearing stale config');
        await _clearAllCredentials();
        return false;
      }
      // Network error — don't clear, might just be connectivity issue
      return true;
    }
  }

  /// Clear all cached VPN credentials and config (forces re-login)
  Future<void> _clearAllCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_configKey);
    state = state.copyWith(
      savedConfig: null,
      error: 'Session expired. Please sign in again.',
    );
    // Clear secure storage too
    try {
      await CredentialStorage.instance.clearAll();
    } catch (_) {}
  }

  /// Send heartbeat to server with current status
  Future<void> _sendHeartbeat() async {
    if (_enrollment == null || !state.status.isConnected) return;

    try {
      await _enrollment.sendHeartbeat(
        vpnIp: state.status.vpnIp,
        bytesSent: state.status.bytesSent,
        bytesReceived: state.status.bytesReceived,
      );
    } catch (e) {
      // Don't fail if heartbeat fails
    }
  }

  /// Handle config update from server
  void _onConfigUpdated(String newConfig) async {
    // Ensure private key is present (server omits it for client-key devices)
    final fullConfig = await _ensurePrivateKey(newConfig);
    _persistConfig(fullConfig);

    // If currently connected, reconnect with new config
    if (state.status.isConnected && state.isDaemonConnected) {
      state = state.copyWith(savedConfig: fullConfig);
      _reconnectWithNewConfig(fullConfig);
    } else {
      state = state.copyWith(savedConfig: fullConfig);
    }
  }

  /// Persist config to SharedPreferences
  Future<void> _persistConfig(String config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_configKey, config);
  }

  /// Ensure config has a valid PrivateKey line by reading from CredentialStorage.
  /// Server returns configs without PrivateKey for client-key devices.
  /// Also handles configs with invalid/corrupt PrivateKey values.
  Future<String> _ensurePrivateKey(String config) async {
    // Check if config already has a valid PrivateKey (base64, 32 bytes).
    // Use [ \t]* instead of \s* to avoid matching across newlines.
    final pkRegex = RegExp(r'PrivateKey[ \t]*=[ \t]*(.+)');
    final pkMatch = pkRegex.firstMatch(config);
    if (pkMatch != null) {
      final keyValue = pkMatch.group(1)?.trim() ?? '';
      if (_isValidWireGuardKey(keyValue)) {
        return config; // Already has a valid key
      }
      // Has PrivateKey but invalid — strip it so we can re-add from storage
      debugPrint('_ensurePrivateKey: existing key is invalid (len=${keyValue.length}), replacing');
      config = config.replaceFirst(pkRegex, '').replaceAll(RegExp(r'\n\n+'), '\n');
    }

    // Also strip any empty PrivateKey lines (e.g., "PrivateKey = \n")
    config = config.replaceAll(RegExp(r'PrivateKey[ \t]*=[ \t]*\n'), '');

    // No valid PrivateKey — try to inject from CredentialStorage
    var privateKey = await CredentialStorage.instance.getWgPrivateKey();

    // If no key in storage either, auto-rotate: generate new keypair and
    // tell the server so it updates the device record (no duplicate created
    // because the device token identifies the existing client).
    if (privateKey == null && ApiClient.instance.isEnrolled) {
      debugPrint('_ensurePrivateKey: key lost, generating new keypair and rotating on server');
      try {
        final keyPair = await CryptoService.generateKeyPair();
        final newConfig = await ApiClient.instance.rotateKey(keyPair.publicKey);
        if (newConfig != null) {
          // Store the new private key and use the fresh config from server
          await CredentialStorage.instance.setWgPrivateKey(keyPair.privateKey);
          privateKey = keyPair.privateKey;
          // Use the server's fresh config (strip any PrivateKey just in case)
          config = newConfig.replaceFirst(RegExp(r'PrivateKey[ \t]*=[ \t]*.+\n?'), '');
          debugPrint('_ensurePrivateKey: key rotated successfully');
        }
      } catch (e) {
        debugPrint('_ensurePrivateKey: key rotation failed: $e');
      }
    }

    if (privateKey == null) {
      debugPrint('_ensurePrivateKey: no key available, cannot fix config');
      return config;
    }

    return _injectPrivateKey(config, privateKey);
  }

  /// Inject a PrivateKey line into a WireGuard config after [Interface].
  String _injectPrivateKey(String config, String privateKey) {
    final interfacePattern = RegExp(r'\[Interface\]\r?\n');
    final match = interfacePattern.firstMatch(config);
    if (match != null) {
      return '${config.substring(0, match.end)}PrivateKey = $privateKey\n${config.substring(match.end)}';
    }
    return '[Interface]\nPrivateKey = $privateKey\n$config';
  }

  /// Validate a WireGuard key: must be valid base64 decoding to exactly 32 bytes.
  bool _isValidWireGuardKey(String key) {
    try {
      final bytes = base64.decode(key);
      return bytes.length == 32;
    } catch (_) {
      return false;
    }
  }

  /// Validate that a WireGuard config has all required fields.
  bool _isValidConfig(String config) {
    return config.contains('[Interface]') &&
        RegExp(r'Address\s*=').hasMatch(config) &&
        config.contains('[Peer]') &&
        RegExp(r'Endpoint\s*=').hasMatch(config);
  }

  /// Fetch a fresh config from the server when the saved config is corrupt.
  /// Returns null if fetch fails or client is not enrolled.
  Future<String?> _fetchFreshConfig() async {
    if (!ApiClient.instance.isEnrolled) return null;

    debugPrint('Fetching fresh config from server...');
    try {
      final response = await ApiClient.instance.get('/api/v1/enrollment/config');
      if (response.isSuccess && response.data is String) {
        final config = response.data as String;
        if (_isValidConfig(config)) {
          debugPrint('Fresh config fetched successfully (length=${config.length})');
          return config;
        }
        debugPrint('Fresh config from server is also invalid');
      } else {
        debugPrint('Failed to fetch config: ${response.error}');
      }
    } catch (e) {
      debugPrint('Failed to fetch fresh config: $e');
    }
    return null;
  }

  /// Reconnect with new config (for seamless config updates)
  Future<void> _reconnectWithNewConfig(String config) async {
    // Disconnect and reconnect with new config
    try {
      await _client.disconnectVpn();
      // Small delay to ensure clean disconnect
      await Future.delayed(const Duration(milliseconds: 500));
      await _client.connectVpn(config);
    } catch (e) {
      state = state.copyWith(error: 'Config update failed: $e');
    }
  }

  /// Schedule a reconnection attempt with exponential backoff
  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _daemonReconnectAttempts++;
    const delays = [2, 5, 10, 30, 60];
    final idx = (_daemonReconnectAttempts - 1).clamp(0, delays.length - 1);
    final delaySecs = delays[idx];
    debugPrint('Daemon reconnect: attempt #$_daemonReconnectAttempts (delay: ${delaySecs}s)');
    _reconnectTimer = Timer(Duration(seconds: delaySecs), () {
      if (!state.isDaemonConnected) {
        connectToDaemon();
      }
    });
  }

  /// Connect to the daemon
  Future<void> connectToDaemon() async {
    state = state.copyWith(isLoading: true);
    final success = await _client.connect();

    if (success) {
      _daemonReconnectAttempts = 0;
      state = state.copyWith(isDaemonConnected: true, isLoading: false, clearError: true);
      // Fetch initial status, then check if we should auto-connect
      await refreshStatus();
      await _checkAutoConnect();
    } else {
      state = state.copyWith(
        isDaemonConnected: false,
        isLoading: false,
        error: 'Failed to connect to VPN service. Is the daemon running?',
      );
      _scheduleReconnect();
    }
  }

  /// Refresh VPN status from daemon
  Future<void> refreshStatus() async {
    if (!state.isDaemonConnected) return;

    try {
      final status = await _client.getStatus();
      state = state.copyWith(status: status, clearError: true);
    } catch (e) {
      state = state.copyWith(error: 'Failed to get status: $e');
    }
  }

  /// Check if we should auto-connect (fallback for when daemon doesn't have state)
  Future<void> _checkAutoConnect() async {
    var config = state.savedConfig;
    if (config == null || config.isEmpty) return;
    if (state.userDisconnected) return;
    if (state.status.isConnected || state.status.isTransitioning) return;
    if (!state.isDaemonConnected) return;

    debugPrint('Auto-connect: starting');

    // Step 0: Validate device with server before connecting (detects server wipe/reset)
    if (_enrollment != null) {
      final valid = await _validateDeviceOrClearConfig();
      if (!valid) {
        debugPrint('Auto-connect: device rejected by server, config cleared');
        return;
      }
    }

    // Step 1: If saved config is corrupt, replace it with a fresh one from server
    if (!_isValidConfig(config)) {
      debugPrint('Auto-connect: saved config invalid (length=${config.length}), fetching fresh');
      final freshConfig = await _fetchFreshConfig();
      if (freshConfig != null) {
        config = freshConfig;
      } else {
        debugPrint('Auto-connect: cannot recover corrupt config, aborting');
        return;
      }
    }

    // Step 2: Ensure PrivateKey is present and valid
    final fullConfig = await _ensurePrivateKey(config);

    // Step 3: Final safety check — never send invalid config to daemon
    if (!_isValidConfig(fullConfig)) {
      debugPrint('Auto-connect: config invalid after key injection (length=${fullConfig.length}), aborting');
      return;
    }

    final hasKey = RegExp(r'PrivateKey[ \t]*=[ \t]*\S+').hasMatch(fullConfig);
    debugPrint('Auto-connect: sending config (PrivateKey=$hasKey, length=${fullConfig.length})');

    // Persist if changed
    if (fullConfig != state.savedConfig) {
      await _persistConfig(fullConfig);
      state = state.copyWith(savedConfig: fullConfig);
    }

    try {
      await _client.connectVpn(fullConfig);
    } catch (e) {
      debugPrint('Auto-connect: $e (daemon will retry)');
    }
  }

  /// Connect to VPN
  Future<void> connect(String config) async {
    if (!state.isDaemonConnected) {
      state = state.copyWith(error: 'Not connected to VPN service');
      return;
    }

    // Clear user-disconnected flag and persist config
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_userDisconnectedKey, false);
    await _persistConfig(config);

    state = state.copyWith(
      isLoading: true,
      savedConfig: config,
      userDisconnected: false,
      clearError: true,
    );

    try {
      await _client.connectVpn(config);
      // Status will be updated via stream
      state = state.copyWith(isLoading: false);
    } on IpcError catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.message,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Connection failed: $e',
      );
    }
  }

  /// Disconnect from VPN
  Future<void> disconnect() async {
    if (!state.isDaemonConnected) {
      state = state.copyWith(error: 'Not connected to VPN service');
      return;
    }

    // Set user-disconnected flag to prevent auto-reconnect
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_userDisconnectedKey, true);

    state = state.copyWith(isLoading: true, userDisconnected: true, clearError: true);

    try {
      await _client.disconnectVpn();
      // Status will be updated via stream
      state = state.copyWith(isLoading: false);
    } on IpcError catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.message,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Disconnect failed: $e',
      );
    }
  }

  /// Clear error message
  void clearError() {
    state = state.copyWith(clearError: true);
  }

  /// Save config without connecting (persists to SharedPreferences)
  Future<void> saveConfig(String config) async {
    await _persistConfig(config);
    state = state.copyWith(savedConfig: config);
  }

  /// Clear saved config (used on logout)
  Future<void> clearConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_configKey);
    await prefs.remove(_userDisconnectedKey);
    state = VpnState(
      isDaemonConnected: state.isDaemonConnected,
      status: state.status,
    );
  }

  @override
  void dispose() {
    _connectionSub?.cancel();
    _statusSub?.cancel();
    _autoConnectRetrySub?.cancel();
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    super.dispose();
  }
}

/// Provider for enrollment service
final enrollmentServiceProvider = Provider<EnrollmentService>((ref) {
  return EnrollmentService.instance;
});

/// Provider for VPN state
final vpnProvider = StateNotifierProvider<VpnNotifier, VpnState>((ref) {
  final client = ref.watch(ipcClientProvider);
  final enrollment = ref.watch(enrollmentServiceProvider);
  return VpnNotifier(client, enrollment: enrollment);
});
