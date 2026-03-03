import 'dart:io';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_cors_headers/shelf_cors_headers.dart';
import 'package:shelf_router/shelf_router.dart';

import 'config.dart';
import 'api/routes/auth_routes.dart';
import 'api/routes/client_routes.dart';
import 'api/routes/dashboard_routes.dart';
import 'api/routes/enrollment_routes.dart';
import 'api/routes/features_routes.dart';
import 'api/routes/log_routes.dart';
import 'api/routes/settings_routes.dart';
import 'api/routes/sso_routes.dart';
import 'api/routes/update_routes.dart';
import 'api/routes/admin_user_routes.dart';
import 'api/routes/user_auth_routes.dart';
import 'api/routes/user_devices_routes.dart';
import 'api/routes/health_routes.dart';
import 'api/routes/metrics_routes.dart';
import 'api/routes/websocket_routes.dart';
import 'services/redis_service.dart';
import 'api/middleware/logging_middleware.dart';
import 'api/middleware/auth_middleware.dart';
import 'database/database.dart';
import 'services/client_service.dart';
import 'services/config_generator_service.dart';
import 'services/email_service.dart';
import 'services/email_queue_service.dart';
import 'services/key_service.dart';
import 'services/sso/sso_manager.dart';
import 'services/user_auth_service.dart';
import 'services/user_device_service.dart';
import 'repositories/client_repository.dart';
import 'repositories/admin_repository.dart';
import 'repositories/api_key_repository.dart';
import 'repositories/email_settings_repository.dart';
import 'repositories/log_repository.dart';
import 'repositories/server_config_repository.dart';
import 'repositories/user_repository.dart';
import 'repositories/user_session_repository.dart';
import 'repositories/feature_flags_repository.dart';
import 'services/cleanup_service.dart';
import 'services/vpn_daemon_client.dart';

class MinnowVpnServer {
  final ServerConfig config;
  final _log = Logger('MinnowVpnServer');

  HttpServer? _server;
  Database? _database;
  RedisService? _redis;
  WebSocketRoutes? _wsRoutes;
  EmailService? _emailService;
  EmailQueueService? _emailQueueService;
  CleanupService? _cleanupService;

  MinnowVpnServer(this.config);

