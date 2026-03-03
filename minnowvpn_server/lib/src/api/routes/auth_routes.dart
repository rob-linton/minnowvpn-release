import 'dart:convert';

import 'package:bcrypt/bcrypt.dart';
import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:uuid/uuid.dart';

import '../../repositories/admin_repository.dart';
import '../../repositories/log_repository.dart';
import '../../repositories/server_config_repository.dart';
import '../../services/key_service.dart';
import '../../services/redis_service.dart';
import '../../utils/validators.dart';

/// Authentication routes
class AuthRoutes {
  final AdminRepository adminRepo;
  final LogRepository logRepo;
  final ServerConfigRepository serverConfigRepo;
  final KeyService keyService;
  final String jwtSecret;
  final String serverDomain;
  final RedisService? redis;

  final _log = Logger('AuthRoutes');
  final _uuid = const Uuid();

  AuthRoutes(
    this.adminRepo,
    this.jwtSecret,
    this.logRepo, {
    required this.serverConfigRepo,
    required this.keyService,
    required this.serverDomain,
    this.redis,
  });

  Router get router {
    final router = Router();

    // Setup routes (unauthenticated)
    router.get('/setup/status', _checkSetupStatus);
    router.post('/setup', _setupAdmin);

    // Auth routes
    router.post('/login', _login);
    router.post('/logout', _logout);
    router.post('/refresh', _refresh);

    return router;
  }

