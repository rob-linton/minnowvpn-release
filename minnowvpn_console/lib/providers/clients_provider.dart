import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/client.dart';
import '../models/logs.dart';
import '../models/user.dart';
import '../providers/features_provider.dart';
import '../services/api_service.dart';

// Re-export Client, EnrollmentCode, SecurityAlerts, AuditLog, and ActiveClient for convenience
export '../models/client.dart';
export '../models/logs.dart' show AuditLog;
export '../services/api_service.dart' show EnrollmentCode, SecurityAlerts, ActiveClient;

// Clients list provider
final clientsProvider = StateNotifierProvider<ClientsNotifier, AsyncValue<List<Client>>>((ref) {
  return ClientsNotifier(ref);
});

class ClientsNotifier extends StateNotifier<AsyncValue<List<Client>>> {
  final Ref _ref;
  String? _searchQuery;
  String? _statusFilter;
  Timer? _autoRefreshTimer;

  ClientsNotifier(this._ref) : super(const AsyncValue.loading()) {
    _loadClients();
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _silentRefresh(),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadClients() async {
    state = const AsyncValue.loading();
    try {
      final api = _ref.read(apiServiceProvider);
      final clients = await api.getClients(
        search: _searchQuery,
        status: _statusFilter,
      );
      state = AsyncValue.data(clients);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  /// Silent refresh: no loading spinner, keeps previous data on error.
  /// Fetches both clients and active clients in parallel so bandwidth
  /// data stays current without triggering FutureProvider loading flash.
  Future<void> _silentRefresh() async {
    try {
      final api = _ref.read(apiServiceProvider);
      final clientsFuture = api.getClients(
        search: _searchQuery,
        status: _statusFilter,
      );
      final activeFuture = api.getActiveClients(limit: 100);

      final clients = await clientsFuture;
      final activeClients = await activeFuture;

      if (mounted) {
        state = AsyncValue.data(clients);
        _ref.read(_activeClientsCacheProvider.notifier).state = activeClients;
      }
    } catch (_) {
      // Keep previous data on error
    }
  }

  Future<void> refresh() async {
    _ref.read(_activeClientsCacheProvider.notifier).state = null;
    _ref.invalidate(activeClientsProvider);
    await _loadClients();
  }

  void search(String query) {
    _searchQuery = query.isEmpty ? null : query;
    _loadClients();
  }

  void filterByStatus(String? status) {
    _statusFilter = status == 'all' ? null : status;
    _loadClients();
  }

  Future<void> createClient({
    required String name,
    String? description,
    String? userEmail,
  }) async {
    final api = _ref.read(apiServiceProvider);
    await api.createClient(
      name: name,
      description: description,
      userEmail: userEmail,
    );
    await _loadClients();
  }

  Future<void> updateClient(String id, {
    String? name,
    String? description,
    String? userEmail,
  }) async {
    final api = _ref.read(apiServiceProvider);
    await api.updateClient(
      id,
      name: name,
      description: description,
      userEmail: userEmail,
    );
    await _loadClients();
  }

  Future<void> deleteClient(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.deleteClient(id);
    await _loadClients();
  }

  Future<void> enableClient(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.enableClient(id);
    await _loadClients();
  }

  Future<void> disableClient(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.disableClient(id);
    await _loadClients();
  }

  Future<void> downloadConfig(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.downloadClientConfig(id);
  }
}

// Single client provider
final clientDetailProvider = FutureProvider.family<Client, String>((ref, id) async {
  final api = ref.read(apiServiceProvider);
  return api.getClient(id);
});

// QR code provider
final clientQrCodeProvider = FutureProvider.family<Uint8List, String>((ref, id) async {
  final api = ref.read(apiServiceProvider);
  return api.getClientQrCode(id);
});

// Enrollment code provider
final enrollmentCodeProvider = FutureProvider.family<EnrollmentCode?, String>((ref, clientId) async {
  final api = ref.read(apiServiceProvider);
  return api.getEnrollmentCode(clientId);
});

// Security alerts provider
final clientSecurityAlertsProvider = FutureProvider.family<SecurityAlerts, String>((ref, clientId) async {
  final api = ref.read(apiServiceProvider);
  return api.getSecurityAlerts(clientId);
});

// Client activity logs provider
final clientActivityProvider = FutureProvider.family<List<AuditLog>, String>((ref, clientId) async {
  final api = ref.read(apiServiceProvider);
  return api.getAuditLogs(
    resourceType: 'client',
    resourceId: clientId,
    limit: 10,
  );
});

// Client metrics provider (fetches from active clients and filters by ID)
final clientMetricsProvider = FutureProvider.family<ActiveClient?, String>((ref, clientId) async {
  final api = ref.read(apiServiceProvider);
  final activeClients = await api.getActiveClients(limit: 100);
  // Find the client in active clients list
  try {
    return activeClients.firstWhere((c) => c.id == clientId);
  } catch (_) {
    return null; // Client not in active list (offline)
  }
});

// Active clients provider (fetches all currently online clients)
final activeClientsProvider = FutureProvider<List<ActiveClient>>((ref) async {
  final api = ref.read(apiServiceProvider);
  return api.getActiveClients(limit: 100);
});

/// Silent active clients cache — updated by auto-refresh without loading flash.
/// null = not yet cached, fall back to activeClientsProvider.
final _activeClientsCacheProvider = StateProvider<List<ActiveClient>?>((ref) => null);

// ═══════════════════════════════════════════════════════════════════
// GROUPED CLIENTS
// ═══════════════════════════════════════════════════════════════════

/// Client with merged bandwidth data from Redis
class ClientWithBandwidth {
  final Client client;
  final int bytesSent;
  final int bytesReceived;
  final bool isOnline;

  const ClientWithBandwidth({
    required this.client,
    this.bytesSent = 0,
    this.bytesReceived = 0,
    this.isOnline = false,
  });
}

/// A group of clients belonging to a user (or unassigned)
class ClientGroup {
  final String? userId;
  final String? userName;
  final String? userEmail;
  final int? deviceLimit;
  final int totalBytesSent;
  final int totalBytesReceived;
  final List<ClientWithBandwidth> clients;

  const ClientGroup({
    this.userId,
    this.userName,
    this.userEmail,
    this.deviceLimit,
    this.totalBytesSent = 0,
    this.totalBytesReceived = 0,
    this.clients = const [],
  });

  String get displayName => userName ?? userEmail ?? 'Unknown';
  int get deviceCount => clients.length;
  int get onlineCount => clients.where((c) => c.isOnline).length;
}

/// All clients grouped by user
class GroupedClients {
  final List<ClientGroup> userGroups;
  final ClientGroup unassigned;

  const GroupedClients({
    this.userGroups = const [],
    this.unassigned = const ClientGroup(),
  });

  int get totalClients =>
      userGroups.fold(0, (sum, g) => sum + g.deviceCount) + unassigned.deviceCount;
}

/// Unfiltered users provider for device limits (separate from usersProvider to avoid filter contamination)
final allUsersProvider = FutureProvider<List<User>>((ref) async {
  // Only fetch when user auth is enabled
  final featuresAsync = ref.watch(featuresProvider);
  final features = featuresAsync.valueOrNull;
  if (features == null || !features.userAuthEnabled) return [];

  final api = ref.read(apiServiceProvider);
  try {
    return await api.getUsers();
  } catch (_) {
    return []; // User auth routes may not be mounted
  }
});

/// Provider that groups clients by user and merges bandwidth data
final groupedClientsProvider = Provider<AsyncValue<GroupedClients>>((ref) {
  final clientsAsync = ref.watch(clientsProvider);
  final silentCache = ref.watch(_activeClientsCacheProvider);
  final activeAsync = ref.watch(activeClientsProvider);
  final usersAsync = ref.watch(allUsersProvider);

  return clientsAsync.when(
    loading: () => const AsyncValue.loading(),
    error: (e, st) => AsyncValue.error(e, st),
    data: (clients) {
      // Prefer silent cache (updated without loading flash),
      // fall back to FutureProvider for initial load
      final activeClients = silentCache ?? activeAsync.valueOrNull ?? [];
      final activeMap = <String, ActiveClient>{};
      for (final ac in activeClients) {
        activeMap[ac.id] = ac;
      }

      // Build user lookup for device limits
      final users = usersAsync.valueOrNull ?? [];
      final userMap = <String, User>{};
      for (final user in users) {
        userMap[user.id] = user;
      }

      // Merge bandwidth into clients
      final enriched = clients.map((client) {
        final ac = activeMap[client.id];
        return ClientWithBandwidth(
          client: client,
          bytesSent: ac?.bytesSent ?? 0,
          bytesReceived: ac?.bytesReceived ?? 0,
          isOnline: ac?.isOnline ?? false,
        );
      }).toList();

      // Group by userId
      final userGroupMap = <String, List<ClientWithBandwidth>>{};
      final unassignedList = <ClientWithBandwidth>[];

      for (final cwb in enriched) {
        final uid = cwb.client.userId;
        if (uid != null) {
          userGroupMap.putIfAbsent(uid, () => []).add(cwb);
        } else {
          unassignedList.add(cwb);
        }
      }

      // Build user groups
      final userGroups = userGroupMap.entries.map((entry) {
        final uid = entry.key;
        final groupClients = entry.value;
        final user = userMap[uid];
        // Fall back to client-level user info if user data unavailable
        final firstClient = groupClients.first.client;

        return ClientGroup(
          userId: uid,
          userName: user?.name ?? firstClient.userName,
          userEmail: user?.email ?? firstClient.userEmail,
          deviceLimit: user?.deviceLimit,
          totalBytesSent: groupClients.fold(0, (sum, c) => sum + c.bytesSent),
          totalBytesReceived: groupClients.fold(0, (sum, c) => sum + c.bytesReceived),
          clients: groupClients,
        );
      }).toList();

      // Sort user groups alphabetically by display name
      userGroups.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));

      final unassigned = ClientGroup(
        totalBytesSent: unassignedList.fold(0, (sum, c) => sum + c.bytesSent),
        totalBytesReceived: unassignedList.fold(0, (sum, c) => sum + c.bytesReceived),
        clients: unassignedList,
      );

      return AsyncValue.data(GroupedClients(
        userGroups: userGroups,
        unassigned: unassigned,
      ));
    },
  );
});
