import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../repositories/client_repository.dart';
import '../../repositories/log_repository.dart';
import '../../repositories/user_repository.dart';
import '../../services/redis_service.dart';
import '../../services/sso/sso_manager.dart';
import '../../services/sso/sso_provider.dart';
import '../../services/user_auth_service.dart';
import '../../services/user_device_service.dart';
import '../../services/vpn_daemon_client.dart';
import '../../utils/validators.dart';

/// User authentication routes (/api/v1/user/auth/*)
class UserAuthRoutes {
  final UserAuthService authService;
  final UserDeviceService? deviceService;
  final RedisService? redis;
  final VpnDaemonClient? vpnDaemonClient;
  final ClientRepository? clientRepo;
  final SSOManager? ssoManager;
  final UserRepository? userRepo;
  final LogRepository? logRepo;

  final _log = Logger('UserAuthRoutes');

  UserAuthRoutes(
    this.authService, {
    this.deviceService,
    this.redis,
    this.vpnDaemonClient,
    this.clientRepo,
    this.ssoManager,
    this.userRepo,
    this.logRepo,
  });

  Router get router {
    final router = Router();

    router.post('/login', _login);
    router.post('/logout', _logout);
    router.post('/logout-all', _logoutAll);
    router.post('/refresh', _refresh);

    // SSO endpoints (only if SSOManager is available)
    if (ssoManager != null) {
      router.get('/sso/providers', _listSsoProviders);
      router.post('/sso/<provider>/device', _startSsoDeviceFlow);
      router.post('/sso/<provider>/device/poll', _pollSsoDeviceFlow);
    }

    return router;
  }

