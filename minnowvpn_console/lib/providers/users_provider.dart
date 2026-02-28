import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/client.dart';
import '../models/user.dart';
import '../services/api_service.dart';

// Re-export User for convenience
export '../models/user.dart';

// Users list provider
final usersProvider = StateNotifierProvider<UsersNotifier, AsyncValue<List<User>>>((ref) {
  return UsersNotifier(ref);
});

class UsersNotifier extends StateNotifier<AsyncValue<List<User>>> {
  final Ref _ref;
  String? _searchQuery;
  String? _statusFilter;
  bool? _lockedFilter;

  UsersNotifier(this._ref) : super(const AsyncValue.loading()) {
    _loadUsers();
  }

  Future<void> _loadUsers() async {
    state = const AsyncValue.loading();
    try {
      final api = _ref.read(apiServiceProvider);
      final users = await api.getUsers(
        search: _searchQuery,
        status: _statusFilter,
        locked: _lockedFilter,
      );
      state = AsyncValue.data(users);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> refresh() async {
    await _loadUsers();
  }

  void search(String query) {
    _searchQuery = query.isEmpty ? null : query;
    _loadUsers();
  }

  void filterByStatus(String? status) {
    if (status == 'locked') {
      // Special case: locked is a separate filter
      _statusFilter = null;
      _lockedFilter = true;
    } else {
      _statusFilter = status == 'all' ? null : status;
      _lockedFilter = null;
    }
    _loadUsers();
  }

  Future<User> createUser({
    required String email,
    String? name,
    String? password,
    int deviceLimit = 5,
    DateTime? expiresAt,
    bool sendInvite = false,
  }) async {
    final api = _ref.read(apiServiceProvider);
    final user = await api.createUser(
      email: email,
      name: name,
      password: password,
      deviceLimit: deviceLimit,
      expiresAt: expiresAt,
      sendInvite: sendInvite,
    );
    await _loadUsers();
    return user;
  }

  Future<User> updateUser(String id, {String? name, int? deviceLimit}) async {
    final api = _ref.read(apiServiceProvider);
    final user = await api.updateUser(id, name: name, deviceLimit: deviceLimit);
    await _loadUsers();
    return user;
  }

  Future<void> enableUser(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.enableUser(id);
    await _loadUsers();
  }

  Future<void> disableUser(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.disableUser(id);
    await _loadUsers();
  }

  Future<void> unlockUser(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.unlockUser(id);
    await _loadUsers();
  }

  Future<void> logoutAllSessions(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.logoutAllUserSessions(id);
    // No need to reload list - sessions don't affect list display
  }

  Future<void> deleteUser(String id) async {
    final api = _ref.read(apiServiceProvider);
    await api.deleteUser(id);
    await _loadUsers();
  }
}

// Single user detail provider
final userDetailProvider = FutureProvider.family<User, String>((ref, id) async {
  final api = ref.read(apiServiceProvider);
  return api.getUser(id);
});

// User's devices provider
final userDevicesProvider = FutureProvider.family<List<Client>, String>((ref, userId) async {
  final api = ref.read(apiServiceProvider);
  return api.getUserDevices(userId);
});