  Future<void> start() async {
    // Initialize database
    _database = Database(
      host: config.dbHost,
      port: config.dbPort,
      database: config.dbName,
      username: config.dbUser,
      password: config.dbPassword,
      sslEnabled: config.dbSslEnabled,
    );

    // Run migrations
    await _database!.migrate();
    _log.info('Database initialized and migrated');

    // Initialize repositories
    final clientRepo = ClientRepository(_database!);
    final adminRepo = AdminRepository(_database!);
    final apiKeyRepo = ApiKeyRepository(_database!);
    final logRepo = LogRepository(_database!);
    final serverConfigRepo = ServerConfigRepository(_database!);

    // Initialize cleanup service for log retention
    _cleanupService = CleanupService(_database!);
    _cleanupService!.startScheduledCleanup();
    _log.info('Cleanup service started');

    // Initialize services
    final keyService = KeyService(encryptionKey: config.encryptionKey);
    final configGenerator = ConfigGeneratorService();
    final clientService = ClientService(
      clientRepo: clientRepo,
      serverConfigRepo: serverConfigRepo,
      keyService: keyService,
      configGenerator: configGenerator,
      db: _database!,
      serverDomain: config.serverDomain,
    );

    // Initialize SSO manager with key service for secret encryption
    final ssoManager = SSOManager(_database!, keyService: keyService);
    await ssoManager.init();
    _log.info('SSO manager initialized');

    // Initialize Redis for pub/sub and caching
    _redis = RedisService(
      host: config.redisHost,
      port: config.redisPort,
      password: config.redisPassword,
    );
    await _redis!.init();
    _log.info('Redis service initialized');

    // Initialize VPN daemon client for peer management
    final vpnDaemonClient = VpnDaemonClient();
    try {
      await vpnDaemonClient.connect();
      _log.info('VPN daemon client connected (port ${vpnDaemonClient.port})');
    } catch (e) {
      _log.warning('VPN daemon not available: $e (peer sync will retry per-call)');
    }

    // Auto-start VPN tunnel from database config if daemon is idle
    // Uses a helper that retries if the daemon isn't ready yet (Docker startup race)
    _autoStartVpnTunnel(vpnDaemonClient, serverConfigRepo, clientRepo,
        keyService, configGenerator);

    // Initialize email service
    _emailService = EmailService(encryptionKey: config.encryptionKey);
    final emailSettingsRepo = EmailSettingsRepository(_database!);

    // Configure email service from database settings
    final emailSettings = await emailSettingsRepo.get();
    if (emailSettings != null && emailSettings.enabled) {
      String? password;
      if (emailSettings.smtpPasswordEnc != null) {
        password = await _emailService!.decryptPassword(emailSettings.smtpPasswordEnc!);
      }
      await _emailService!.configure(emailSettings.toSmtpConfig(decryptedPassword: password));
      _log.info('Email service configured');
    }

    // Initialize email queue service
    _emailQueueService = EmailQueueService(
      redis: _redis!,
      emailService: _emailService!,
    );
    _emailQueueService!.startProcessor();
    _log.info('Email queue processor started');

    // Initialize WebSocket routes for real-time updates
    _wsRoutes = WebSocketRoutes(
      redis: _redis!,
      clientRepo: clientRepo,
      logRepo: logRepo,
      jwtSecret: config.jwtSecret,
    );
    _log.info('WebSocket routes initialized');

    // Initialize feature flags repository
    final featureFlagsRepo = FeatureFlagsRepository(_database!);

    // Initialize user repositories and services (for user auth feature)
    final userRepo = UserRepository(_database!);
    final userSessionRepo = UserSessionRepository(_database!);

    // Initialize user auth service
    final userAuthService = UserAuthService(
      userRepo: userRepo,
      sessionRepo: userSessionRepo,
      logRepo: logRepo,
      jwtSecret: config.jwtSecret,
      redis: _redis,
    );

    // Initialize user device service
    final userDeviceService = UserDeviceService(
      clientRepo: clientRepo,
      userRepo: userRepo,
      serverConfigRepo: serverConfigRepo,
      keyService: keyService,
      db: _database!,
      vpnDaemonClient: vpnDaemonClient,
    );

    // Initialize middleware
    final authMiddleware = AuthMiddleware(
      config.jwtSecret,
      adminRepo,
      apiKeyRepo: apiKeyRepo,
      userRepo: userRepo,
      redis: _redis,
      acceptLegacyApiPrefix: config.acceptLegacyApiPrefix,
    );

    // Set up routes
    final router = Router();

    // Health check (no auth) - with DB and Redis for readiness checks
    final healthRoutes = HealthRoutes(database: _database, redis: _redis);
    router.mount('/api/v1/health', healthRoutes.router.call);

    // Prometheus metrics (no auth) - for observability
    final metricsRoutes = MetricsRoutes(database: _database, redis: _redis);
    router.mount('/metrics', metricsRoutes.router.call);

    // Feature flags (no auth for read, admin auth for write)
    final featuresRoutes = FeaturesRoutes(
      featureFlagsRepo: featureFlagsRepo,
      logRepo: logRepo,
    );
    router.mount('/api/v1/features', featuresRoutes.router.call);

    // Auth routes (no auth for login)
    final authRoutes = AuthRoutes(
      adminRepo,
      config.jwtSecret,
      logRepo,
      serverConfigRepo: serverConfigRepo,
      keyService: keyService,
      serverDomain: config.serverDomain,
      redis: _redis,
    );
    router.mount('/api/v1/auth', authRoutes.router.call);

    // SSO routes - public endpoints (authorization flow)
    final ssoRoutes = SSORoutes(
      ssoManager: ssoManager,
      adminRepo: adminRepo,
      clientRepo: clientRepo,
      logRepo: logRepo,
      jwtSecret: config.jwtSecret,
    );
    router.mount('/api/v1/auth/sso', ssoRoutes.router.call);

    // SSO routes - admin endpoints (configuration management)
    router.mount(
      '/api/v1/admin/sso',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(ssoRoutes.adminRouter.call),
    );

    // Feature flags - admin endpoints (enable/disable features)
    router.mount(
      '/api/v1/admin/features',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(featuresRoutes.adminRouter.call),
    );

    // User authentication routes (conditionally enabled based on feature flag)
    final featureFlags = await featureFlagsRepo.get();
    if (featureFlags.userAuthEnabled) {
      _log.info('User authentication feature enabled');

      // User auth routes (no auth for login/register)
      final userAuthRoutes = UserAuthRoutes(
        userAuthService,
        deviceService: userDeviceService,
        redis: _redis,
        vpnDaemonClient: vpnDaemonClient,
        clientRepo: clientRepo,
        ssoManager: ssoManager,
        userRepo: userRepo,
        logRepo: logRepo,
      );
      router.mount('/api/v1/user/auth', userAuthRoutes.router.call);

      // User devices routes (user auth required)
      final userDevicesRoutes = UserDevicesRoutes(
        clientRepo: clientRepo,
        userRepo: userRepo,
        sessionRepo: userSessionRepo,
        logRepo: logRepo,
        redis: _redis,
      );
      router.mount(
        '/api/v1/user/devices',
        Pipeline()
            .addMiddleware(authMiddleware.requireUser())
            .addHandler(userDevicesRoutes.router.call),
      );

      // Admin user management routes (admin auth required)
      final adminUserRoutes = AdminUserRoutes(
        userRepo: userRepo,
        sessionRepo: userSessionRepo,
        clientRepo: clientRepo,
        logRepo: logRepo,
        userAuthService: userAuthService,
        redis: _redis,
        emailQueueService: _emailQueueService,
        serverDomain: config.serverDomain,
      );
      router.mount(
        '/api/v1/admin/users',
        Pipeline()
            .addMiddleware(authMiddleware.requireAdmin())
            .addHandler(adminUserRoutes.router.call),
      );
    }

    // Client routes (admin auth required)
    final clientRoutes = ClientRoutes(
      clientService,
      logRepo,
      emailQueueService: _emailQueueService,
      serverDomain: config.serverDomain,
      vpnDaemonClient: vpnDaemonClient,
    );
    router.mount(
      '/api/v1/clients',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(clientRoutes.router.call),
    );

    // Settings routes (admin auth required)
    final settingsRoutes = SettingsRoutes(
      adminRepo: adminRepo,
      apiKeyRepo: apiKeyRepo,
      emailSettingsRepo: emailSettingsRepo,
      serverConfigRepo: serverConfigRepo,
      emailService: _emailService!,
      emailQueueService: _emailQueueService!,
      keyService: keyService,
      logRepo: logRepo,
    );
    router.mount(
      '/api/v1/admin/settings',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(settingsRoutes.router.call),
    );

    // Enrollment routes (some require device auth)
    final enrollmentRoutes = EnrollmentRoutes(
      clientService,
      logRepo,
      redis: _redis,
      jwtSecret: config.jwtSecret,
      clientRepo: clientRepo,
      enableTokenExpiration: config.enableTokenExpiration,
      vpnDaemonClient: vpnDaemonClient,
      deviceAuthMiddleware: authMiddleware.requireDevice(),
    );
    router.mount('/api/v1/enrollment', enrollmentRoutes.router.call);

    // Update routes - public endpoints (check, manifest, download)
    final updateRoutes = UpdateRoutes(_database!);
    router.mount('/api/v1/updates', updateRoutes.router.call);

    // Update routes - admin endpoints (release management)
    router.mount(
      '/api/v1/updates/releases',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(updateRoutes.adminRouter.call),
    );

    // Log routes (admin auth required)
    final logRoutes = LogRoutes(logRepo);
    router.mount(
      '/api/v1/logs',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(logRoutes.router.call),
    );

    // Dashboard routes (admin auth required)
    final dashboardRoutes = DashboardRoutes(
      clientRepo: clientRepo,
      logRepo: logRepo,
      redis: _redis!,
    );
    router.mount(
      '/api/v1/dashboard',
      Pipeline()
          .addMiddleware(authMiddleware.requireAdmin())
          .addHandler(dashboardRoutes.router.call),
    );

    // WebSocket routes for real-time dashboard updates
    // Note: WebSocket upgrades bypass normal middleware, so auth is handled in the handler
    router.mount('/api/v1/ws', _wsRoutes!.router.call);

    // Build handler with middleware
    // Use '*' for CORS in development - browsers don't support multiple origins
    final handler = Pipeline()
        .addMiddleware(logRequests())
        .addMiddleware(maxBodySize()) // 5MB default limit for DoS protection
        .addMiddleware(corsHeaders(
          headers: {
            ACCESS_CONTROL_ALLOW_ORIGIN: '*',
            ACCESS_CONTROL_ALLOW_METHODS: 'GET, POST, PUT, DELETE, PATCH, OPTIONS',
            ACCESS_CONTROL_ALLOW_HEADERS: 'Origin, Content-Type, Authorization',
          },
        ))
        .addMiddleware(requestLogger())
        .addHandler(router.call);

    // Start server
    _server = await shelf_io.serve(
      handler,
      config.host,
      config.port,
    );

    _log.info('Server running on http://${config.host}:${config.port}');
  }

