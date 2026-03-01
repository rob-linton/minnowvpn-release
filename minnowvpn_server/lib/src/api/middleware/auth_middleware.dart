import 'dart:convert';

import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

import '../../repositories/admin_repository.dart';
import '../../repositories/api_key_repository.dart';
import '../../repositories/user_repository.dart';
import '../../services/redis_service.dart';

/// Middleware for JWT and API key authentication
class AuthMiddleware {
  final String jwtSecret;
  final AdminRepository adminRepo;
  final ApiKeyRepository? apiKeyRepo;
  final UserRepository? userRepo;
  final RedisService? redis;
  final bool acceptLegacyApiPrefix;
  final _log = Logger('AuthMiddleware');

  AuthMiddleware(
    this.jwtSecret,
    this.adminRepo, {
    this.apiKeyRepo,
    this.userRepo,
    this.redis,
    this.acceptLegacyApiPrefix = true,
  });

  /// Check if the authorization header contains an API key
  bool _isApiKeyAuth(String authHeader) {
    if (!authHeader.startsWith('Bearer ')) return false;
    final token = authHeader.substring(7);
    return ApiKeyRepository.hasValidPrefix(token, acceptLegacy: acceptLegacyApiPrefix);
  }

  /// Require admin authentication (supports JWT and API keys)
  Middleware requireAdmin() {
    return (Handler innerHandler) {
      return (Request request) async {
        final authHeader = request.headers['authorization'];

        if (authHeader == null) {
          return Response(401,
              body: jsonEncode({'error': 'Missing authorization header'}),
              headers: {'content-type': 'application/json'});
        }

        // Check for API key (supports both minnowvpn_ and legacy sg_live_ prefixes)
        if (apiKeyRepo != null && _isApiKeyAuth(authHeader)) {
          final apiKey = authHeader.substring(7); // Remove "Bearer "
          return _handleApiKeyAuth(request, apiKey, innerHandler);
        }

        // Handle JWT Bearer token
        if (!authHeader.startsWith('Bearer ')) {
          return Response(401,
              body: jsonEncode({'error': 'Invalid authorization header format'}),
              headers: {'content-type': 'application/json'});
        }

        final token = authHeader.substring(7);

        try {
          final jwt = JWT.verify(token, SecretKey(jwtSecret));
          final payload = jwt.payload as Map<String, dynamic>;

          final adminId = payload['sub'] as String?;
          final role = payload['role'] as String?;

          if (adminId == null) {
            return Response(401,
                body: jsonEncode({'error': 'Invalid token payload'}),
                headers: {'content-type': 'application/json'});
          }

          // Add admin info to request context
          final updatedRequest = request.change(context: {
            'adminId': adminId,
            'adminRole': role ?? 'admin',
            'authType': 'jwt',
          });

          return await innerHandler(updatedRequest);
        } on JWTExpiredException {
          return Response(401,
              body: jsonEncode({'error': 'Token expired'}),
              headers: {'content-type': 'application/json'});
        } on JWTException catch (e) {
          return Response(401,
              body: jsonEncode({'error': 'Invalid token: ${e.message}'}),
              headers: {'content-type': 'application/json'});
        }
      };
    };
  }

  /// Handle API key authentication
  Future<Response> _handleApiKeyAuth(
    Request request,
    String apiKey,
    Handler innerHandler,
  ) async {
    try {
      final key = await apiKeyRepo!.getByKey(apiKey);

      if (key == null) {
        return Response(401,
            body: jsonEncode({'error': 'Invalid API key'}),
            headers: {'content-type': 'application/json'});
      }

      if (!key.isValid) {
        return Response(401,
            body: jsonEncode({'error': key.isExpired ? 'API key expired' : 'API key revoked'}),
            headers: {'content-type': 'application/json'});
      }

      // Update last used timestamp (non-blocking but logged on failure)
      apiKeyRepo!.updateLastUsed(key.id).catchError((e) {
        _log.warning('Failed to update API key last_used timestamp: $e');
      });

      // Add API key info to request context
      final updatedRequest = request.change(context: {
        'adminId': key.createdBy ?? 'api_key_${key.id}',
        'adminRole': key.permissions == 'admin' ? 'admin' : 'api_key',
        'authType': 'api_key',
        'apiKeyId': key.id,
        'apiKeyPermissions': key.permissions,
      });

      return await innerHandler(updatedRequest);
    } catch (e) {
      return Response(500,
          body: jsonEncode({'error': 'API key validation failed: $e'}),
          headers: {'content-type': 'application/json'});
    }
  }

  /// Require device authentication (for enrollment endpoints)
  Middleware requireDevice() {
    return (Handler innerHandler) {
      return (Request request) async {
        final authHeader = request.headers['authorization'];

        if (authHeader == null || !authHeader.startsWith('Bearer ')) {
          return Response(401,
              body: jsonEncode({'error': 'Missing or invalid authorization header'}),
              headers: {'content-type': 'application/json'});
        }

        final token = authHeader.substring(7);

        try {
          final jwt = JWT.verify(token, SecretKey(jwtSecret));
          final payload = jwt.payload as Map<String, dynamic>;

          final clientId = payload['sub'] as String?;
          final tokenType = payload['type'] as String?;

          if (clientId == null || tokenType != 'device') {
            return Response(401,
                body: jsonEncode({'error': 'Invalid device token'}),
                headers: {'content-type': 'application/json'});
          }

          // Add device info to request context
          final updatedRequest = request.change(context: {
            'clientId': clientId,
          });

          return await innerHandler(updatedRequest);
        } on JWTExpiredException {
          return Response(401,
              body: jsonEncode({'error': 'Device token expired'}),
              headers: {'content-type': 'application/json'});
        } on JWTException catch (e) {
          return Response(401,
              body: jsonEncode({'error': 'Invalid device token: ${e.message}'}),
              headers: {'content-type': 'application/json'});
        }
      };
    };
  }

