import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../providers/user_provider.dart';
import '../providers/vpn_provider.dart';
import '../services/credential_storage.dart';
import '../services/crypto_service.dart';
import '../services/enrollment_service.dart';
import '../widgets/animated_shield_logo.dart';
import 'device_code_screen.dart';
import 'enrollment_screen.dart';
import 'home_screen.dart';

/// Screen for user login with email and password
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _serverUrlController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _obscurePassword = true;
  Timer? _ssoFetchDebounce;

  @override
  void initState() {
    super.initState();
    _loadStoredServerUrl();
    _serverUrlController.addListener(_onServerUrlChanged);
  }

  /// Load previously used server URL if available
  Future<void> _loadStoredServerUrl() async {
    String? storedUrl;
    try {
      storedUrl = await CredentialStorage.instance.getServerUrl();
    } on PlatformException catch (e) {
      debugPrint('Keychain access failed reading server URL: ${e.message}');
      return;
    }
    if (storedUrl != null && storedUrl.isNotEmpty && mounted) {
      // Strip /api/v1 suffix for display
      var displayUrl = storedUrl;
      if (displayUrl.endsWith('/api/v1')) {
        displayUrl = displayUrl.substring(0, displayUrl.length - 7);
      }
      _serverUrlController.text = displayUrl;
      // Listener will debounce-trigger _fetchSsoProviders() via _onServerUrlChanged
    }
  }

  /// Debounced fetch of SSO providers when server URL changes
  void _onServerUrlChanged() {
    _ssoFetchDebounce?.cancel();
    _ssoFetchDebounce = Timer(const Duration(milliseconds: 800), () {
      _fetchSsoProviders();
    });
  }

  /// Fetch SSO providers from the server
  Future<void> _fetchSsoProviders() async {
    final url = _serverUrlController.text.trim();
    if (url.isEmpty) return;

    final serverUrl = _normalizeServerUrl(url);
    await ref.read(userProvider.notifier).fetchSsoProviders(serverUrl);
  }

  /// Start SSO device code flow for a provider
  Future<void> _startSsoFlow(SsoProvider provider) async {
    final serverUrl = _normalizeServerUrl(_serverUrlController.text);

    // Generate X25519 keypair (private key never leaves device)
    final keyPair = await CryptoService.generateKeyPair();

    final userNotifier = ref.read(userProvider.notifier);
    final deviceAuth = await userNotifier.startSsoDeviceFlow(
      serverUrl: serverUrl,
      providerId: provider.id,
    );

    if (!mounted || deviceAuth == null) return;

    // Navigate to device code screen
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DeviceCodeScreen(
          deviceAuth: deviceAuth,
          providerId: provider.id,
          providerName: provider.name,
          serverUrl: serverUrl,
          privateKey: keyPair.privateKey,
          publicKey: keyPair.publicKey,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _ssoFetchDebounce?.cancel();
    _serverUrlController.removeListener(_onServerUrlChanged);
    _serverUrlController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// Normalize user-entered URL to API base URL
  String _normalizeServerUrl(String input) {
    var url = input.trim();

    // Remove trailing slash
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }

    // Add https:// if no scheme provided
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }

    // Add /api/v1 if not present
    if (!url.endsWith('/api/v1')) {
      url = '$url/api/v1';
    }

    return url;
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;

    // Generate X25519 keypair (private key never leaves device)
    // Note: only persisted after successful login below
    final keyPair = await CryptoService.generateKeyPair();

    // Get device info
    final enrollmentService = EnrollmentService.instance;
    final hardwareId = await enrollmentService.getHardwareId();
    final hostname = Platform.localHostname;

    // Normalize server URL
    final serverUrl = _normalizeServerUrl(_serverUrlController.text);

    final userNotifier = ref.read(userProvider.notifier);
    final success = await userNotifier.login(
      serverUrl: serverUrl,
      email: _emailController.text.trim(),
      password: _passwordController.text,
      hardwareId: hardwareId,
      platform: Platform.operatingSystem,
      hostname: hostname,
      publicKey: keyPair.publicKey,
    );

    if (!mounted) return;

    if (success) {
      // Persist private key only after successful login
      await CredentialStorage.instance.setWgPrivateKey(keyPair.privateKey);

      final userState = ref.read(userProvider);

      // If we got a WireGuard config, prepend local private key and connect
      if (userState.wireguardConfig != null) {
        final serverConfig = userState.wireguardConfig!;

        // Assemble full config: insert PrivateKey if not already present
        String fullConfig;
        if (serverConfig.contains('PrivateKey')) {
          fullConfig = serverConfig;
        } else {
          // Insert PrivateKey after [Interface] line, handling any line endings
          final interfacePattern = RegExp(r'\[Interface\]\r?\n');
          final match = interfacePattern.firstMatch(serverConfig);
          if (match != null) {
            fullConfig =
                '${serverConfig.substring(0, match.end)}PrivateKey = ${keyPair.privateKey}\n${serverConfig.substring(match.end)}';
          } else {
            // Fallback: prepend full [Interface] section
            fullConfig =
                '[Interface]\nPrivateKey = ${keyPair.privateKey}\n$serverConfig';
          }
        }

        final vpnNotifier = ref.read(vpnProvider.notifier);
        await vpnNotifier.connect(fullConfig);
      }

      if (!mounted) return;

      // Show device provisioning warning if applicable
      final postLoginState = ref.read(userProvider);
      if (postLoginState.errorCode != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              postLoginState.error ?? 'Device setup issue',
            ),
            backgroundColor: Colors.orange,
            duration: const Duration(seconds: 5),
          ),
        );
      }

      // Navigate to home screen
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const HomeScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final userState = ref.watch(userProvider);

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : const Color(0xFFF5F5F5),
      body: Column(
        children: [
          // Custom title bar
          _buildTitleBar(context, isDark),

          // Main content
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Header with animated shield
                    const AnimatedShieldLogo(
                      color: Color(0xFF3B82F6),
                      size: 80,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Sign In',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sign in to connect to the VPN.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: isDark ? Colors.white60 : Colors.black54,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),

                    // Error message
                    if (userState.error != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: 16),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.error_outline, color: Colors.red, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                userState.error!,
                                style: const TextStyle(color: Colors.red),
                              ),
                            ),
                          ],
                        ),
                      ),

                    // Server URL field
                    TextFormField(
                      controller: _serverUrlController,
                      decoration: _inputDecoration(
                        isDark: isDark,
                        labelText: 'Server URL',
                        hintText: 'vpn.company.com',
                        prefixIcon: Icons.dns_outlined,
                      ),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      enabled: !userState.isLoading,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Please enter the server URL';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),

                    // Email field
                    TextFormField(
                      controller: _emailController,
                      decoration: _inputDecoration(
                        isDark: isDark,
                        labelText: 'Email',
                        hintText: 'you@company.com',
                        prefixIcon: Icons.email_outlined,
                      ),
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      enabled: !userState.isLoading,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Please enter your email';
                        }
                        if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,}$').hasMatch(value)) {
                          return 'Please enter a valid email';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),

                    // Password field
                    TextFormField(
                      controller: _passwordController,
                      decoration: _inputDecoration(
                        isDark: isDark,
                        labelText: 'Password',
                        prefixIcon: Icons.lock_outlined,
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () {
                            setState(() {
                              _obscurePassword = !_obscurePassword;
                            });
                          },
                        ),
                      ),
                      obscureText: _obscurePassword,
                      textInputAction: TextInputAction.done,
                      enabled: !userState.isLoading,
                      onFieldSubmitted: (_) => _login(),
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Please enter your password';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 24),

                    // Sign in button
                    SizedBox(
                      height: 48,
                      child: ElevatedButton(
                        onPressed: userState.isLoading ? null : _login,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF3B82F6),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          elevation: 0,
                        ),
                        child: userState.isLoading
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                                ),
                              )
                            : const Text(
                                'Sign In',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 24),

                    // SSO providers section (dynamic)
                    if (userState.ssoProviders.isNotEmpty) ...[
                      // Divider
                      _buildDivider(isDark, 'or sign in with'),
                      const SizedBox(height: 16),

                      // SSO provider buttons
                      ...userState.ssoProviders.map((provider) => Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: SizedBox(
                              height: 48,
                              child: OutlinedButton.icon(
                                onPressed: userState.isLoading
                                    ? null
                                    : () => _startSsoFlow(provider),
                                icon: Icon(_ssoProviderIcon(provider.id)),
                                label: Text(provider.name),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  side: BorderSide(
                                    color: isDark ? Colors.white24 : Colors.black26,
                                  ),
                                ),
                              ),
                            ),
                          )),
                      const SizedBox(height: 12),
                    ],

                    // Divider before enrollment code
                    _buildDivider(isDark, 'or'),
                    const SizedBox(height: 24),

                    // Use enrollment code button
                    OutlinedButton(
                      onPressed: userState.isLoading
                          ? null
                          : () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const EnrollmentScreen(),
                                ),
                              );
                            },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        side: BorderSide(
                          color: isDark ? Colors.white24 : Colors.black26,
                        ),
                      ),
                      child: const Text('Use Enrollment Code'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Shared input decoration for consistent field styling
  InputDecoration _inputDecoration({
    required bool isDark,
    required String labelText,
    String? hintText,
    required IconData prefixIcon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      prefixIcon: Icon(prefixIcon),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: isDark ? Colors.white10 : Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: isDark ? Colors.white12 : Colors.black12,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(
          color: Color(0xFF3B82F6),
          width: 2,
        ),
      ),
    );
  }

  /// Get an icon for an SSO provider
  IconData _ssoProviderIcon(String providerId) {
    return switch (providerId) {
      'azure' => Icons.window,
      'google' => Icons.g_mobiledata,
      'okta' => Icons.shield_outlined,
      _ => Icons.login,
    };
  }

  /// Build a divider with centered text
  Widget _buildDivider(bool isDark, String text) {
    return Row(
      children: [
        Expanded(
          child: Divider(
            color: isDark ? Colors.white24 : Colors.black12,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            text,
            style: TextStyle(
              color: isDark ? Colors.white38 : Colors.black38,
            ),
          ),
        ),
        Expanded(
          child: Divider(
            color: isDark ? Colors.white24 : Colors.black12,
          ),
        ),
      ],
    );
  }

  Widget _buildTitleBar(BuildContext context, bool isDark) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          border: Border(
            bottom: BorderSide(
              color: isDark ? Colors.white10 : Colors.black12,
            ),
          ),
        ),
        child: Row(
          children: [
            // macOS-style traffic light buttons placeholder
            if (Platform.isMacOS) const SizedBox(width: 68),

            // Title
            Expanded(
              child: Text(
                'MinnowVPN',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
              ),
            ),

            // Balance the traffic light buttons
            if (Platform.isMacOS) const SizedBox(width: 68),
          ],
        ),
      ),
    );
  }
}
