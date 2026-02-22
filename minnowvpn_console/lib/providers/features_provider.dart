import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/api_service.dart';

/// Provider for server feature flags
/// Caches the result to avoid repeated API calls
final featuresProvider = FutureProvider<ServerFeatures>((ref) async {
  final api = ref.read(apiServiceProvider);
  final features = await api.getFeatures();
  return ServerFeatures.fromMap(features);
});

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
}
