import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../config.dart';

/// Feature flags routes (/api/v1/features)
class FeaturesRoutes {
  final ServerConfig config;

  FeaturesRoutes(this.config);

  Router get router {
    final router = Router();

    router.get('/', _getFeatures);

    return router;
  }

  /// GET / - Get enabled feature flags
  /// This endpoint is public (no auth required) so clients can check
  /// which features are available before attempting to use them
  Future<Response> _getFeatures(Request request) async {
    return Response.ok(
      jsonEncode({
        'features': {
          'user_auth_enabled': config.enableUserAuth,
          'key_expiry_enabled': config.enableKeyExpiry,
          'device_approval_enabled': config.enableDeviceApproval,
          'magic_dns_enabled': config.enableMagicDns,
        },
      }),
      headers: {'content-type': 'application/json'},
    );
  }
}
