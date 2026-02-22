import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../database/database.dart';
import '../../services/redis_service.dart';

/// Health check routes
class HealthRoutes {
  final Database? database;
  final RedisService? redis;
  final _log = Logger('HealthRoutes');

  HealthRoutes({this.database, this.redis});

  Router get router {
    final router = Router();

    router.get('/', _health);
    router.get('/ready', _ready);
    router.get('/live', _live);

    return router;
  }

  /// Basic health check - always returns healthy if the server is running
  Response _health(Request request) {
    return Response.ok(
      jsonEncode({
        'status': 'healthy',
        'service': 'minnowvpn-api',
        'version': '0.1.0',
        'timestamp': DateTime.now().toUtc().toIso8601String(),
      }),
      headers: {'content-type': 'application/json'},
    );
  }

  /// Readiness check - verifies database and Redis connectivity
  /// Returns 503 if any dependency is unavailable
  Future<Response> _ready(Request request) async {
    final checks = <String, dynamic>{};
    var allHealthy = true;

    // Check database connectivity (uses pool)
    if (database != null) {
      try {
        await database!.execute('SELECT 1');
        checks['database'] = 'ok';
      } catch (e) {
        _log.warning('Database health check failed: $e');
        checks['database'] = 'error: ${e.toString()}';
        allHealthy = false;
      }
    } else {
      checks['database'] = 'not configured';
      allHealthy = false;
    }

    // Check Redis connectivity
    if (redis != null) {
      try {
        if (!redis!.isConnected) {
          checks['redis'] = 'error: not connected';
          allHealthy = false;
        } else {
          final result = await redis!.sendCommand(['PING']);
          if (result == 'PONG') {
            checks['redis'] = 'ok';
          } else {
            checks['redis'] = 'error: unexpected response';
            allHealthy = false;
          }
        }
      } catch (e) {
        _log.warning('Redis health check failed: $e');
        checks['redis'] = 'error: ${e.toString()}';
        allHealthy = false;
      }
    } else {
      checks['redis'] = 'not configured';
      // Redis is optional, don't fail health check if not configured
    }

    final status = allHealthy ? 'healthy' : 'unhealthy';
    final statusCode = allHealthy ? 200 : 503;

    return Response(
      statusCode,
      body: jsonEncode({
        'status': status,
        'checks': checks,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
      }),
      headers: {'content-type': 'application/json'},
    );
  }

  /// Liveness check - simple check that the server process is running
  Response _live(Request request) {
    return Response.ok(
      jsonEncode({
        'live': true,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
      }),
      headers: {'content-type': 'application/json'},
    );
  }
}
