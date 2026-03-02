import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:window_manager/window_manager.dart';

import '../providers/user_provider.dart';
import '../providers/vpn_provider.dart';
import '../services/credential_storage.dart';
import '../services/enrollment_service.dart';
import 'home_screen.dart';

/// Screen for SSO device code flow — polls for completion.
///
/// On macOS/Windows, loads the SSO sign-in URL in an inline WebView so the
/// user never has to leave the app. Uses [SsoDeviceAuthInfo.verificationUriComplete]
/// when available (code pre-filled) or falls back to [SsoDeviceAuthInfo.verificationUri].
/// On Linux (no webview_flutter support) or if WebView init throws, falls back
/// to the step-by-step code+instructions layout.
class DeviceCodeScreen extends ConsumerStatefulWidget {
  final SsoDeviceAuthInfo deviceAuth;
  final String providerId;
  final String providerName;
  final String serverUrl;
  final String privateKey;
  final String publicKey;

  const DeviceCodeScreen({
    super.key,
    required this.deviceAuth,
    required this.providerId,
    required this.providerName,
    required this.serverUrl,
    required this.privateKey,
    required this.publicKey,
  });

  @override
  ConsumerState<DeviceCodeScreen> createState() => _DeviceCodeScreenState();
}

class _DeviceCodeScreenState extends ConsumerState<DeviceCodeScreen> {
  Timer? _pollTimer;
  bool _isPolling = false;
  bool _isExpired = false;
  String? _error;
  int _pollInterval = 5;
  late DateTime _expiresAt;

  // WebView — null on Linux or if WebView init throws
  WebViewController? _webViewController;
  bool _webViewLoading = true;

  @override
  void initState() {
    super.initState();
    _pollInterval = widget.deviceAuth.interval;
    _expiresAt = DateTime.now().add(Duration(seconds: widget.deviceAuth.expiresIn));

    // Start polling (unchanged from original)
    _startPolling();

    // Always show WebView on macOS/Windows — use verificationUriComplete when available
    // (code pre-filled in the URL), otherwise verificationUri (user types code manually).
    // webview_flutter has no Linux desktop support — Linux always uses code+steps fallback.
    final webViewUri = widget.deviceAuth.verificationUriComplete
        ?? widget.deviceAuth.verificationUri;
    if (!Platform.isLinux) {
      try {
        _webViewController = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..setUserAgent(_browserUserAgent())
          ..setNavigationDelegate(NavigationDelegate(
            onPageFinished: (_) => setState(() => _webViewLoading = false),
            onWebResourceError: (error) {
              debugPrint('WebView error: ${error.description}');
              // Dismiss the loading overlay if the main frame itself fails to load
              if (error.isForMainFrame == true && _webViewLoading) {
                setState(() => _webViewLoading = false);
              }
            },
            onNavigationRequest: (request) {
              // Prevent WebView from handling our custom deep-link scheme
              if (request.url.startsWith('minnowvpn://')) {
                return NavigationDecision.prevent;
              }
              // Allow all other navigation, including MFA pop-ups (Okta, Azure AD)
              return NavigationDecision.navigate;
            },
          ))
          ..loadRequest(Uri.parse(webViewUri));

        // Widen the window for the SSO form — post-frame to avoid single-frame flash
        WidgetsBinding.instance.addPostFrameCallback((_) {
          windowManager.setSize(const Size(600, 720));
          windowManager.setMinimumSize(const Size(500, 600));
        });
      } catch (e) {
        // WebView failed to initialize (e.g. WebView2 runtime missing on Windows)
        // Leave _webViewController = null → code+steps layout shown instead
        debugPrint('WebView init failed, using code+steps fallback: $e');
      }
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    // Restore window to normal size if we widened it for the WebView
    if (_webViewController != null) {
      windowManager.setSize(const Size(400, 780));
      windowManager.setMinimumSize(const Size(350, 650));
    }
    super.dispose();
  }

  /// Platform-appropriate user agent so IdPs (Google, Microsoft, Okta) don't
  /// block the embedded WebView as "insecure".
  String _browserUserAgent() {
    if (Platform.isMacOS) {
      return 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) '
          'Version/17.5 Safari/605.1.15';
    } else if (Platform.isWindows) {
      return 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
          'AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0';
    } else {
      return 'Mozilla/5.0 (X11; Linux x86_64) '
          'AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/124.0.0.0 Safari/537.36';
    }
  }

