import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../repositories/client_repository.dart';
import '../../repositories/log_repository.dart';
import '../../repositories/user_repository.dart';
import '../../repositories/user_session_repository.dart';
import '../../services/redis_service.dart';

/// User device self-service routes (/api/v1/user/devices/*)
class UserDevicesRoutes {
  final ClientRepository clientRepo;
  final UserRepository userRepo;
  final UserSessionRepository sessionRepo;
  final LogRepository logRepo;
  final RedisService? redis;

  final _log = Logger('UserDevicesRoutes');

  UserDevicesRoutes({
    required this.clientRepo,
    required this.userRepo,
    required this.sessionRepo,
    required this.logRepo,
    this.redis,
  });

  Router get router {
    final router = Router();

    router.get('/', _listDevices);
    router.get('/<id>', _getDevice);
    router.put('/<id>', _updateDevice);
    router.delete('/<id>', _deleteDevice);
    router.post('/<id>/logout', _logoutDevice);
    router.post('/link', _linkDevice);

    return router;
  }

  /// GET / - List user's devices
  Future<Response> _listDevices(Request request) async {
    try {
      final userId = request.context['userId'] as String?;
      final currentDeviceId = request.context['deviceId'] as String?;

      if (userId == null) {
        return Response(401,
            body: jsonEncode({
              'error': 'User ID not found in context',
              'error_code': 'UNAUTHORIZED',
            }),
            headers: {'content-type': 'application/json'});
      }

      final devices = await clientRepo.getUserDevices(userId);
      final user = await userRepo.getById(userId);

      return Response.ok(
        jsonEncode({
          'devices': devices.map((d) => d.toUserDeviceJson(
            isCurrent: d.id == currentDeviceId,
          )).toList(),
          'device_count': devices.length,
          'device_limit': user?.deviceLimit ?? 5,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to list devices', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Failed to list devices',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// GET /<id> - Get device details
  Future<Response> _getDevice(Request request, String id) async {
    try {
      final userId = request.context['userId'] as String?;
      final currentDeviceId = request.context['deviceId'] as String?;

      if (userId == null) {
        return Response(401,
            body: jsonEncode({
              'error': 'User ID not found in context',
              'error_code': 'UNAUTHORIZED',
            }),
            headers: {'content-type': 'application/json'});
      }

      final device = await clientRepo.getById(id);

      if (device == null) {
        return Response(404,
            body: jsonEncode({
              'error': 'Device not found',
              'error_code': 'NOT_FOUND',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Verify device belongs to user
      if (device.userId != userId) {
        return Response(403,
            body: jsonEncode({
              'error': 'Device does not belong to you',
              'error_code': 'FORBIDDEN',
            }),
            headers: {'content-type': 'application/json'});
      }

      return Response.ok(
        jsonEncode({
          'device': device.toUserDeviceJson(
            isCurrent: device.id == currentDeviceId,
          ),
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to get device', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Failed to get device',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// PUT /<id> - Update device (rename)
  Future<Response> _updateDevice(Request request, String id) async {
    try {
      final userId = request.context['userId'] as String?;

      if (userId == null) {
        return Response(401,
            body: jsonEncode({
              'error': 'User ID not found in context',
              'error_code': 'UNAUTHORIZED',
            }),
            headers: {'content-type': 'application/json'});
      }

      final device = await clientRepo.getById(id);

      if (device == null) {
        return Response(404,
            body: jsonEncode({
              'error': 'Device not found',
              'error_code': 'NOT_FOUND',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Verify device belongs to user
      if (device.userId != userId) {
        return Response(403,
            body: jsonEncode({
              'error': 'Device does not belong to you',
              'error_code': 'FORBIDDEN',
            }),
            headers: {'content-type': 'application/json'});
      }

      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      // Only allow name updates from user
      final name = data['name'] as String?;

      if (name == null || name.isEmpty) {
        return Response(400,
            body: jsonEncode({
              'error': 'Name is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      if (name.length > 255) {
        return Response(400,
            body: jsonEncode({
              'error': 'Name must be 255 characters or less',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      final updatedDevice = await clientRepo.update(id, {'name': name});

      // Log the update
      await logRepo.auditLog(
        actorType: 'user',
        actorId: userId,
        eventType: 'USER_DEVICE_RENAMED',
        severity: 'INFO',
        resourceType: 'client',
        resourceId: id,
        resourceName: name,
        details: {
          'old_name': device.name,
          'new_name': name,
        },
        ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
      );

      return Response.ok(
        jsonEncode({
          'device': updatedDevice?.toUserDeviceJson() ?? device.toUserDeviceJson(),
          'message': 'Device renamed successfully',
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to update device', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Failed to update device',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// DELETE /<id> - Remove device
  Future<Response> _deleteDevice(Request request, String id) async {
    try {
      final userId = request.context['userId'] as String?;
      final currentDeviceId = request.context['deviceId'] as String?;

      if (userId == null) {
        return Response(401,
            body: jsonEncode({
              'error': 'User ID not found in context',
              'error_code': 'UNAUTHORIZED',
            }),
            headers: {'content-type': 'application/json'});
      }

      final device = await clientRepo.getById(id);

      if (device == null) {
        return Response(404,
            body: jsonEncode({
              'error': 'Device not found',
              'error_code': 'NOT_FOUND',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Verify device belongs to user
      if (device.userId != userId) {
        return Response(403,
            body: jsonEncode({
              'error': 'Device does not belong to you',
              'error_code': 'FORBIDDEN',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Prevent deleting current device (would invalidate their session)
      if (device.id == currentDeviceId) {
        return Response(400,
            body: jsonEncode({
              'error': 'Cannot delete the device you are currently using',
              'error_code': 'CANNOT_DELETE_CURRENT',
            }),
            headers: {'content-type': 'application/json'});
      }

      await clientRepo.delete(id);

      // Log the removal
      await logRepo.auditLog(
        actorType: 'user',
        actorId: userId,
        eventType: 'USER_DEVICE_REMOVED',
        severity: 'INFO',
        resourceType: 'client',
        resourceId: id,
        resourceName: device.name,
        ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
      );

      return Response.ok(
        jsonEncode({
          'message': 'Device removed successfully',
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to delete device', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Failed to delete device',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// POST /<id>/logout - Logout device (invalidate sessions)
  Future<Response> _logoutDevice(Request request, String id) async {
    try {
      final userId = request.context['userId'] as String?;

      if (userId == null) {
        return Response(401,
            body: jsonEncode({
              'error': 'User ID not found in context',
              'error_code': 'UNAUTHORIZED',
            }),
            headers: {'content-type': 'application/json'});
      }

      final device = await clientRepo.getById(id);

      if (device == null) {
        return Response(404,
            body: jsonEncode({
              'error': 'Device not found',
              'error_code': 'NOT_FOUND',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Verify device belongs to user
      if (device.userId != userId) {
        return Response(403,
            body: jsonEncode({
              'error': 'Device does not belong to you',
              'error_code': 'FORBIDDEN',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Get all sessions for this device and blacklist them
      final sessions = await sessionRepo.getDeviceSessions(id);
      for (final session in sessions) {
        // Blacklist the token in Redis
        if (redis != null && redis!.isConnected) {
          try {
            final ttl = session.expiresAt.difference(DateTime.now()).inSeconds;
            if (ttl > 0) {
              await redis!.sendCommand([
                'SET',
                'token:blacklist:${session.tokenJti}',
                '1',
                'EX',
                ttl.toString(),
              ]);
            }
          } catch (e) {
            _log.warning('Failed to blacklist session token: $e');
          }
        }
      }

      // Delete all sessions for this device
      final sessionsRevoked = await sessionRepo.deleteAllForDevice(id);

      // Log the logout
      await logRepo.auditLog(
        actorType: 'user',
        actorId: userId,
        eventType: 'USER_DEVICE_LOGOUT',
        severity: 'INFO',
        resourceType: 'client',
        resourceId: id,
        resourceName: device.name,
        details: {'sessions_revoked': sessionsRevoked},
        ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
      );

      return Response.ok(
        jsonEncode({
          'message': 'Device logged out successfully',
          'sessions_revoked': sessionsRevoked,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to logout device', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Failed to logout device',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// POST /link - Link an anonymous device to user account
  Future<Response> _linkDevice(Request request) async {
    try {
      final userId = request.context['userId'] as String?;

      if (userId == null) {
        return Response(401,
            body: jsonEncode({
              'error': 'User ID not found in context',
              'error_code': 'UNAUTHORIZED',
            }),
            headers: {'content-type': 'application/json'});
      }

      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final hardwareId = data['hardware_id'] as String?;

      if (hardwareId == null || hardwareId.isEmpty) {
        return Response(400,
            body: jsonEncode({
              'error': 'Hardware ID is required',
              'error_code': 'VALIDATION_ERROR',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Check device limit
      final hasReachedLimit = await userRepo.hasReachedDeviceLimit(userId);
      if (hasReachedLimit) {
        return Response(403,
            body: jsonEncode({
              'error': 'Device limit reached. Remove a device before linking a new one.',
              'error_code': 'DEVICE_LIMIT_EXCEEDED',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Find anonymous device by hardware_id
      final device = await clientRepo.getByHardwareId(hardwareId);

      if (device == null) {
        return Response(404,
            body: jsonEncode({
              'error': 'No device found with this hardware ID',
              'error_code': 'DEVICE_NOT_FOUND',
            }),
            headers: {'content-type': 'application/json'});
      }

      if (device.userId != null) {
        return Response(400,
            body: jsonEncode({
              'error': 'Device is already linked to a user',
              'error_code': 'DEVICE_ALREADY_OWNED',
            }),
            headers: {'content-type': 'application/json'});
      }

      // Link the device
      final linkedDevice = await clientRepo.linkToUser(device.id, userId);

      // Log the linking
      await logRepo.auditLog(
        actorType: 'user',
        actorId: userId,
        eventType: 'USER_DEVICE_LINKED',
        severity: 'INFO',
        resourceType: 'client',
        resourceId: device.id,
        resourceName: device.name,
        details: {
          'hardware_id': hardwareId,
        },
        ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
      );

      return Response.ok(
        jsonEncode({
          'device': linkedDevice?.toUserDeviceJson() ?? device.toUserDeviceJson(),
          'message': 'Device linked successfully',
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e, stack) {
      _log.severe('Failed to link device', e, stack);
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Failed to link device',
          'error_code': 'INTERNAL_ERROR',
        }),
        headers: {'content-type': 'application/json'},
      );
    }
  }
}
