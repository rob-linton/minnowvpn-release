import 'package:bcrypt/bcrypt.dart';
import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../models/user.dart';
import '../repositories/log_repository.dart';
import '../repositories/user_repository.dart';
import '../repositories/user_session_repository.dart';
import 'redis_service.dart';

/// Result of a login attempt
class LoginResult {
  final bool success;
  final User? user;
  final String? accessToken;
  final String? refreshToken;
  final String? sessionId;
  final String? errorCode;
  final String? errorMessage;
  final int? retryAfterSeconds;

  LoginResult.success({
    required this.user,
    required this.accessToken,
    required this.refreshToken,
    required this.sessionId,
  })  : success = true,
        errorCode = null,
        errorMessage = null,
        retryAfterSeconds = null;

  LoginResult.failure({
    required this.errorCode,
    required this.errorMessage,
    this.retryAfterSeconds,
  })  : success = false,
        user = null,
        accessToken = null,
        refreshToken = null,
        sessionId = null;
}

/// Result of a token refresh
class RefreshResult {
  final bool success;
  final String? accessToken;
  final String? refreshToken;
  final String? errorCode;
  final String? errorMessage;

  RefreshResult.success({
    required this.accessToken,
    required this.refreshToken,
  })  : success = true,
        errorCode = null,
        errorMessage = null;

  RefreshResult.failure({
    required this.errorCode,
    required this.errorMessage,
  })  : success = false,
        accessToken = null,
        refreshToken = null;
}

/// Service for user authentication
class UserAuthService {
  final UserRepository userRepo;
  final UserSessionRepository sessionRepo;
  final LogRepository logRepo;
  final RedisService? redis;
  final String jwtSecret;

  final _log = Logger('UserAuthService');
  final _uuid = const Uuid();

  /// Maximum failed login attempts before lockout
  static const maxFailedAttempts = 10;

  /// Lockout duration in minutes
  static const lockoutDurationMinutes = 30;

  /// Access token expiry in minutes
  static const accessTokenExpiryMinutes = 15;

  /// Refresh token expiry in days
  static const refreshTokenExpiryDays = 7;

  UserAuthService({
    required this.userRepo,
    required this.sessionRepo,
    required this.logRepo,
    required this.jwtSecret,
    this.redis,
  });

  /// Attempt to log in a user with email and password
  Future<LoginResult> login({
    required String email,
    required String password,
    String? ipAddress,
    String? userAgent,
    String? deviceId,
  }) async {
    // Find user by email
    final user = await userRepo.getByEmail(email);

    if (user == null) {
      await _logLoginFailure(email, 'User not found', ipAddress);
      return LoginResult.failure(
        errorCode: 'INVALID_CREDENTIALS',
        errorMessage: 'Invalid email or password',
      );
    }

    // Check if account is locked
    if (user.isLocked) {
      final remainingSeconds = user.lockedUntil!.difference(DateTime.now()).inSeconds;
      final remainingMinutes = (remainingSeconds / 60).ceil();

      await _logLoginFailure(email, 'Account locked', ipAddress, userId: user.id);
      return LoginResult.failure(
        errorCode: 'ACCOUNT_LOCKED',
        errorMessage: 'Account locked. Try again in $remainingMinutes minutes.',
        retryAfterSeconds: remainingSeconds,
      );
    }

    // Check user status
    if (user.status == 'disabled') {
      await _logLoginFailure(email, 'Account disabled', ipAddress, userId: user.id);
      return LoginResult.failure(
        errorCode: 'USER_DISABLED',
        errorMessage: 'Account has been disabled',
      );
    }

    if (user.status == 'pending') {
      await _logLoginFailure(email, 'Account pending', ipAddress, userId: user.id);
      return LoginResult.failure(
        errorCode: 'USER_PENDING',
        errorMessage: 'Account pending activation',
      );
    }

    // Check if account is expired
    if (user.isExpired) {
      await _logLoginFailure(email, 'Account expired', ipAddress, userId: user.id);
      return LoginResult.failure(
        errorCode: 'USER_EXPIRED',
        errorMessage: 'Account has expired',
      );
    }

    // Verify password
    if (user.passwordHash == null) {
      await _logLoginFailure(email, 'No password set (SSO only)', ipAddress, userId: user.id);
      return LoginResult.failure(
        errorCode: 'SSO_ONLY',
        errorMessage: 'This account requires SSO login',
      );
    }

    if (!BCrypt.checkpw(password, user.passwordHash!)) {
      // Increment failed attempts
      final failedAttempts = await userRepo.incrementFailedAttempts(user.id);

      // Check if we should lock the account
      if (failedAttempts >= maxFailedAttempts) {
        final lockUntil = DateTime.now().add(const Duration(minutes: lockoutDurationMinutes));
        await userRepo.lockAccount(user.id, lockUntil);

        await logRepo.auditLog(
          actorType: 'system',
          eventType: 'USER_LOCKED',
          severity: 'WARNING',
          resourceType: 'user',
          resourceId: user.id,
          resourceName: user.email,
          details: {
            'reason': 'Too many failed login attempts',
            'failed_attempts': failedAttempts,
            'locked_until': lockUntil.toIso8601String(),
          },
          ipAddress: ipAddress,
        );
      }

      await _logLoginFailure(email, 'Invalid password', ipAddress,
          userId: user.id, failedAttempts: failedAttempts);

      return LoginResult.failure(
        errorCode: 'INVALID_CREDENTIALS',
        errorMessage: 'Invalid email or password',
      );
    }

    // Login successful - generate tokens and create session
    final sessionJti = _uuid.v4();
    final accessToken = _generateAccessToken(user, deviceId: deviceId);
    final refreshToken = _generateRefreshToken(user.id, sessionJti);

    // Create session record
    final session = await sessionRepo.create(
      userId: user.id,
      tokenJti: sessionJti,
      expiresAt: DateTime.now().add(const Duration(days: refreshTokenExpiryDays)),
      deviceId: deviceId,
      ipAddress: ipAddress,
      userAgent: userAgent,
    );

    // Update last login and reset failed attempts
    await userRepo.updateLastLogin(user.id);

    // Log successful login
    await logRepo.auditLog(
      actorType: 'user',
      actorId: user.id,
      actorName: user.email,
      eventType: 'USER_LOGIN',
      severity: 'INFO',
      ipAddress: ipAddress,
      userAgent: userAgent,
    );

    return LoginResult.success(
      user: user,
      accessToken: accessToken,
      refreshToken: refreshToken,
      sessionId: session.id,
    );
  }

