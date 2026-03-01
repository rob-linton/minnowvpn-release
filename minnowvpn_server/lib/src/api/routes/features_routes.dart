import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../repositories/feature_flags_repository.dart';
import '../../repositories/log_repository.dart';

/// Feature flags routes (/api/v1/features)
class FeaturesRoutes {
  final FeatureFlagsRepository featureFlagsRepo;
  final LogRepository? logRepo;

  FeaturesRoutes({
    required this.featureFlagsRepo,
    this.logRepo,
  });

  Router get router {
    final router = Router();

    router.get('/', _getFeatures);

    return router;
  }

  /// Admin router for feature flag management (requires auth)
  Router get adminRouter {
    final router = Router();

    router.get('/', _getFeatures);
    router.put('/', _updateFeatures);
    router.put('/<flag>', _updateSingleFlag);

    return router;
  }

  /// GET / - Get enabled feature flags
  /// This endpoint is public (no auth required) so clients can check
  /// which features are available before attempting to use them
  Future<Response> _getFeatures(Request request) async {
    final flags = await featureFlagsRepo.get();

    return Response.ok(
      jsonEncode({
        'features': flags.toJson(),
      }),
      headers: {'content-type': 'application/json'},
    );
  }

  /// PUT / - Update multiple feature flags (admin only)
  Future<Response> _updateFeatures(Request request) async {
    try {
      final actorId = request.context['adminId'] as String?;
      final body = jsonDecode(await request.readAsString()) as Map<String, dynamic>;

      final flags = await featureFlagsRepo.updateAll(
        userAuthEnabled: body['user_auth_enabled'] as bool?,
        keyExpiryEnabled: body['key_expiry_enabled'] as bool?,
        deviceApprovalEnabled: body['device_approval_enabled'] as bool?,
        magicDnsEnabled: body['magic_dns_enabled'] as bool?,
      );

      // Audit log
      if (logRepo != null && actorId != null) {
        await logRepo!.auditLog(
          actorType: 'admin',
          actorId: actorId,
          eventType: 'FEATURE_FLAGS_UPDATED',
          severity: 'WARNING',
          resourceType: 'settings',
          resourceName: 'feature_flags',
          details: body,
          ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
        );
      }

      return Response.ok(
        jsonEncode({
          'features': flags.toJson(),
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to update features: $e'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  /// PUT /<flag> - Update a single feature flag (admin only)
  Future<Response> _updateSingleFlag(Request request, String flag) async {
    try {
      final actorId = request.context['adminId'] as String?;
      final body = jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final enabled = body['enabled'] as bool?;

      if (enabled == null) {
        return Response(400,
            body: jsonEncode({'error': 'enabled field is required'}),
            headers: {'content-type': 'application/json'});
      }

      final flags = await featureFlagsRepo.setFlag(flag, enabled);

      // Audit log
      if (logRepo != null && actorId != null) {
        await logRepo!.auditLog(
          actorType: 'admin',
          actorId: actorId,
          eventType: 'FEATURE_FLAG_UPDATED',
          severity: 'WARNING',
          resourceType: 'settings',
          resourceName: 'feature_flags',
          details: {'flag': flag, 'enabled': enabled},
          ipAddress: request.headers['x-forwarded-for'] ?? request.headers['x-real-ip'],
        );
      }

      return Response.ok(
        jsonEncode({
          'features': flags.toJson(),
        }),
        headers: {'content-type': 'application/json'},
      );
    } on ArgumentError catch (e) {
      return Response(400,
          body: jsonEncode({'error': e.message}),
          headers: {'content-type': 'application/json'});
    } catch (e) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to update feature: $e'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }
}
