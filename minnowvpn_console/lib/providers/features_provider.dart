import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/api_service.dart';

/// Provider for server feature flags
/// Uses StateNotifier to support updating flags from Settings UI
final featuresProvider = StateNotifierProvider<FeaturesNotifier, AsyncValue<ServerFeatures>>((ref) {
  return FeaturesNotifier(ref);
});

class FeaturesNotifier extends StateNotifier<AsyncValue<ServerFeatures>> {
  final Ref _ref;

  FeaturesNotifier(this._ref) : super(const AsyncValue.loading()) {
    _loadFeatures();
  }

  Future<void> _loadFeatures() async {
    state = const AsyncValue.loading();
    try {
      final api = _ref.read(apiServiceProvider);
      final features = await api.getFeatures();
      state = AsyncValue.data(ServerFeatures.fromMap(features));
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> refresh() => _loadFeatures();

  Future<void> setFlag(String flag, bool enabled) async {
    final api = _ref.read(apiServiceProvider);
    final features = await api.setFeatureFlag(flag, enabled);
    state = AsyncValue.data(ServerFeatures.fromMap(features));
  }

  Future<void> updateAll(Map<String, bool> flags) async {
    final api = _ref.read(apiServiceProvider);
    final features = await api.updateFeatures(flags);
    state = AsyncValue.data(ServerFeatures.fromMap(features));
  }
}

/// Server feature flags
class ServerFeatures {
  final bool userAuthEnabled;
  final bool keyExpiryEnabled;
  final bool deviceApprovalEnabled;
  final bool magicDnsEnabled;

  const ServerFeatures({
    this.userAuthEnabled = false,
    this.keyExpiryEnabled = false,
    this.deviceApprovalEnabled = false,
    this.magicDnsEnabled = false,
  });

  factory ServerFeatures.fromMap(Map<String, bool> map) {
    return ServerFeatures(
      userAuthEnabled: map['user_auth_enabled'] ?? false,
      keyExpiryEnabled: map['key_expiry_enabled'] ?? false,
      deviceApprovalEnabled: map['device_approval_enabled'] ?? false,
      magicDnsEnabled: map['magic_dns_enabled'] ?? false,
    );
  }

  Map<String, bool> toMap() {
    return {
      'user_auth_enabled': userAuthEnabled,
      'key_expiry_enabled': keyExpiryEnabled,
      'device_approval_enabled': deviceApprovalEnabled,
      'magic_dns_enabled': magicDnsEnabled,
    };
  }
}