  /// Log out a user by blacklisting their tokens
  Future<void> logout({
    required String accessToken,
    String? refreshToken,
    String? userId,
    String? ipAddress,
  }) async {
    // Blacklist access token
    await _blacklistToken(accessToken);

    // Blacklist refresh token and delete session
    if (refreshToken != null) {
      await _blacklistToken(refreshToken);

      // Try to delete the session from DB
      try {
        final jwt = JWT.decode(refreshToken);
        final payload = jwt.payload as Map<String, dynamic>;
        final jti = payload['jti'] as String?;
        if (jti != null) {
          await sessionRepo.deleteByJti(jti);
        }
      } catch (e) {
        _log.warning('Failed to delete session during logout: $e');
      }
    }

    // Log logout
    if (userId != null) {
      await logRepo.auditLog(
        actorType: 'user',
        actorId: userId,
        eventType: 'USER_LOGOUT',
        severity: 'INFO',
        ipAddress: ipAddress,
      );
    }
  }

  /// Log out all sessions for a user
  Future<int> logoutAll(String userId, {String? ipAddress}) async {
    // Get all session JTIs for blacklisting
    final jtis = await sessionRepo.getUserJtis(userId);

    // Blacklist all tokens in Redis
    for (final jti in jtis) {
      await _blacklistJti(jti, const Duration(days: refreshTokenExpiryDays));
    }

    // Delete all sessions from DB
    final count = await sessionRepo.deleteAllForUser(userId);

    // Log logout all
    await logRepo.auditLog(
      actorType: 'user',
      actorId: userId,
      eventType: 'USER_LOGOUT_ALL',
      severity: 'INFO',
      details: {'sessions_revoked': count},
      ipAddress: ipAddress,
    );

    return count;
  }

