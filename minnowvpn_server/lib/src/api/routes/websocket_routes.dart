import 'dart:async';
import 'dart:convert';

import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../services/redis_service.dart';
import '../../repositories/client_repository.dart';
import '../../repositories/log_repository.dart';

/// Tracks authentication state for a WebSocket connection
class _AuthenticatedClient {
  final WebSocketChannel channel;
  final String adminId;
  final String email;

  _AuthenticatedClient({
    required this.channel,
    required this.adminId,
    required this.email,
  });
}

/// WebSocket routes for real-time dashboard updates
class WebSocketRoutes {
  final RedisService redis;
  final ClientRepository clientRepo;
  final LogRepository logRepo;
  final String jwtSecret;
  final _log = Logger('WebSocketRoutes');

  /// Authenticated dashboard clients
  final _dashboardClients = <_AuthenticatedClient>[];

  /// Pending connections awaiting authentication (with timeout)
  final _pendingConnections = <WebSocketChannel, Timer>{};

  /// Auth timeout duration
  static const _authTimeout = Duration(seconds: 10);

  Timer? _metricsTimer;

  WebSocketRoutes({
    required this.redis,
    required this.clientRepo,
    required this.logRepo,
    required this.jwtSecret,
  }) {
    _startMetricsBroadcast();
    _subscribeToRedisChannels();
  }

  /// Router for WebSocket endpoints
  Router get router {
    final router = Router();

    // Dashboard real-time updates
    // Authentication happens via first message (not URL param)
    router.get('/dashboard', _dashboardHandler);

    return router;
  }

  /// WebSocket handler - connection is unauthenticated until first message
  Handler get _dashboardHandler => webSocketHandler(_handleNewConnection);

  void _handleNewConnection(WebSocketChannel webSocket) {
    _log.info('New WebSocket connection, awaiting authentication...');

    // Set up auth timeout - close connection if no auth within timeout
    final timeoutTimer = Timer(_authTimeout, () {
      _log.warning('WebSocket auth timeout, closing connection');
      _pendingConnections.remove(webSocket);
      webSocket.sink.add(jsonEncode({
        'type': 'auth_error',
        'error': 'Authentication timeout',
      }));
      webSocket.sink.close();
    });

    _pendingConnections[webSocket] = timeoutTimer;

    // Listen for messages
    webSocket.stream.listen(
      (message) => _handleMessage(webSocket, message),
      onDone: () {
        _log.info('WebSocket client disconnected');
        _removeClient(webSocket);
      },
      onError: (error) {
        _log.warning('WebSocket error: $error');
        _removeClient(webSocket);
      },
    );
  }

  void _handleMessage(WebSocketChannel webSocket, dynamic message) {
    try {
      final data = jsonDecode(message as String) as Map<String, dynamic>;
      final type = data['type'] as String?;

      // Check if this is an unauthenticated connection waiting for auth
      if (_pendingConnections.containsKey(webSocket)) {
        if (type == 'auth') {
          _handleAuthMessage(webSocket, data);
        } else {
          // Non-auth message on unauthenticated connection
          webSocket.sink.add(jsonEncode({
            'type': 'auth_error',
            'error': 'Authentication required. Send auth message first.',
          }));
        }
        return;
      }

      // Authenticated connection - handle normal messages
      switch (type) {
        case 'ping':
          webSocket.sink.add(jsonEncode({'type': 'pong'}));
          break;
        case 'subscribe':
          // Handle specific subscriptions if needed
          break;
      }
    } catch (e) {
      _log.warning('Failed to handle client message: $e');
    }
  }

  void _handleAuthMessage(WebSocketChannel webSocket, Map<String, dynamic> data) {
    final token = data['token'] as String?;

    if (token == null || token.isEmpty) {
      webSocket.sink.add(jsonEncode({
        'type': 'auth_error',
        'error': 'Missing token in auth message',
      }));
      return;
    }

    try {
      // Verify JWT token
      final jwt = JWT.verify(token, SecretKey(jwtSecret));
      final payload = jwt.payload as Map<String, dynamic>;

      // Ensure it's an access token (not refresh token)
      if (payload['type'] != 'access') {
        webSocket.sink.add(jsonEncode({
          'type': 'auth_error',
          'error': 'Invalid token type',
        }));
        return;
      }

      final adminId = payload['sub'] as String;
      final email = payload['email'] as String? ?? 'unknown';

      // Cancel auth timeout
      _pendingConnections.remove(webSocket)?.cancel();

      // Add to authenticated clients
      _dashboardClients.add(_AuthenticatedClient(
        channel: webSocket,
        adminId: adminId,
        email: email,
      ));

      _log.info('WebSocket authenticated: $email');

      // Send auth success
      webSocket.sink.add(jsonEncode({
        'type': 'auth_success',
        'user': {'id': adminId, 'email': email},
      }));

      // Send initial state
      _sendInitialState(webSocket);
    } on JWTExpiredException {
      webSocket.sink.add(jsonEncode({
        'type': 'auth_error',
        'error': 'Token expired',
      }));
    } on JWTException catch (e) {
      webSocket.sink.add(jsonEncode({
        'type': 'auth_error',
        'error': 'Invalid token: ${e.message}',
      }));
    }
  }

