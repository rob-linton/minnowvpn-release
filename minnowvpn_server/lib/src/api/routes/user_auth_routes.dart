import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../services/redis_service.dart';
import '../../services/user_auth_service.dart';
import '../../services/user_device_service.dart';
import '../../utils/validators.dart';

/// User authentication routes (/api/v1/user/auth/*)
class UserAuthRoutes {
  final UserAuthService authService;
  final UserDeviceService? deviceService;
  final RedisService? redis;

  final _log = Logger('UserAuthRoutes');

  UserAuthRoutes(this.authService, {this.deviceService, this.redis});

  Router get router {
    final router = Router();

    router.post('/login', _login);
    router.post('/logout', _logout);
    router.post('/logout-all', _logoutAll);
    router.post('/refresh', _refresh);

    return router;
  }

  /// POST /login - User login with email and password
  Future<Response> _login(Request request) async {
    try {
      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'] ??
          'unknown';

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
          responseData['device'] = {
            'id': deviceResult.device!.id,
            'name': deviceResult.device!.name,
            'is_new': deviceResult.isNewDevice,
            'dns_name': deviceResult.device!.dnsName,
            'dns_fqdn': deviceResult.device!.dnsFqdn,
            'key_expires_at': deviceResult.device!.keyExpiresAt?.toIso8601String(),
            'approval_status': deviceResult.device!.approvalStatus,
            'config': deviceResult.wireguardConfig,
          };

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
}