  /// Refresh an access token using a refresh token
  Future<RefreshResult> refresh(String refreshToken) async {
    try {
      // Verify refresh token
      final jwt = JWT.verify(refreshToken, SecretKey(jwtSecret));
      final payload = jwt.payload as Map<String, dynamic>;

      if (payload['type'] != 'user_refresh') {
        return RefreshResult.failure(
          errorCode: 'INVALID_TOKEN',
          errorMessage: 'Invalid token type',
        );
      }

      final userId = payload['sub'] as String?;
      final jti = payload['jti'] as String?;

      if (userId == null || jti == null) {
        return RefreshResult.failure(
          errorCode: 'INVALID_TOKEN',
          errorMessage: 'Invalid token payload',
        );
      }

      // Check if token is blacklisted
      if (await _isJtiBlacklisted(jti)) {
        return RefreshResult.failure(
          errorCode: 'TOKEN_REVOKED',
          errorMessage: 'Token has been revoked',
        );
      }

      // Verify session still exists
      final sessionValid = await sessionRepo.isSessionValid(jti);
      if (!sessionValid) {
        return RefreshResult.failure(
          errorCode: 'SESSION_EXPIRED',
          errorMessage: 'Session has expired',
        );
      }

      // Get user and verify still active
      final user = await userRepo.getById(userId);
      if (user == null) {
        return RefreshResult.failure(
          errorCode: 'USER_NOT_FOUND',
          errorMessage: 'User not found',
        );
      }

      if (!user.canAuthenticate) {
        return RefreshResult.failure(
          errorCode: 'USER_INACTIVE',
          errorMessage: user.isLocked
              ? 'Account is locked'
              : user.isExpired
                  ? 'Account has expired'
                  : 'Account is not active',
        );
      }

      // Blacklist old refresh token (token rotation)
      await _blacklistJti(jti, const Duration(days: refreshTokenExpiryDays));

      // Generate new tokens with new JTI
      final newSessionJti = _uuid.v4();
      final session = await sessionRepo.getByJti(jti);
      final newAccessToken = _generateAccessToken(user, deviceId: session?.deviceId);
      final newRefreshToken = _generateRefreshToken(userId, newSessionJti);

      // Update session with new JTI (or create new session)
      // For simplicity, delete old and create new
      await sessionRepo.deleteByJti(jti);
      await sessionRepo.create(
        userId: userId,
        tokenJti: newSessionJti,
        expiresAt: DateTime.now().add(const Duration(days: refreshTokenExpiryDays)),
        deviceId: session?.deviceId,
        ipAddress: session?.ipAddress,
        userAgent: session?.userAgent,
      );

      return RefreshResult.success(
        accessToken: newAccessToken,
        refreshToken: newRefreshToken,
      );
    } on JWTExpiredException {
      return RefreshResult.failure(
        errorCode: 'TOKEN_EXPIRED',
        errorMessage: 'Refresh token has expired',
      );
    } on JWTException {
      return RefreshResult.failure(
        errorCode: 'INVALID_TOKEN',
        errorMessage: 'Invalid refresh token',
      );
    } catch (e) {
      _log.severe('Token refresh failed: $e');
      return RefreshResult.failure(
        errorCode: 'REFRESH_FAILED',
        errorMessage: 'Token refresh failed',
      );
    }
  }

  /// Verify an access token and return the user ID if valid
  Future<({String userId, String? deviceId})?> verifyAccessToken(String token) async {
    try {
      final jwt = JWT.verify(token, SecretKey(jwtSecret));
      final payload = jwt.payload as Map<String, dynamic>;

      if (payload['type'] != 'user') {
        return null;
      }

      final userId = payload['sub'] as String?;
      final jti = payload['jti'] as String?;

      if (userId == null) return null;

      // Check if token is blacklisted (fail-open if Redis unavailable)
      if (jti != null && await _isJtiBlacklisted(jti)) {
        return null;
      }

      final deviceId = payload['device_id'] as String?;
      return (userId: userId, deviceId: deviceId);
    } on JWTException {
      return null;
    }
  }

  /// Log in a user via SSO (skips password verification)
  ///
  /// Used after SSO authentication completes to generate session/tokens.
  Future<LoginResult> loginFromSSO({
    required User user,
    String? deviceId,
    String? ipAddress,
    String? userAgent,
  }) async {
    // Check if account is locked
    if (user.isLocked) {
      final remainingSeconds = user.lockedUntil!.difference(DateTime.now()).inSeconds;
      final remainingMinutes = (remainingSeconds / 60).ceil();

      return LoginResult.failure(
        errorCode: 'ACCOUNT_LOCKED',
        errorMessage: 'Account locked. Try again in $remainingMinutes minutes.',
        retryAfterSeconds: remainingSeconds,
      );
    }

    // Check user status
    if (user.status == 'disabled') {
      return LoginResult.failure(
        errorCode: 'USER_DISABLED',
        errorMessage: 'Account has been disabled',
      );
    }

    if (user.status == 'pending') {
      return LoginResult.failure(
        errorCode: 'USER_PENDING',
        errorMessage: 'Account pending activation',
      );
    }

    // Check if account is expired
    if (user.isExpired) {
      return LoginResult.failure(
        errorCode: 'USER_EXPIRED',
        errorMessage: 'Account has expired',
      );
    }

    // Generate tokens and create session
    final sessionJti = _uuid.v4();
    final accessToken = _generateAccessToken(user, deviceId: deviceId);
    final refreshToken = _generateRefreshToken(user.id, sessionJti);

    // Create session record
    final session = await sessionRepo.create(
      userId: user.id,
      tokenJti: sessionJti,
      expiresAt: DateTime.now().add(const Duration(days: refreshTokenExpiryDays)),
      deviceId: deviceId,
      ipAddress: ipAddress,
      userAgent: userAgent,
    );

    // Update last login and reset failed attempts
    await userRepo.updateLastLogin(user.id);

    // Log successful SSO login
    await logRepo.auditLog(
      actorType: 'user',
      actorId: user.id,
      actorName: user.email,
      eventType: 'USER_SSO_LOGIN',
      severity: 'INFO',
      ipAddress: ipAddress,
      userAgent: userAgent,
    );

    return LoginResult.success(
      user: user,
      accessToken: accessToken,
      refreshToken: refreshToken,
      sessionId: session.id,
    );
  }

