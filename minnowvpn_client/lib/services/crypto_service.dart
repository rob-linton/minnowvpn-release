import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// Service for client-side WireGuard key generation
class CryptoService {
  /// Generate X25519 keypair for WireGuard
  /// Returns base64-encoded private and public keys
  static Future<({String privateKey, String publicKey})> generateKeyPair() async {
    final algorithm = X25519();
    final keyPair = await algorithm.newKeyPair();
    final privateBytes = await keyPair.extractPrivateKeyBytes();
    final publicKey = await keyPair.extractPublicKey();
    return (
      privateKey: base64.encode(privateBytes),
      publicKey: base64.encode(publicKey.bytes),
    );
  }
}