  /// POST /login - User login with email and password
  Future<Response> _login(Request request) async {
    try {
      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'] ??
          '127.0.0.1';

      // Rate limiting: 5 attempts per minute per IP
      if (redis != null && redis!.isConnected) {
        final rateLimitKey = 'ratelimit:user:login:${ip.replaceAll(RegExp(r'[^a-zA-Z0-9.:]'), '_')}';
        final rateLimit = await redis!.checkRateLimit(
          key: rateLimitKey,
          maxRequests: 5,
          windowSeconds: 60,
        );

        if (!rateLimit.allowed) {
          return Response(429,
              body: jsonEncode({
                'error': 'Too many login attempts. Please try again later.',
                'error_code': 'RATE_LIMITED',
                'retry_after': rateLimit.resetSeconds,
              }),
              headers: {
                'content-type': 'application/json',
                'retry-after': rateLimit.resetSeconds.toString(),
              });
        }
      }

      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final email = data['email'] as String?;
      final password = data['password'] as String?;

      // Validate input
      if (email == null || email.isEmpty) {
        return Response(400,
            body: jsonEncode({
              'error': 'Email is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      if (!isValidEmail(email)) {
        return Response(400,
            body: jsonEncode({
              'error': 'Invalid email format',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      if (password == null || password.isEmpty) {
        return Response(400,
            body: jsonEncode({
              'error': 'Password is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Parse optional device info for auto-provisioning
      final deviceData = data['device'] as Map<String, dynamic>?;
      DeviceProvisionRequest? deviceRequest;
      if (deviceData != null && deviceData['hardware_id'] != null) {
        deviceRequest = DeviceProvisionRequest.fromJson(deviceData);
      }

      // Attempt login (without device ID initially)
      final result = await authService.login(
        email: email,
        password: password,
        ipAddress: ip,
        userAgent: request.headers['user-agent'],
      );

      if (!result.success) {
        // Map error codes to HTTP status codes
        final statusCode = switch (result.errorCode) {
          'ACCOUNT_LOCKED' => 423,
          'USER_DISABLED' || 'USER_PENDING' || 'USER_EXPIRED' || 'SSO_ONLY' => 403,
          'INVALID_CREDENTIALS' => 401,
          _ => 401,
        };

        final response = <String, dynamic>{
          'error': result.errorMessage,
          'error_code': result.errorCode,
        };

        if (result.retryAfterSeconds != null) {
          response['retry_after'] = result.retryAfterSeconds;
        }

        return Response(statusCode,
            body: jsonEncode(response),
            headers: {
              'content-type': 'application/json',
              if (result.retryAfterSeconds != null)
                'retry-after': result.retryAfterSeconds.toString(),
            });
      }

      // Build response
      final responseData = <String, dynamic>{
        'access_token': result.accessToken,
        'refresh_token': result.refreshToken,
        'token_type': 'Bearer',
        'expires_in': UserAuthService.accessTokenExpiryMinutes * 60,
        'user': result.user!.toJson(),
      };

      // If device info provided and device service available, provision device
      if (deviceRequest != null && deviceService != null) {
        final deviceResult = await deviceService!.provisionDevice(
          userId: result.user!.id,
          deviceInfo: deviceRequest,
          generateConfig: true,
        );

        if (deviceResult.success) {
          // Generate device token for heartbeat/enrollment API access
          String? deviceToken;
          try {
            final clientId = deviceResult.device!.id;
            final token = _generateDeviceToken(clientId, deviceRequest.hardwareId);
            final tokenHash = sha256.convert(utf8.encode(token)).toString();
            await clientRepo?.updateDeviceTokenHash(clientId, tokenHash);
            deviceToken = token;
          } catch (e) {
            _log.warning('Failed to generate device token during login: $e');
          }

          responseData['device'] = {
            'id': deviceResult.device!.id,
            'name': deviceResult.device!.name,
            'is_new': deviceResult.isNewDevice,
            'dns_name': deviceResult.device!.dnsName,
            'dns_fqdn': deviceResult.device!.dnsFqdn,
            'key_expires_at': deviceResult.device!.keyExpiresAt?.toIso8601String(),
            'approval_status': deviceResult.device!.approvalStatus,
            'config': deviceResult.wireguardConfig,
            if (deviceToken != null) 'device_token': deviceToken,
          };

          // Sync new peer to VPN daemon (best-effort)
          if (deviceResult.isNewDevice) {
            await _syncAddPeerToDaemon(deviceResult.device!.id);
          }

          // If device is pending approval, indicate that
          if (deviceResult.device!.isPendingApproval) {
            responseData['device_pending_approval'] = true;
          }
        } else {
          // Device provisioning failed - include error but don't fail login
          responseData['device_error'] = {
            'error_code': deviceResult.errorCode,
            'error': deviceResult.errorMessage,
          };
        }
      }

      return Response.ok(
        jsonEncode(responseData),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Login failed', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Login failed',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// POST /logout - Logout current session
  Future<Response> _logout(Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final accessToken = data['access_token'] as String?;
      final refreshToken = data['refresh_token'] as String?;

      if (accessToken == null && refreshToken == null) {
        return Response(400,
            body: jsonEncode({
              'error': 'At least one token is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'];

      // Get user ID from token if available
      String? userId;
      if (accessToken != null) {
        final verified = await authService.verifyAccessToken(accessToken);
        userId = verified?.userId;
      }

      await authService.logout(
        accessToken: accessToken ?? '',
        refreshToken: refreshToken,
        userId: userId,
        ipAddress: ip,
      );

      return Response.ok(
        jsonEncode({'message': 'Logged out successfully'}),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      // Logout should not fail - return success anyway
      _log.warning('Logout error (returning success anyway): $e');
      return Response.ok(
        jsonEncode({'message': 'Logged out successfully'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// POST /logout-all - Logout all sessions (requires authentication)
  Future<Response> _logoutAll(Request request) async {
    try {
      // Get user ID from request context (set by requireUser middleware)
      final userId = request.context['userId'] as String?;

      if (userId == null) {
        // Try to get from authorization header
        final authHeader = request.headers['authorization'];
        if (authHeader == null || !authHeader.startsWith('Bearer ')) {
          return Response(401,
              body: jsonEncode({
                'error': 'Authentication required',
                'error_code': 'UNAUTHORIZED',
              }),
              headers: {'content-type': 'application/json'});
        }

        final token = authHeader.substring(7);
        final verified = await authService.verifyAccessToken(token);

        if (verified == null) {
          return Response(401,
              body: jsonEncode({
                'error': 'Invalid or expired token',
                'error_code': 'INVALID_TOKEN',
              }),
              headers: {'content-type': 'application/json'});
        }

        final ip = request.headers['x-forwarded-for'] ??
            request.headers['x-real-ip'];

        final count = await authService.logoutAll(verified.userId, ipAddress: ip);

        return Response.ok(
          jsonEncode({
            'message': 'All sessions logged out',
            'sessions_revoked': count,
          }),
          headers: {'content-type': 'application/json'},
        );
      }

      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'];

      final count = await authService.logoutAll(userId, ipAddress: ip);

      return Response.ok(
        jsonEncode({
          'message': 'All sessions logged out',
          'sessions_revoked': count,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Logout all failed', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Logout failed',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// POST /refresh - Refresh access token
  Future<Response> _refresh(Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final refreshToken = data['refresh_token'] as String?;

      if (refreshToken == null) {
        return Response(400,
            body: jsonEncode({
              'error': 'Refresh token is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      final result = await authService.refresh(refreshToken);

      if (!result.success) {
        return Response(401,
            body: jsonEncode({
              'error': result.errorMessage,
              'error_code': result.errorCode,
            }),
            headers: {'content-type': 'application/json'});
      }

      return Response.ok(
        jsonEncode({
          'access_token': result.accessToken,
          'refresh_token': result.refreshToken,
          'token_type': 'Bearer',
          'expires_in': UserAuthService.accessTokenExpiryMinutes * 60,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Token refresh failed', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Token refresh failed',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// GET /sso/providers - List available SSO providers for user login
  Future<Response> _listSsoProviders(Request request) async {
    final providers = ssoManager!.enabledProviders.map((p) => {
          'id': p.providerId,
          'name': p.displayName,
        }).toList();

    return Response.ok(
      jsonEncode({'providers': providers}),
      headers: {'content-type': 'application/json'},
    );
  }

  /// POST /sso/:provider/device - Start SSO device code flow
  Future<Response> _startSsoDeviceFlow(Request request, String provider) async {
    try {
      // Rate limiting: 10 device code requests per minute per IP
      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'] ??
          '127.0.0.1';

      if (redis != null && redis!.isConnected) {
        final rateLimitKey = 'ratelimit:user:sso:device:${ip.replaceAll(RegExp(r'[^a-zA-Z0-9.:]'), '_')}';
        final rateLimit = await redis!.checkRateLimit(
          key: rateLimitKey,
          maxRequests: 10,
          windowSeconds: 60,
        );

        if (!rateLimit.allowed) {
          return Response(429,
              body: jsonEncode({
                'error': 'Too many requests. Please try again later.',
                'error_code': 'RATE_LIMITED',
                'retry_after': rateLimit.resetSeconds,
              }),
              headers: {
                'content-type': 'application/json',
                'retry-after': rateLimit.resetSeconds.toString(),
              });
        }
      }

      final deviceAuth = await ssoManager!.startDeviceFlow(provider);

      return Response.ok(
        jsonEncode({
          'device_code': deviceAuth.deviceCode,
          'user_code': deviceAuth.userCode,
          'verification_uri': deviceAuth.verificationUri,
          'verification_uri_complete': deviceAuth.verificationUriComplete,
          'expires_in': deviceAuth.expiresIn,
          'interval': deviceAuth.interval,
        }),
        headers: {'content-type': 'application/json'},
      );
    } on SSOException catch (e) {
      return Response(400,
          body: jsonEncode({'error': e.message}),
          headers: {'content-type': 'application/json'});
    } catch (e) {
      _log.severe('Failed to start SSO device flow: $e');
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to start device flow'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// POST /sso/:provider/device/poll - Poll SSO device code completion
  ///
  /// On success: finds or creates user, generates session/tokens, provisions device
  Future<Response> _pollSsoDeviceFlow(Request request, String provider) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;
      final deviceCode = data['device_code'] as String?;

      if (deviceCode == null) {
        return Response(400,
            body: jsonEncode({
              'error': 'device_code is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Poll upstream identity provider
      final result = await ssoManager!.pollDeviceFlow(
        providerId: provider,
        deviceCode: deviceCode,
      );

      // Extract email from SSO result (required)
      final email = result.userInfo.email;
      if (email == null) {
        return Response(400,
            body: jsonEncode({
              'error': 'Email not provided by SSO provider',
              'error_code': 'SSO_NO_EMAIL',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Find user by SSO subject, then by email
      var user = await userRepo!.getBySsoSubject(provider, result.userInfo.subject);

      if (user == null) {
        // Try to find by email and link SSO
        user = await userRepo!.getByEmail(email);
        if (user != null) {
          await userRepo!.linkSSO(user.id, provider, result.userInfo.subject);
          // Reload user to get updated SSO fields
          user = await userRepo!.getById(user.id);
        }
      }

      if (user == null) {
        // Create new user from SSO (auto-active, email verified)
        user = await userRepo!.createFromSSO(
          email: email,
          ssoProvider: provider,
          ssoSubject: result.userInfo.subject,
          name: result.userInfo.name,
        );

        final ip = request.headers['x-forwarded-for'] ??
            request.headers['x-real-ip'];

        await logRepo?.auditLog(
          actorType: 'system',
          eventType: 'USER_SSO_CREATED',
          severity: 'INFO',
          resourceType: 'user',
          resourceId: user.id,
          resourceName: email,
          details: {
            'provider': provider,
            'subject': result.userInfo.subject,
          },
          ipAddress: ip,
        );
      }

      // Generate session and tokens via UserAuthService
      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'] ??
          '127.0.0.1';

      final loginResult = await authService.loginFromSSO(
        user: user,
        ipAddress: ip,
        userAgent: request.headers['user-agent'],
      );

      if (!loginResult.success) {
        final statusCode = switch (loginResult.errorCode) {
          'ACCOUNT_LOCKED' => 423,
          'USER_DISABLED' || 'USER_PENDING' || 'USER_EXPIRED' => 403,
          _ => 403,
        };

        return Response(statusCode,
            body: jsonEncode({
              'error': loginResult.errorMessage,
              'error_code': loginResult.errorCode,
            }),
            headers: {'content-type': 'application/json'});
      }

      // Build response (same format as email/password login)
      final responseData = <String, dynamic>{
        'access_token': loginResult.accessToken,
        'refresh_token': loginResult.refreshToken,
        'token_type': 'Bearer',
        'expires_in': UserAuthService.accessTokenExpiryMinutes * 60,
        'user': loginResult.user!.toJson(),
      };

      // Device provisioning if device info provided
      final deviceData = data['device'] as Map<String, dynamic>?;
      if (deviceData != null && deviceData['hardware_id'] != null && deviceService != null) {
        final deviceRequest = DeviceProvisionRequest.fromJson(deviceData);

        final deviceResult = await deviceService!.provisionDevice(
          userId: loginResult.user!.id,
          deviceInfo: deviceRequest,
          generateConfig: true,
        );

        if (deviceResult.success) {
          // Generate device token for heartbeat/enrollment API access
          String? deviceToken;
          try {
            final clientId = deviceResult.device!.id;
            final token = _generateDeviceToken(clientId, deviceRequest.hardwareId);
            final tokenHash = sha256.convert(utf8.encode(token)).toString();
            await clientRepo?.updateDeviceTokenHash(clientId, tokenHash);
            deviceToken = token;
          } catch (e) {
            _log.warning('Failed to generate device token during SSO login: $e');
          }

          responseData['device'] = {
            'id': deviceResult.device!.id,
            'name': deviceResult.device!.name,
            'is_new': deviceResult.isNewDevice,
            'dns_name': deviceResult.device!.dnsName,
            'dns_fqdn': deviceResult.device!.dnsFqdn,
            'key_expires_at': deviceResult.device!.keyExpiresAt?.toIso8601String(),
            'approval_status': deviceResult.device!.approvalStatus,
            'config': deviceResult.wireguardConfig,
            if (deviceToken != null) 'device_token': deviceToken,
          };

          // Sync new peer to VPN daemon
          if (deviceResult.isNewDevice) {
            await _syncAddPeerToDaemon(deviceResult.device!.id);
          }

          if (deviceResult.device!.isPendingApproval) {
            responseData['device_pending_approval'] = true;
          }
        } else {
          responseData['device_error'] = {
            'error_code': deviceResult.errorCode,
            'error': deviceResult.errorMessage,
          };
        }
      }

      return Response.ok(
        jsonEncode(responseData),
        headers: {'content-type': 'application/json'},
      );
    } on AuthorizationPendingException {
      return Response(400,
          body: jsonEncode({
            'error': 'authorization_pending',
            'error_description': 'The user has not yet completed authorization',
          }),
          headers: {'content-type': 'application/json'});
    } on SlowDownException {
      return Response(400,
          body: jsonEncode({
            'error': 'slow_down',
            'error_description': 'Polling too frequently',
          }),
          headers: {'content-type': 'application/json'});
    } on ExpiredDeviceCodeException {
      return Response(400,
          body: jsonEncode({
            'error': 'expired_token',
            'error_description': 'The device code has expired',
          }),
          headers: {'content-type': 'application/json'});
    } on SSOException catch (e) {
      return Response(400,
          body: jsonEncode({'error': e.message}),
          headers: {'content-type': 'application/json'});
    } catch (e, stack) {
      _log.severe('SSO device poll failed', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'SSO login failed',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Generate a device token (JWT) for heartbeat/enrollment API access
  String _generateDeviceToken(String clientId, String hardwareId) {
    final now = DateTime.now();
    final payload = <String, dynamic>{
      'sub': clientId,
      'type': 'device',
      'hardware_id': hardwareId,
      'iat': now.millisecondsSinceEpoch ~/ 1000,
      'version': 2,
    };

    final jwt = JWT(payload);
    return jwt.sign(SecretKey(authService.jwtSecret));
  }

  /// Sync newly provisioned peer to VPN daemon (best-effort)
  Future<void> _syncAddPeerToDaemon(String clientId) async {
    if (vpnDaemonClient == null || clientRepo == null) return;

    try {
      final client = await clientRepo!.getById(clientId);
      if (client == null) return;

      if (!vpnDaemonClient!.isConnected) {
        await vpnDaemonClient!.connect();
      }

      await vpnDaemonClient!.addPeer(
        publicKey: client.publicKey,
        allowedIps: ['${client.assignedIp}/32'],
        presharedKey: client.presharedKey,
      );
      _log.info('Synced new peer to VPN daemon: ${client.id}');
    } catch (e) {
      _log.warning('Could not sync peer to VPN daemon: $e');
    }
  }
}