  void _removeClient(WebSocketChannel webSocket) {
    // Remove from pending if present
    _pendingConnections.remove(webSocket)?.cancel();

    // Remove from authenticated clients
    _dashboardClients.removeWhere((c) => c.channel == webSocket);
  }

  Future<void> _sendInitialState(WebSocketChannel webSocket) async {
    try {
      // Fetch current stats
      final stats = await _gatherDashboardStats();
      webSocket.sink.add(jsonEncode({
        'type': 'initial_state',
        'data': stats,
      }));
    } catch (e) {
      _log.warning('Failed to send initial state: $e');
    }
  }

  Future<Map<String, dynamic>> _gatherDashboardStats() async {
    // Get client counts
    final clientsResult = await clientRepo.list(limit: 1000);
    final clients = clientsResult['clients'] as List;
    final totalClients = clientsResult['pagination']['total'] as int;
    final activeClients = clients.where((c) => c['status'] == 'active').length;

    // Get online count from Redis
    final onlineCount = await redis.getOnlineClientCount();

    // Get connection stats from database
    final connectionStats = await logRepo.getConnectionStats();

    // Get error counts by severity
    final errorSummary = await logRepo.getErrorCountsBySeverity();

    // Get recent connection activity
    final recentConnectionsResult = await logRepo.queryConnectionLog(limit: 10);
    final recentConnections = recentConnectionsResult['connections'] as List;

    return {
      'active_connections': onlineCount,
      'total_clients': totalClients,
      'active_clients': activeClients,
      'bandwidth': {
        'upload_rate': connectionStats['total_bytes_sent'] ?? 0,
        'download_rate': connectionStats['total_bytes_received'] ?? 0,
      },
      'connection_stats': connectionStats,
      'error_summary': errorSummary,
      'recent_connections': recentConnections,
      'timestamp': DateTime.now().toIso8601String(),
    };
  }

  void _startMetricsBroadcast() {
    // Broadcast metrics every 10 seconds
    _metricsTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      if (_dashboardClients.isEmpty) return;

      try {
        final stats = await _gatherDashboardStats();
        _broadcastToDashboard({
          'type': 'metrics_update',
          'data': stats,
        });
      } catch (e) {
        _log.warning('Failed to broadcast metrics: $e');
      }
    });
  }

  void _subscribeToRedisChannels() {
    if (!redis.isConnected) return;

    // Subscribe to connection events
    redis.subscribe(RedisChannels.connections).listen((event) {
      _broadcastToDashboard({
        'type': 'connection_event',
        'data': event,
      });
    });

    // Subscribe to error events
    redis.subscribe(RedisChannels.errors).listen((event) {
      _broadcastToDashboard({
        'type': 'error_event',
        'data': event,
      });
    });

    // Subscribe to audit events
    redis.subscribe(RedisChannels.audit).listen((event) {
      _broadcastToDashboard({
        'type': 'audit_event',
        'data': event,
      });
    });
  }

  void _broadcastToDashboard(Map<String, dynamic> message) {
    final json = jsonEncode(message);
    final deadClients = <_AuthenticatedClient>[];

    for (final client in _dashboardClients) {
      try {
        client.channel.sink.add(json);
      } catch (e) {
        deadClients.add(client);
      }
    }

    // Clean up dead clients
    for (final client in deadClients) {
      _dashboardClients.remove(client);
    }
  }

  /// Publish an event to connected dashboard clients
  void publishEvent(String type, Map<String, dynamic> data) {
    _broadcastToDashboard({
      'type': type,
      'data': data,
      'timestamp': DateTime.now().toIso8601String(),
    });

    // Also publish to Redis for other server instances
    if (redis.isConnected) {
      final channel = switch (type) {
        'connection_event' => RedisChannels.connections,
        'error_event' => RedisChannels.errors,
        'audit_event' => RedisChannels.audit,
        _ => RedisChannels.metrics,
      };
      redis.publish(channel, data);
    }
  }

  void dispose() {
    _metricsTimer?.cancel();

    // Close pending connections
    for (final entry in _pendingConnections.entries) {
      entry.value.cancel();
      entry.key.sink.close();
    }
    _pendingConnections.clear();

    // Close authenticated clients
    for (final client in _dashboardClients) {
      client.channel.sink.close();
    }
    _dashboardClients.clear();
  }
}