  Future<void> stop() async {
    _cleanupService?.dispose();
    _emailQueueService?.stopProcessor();
    _wsRoutes?.dispose();
    await _redis?.close();
    await _server?.close();
    await _database?.close();
    _log.info('Server stopped');
  }

  /// Auto-start VPN tunnel, retrying if daemon isn't ready yet (Docker startup race)
  void _autoStartVpnTunnel(
    VpnDaemonClient vpnDaemonClient,
    ServerConfigRepository serverConfigRepo,
    ClientRepository clientRepo,
    KeyService keyService,
    ConfigGeneratorService configGenerator,
  ) async {
    // Retry up to 6 times with 5-second delays (30 seconds total)
    for (var attempt = 1; attempt <= 6; attempt++) {
      try {
        if (!vpnDaemonClient.isConnected) {
          await vpnDaemonClient.connect();
          _log.info('VPN daemon client connected (attempt $attempt)');
        }

        final status = await vpnDaemonClient.getStatus();
        if (status['state'] != 'disconnected') {
          _log.info('VPN daemon already has active tunnel');
          return;
        }

        final sc = await serverConfigRepo.get();
        if (sc == null) {
          _log.info('No server config in database - VPN tunnel not started');
          return;
        }

        final privateKey = await keyService.decryptPrivateKey(sc.privateKeyEnc);
        final activeClients = await clientRepo.listActive();
        final peers = activeClients.map((c) => PeerConfig(
          publicKey: c.publicKey,
          allowedIps: ['${c.assignedIp}/32'],
          presharedKey: c.presharedKey,
        )).toList();

        final wgConfig = configGenerator.generateServerConfig(
          privateKey: privateKey,
          address: sc.ipSubnet,
          listenPort: sc.listenPort,
          peers: peers,
          mtu: sc.mtu,
        );

        await vpnDaemonClient.startServer(wgConfig);
        _log.info('VPN server tunnel auto-started with ${peers.length} peers');
        return;
      } catch (e) {
        if (attempt < 6) {
          _log.info('VPN daemon not ready (attempt $attempt/6), retrying in 5s...');
          await Future.delayed(const Duration(seconds: 5));
        } else {
          _log.warning('Could not auto-start VPN tunnel after 6 attempts: $e');
        }
      }
    }
  }
}
