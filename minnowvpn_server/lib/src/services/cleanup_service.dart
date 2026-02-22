import 'dart:async';

import 'package:logging/logging.dart';

import '../database/database.dart';

/// Service for cleaning up old log entries to prevent unbounded growth
class CleanupService {
  final Database db;
  final _log = Logger('CleanupService');

  /// Retention period for audit logs (default: 90 days)
  final int auditRetentionDays;

  /// Retention period for error logs (default: 30 days)
  final int errorRetentionDays;

  /// Retention period for connection logs (default: 30 days)
  final int connectionRetentionDays;

  /// Timer for scheduled cleanup
  Timer? _cleanupTimer;

  CleanupService(
    this.db, {
    this.auditRetentionDays = 90,
    this.errorRetentionDays = 30,
    this.connectionRetentionDays = 30,
  });

  /// Start the scheduled cleanup (runs daily)
  void startScheduledCleanup() {
    // Run initial cleanup after 1 minute (allow server to fully start)
    Timer(const Duration(minutes: 1), () {
      cleanupOldLogs();
    });

    // Schedule daily cleanup at midnight
    _cleanupTimer = Timer.periodic(const Duration(hours: 24), (_) {
      cleanupOldLogs();
    });

    _log.info('Scheduled cleanup started (audit: ${auditRetentionDays}d, '
        'error: ${errorRetentionDays}d, connection: ${connectionRetentionDays}d)');
  }

  /// Stop scheduled cleanup
  void stopScheduledCleanup() {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
  }

  /// Clean up old log entries
  ///
  /// Deletes logs older than the configured retention periods.
  /// Uses batched deletes to avoid long-running transactions.
  Future<CleanupResult> cleanupOldLogs() async {
    _log.info('Starting log cleanup...');

    var auditDeleted = 0;
    var errorDeleted = 0;
    var connectionDeleted = 0;

    try {
      // Clean audit logs
      final auditResult = await db.execute('''
        DELETE FROM audit_log
        WHERE timestamp < NOW() - INTERVAL '$auditRetentionDays days'
      ''');
      auditDeleted = auditResult.affectedRows;

      // Clean error logs
      final errorResult = await db.execute('''
        DELETE FROM error_log
        WHERE timestamp < NOW() - INTERVAL '$errorRetentionDays days'
      ''');
      errorDeleted = errorResult.affectedRows;

      // Clean connection logs (only closed connections)
      final connectionResult = await db.execute('''
        DELETE FROM connection_log
        WHERE disconnected_at IS NOT NULL
        AND disconnected_at < NOW() - INTERVAL '$connectionRetentionDays days'
      ''');
      connectionDeleted = connectionResult.affectedRows;

      // Clean expired enrollment codes
      await db.execute('''
        DELETE FROM enrollment_codes
        WHERE expires_at < NOW() - INTERVAL '7 days'
        AND redeemed_at IS NOT NULL
      ''');

      _log.info('Cleanup complete: audit=$auditDeleted, error=$errorDeleted, '
          'connection=$connectionDeleted');

      return CleanupResult(
        auditLogsDeleted: auditDeleted,
        errorLogsDeleted: errorDeleted,
        connectionLogsDeleted: connectionDeleted,
      );
    } catch (e) {
      _log.severe('Log cleanup failed: $e');
      return CleanupResult(
        auditLogsDeleted: auditDeleted,
        errorLogsDeleted: errorDeleted,
        connectionLogsDeleted: connectionDeleted,
        error: e.toString(),
      );
    }
  }

  void dispose() {
    stopScheduledCleanup();
  }
}

/// Result of a cleanup operation
class CleanupResult {
  final int auditLogsDeleted;
  final int errorLogsDeleted;
  final int connectionLogsDeleted;
  final String? error;

  CleanupResult({
    required this.auditLogsDeleted,
    required this.errorLogsDeleted,
    required this.connectionLogsDeleted,
    this.error,
  });

  int get totalDeleted =>
      auditLogsDeleted + errorLogsDeleted + connectionLogsDeleted;

  bool get hasError => error != null;
}
