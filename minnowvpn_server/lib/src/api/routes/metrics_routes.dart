import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../database/database.dart';
import '../../services/redis_service.dart';

/// Prometheus-format metrics endpoint for observability
class MetricsRoutes {
  final Database? database;
  final RedisService? redis;
  final _log = Logger('MetricsRoutes');

  /// Track HTTP request counts by status
  static int _requestsTotal = 0;
  static int _requests2xx = 0;
  static int _requests4xx = 0;
  static int _requests5xx = 0;

  MetricsRoutes({this.database, this.redis});

  Router get router {
    final router = Router();
    router.get('/', _metrics);
    return router;
  }

  /// Increment request counters (call from middleware)
  static void recordRequest(int statusCode) {
    _requestsTotal++;
    if (statusCode >= 200 && statusCode < 300) {
      _requests2xx++;
    } else if (statusCode >= 400 && statusCode < 500) {
      _requests4xx++;
    } else if (statusCode >= 500) {
      _requests5xx++;
    }
  }

  /// Return Prometheus-format metrics
  Future<Response> _metrics(Request request) async {
    final buffer = StringBuffer();

    // HTTP request metrics
    buffer.writeln('# HELP http_requests_total Total HTTP requests processed');
    buffer.writeln('# TYPE http_requests_total counter');
    buffer.writeln('http_requests_total $_requestsTotal');
    buffer.writeln('http_requests_total{status="2xx"} $_requests2xx');
    buffer.writeln('http_requests_total{status="4xx"} $_requests4xx');
    buffer.writeln('http_requests_total{status="5xx"} $_requests5xx');

    // VPN connection metrics from Redis
    if (redis != null && redis!.isConnected) {
      try {
        // Active connections
        final activeCount = await redis!.sendCommand(['SCARD', 'client:online:set']);
        buffer.writeln('');
        buffer.writeln('# HELP vpn_active_connections Current active VPN connections');
        buffer.writeln('# TYPE vpn_active_connections gauge');
        buffer.writeln('vpn_active_connections ${activeCount ?? 0}');

        // Bandwidth metrics
        final txBytes = await redis!.sendCommand(['GET', 'metrics:total:bytes_tx']);
        final rxBytes = await redis!.sendCommand(['GET', 'metrics:total:bytes_rx']);
        buffer.writeln('');
        buffer.writeln('# HELP vpn_bytes_transmitted_total Total bytes transmitted');
        buffer.writeln('# TYPE vpn_bytes_transmitted_total counter');
        buffer.writeln('vpn_bytes_transmitted_total ${txBytes ?? 0}');
        buffer.writeln('');
        buffer.writeln('# HELP vpn_bytes_received_total Total bytes received');
        buffer.writeln('# TYPE vpn_bytes_received_total counter');
        buffer.writeln('vpn_bytes_received_total ${rxBytes ?? 0}');

        // Total connections counter
        final totalConnections = await redis!.sendCommand(['GET', 'metrics:total:connections']);
        buffer.writeln('');
        buffer.writeln('# HELP vpn_connections_total Total VPN connections since server start');
        buffer.writeln('# TYPE vpn_connections_total counter');
        buffer.writeln('vpn_connections_total ${totalConnections ?? 0}');

        // Handshake metrics
        final handshakeSuccess = await redis!.sendCommand(['GET', 'metrics:handshakes:success']);
        buffer.writeln('');
        buffer.writeln('# HELP vpn_handshakes_total Successful VPN handshakes');
        buffer.writeln('# TYPE vpn_handshakes_total counter');
        buffer.writeln('vpn_handshakes_total ${handshakeSuccess ?? 0}');
      } catch (e) {
        _log.warning('Failed to fetch Redis metrics: $e');
      }
    }

    // Database metrics
    if (database != null) {
      try {
        // Total clients
        final clientResult = await database!.execute('SELECT COUNT(*) FROM clients');
        final totalClients = clientResult.isNotEmpty ? clientResult.first[0] : 0;
        buffer.writeln('');
        buffer.writeln('# HELP vpn_clients_total Total registered VPN clients');
        buffer.writeln('# TYPE vpn_clients_total gauge');
        buffer.writeln('vpn_clients_total $totalClients');

        // Active clients (status = 'active')
        final activeResult = await database!.execute(
          "SELECT COUNT(*) FROM clients WHERE status = 'active'"
        );
        final activeClients = activeResult.isNotEmpty ? activeResult.first[0] : 0;
        buffer.writeln('');
        buffer.writeln('# HELP vpn_clients_active Active VPN clients');
        buffer.writeln('# TYPE vpn_clients_active gauge');
        buffer.writeln('vpn_clients_active $activeClients');

        // Pending enrollment codes
        final pendingCodes = await database!.execute(
          'SELECT COUNT(*) FROM enrollment_codes WHERE redeemed_at IS NULL AND expires_at > NOW()'
        );
        final pendingCount = pendingCodes.isNotEmpty ? pendingCodes.first[0] : 0;
        buffer.writeln('');
        buffer.writeln('# HELP vpn_enrollment_codes_pending Pending enrollment codes');
        buffer.writeln('# TYPE vpn_enrollment_codes_pending gauge');
        buffer.writeln('vpn_enrollment_codes_pending $pendingCount');

        // Error counts (last 24 hours)
        final errorResult = await database!.execute('''
          SELECT severity, COUNT(*)
          FROM error_log
          WHERE timestamp > NOW() - INTERVAL '24 hours'
          GROUP BY severity
        ''');
        buffer.writeln('');
        buffer.writeln('# HELP vpn_errors_24h Errors in the last 24 hours by severity');
        buffer.writeln('# TYPE vpn_errors_24h gauge');
        for (final row in errorResult) {
          final severity = row[0]?.toString().toLowerCase() ?? 'unknown';
          final count = row[1] ?? 0;
          buffer.writeln('vpn_errors_24h{severity="$severity"} $count');
        }
      } catch (e) {
        _log.warning('Failed to fetch database metrics: $e');
      }
    }

    // Server info
    buffer.writeln('');
    buffer.writeln('# HELP vpn_server_info Server information');
    buffer.writeln('# TYPE vpn_server_info gauge');
    buffer.writeln('vpn_server_info{version="1.0.0"} 1');

    return Response.ok(
      buffer.toString(),
      headers: {
        'content-type': 'text/plain; version=0.0.4; charset=utf-8',
      },
    );
  }
}