  /// Open a URL in the system browser
  Future<void> _openBrowser(String url) async {
    try {
      if (Platform.isMacOS) {
        await Process.run('open', [url]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [url]);
      } else if (Platform.isWindows) {
        await Process.run('start', [url], runInShell: true);
      }
    } catch (e) {
      // Best effort — user can copy the URL manually
    }
  }

  void _startPolling() {
    _pollTimer = Timer.periodic(
      Duration(seconds: _pollInterval),
      (_) => _poll(),
    );
  }

  Future<void> _poll() async {
    if (_isPolling || _isExpired) return;

    // Check if expired
    if (DateTime.now().isAfter(_expiresAt)) {
      setState(() {
        _isExpired = true;
        _error = 'The device code has expired. Please try again.';
      });
      _pollTimer?.cancel();
      return;
    }

    _isPolling = true;

    final userNotifier = ref.read(userProvider.notifier);
    final hardwareId = await EnrollmentService.instance.getHardwareId();

    final result = await userNotifier.pollSsoDeviceFlow(
      serverUrl: widget.serverUrl,
      providerId: widget.providerId,
      deviceCode: widget.deviceAuth.deviceCode,
      hardwareId: hardwareId,
      platform: Platform.operatingSystem,
      hostname: Platform.localHostname,
      publicKey: widget.publicKey,
    );

    _isPolling = false;
    if (!mounted) return;

    switch (result) {
      case 'success':
        // Clear WebView cookies and cache for privacy
        if (_webViewController != null) {
          await WebViewCookieManager().clearCookies();
          await _webViewController!.clearCache();
        }

        // Persist private key
        await CredentialStorage.instance.setWgPrivateKey(widget.privateKey);

        // Connect VPN if config was provided
        final userState = ref.read(userProvider);
        if (userState.wireguardConfig != null) {
          final serverConfig = userState.wireguardConfig!;
          String fullConfig;
          if (serverConfig.contains('PrivateKey')) {
            fullConfig = serverConfig;
          } else {
            final interfacePattern = RegExp(r'\[Interface\]\r?\n');
            final match = interfacePattern.firstMatch(serverConfig);
            if (match != null) {
              fullConfig =
                  '${serverConfig.substring(0, match.end)}PrivateKey = ${widget.privateKey}\n${serverConfig.substring(match.end)}';
            } else {
              fullConfig =
                  '[Interface]\nPrivateKey = ${widget.privateKey}\n$serverConfig';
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
              content: Text(postLoginState.error ?? 'Device setup issue'),
              backgroundColor: Colors.orange,
              duration: const Duration(seconds: 5),
            ),
          );
        }

        // Navigate to home
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const HomeScreen()),
          (route) => false,
        );

      case 'authorization_pending':
        // Keep polling — nothing to do
        break;

      case 'slow_down':
        // Increase poll interval
        _pollTimer?.cancel();
        _pollInterval += 5;
        _startPolling();

      case 'expired_token':
        setState(() {
          _isExpired = true;
          _error = 'The device code has expired. Please try again.';
        });
        _pollTimer?.cancel();