  Future<Response> _checkSetupStatus(Request request) async {
    try {
      final hasAdmins = await adminRepo.hasAnyAdmin();
      return Response.ok(
        jsonEncode({'needs_setup': !hasAdmins}),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to check setup status: $e'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  Future<Response> _setupAdmin(Request request) async {
    try {
      // Check if setup is still needed
      final hasAdmins = await adminRepo.hasAnyAdmin();
      if (hasAdmins) {
        return Response(403,
            body: jsonEncode({'error': 'Setup already completed'}),
            headers: {'content-type': 'application/json'});
      }

      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final email = data['email'] as String?;
      final password = data['password'] as String?;

      if (email == null || !isValidEmail(email)) {
        return Response(400,
            body: jsonEncode({'error': 'Valid email is required'}),
            headers: {'content-type': 'application/json'});
      }

      final passwordError = password != null ? validatePassword(password) : 'Password is required';
      if (passwordError != null) {
        return Response(400,
            body: jsonEncode({'error': passwordError}),
            headers: {'content-type': 'application/json'});
      }

      // Hash password (password is validated non-null above)
      final passwordHash = BCrypt.hashpw(password!, BCrypt.gensalt());

      // Create admin
      final admin = await adminRepo.create(
        email: email,
        passwordHash: passwordHash,
        role: 'super_admin',
      );

      // Initialize VPN server config with defaults if not already set
      final existingConfig = await serverConfigRepo.get();
      if (existingConfig == null) {
        // Generate server keys
        final (privateKey, publicKey) = await keyService.generateKeyPair();
        final privateKeyEnc = await keyService.encryptPrivateKey(privateKey);

        // Create default VPN config
        await serverConfigRepo.upsert(
          privateKeyEnc: privateKeyEnc,
          publicKey: publicKey,
          endpoint: '$serverDomain:51820',
          listenPort: 51820,
          ipSubnet: '10.0.0.0/24',
          dnsServers: ['1.1.1.1', '8.8.8.8'],
          mtu: 1420,
        );
      }

      // Log the setup
      await logRepo.auditLog(
        actorType: 'system',
        eventType: 'INITIAL_SETUP',
        severity: 'INFO',
        resourceType: 'admin',
        resourceId: admin.id,
        resourceName: email,
        details: {
          'message': 'Initial admin account created',
          'vpn_config_initialized': existingConfig == null,
        },
        ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
      );

      return Response.ok(
        jsonEncode({
          'message': 'Admin account created successfully',
          'admin': {
            'id': admin.id,
            'email': admin.email,
            'role': admin.role,
          },
          'vpn_config_initialized': existingConfig == null,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Setup failed: $e'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  Future<Response> _login(Request request) async {
    try {
      // Rate limiting: 5 attempts per minute per IP
      final ip = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'] ??
          '127.0.0.1';

      if (redis != null && redis!.isConnected) {
        final rateLimitKey = 'ratelimit:login:${ip.replaceAll(RegExp(r'[^a-zA-Z0-9.:]'), '_')}';
        final rateLimit = await redis!.checkRateLimit(
          key: rateLimitKey,
          maxRequests: 5,
          windowSeconds: 60,
        );

        if (!rateLimit.allowed) {
          await logRepo.auditLog(
            actorType: 'system',
            eventType: 'LOGIN_RATE_LIMITED',
            severity: 'WARNING',
            details: {'ip': ip, 'retry_after': rateLimit.resetSeconds},
            ipAddress: ip,
          );
          return Response(429,
              body: jsonEncode({
                'error': 'Too many login attempts. Please try again later.',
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

      if (email == null || password == null) {
        return Response(400,
            body: jsonEncode({'error': 'Email and password required'}),
            headers: {'content-type': 'application/json'});
      }

      // Find admin by email
      final admin = await adminRepo.getByEmail(email);
      if (admin == null) {
        await logRepo.auditLog(
          actorType: 'system',
          eventType: 'LOGIN_FAILED',
          severity: 'WARNING',
          details: {'email': email, 'reason': 'User not found'},
          ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
        );
        return Response(401,
            body: jsonEncode({'error': 'Invalid credentials'}),
            headers: {'content-type': 'application/json'});
      }

      // Verify password
      if (!BCrypt.checkpw(password, admin.passwordHash ?? '')) {
        await logRepo.auditLog(
          actorType: 'system',
          eventType: 'LOGIN_FAILED',
          severity: 'WARNING',
          details: {'email': email, 'reason': 'Invalid password'},
          ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
        );
        return Response(401,
            body: jsonEncode({'error': 'Invalid credentials'}),
            headers: {'content-type': 'application/json'});
      }

      if (!admin.isActive) {
        return Response(403,
            body: jsonEncode({'error': 'Account disabled'}),
            headers: {'content-type': 'application/json'});
      }

      // Generate tokens
      final accessToken = _generateAccessToken(admin.id, admin.email, admin.role);
      final refreshToken = _generateRefreshToken(admin.id);

      // Update last login
      await adminRepo.updateLastLogin(admin.id);

      // Log successful login
      await logRepo.auditLog(
        actorType: 'admin',
        actorId: admin.id,
        actorName: admin.email,
        eventType: 'LOGIN_SUCCESS',
        severity: 'INFO',
        ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
        userAgent: request.headers['user-agent'],
      );

      return Response.ok(
        jsonEncode({
          'access_token': accessToken,
          'refresh_token': refreshToken,
          'token_type': 'Bearer',
          'expires_in': 900, // 15 minutes
          'user': {
            'id': admin.id,
            'email': admin.email,
            'role': admin.role,
          },
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Login failed: $e'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  Future<Response> _logout(Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final refreshToken = data['refresh_token'] as String?;
      final accessToken = data['access_token'] as String?;

      // Blacklist tokens if Redis is available
      if (redis != null) {
        try {
          // Blacklist refresh token
          if (refreshToken != null) {
            await _blacklistToken(refreshToken);
          }

          // Blacklist access token
          if (accessToken != null) {
            await _blacklistToken(accessToken);
          }
        } catch (e) {
          // Log error but don't fail logout - fail open for availability
          _log.warning('Failed to blacklist tokens in Redis: $e');
        }
      }

      return Response.ok(
        jsonEncode({'message': 'Logged out successfully'}),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      // Even on error, return success - logout should not fail
      return Response.ok(
        jsonEncode({'message': 'Logged out successfully'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Add a token to the Redis blacklist
  Future<void> _blacklistToken(String token) async {
    if (redis == null || !redis!.isConnected) return;

    try {
      // Decode token to get JTI and expiry
      final jwt = JWT.decode(token);
      final payload = jwt.payload as Map<String, dynamic>;
      final jti = payload['jti'] as String?;
      final exp = payload['exp'] as int?;

      if (jti == null) {
        // Legacy token without JTI - use hash of token as key
        final tokenHash = token.hashCode.toRadixString(16);
        // Default TTL of 7 days (max refresh token lifetime)
        await redis!.sendCommand(['SET', 'token:blacklist:$tokenHash', '1', 'EX', '604800']);
        return;
      }

      // Calculate remaining TTL in seconds
      final expiryTime = exp != null
          ? DateTime.fromMillisecondsSinceEpoch(exp * 1000)
          : DateTime.now().add(const Duration(days: 7));
      final ttlSeconds = expiryTime.difference(DateTime.now()).inSeconds;

      if (ttlSeconds <= 0) {
        // Token already expired, no need to blacklist
        return;
      }

      await redis!.sendCommand(['SET', 'token:blacklist:$jti', '1', 'EX', ttlSeconds.toString()]);
    } catch (e) {
      _log.warning('Failed to blacklist token: $e');
    }
  }

  /// Check if a token is blacklisted
  Future<bool> _isTokenBlacklisted(String token) async {
    if (redis == null || !redis!.isConnected) return false;

    try {
      final jwt = JWT.decode(token);
      final payload = jwt.payload as Map<String, dynamic>;
      final jti = payload['jti'] as String?;

      if (jti == null) {
        // Legacy token - check by hash
        final tokenHash = token.hashCode.toRadixString(16);
        final result = await redis!.sendCommand(['GET', 'token:blacklist:$tokenHash']);
        return result != null;
      }

      final result = await redis!.sendCommand(['GET', 'token:blacklist:$jti']);
      return result != null;
    } catch (e) {
      // Log error but fail open for availability
      _log.warning('Failed to check token blacklist: $e');
      return false;
    }
  }

  Future<Response> _refresh(Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final refreshToken = data['refresh_token'] as String?;

      if (refreshToken == null) {
        return Response(400,
            body: jsonEncode({'error': 'Refresh token required'}),
            headers: {'content-type': 'application/json'});
      }

      try {
        final jwt = JWT.verify(refreshToken, SecretKey(jwtSecret));
        final payload = jwt.payload as Map<String, dynamic>;

        if (payload['type'] != 'refresh') {
          return Response(401,
              body: jsonEncode({'error': 'Invalid token type'}),
              headers: {'content-type': 'application/json'});
        }

        // Check if token is blacklisted (logout was called)
        if (await _isTokenBlacklisted(refreshToken)) {
          return Response(401,
              body: jsonEncode({'error': 'Token has been revoked'}),
              headers: {'content-type': 'application/json'});
        }

        final adminId = payload['sub'] as String;

        // Get admin details
        final admin = await adminRepo.getById(adminId);
        if (admin == null || !admin.isActive) {
          return Response(401,
              body: jsonEncode({'error': 'User not found or disabled'}),
              headers: {'content-type': 'application/json'});
        }

        // Blacklist the old refresh token (token rotation)
        await _blacklistToken(refreshToken);

        // Generate new tokens
        final newAccessToken = _generateAccessToken(admin.id, admin.email, admin.role);
        final newRefreshToken = _generateRefreshToken(admin.id);

        return Response.ok(
          jsonEncode({
            'access_token': newAccessToken,
            'refresh_token': newRefreshToken,
            'token_type': 'Bearer',
            'expires_in': 900,
          }),
          headers: {'content-type': 'application/json'},
        );
      } on JWTExpiredException {
        return Response(401,
            body: jsonEncode({'error': 'Refresh token expired'}),
            headers: {'content-type': 'application/json'});
      } on JWTException catch (e) {
        return Response(401,
            body: jsonEncode({'error': 'Invalid refresh token: ${e.message}'}),
            headers: {'content-type': 'application/json'});
      }
    } catch (e) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Token refresh failed: $e'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  String _generateAccessToken(String adminId, String email, String role) {
    final jwt = JWT({
      'sub': adminId,
      'email': email,
      'role': role,
      'type': 'access',
      'jti': _uuid.v4(), // JWT ID for blacklisting
    });

    return jwt.sign(
      SecretKey(jwtSecret),
      expiresIn: const Duration(minutes: 15),
    );
  }

  String _generateRefreshToken(String adminId) {
    final jwt = JWT({
      'sub': adminId,
      'type': 'refresh',
      'jti': _uuid.v4(), // JWT ID for blacklisting
    });

    return jwt.sign(
      SecretKey(jwtSecret),
      expiresIn: const Duration(days: 7),
    );
  }
}
