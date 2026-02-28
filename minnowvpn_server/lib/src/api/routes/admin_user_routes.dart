import 'dart:convert';

import 'package:bcrypt/bcrypt.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../repositories/client_repository.dart';
import '../../repositories/log_repository.dart';
import '../../repositories/user_repository.dart';
import '../../repositories/user_session_repository.dart';
import '../../services/email_queue_service.dart';
import '../../services/redis_service.dart';
import '../../services/user_auth_service.dart';

/// Admin routes for managing VPN users
class AdminUserRoutes {
  final UserRepository userRepo;
  final UserSessionRepository sessionRepo;
  final ClientRepository clientRepo;
  final LogRepository logRepo;
  final UserAuthService userAuthService;
  final RedisService? redis;
  final EmailQueueService? emailQueueService;
  final String? serverDomain;
  final _log = Logger('AdminUserRoutes');

  // Email validation regex (RFC 5322 simplified)
  static final _emailRegex = RegExp(
    r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$',
  );

  AdminUserRoutes({
    required this.userRepo,
    required this.sessionRepo,
    required this.clientRepo,
    required this.logRepo,
    required this.userAuthService,
    this.redis,
    this.emailQueueService,
    this.serverDomain,
  });

  Router get router {
    final router = Router();

    // List users (paginated, searchable, filterable)
    router.get('/', _listUsers);

    // Get single user
    router.get('/<id>', _getUser);

    // Create user
    router.post('/', _createUser);

    // Update user
    router.put('/<id>', _updateUser);

    // Enable user
    router.post('/<id>/enable', _enableUser);

    // Disable user (blacklists all sessions)
    router.post('/<id>/disable', _disableUser);

    // Unlock user account
    router.post('/<id>/unlock', _unlockUser);

    // Delete user
    router.delete('/<id>', _deleteUser);

    // List user's devices
    router.get('/<id>/devices', _getUserDevices);

    // List user's sessions
    router.get('/<id>/sessions', _getUserSessions);

    // Force logout all sessions
    router.post('/<id>/logout-all', _logoutAll);

    return router;
  }