      default:
        final userState = ref.read(userProvider);
        setState(() {
          _error = userState.error ?? 'Authentication failed';
        });
        _pollTimer?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : const Color(0xFFF5F5F5),
      body: Column(
        children: [
          _buildTitleBar(isDark),
          Expanded(
            child: _webViewController != null
                ? _buildWebViewLayout(isDark)
                : _buildCodeLayout(isDark, theme),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // WebView layout (macOS / Windows)
  // ---------------------------------------------------------------------------

  Widget _buildWebViewLayout(bool isDark) {
    // URL with code pre-filled — used for all "open in browser" fallbacks
    final fallbackUrl = widget.deviceAuth.verificationUriComplete ??
        widget.deviceAuth.verificationUri;

    return Column(
      children: [
        // Header: icon + provider name + polling indicator + Cancel
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 12),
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
              const Icon(Icons.security, size: 18, color: Color(0xFF3B82F6)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Sign in with ${widget.providerName}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.white70 : Colors.black87,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // Small polling spinner — hidden once an error is set
              if (_error == null) ...[
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(Color(0xFF3B82F6)),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),

        // WebView — takes all remaining height
        Expanded(
          child: Stack(
            children: [
              WebViewWidget(controller: _webViewController!),
              if (_webViewLoading)
                const Center(child: CircularProgressIndicator()),
            ],
          ),
        ),

        // Error banner
        if (_error != null)
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            decoration: BoxDecoration(
              color: Colors.red.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.red, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Colors.red, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),

        // Action buttons for error states
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: _isExpired
                ? SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF3B82F6),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const Text('Try Again'),
                    ),
                  )
                : Row(
                    children: [
                      Expanded(
                        child: ElevatedButton(
                          onPressed: () {
                            setState(() => _error = null);
                            _startPolling();
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF3B82F6),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: const Text('Retry'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _openBrowser(fallbackUrl),
                          icon: const Icon(Icons.open_in_browser, size: 16),
                          label: const Text('Open Browser'),
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),

        // "Trouble signing in?" — collapsed by default; shows code + browser fallback
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              // Auto-expand when verificationUriComplete is absent — user needs to
              // see the code to type it manually into the sign-in page in the WebView.
              initiallyExpanded:
                  widget.deviceAuth.verificationUriComplete == null,
              title: Text(
                'Trouble signing in?',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? Colors.white38 : Colors.black38,
                ),
              ),
              children: [
                _buildUserCodeBox(isDark),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () => _openBrowser(fallbackUrl),
                  icon: const Icon(Icons.open_in_browser, size: 16),
                  label: const Text('Open in browser instead'),
                  style: TextButton.styleFrom(
                    foregroundColor: isDark ? Colors.white54 : Colors.black54,
                    textStyle: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(height: 4),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Fallback code+steps layout (Linux or WebView init failure)
  // ---------------------------------------------------------------------------

  Widget _buildCodeLayout(bool isDark, ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.security,
              size: 48,
              color: Color(0xFF3B82F6),
            ),
            const SizedBox(height: 16),

            Text(
              'Sign in with ${widget.providerName}',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 24),

            _buildStep(isDark, step: '1', label: 'Copy this code'),
            const SizedBox(height: 10),

            _buildUserCodeBox(isDark),
            const SizedBox(height: 20),

            _buildStep(isDark, step: '2', label: 'Open the sign-in page'),
            const SizedBox(height: 10),

            FilledButton.icon(
              onPressed: () => _openBrowser(
                widget.deviceAuth.verificationUriComplete ??
                    widget.deviceAuth.verificationUri,
              ),
              icon: const Icon(Icons.open_in_browser, size: 18),
              label: const Text('Open Browser'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF3B82F6),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.deviceAuth.verificationUri,
              style: theme.textTheme.bodySmall?.copyWith(
                color: isDark ? Colors.white38 : Colors.black38,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),

            _buildStep(isDark, step: '3', label: 'Enter the code and sign in'),
            const SizedBox(height: 32),

            // Status area
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.red.withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        color: Colors.red, size: 20),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (_isExpired)
                ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF3B82F6),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Try Again'),
                ),
            ] else ...[
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    Color(0xFF3B82F6),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Waiting for authorization...',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: isDark ? Colors.white38 : Colors.black38,
                ),
              ),
            ],
            const SizedBox(height: 24),

            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Shared widgets
  // ---------------------------------------------------------------------------

  /// Large user-code box — tap to copy; shared by both layouts
  Widget _buildUserCodeBox(bool isDark) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          Clipboard.setData(
            ClipboardData(text: widget.deviceAuth.userCode),
          );
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Code copied to clipboard'),
              duration: Duration(seconds: 2),
            ),
          );
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          decoration: BoxDecoration(
            color: isDark ? Colors.white10 : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: const Color(0xFF3B82F6).withValues(alpha: 0.3),
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.deviceAuth.userCode,
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(width: 10),
              Icon(
                Icons.copy,
                size: 18,
                color: isDark ? Colors.white38 : Colors.black38,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStep(bool isDark, {required String step, required String label}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: const Color(0xFF3B82F6),
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: Alignment.center,
          child: Text(
            step,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white70 : Colors.black87,
          ),
        ),
      ],
    );
  }

  Widget _buildTitleBar(bool isDark) {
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
            if (Platform.isMacOS) const SizedBox(width: 68),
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
            if (Platform.isMacOS) const SizedBox(width: 68),
          ],
        ),
      ),
    );
  }
}