  /// Manually unlock a user account (admin action)
  Future<User?> unlockAccount(String userId, {String? adminId, String? ipAddress}) async {
    final user = await userRepo.unlockAccount(userId);

    if (user != null) {
      await logRepo.auditLog(
        actorType: adminId != null ? 'admin' : 'system',
        actorId: adminId,
        eventType: 'USER_UNLOCKED',
        severity: 'INFO',
        resourceType: 'user',
        resourceId: userId,
        resourceName: user.email,
        ipAddress: ipAddress,
      );
    }

    return user;
  }

  /// Hash a password using bcrypt
  String hashPassword(String password) {
    return BCrypt.hashpw(password, BCrypt.gensalt());
  }

  /// Generate an access token for a user
  String _generateAccessToken(User user, {String? deviceId}) {
    final jwt = JWT({
      'sub': user.id,
      'email': user.email,
      'type': 'user',
      'device_id': deviceId,
      'jti': _uuid.v4(),
    });

    return jwt.sign(
      SecretKey(jwtSecret),
      expiresIn: const Duration(minutes: accessTokenExpiryMinutes),
    );
  }

  /// Generate a refresh token for a user
  String _generateRefreshToken(String userId, String sessionJti) {
    final jwt = JWT({
      'sub': userId,
      'type': 'user_refresh',
      'jti': sessionJti,
    });

    return jwt.sign(
      SecretKey(jwtSecret),
      expiresIn: const Duration(days: refreshTokenExpiryDays),
    );
  }

  /// Blacklist a token in Redis
  Future<void> _blacklistToken(String token) async {
    if (redis == null || !redis!.isConnected) return;

    try {
      final jwt = JWT.decode(token);
      final payload = jwt.payload as Map<String, dynamic>;
      final jti = payload['jti'] as String?;
      final exp = payload['exp'] as int?;

      if (jti == null) return;

      // Calculate remaining TTL
      final expiryTime = exp != null
          ? DateTime.fromMillisecondsSinceEpoch(exp * 1000)
          : DateTime.now().add(const Duration(days: refreshTokenExpiryDays));
      final ttlSeconds = expiryTime.difference(DateTime.now()).inSeconds;

      if (ttlSeconds <= 0) return;

      await redis!.sendCommand(['SET', 'token:blacklist:$jti', '1', 'EX', ttlSeconds.toString()]);
    } catch (e) {
      _log.warning('Failed to blacklist token: $e');
    }
  }

  /// Blacklist a JTI directly
  Future<void> _blacklistJti(String jti, Duration ttl) async {
    if (redis == null || !redis!.isConnected) return;

    try {
      await redis!.sendCommand(['SET', 'token:blacklist:$jti', '1', 'EX', ttl.inSeconds.toString()]);
    } catch (e) {
      _log.warning('Failed to blacklist JTI: $e');
    }
  }

  /// Check if a JTI is blacklisted
  Future<bool> _isJtiBlacklisted(String jti) async {
    if (redis == null || !redis!.isConnected) {
      // Fail-open if Redis unavailable
      return false;
    }

    try {
      final result = await redis!.sendCommand(['GET', 'token:blacklist:$jti']);
      return result != null;
    } catch (e) {
      _log.warning('Failed to check JTI blacklist: $e');
      return false; // Fail-open
    }
  }

  /// Log a failed login attempt
  Future<void> _logLoginFailure(
    String email,
    String reason,
    String? ipAddress, {
    String? userId,
    int? failedAttempts,
  }) async {
    await logRepo.auditLog(
      actorType: 'system',
      eventType: 'USER_LOGIN_FAILED',
      severity: 'WARNING',
      resourceType: 'user',
      resourceId: userId,
      resourceName: email,
      details: {
        'email': email,
        'reason': reason,
        if (failedAttempts != null) 'failed_attempts': failedAttempts,
      },
      ipAddress: ipAddress,
    );
  }
}