  /// List users with pagination, search, and filtering
  Future<Response> _listUsers(Request request) async {
    try {
      final queryParams = request.url.queryParameters;
      final page = int.tryParse(queryParams['page'] ?? '1') ?? 1;
      final limit = int.tryParse(queryParams['limit'] ?? '50') ?? 50;
      final status = queryParams['status'];
      final search = queryParams['search'];
      final locked = queryParams['locked'] == 'true' ? true : null;

      final result = await userRepo.list(
        page: page,
        limit: limit > 100 ? 100 : limit, // Cap at 100
        status: status,
        search: search,
        locked: locked,
      );

      return Response.ok(
        jsonEncode(result),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to list users', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to list users'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Get single user with device count
  Future<Response> _getUser(Request request, String id) async {
    try {
      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      // Get device count
      final deviceCount = await userRepo.getDeviceCount(id);

      return Response.ok(
        jsonEncode({
          ...user.toAdminJson(),
          'device_count': deviceCount,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to get user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to get user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Create a new user
  Future<Response> _createUser(Request request) async {
    try {
      final body = jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final actorId = request.context['adminId'] as String;

      // Validate email
      final email = (body['email'] as String?)?.trim().toLowerCase();
      if (email == null || email.isEmpty) {
        return Response(400,
            body: jsonEncode({'error': 'Email is required'}),
            headers: {'content-type': 'application/json'});
      }
      if (email.length > 254 || !_emailRegex.hasMatch(email)) {
        return Response(400,
            body: jsonEncode({'error': 'Invalid email format'}),
            headers: {'content-type': 'application/json'});
      }

      // Check duplicate
      if (await userRepo.getByEmail(email) != null) {
        return Response(409,
            body: jsonEncode({'error': 'Email already in use'}),
            headers: {'content-type': 'application/json'});
      }

      // Validate name
      final name = body['name'] as String?;
      if (name != null && name.length > 255) {
        return Response(400,
            body: jsonEncode({'error': 'Name too long (max 255 characters)'}),
            headers: {'content-type': 'application/json'});
      }

      // Validate device limit
      final deviceLimit = body['device_limit'] as int? ?? 5;
      if (deviceLimit < 1 || deviceLimit > 100) {
        return Response(400,
            body: jsonEncode({'error': 'Device limit must be between 1 and 100'}),
            headers: {'content-type': 'application/json'});
      }

      // Validate password if provided (NIST SP 800-63B: 8-128 chars)
      final password = body['password'] as String?;
      final sendInvite = body['send_invite'] == true;

      // Must have either password or send_invite
      if (password == null && !sendInvite) {
        return Response(400,
            body: jsonEncode({'error': 'Either password or send_invite is required'}),
            headers: {'content-type': 'application/json'});
      }

      String? passwordHash;
      if (password != null) {
        if (password.length < 8) {
          return Response(400,
              body: jsonEncode({'error': 'Password must be at least 8 characters'}),
              headers: {'content-type': 'application/json'});
        }
        if (password.length > 128) {
          return Response(400,
              body: jsonEncode({'error': 'Password must be at most 128 characters'}),
              headers: {'content-type': 'application/json'});
        }
        passwordHash = BCrypt.hashpw(password, BCrypt.gensalt());
      }

      // Parse expires_at if provided
      DateTime? expiresAt;
      if (body['expires_at'] != null) {
        try {
          expiresAt = DateTime.parse(body['expires_at'] as String);
          if (expiresAt.isBefore(DateTime.now())) {
            return Response(400,
                body: jsonEncode({'error': 'Expiration date must be in the future'}),
                headers: {'content-type': 'application/json'});
          }
        } catch (e) {
          return Response(400,
              body: jsonEncode({'error': 'Invalid expires_at format'}),
              headers: {'content-type': 'application/json'});
        }
      }

      // Create user - active if password set, pending if waiting for invite
      final user = await userRepo.create(
        email: email,
        passwordHash: passwordHash,
        name: name,
        status: password != null ? 'active' : 'pending',
        deviceLimit: deviceLimit,
        expiresAt: expiresAt,
      );

      // Send invite email if requested
      bool inviteSent = false;
      if (sendInvite) {
        // TODO: Implement invite email with password reset token
        // For now, just flag that it was requested
        inviteSent = false; // Will be true when implemented
      }

      // Audit log
      await logRepo.auditLog(
        actorType: 'admin',
        actorId: actorId,
        eventType: 'USER_CREATED',
        severity: 'INFO',
        resourceType: 'user',
        resourceId: user.id,
        resourceName: user.email,
        details: {
          'email': user.email,
          'name': name,
          'device_limit': deviceLimit,
          'invite_sent': inviteSent,
        },
        ipAddress: _getIpAddress(request),
      );

      return Response(201,
          body: jsonEncode({
            ...user.toAdminJson(),
            'device_count': 0,
            'invite_sent': inviteSent,
          }),
          headers: {'content-type': 'application/json'});
    } catch (e, stack) {
      _log.severe('Failed to create user', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to create user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Update user profile
  Future<Response> _updateUser(Request request, String id) async {
    try {
      final body = jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final actorId = request.context['adminId'] as String;

      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      // Track what changed
      final changes = <String, dynamic>{};

      // Update name if provided
      if (body.containsKey('name')) {
        final name = body['name'] as String?;
        if (name != null && name.length > 255) {
          return Response(400,
              body: jsonEncode({'error': 'Name too long (max 255 characters)'}),
              headers: {'content-type': 'application/json'});
        }
        await userRepo.updateProfile(id, name: name);
        changes['name'] = name;
      }

      // Update device limit if provided
      if (body.containsKey('device_limit')) {
        final deviceLimit = body['device_limit'] as int;
        if (deviceLimit < 1 || deviceLimit > 100) {
          return Response(400,
              body: jsonEncode({'error': 'Device limit must be between 1 and 100'}),
              headers: {'content-type': 'application/json'});
        }
        await userRepo.updateDeviceLimit(id, deviceLimit);
        changes['device_limit'] = deviceLimit;
      }

      // Fetch updated user
      final updated = await userRepo.getById(id);
      final deviceCount = await userRepo.getDeviceCount(id);

      // Audit log
      if (changes.isNotEmpty) {
        await logRepo.auditLog(
          actorType: 'admin',
          actorId: actorId,
          eventType: 'USER_UPDATED',
          severity: 'INFO',
          resourceType: 'user',
          resourceId: id,
          resourceName: user.email,
          details: changes,
          ipAddress: _getIpAddress(request),
        );
      }

      return Response.ok(
        jsonEncode({
          ...updated!.toAdminJson(),
          'device_count': deviceCount,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to update user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to update user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Enable user (set status to active)
  Future<Response> _enableUser(Request request, String id) async {
    try {
      final actorId = request.context['adminId'] as String;

      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      if (user.status == 'active') {
        return Response(400,
            body: jsonEncode({'error': 'User is already active'}),
            headers: {'content-type': 'application/json'});
      }

      final updated = await userRepo.setStatus(id, 'active');
      final deviceCount = await userRepo.getDeviceCount(id);

      // Audit log
      await logRepo.auditLog(
        actorType: 'admin',
        actorId: actorId,
        eventType: 'USER_ENABLED',
        severity: 'INFO',
        resourceType: 'user',
        resourceId: id,
        resourceName: user.email,
        details: {'previous_status': user.status},
        ipAddress: _getIpAddress(request),
      );

      return Response.ok(
        jsonEncode({
          ...updated!.toAdminJson(),
          'device_count': deviceCount,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to enable user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to enable user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Disable user (set status to disabled AND blacklist all sessions)
  Future<Response> _disableUser(Request request, String id) async {
    try {
      final actorId = request.context['adminId'] as String;

      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      if (user.status == 'disabled') {
        return Response(400,
            body: jsonEncode({'error': 'User is already disabled'}),
            headers: {'content-type': 'application/json'});
      }

      // 1. Set status to disabled
      final updated = await userRepo.setStatus(id, 'disabled');

      // 2. Blacklist all sessions (critical for security)
      final sessionsRevoked = await userAuthService.logoutAll(
        id,
        ipAddress: _getIpAddress(request),
      );

      final deviceCount = await userRepo.getDeviceCount(id);

      // Audit log
      await logRepo.auditLog(
        actorType: 'admin',
        actorId: actorId,
        eventType: 'USER_DISABLED',
        severity: 'ALERT',
        resourceType: 'user',
        resourceId: id,
        resourceName: user.email,
        details: {
          'previous_status': user.status,
          'sessions_revoked': sessionsRevoked,
        },
        ipAddress: _getIpAddress(request),
      );

      return Response.ok(
        jsonEncode({
          ...updated!.toAdminJson(),
          'device_count': deviceCount,
          'sessions_revoked': sessionsRevoked,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to disable user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to disable user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Unlock user account
  Future<Response> _unlockUser(Request request, String id) async {
    try {
      final actorId = request.context['adminId'] as String;

      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      if (!user.isLocked) {
        return Response(400,
            body: jsonEncode({'error': 'User is not locked'}),
            headers: {'content-type': 'application/json'});
      }

      final updated = await userAuthService.unlockAccount(
        id,
        adminId: actorId,
        ipAddress: _getIpAddress(request),
      );

      final deviceCount = await userRepo.getDeviceCount(id);

      return Response.ok(
        jsonEncode({
          ...updated!.toAdminJson(),
          'device_count': deviceCount,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to unlock user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to unlock user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Delete user
  Future<Response> _deleteUser(Request request, String id) async {
    try {
      final actorId = request.context['adminId'] as String;

      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      // Blacklist all tokens before delete (sessions deleted by CASCADE)
      await userAuthService.logoutAll(id, ipAddress: _getIpAddress(request));

      // Delete user (devices become anonymous via SET NULL cascade)
      await userRepo.delete(id);

      // Audit log
      await logRepo.auditLog(
        actorType: 'admin',
        actorId: actorId,
        eventType: 'USER_DELETED',
        severity: 'ALERT',
        resourceType: 'user',
        resourceId: id,
        resourceName: user.email,
        details: {
          'email': user.email,
          'status': user.status,
        },
        ipAddress: _getIpAddress(request),
      );

      return Response(204);
    } catch (e, stack) {
      _log.severe('Failed to delete user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to delete user'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// List user's VPN devices
  Future<Response> _getUserDevices(Request request, String id) async {
    try {
      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      final devices = await clientRepo.getUserDevices(id);

      return Response.ok(
        jsonEncode({
          'clients': devices.map((d) => d.toJson()).toList(),
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to get devices for user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to get user devices'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// List user's active sessions
  Future<Response> _getUserSessions(Request request, String id) async {
    try {
      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      final sessions = await sessionRepo.getUserSessions(id);

      return Response.ok(
        jsonEncode({
          'sessions': sessions.map((s) => s.toJson()).toList(),
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to get sessions for user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to get user sessions'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Force logout all sessions for a user
  Future<Response> _logoutAll(Request request, String id) async {
    try {
      final actorId = request.context['adminId'] as String;

      final user = await userRepo.getById(id);
      if (user == null) {
        return Response(404,
            body: jsonEncode({'error': 'User not found'}),
            headers: {'content-type': 'application/json'});
      }

      // Logout all sessions (blacklist tokens + delete from DB)
      final sessionsRevoked = await userAuthService.logoutAll(
        id,
        ipAddress: _getIpAddress(request),
      );

      // Audit log
      await logRepo.auditLog(
        actorType: 'admin',
        actorId: actorId,
        eventType: 'USER_LOGOUT_ALL',
        severity: 'WARNING',
        resourceType: 'user',
        resourceId: id,
        resourceName: user.email,
        details: {'sessions_revoked': sessionsRevoked},
        ipAddress: _getIpAddress(request),
      );

      return Response.ok(
        jsonEncode({
          'message': 'All sessions revoked',
          'sessions_revoked': sessionsRevoked,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to logout all for user $id', e, stack);
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to logout all sessions'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// Extract IP address from request headers
  String? _getIpAddress(Request request) {
    return request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'];
  }
}