  /// Require user authentication (for user self-service endpoints)
  /// Validates JWT, checks token blacklist (if Redis available),
  /// and optionally verifies user status is active
  Middleware requireUser({bool checkUserStatus = true}) {
    return (Handler innerHandler) {
      return (Request request) async {
        final authHeader = request.headers['authorization'];

        if (authHeader == null || !authHeader.startsWith('Bearer ')) {
          return Response(401,
              body: jsonEncode({
                'error': 'Missing or invalid authorization header',
                'error_code': 'UNAUTHORIZED',
              }),
              headers: {'content-type': 'application/json'});
        }

        final token = authHeader.substring(7);

        try {
          final jwt = JWT.verify(token, SecretKey(jwtSecret));
          final payload = jwt.payload as Map<String, dynamic>;

          // Verify this is a user token
          final tokenType = payload['type'] as String?;
          if (tokenType != 'user') {
            return Response(401,
                body: jsonEncode({
                  'error': 'Invalid token type',
                  'error_code': 'INVALID_TOKEN',
                }),
                headers: {'content-type': 'application/json'});
          }

          final userId = payload['sub'] as String?;
          final userEmail = payload['email'] as String?;
          final deviceId = payload['device_id'] as String?;
          final jti = payload['jti'] as String?;

          if (userId == null) {
            return Response(401,
                body: jsonEncode({
                  'error': 'Invalid token payload',
                  'error_code': 'INVALID_TOKEN',
                }),
                headers: {'content-type': 'application/json'});
          }

          // Check if token is blacklisted (fail-open if Redis unavailable)
          if (jti != null && redis != null && redis!.isConnected) {
            try {
              final blacklisted = await redis!.sendCommand(['GET', 'token:blacklist:$jti']);
              if (blacklisted != null) {
                return Response(401,
                    body: jsonEncode({
                      'error': 'Token has been revoked',
                      'error_code': 'TOKEN_REVOKED',
                    }),
                    headers: {'content-type': 'application/json'});
              }
            } catch (e) {
              // Fail-open: if Redis check fails, continue with request
              _log.warning('Failed to check token blacklist: $e');
            }
          }

          // Optionally check user status in database
          if (checkUserStatus && userRepo != null) {
            final user = await userRepo!.getById(userId);

            if (user == null) {
              return Response(401,
                  body: jsonEncode({
                    'error': 'User not found',
                    'error_code': 'USER_NOT_FOUND',
                  }),
                  headers: {'content-type': 'application/json'});
            }

            if (user.status == 'disabled') {
              return Response(403,
                  body: jsonEncode({
                    'error': 'Account has been disabled',
                    'error_code': 'USER_DISABLED',
                  }),
                  headers: {'content-type': 'application/json'});
            }

            if (user.status == 'pending') {
              return Response(403,
                  body: jsonEncode({
                    'error': 'Account pending activation',
                    'error_code': 'USER_PENDING',
                  }),
                  headers: {'content-type': 'application/json'});
            }

            if (user.isLocked) {
              final remainingSeconds = user.lockedUntil!.difference(DateTime.now()).inSeconds;
              return Response(423,
                  body: jsonEncode({
                    'error': 'Account is locked',
                    'error_code': 'ACCOUNT_LOCKED',
                    'retry_after': remainingSeconds,
                  }),
                  headers: {
                    'content-type': 'application/json',
                    'retry-after': remainingSeconds.toString(),
                  });
            }

            if (user.isExpired) {
              return Response(403,
                  body: jsonEncode({
                    'error': 'Account has expired',
                    'error_code': 'USER_EXPIRED',
                  }),
                  headers: {'content-type': 'application/json'});
            }
          }

          // Add user info to request context
          final updatedRequest = request.change(context: {
            'userId': userId,
            'userEmail': userEmail,
            'deviceId': deviceId,
            'authType': 'user_jwt',
          });

          return await innerHandler(updatedRequest);
        } on JWTExpiredException {
          return Response(401,
              body: jsonEncode({
                'error': 'Token expired',
                'error_code': 'TOKEN_EXPIRED',
              }),
              headers: {'content-type': 'application/json'});
        } on JWTException {
          return Response(401,
              body: jsonEncode({
                'error': 'Invalid token',
                'error_code': 'INVALID_TOKEN',
              }),
              headers: {'content-type': 'application/json'});
        } catch (e, stack) {
          _log.severe('User authentication error', e, stack);
          return Response.internalServerError(
              body: jsonEncode({
                'error': 'Authentication failed',
                'error_code': 'AUTH_ERROR',
              }),
              headers: {'content-type': 'application/json'});
        }
      };
    };
  }
}
