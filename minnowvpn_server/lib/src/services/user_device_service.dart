import 'dart:convert';

import 'package:logging/logging.dart';

import '../database/database.dart';
import '../models/client.dart';
import '../repositories/client_repository.dart';
import '../repositories/server_config_repository.dart';
import '../repositories/user_repository.dart';
import 'key_service.dart';
import 'vpn_daemon_client.dart';

/// Request for device provisioning during login
class DeviceProvisionRequest {
  final String hardwareId;
  final String? platform;
  final String? platformVersion;
  final String? clientVersion;
  final String? hostname;
  final String? publicKey; // Client-provided X25519 public key (base64)

  DeviceProvisionRequest({
    required this.hardwareId,
    this.platform,
    this.platformVersion,
    this.clientVersion,
    this.hostname,
    this.publicKey,
  });

  factory DeviceProvisionRequest.fromJson(Map<String, dynamic> json) {
    return DeviceProvisionRequest(
      hardwareId: json['hardware_id'] as String,
      platform: json['platform'] as String?,
      platformVersion: json['platform_version'] as String?,
      clientVersion: json['client_version'] as String?,
      hostname: json['hostname'] as String?,
      publicKey: json['public_key'] as String?,
    );
  }
}

/// Result of device provisioning
class DeviceProvisionResult {
  final bool success;
  final Client? device;
  final bool isNewDevice;
  final String? wireguardConfig;
  final String? errorCode;
  final String? errorMessage;

  DeviceProvisionResult.success({
    required this.device,
    required this.isNewDevice,
    this.wireguardConfig,
  })  : success = true,
        errorCode = null,
        errorMessage = null;

  DeviceProvisionResult.failure({
    required this.errorCode,
    required this.errorMessage,
  })  : success = false,
        device = null,
        isNewDevice = false,
        wireguardConfig = null;
}

/// Service for user device auto-provisioning
class UserDeviceService {
  final ClientRepository clientRepo;
  final UserRepository userRepo;
  final ServerConfigRepository serverConfigRepo;
  final KeyService keyService;
  final Database db;
  final VpnDaemonClient? vpnDaemonClient;

  final _log = Logger('UserDeviceService');

  UserDeviceService({
    required this.clientRepo,
    required this.userRepo,
    required this.serverConfigRepo,
    required this.keyService,
    required this.db,
    this.vpnDaemonClient,
  });

  /// Provision a device for a user during login
  /// Uses atomic upsert to prevent race conditions
  Future<DeviceProvisionResult> provisionDevice({
    required String userId,
    required DeviceProvisionRequest deviceInfo,
    bool generateConfig = true,
  }) async {
    try {
      // Check device limit before attempting to create
      final hasReachedLimit = await userRepo.hasReachedDeviceLimit(userId);

      // First, check if device already exists for this user
      final existingDevice = await clientRepo.getByUserAndHardwareId(
        userId,
        deviceInfo.hardwareId,
      );

      if (existingDevice != null) {
        // Device exists - update last seen
        await clientRepo.updateLastSeen(existingDevice.id);

        // If client sent a new public key (re-login with fresh keys), update it
        if (deviceInfo.publicKey != null &&
            deviceInfo.publicKey != existingDevice.publicKey) {
          _log.info('Updating public key for device ${existingDevice.id} (re-login)');
          return await _regenerateKeysForDevice(
            existingDevice,
            generateConfig,
            newPublicKey: deviceInfo.publicKey,
          );
        }

        // Check if keys are expired and need regeneration
        if (existingDevice.isKeyExpired) {
          return await _regenerateKeysForDevice(
            existingDevice,
            generateConfig,
            newPublicKey: deviceInfo.publicKey,
          );
        }

        // Generate config if requested
        String? config;
        if (generateConfig && existingDevice.isApproved) {
          config = await _generateWireGuardConfig(existingDevice);
        }

        return DeviceProvisionResult.success(
          device: existingDevice,
          isNewDevice: false,
          wireguardConfig: config,
        );
      }

      // Not found under current user — check if the same hardware_id exists under
      // a different user (e.g. device switched from local account to SSO account).
      // If found, reassign it to the current user instead of creating a duplicate.
      final crossUserDevice =
          await clientRepo.getByHardwareId(deviceInfo.hardwareId);
      if (crossUserDevice != null) {
        _log.info(
          'hardware_id ${deviceInfo.hardwareId} found under user '
          '${crossUserDevice.userId} — reassigning to $userId',
        );
        return await _reassignDevice(
          crossUserDevice,
          userId: userId,
          deviceInfo: deviceInfo,
          generateConfig: generateConfig,
        );
      }

      // Device doesn't exist anywhere - check limit before creating
      if (hasReachedLimit) {
        return DeviceProvisionResult.failure(
          errorCode: 'DEVICE_LIMIT_EXCEEDED',
          errorMessage: 'Maximum devices reached. Remove a device first.',
        );
      }

      // Create new device
      return await _createNewDevice(
        userId: userId,
        deviceInfo: deviceInfo,
        generateConfig: generateConfig,
      );
    } catch (e, stack) {
      _log.severe('Device provisioning failed', e, stack);
      return DeviceProvisionResult.failure(
        errorCode: 'PROVISIONING_FAILED',
        errorMessage: 'Failed to provision device',
      );
    }
  }

  /// Reassign an existing device (from another user) to the current user.
  /// Keeps the same assigned IP. Updates keys if the client sent a new public key.
  Future<DeviceProvisionResult> _reassignDevice(
    Client existing, {
    required String userId,
    required DeviceProvisionRequest deviceInfo,
    required bool generateConfig,
  }) async {
    String? newPublicKey;
    String? newPrivateKeyEnc;
    String? newPresharedKey;

    // If the client provides a new public key (fresh login generates new keypair),
    // validate and accept it so the WireGuard config stays in sync.
    if (deviceInfo.publicKey != null &&
        deviceInfo.publicKey != existing.publicKey) {
      try {
        final keyBytes = base64.decode(deviceInfo.publicKey!);
        if (keyBytes.length != 32) {
          return DeviceProvisionResult.failure(
            errorCode: 'INVALID_PUBLIC_KEY',
            errorMessage: 'Invalid public key: must be 32 bytes (X25519)',
          );
        }
      } catch (_) {
        return DeviceProvisionResult.failure(
          errorCode: 'INVALID_PUBLIC_KEY',
          errorMessage: 'Invalid public key: not valid base64',
        );
      }
      newPublicKey = deviceInfo.publicKey;
      newPrivateKeyEnc = ''; // Private key lives on client only
      newPresharedKey = await keyService.generatePresharedKey();
    }

    final reassigned = await clientRepo.reassignDeviceToUser(
      existing.id,
      newUserId: userId,
      hostname: deviceInfo.hostname,
      platform: deviceInfo.platform,
      platformVersion: deviceInfo.platformVersion,
      clientVersion: deviceInfo.clientVersion,
      newPublicKey: newPublicKey,
      newPrivateKeyEnc: newPrivateKeyEnc,
      newPresharedKey: newPresharedKey,
    );

    if (reassigned == null) {
      return DeviceProvisionResult.failure(
        errorCode: 'PROVISIONING_FAILED',
        errorMessage: 'Failed to reassign device',
      );
    }

    String? config;
    if (generateConfig && reassigned.isApproved) {
      config = await _generateWireGuardConfig(reassigned);
    }

    // isNewDevice=true when public key changed so the route handler syncs the
    // updated peer to the VPN daemon (new public key must be registered).
    return DeviceProvisionResult.success(
      device: reassigned,
      isNewDevice: newPublicKey != null,
      wireguardConfig: config,
    );
  }

  /// Create a new device for a user
  Future<DeviceProvisionResult> _createNewDevice({
    required String userId,
    required DeviceProvisionRequest deviceInfo,
    required bool generateConfig,
  }) async {
    // Get server config for subnet
    final serverConfig = await serverConfigRepo.get();
    if (serverConfig == null) {
      return DeviceProvisionResult.failure(
        errorCode: 'SERVER_NOT_CONFIGURED',
        errorMessage: 'VPN server configuration not initialized',
      );
    }

    // Generate or use client-provided WireGuard keys
    String publicKey;
    String privateKeyEnc;
    if (deviceInfo.publicKey != null) {
      // Validate client-provided public key: must be valid base64, exactly 32 bytes
      try {
        final keyBytes = base64.decode(deviceInfo.publicKey!);
        if (keyBytes.length != 32) {
          return DeviceProvisionResult.failure(
            errorCode: 'INVALID_PUBLIC_KEY',
            errorMessage: 'Invalid public key: must be 32 bytes (X25519)',
          );
        }
      } catch (e) {
        return DeviceProvisionResult.failure(
          errorCode: 'INVALID_PUBLIC_KEY',
          errorMessage: 'Invalid public key: not valid base64',
        );
      }
      // Client provided their own public key — private key stays on client
      publicKey = deviceInfo.publicKey!;
      privateKeyEnc = ''; // Empty — private key never leaves the client device
    } else {
      // Legacy flow: server generates everything
      final (privKey, pubKey) = await keyService.generateKeyPair();
      publicKey = pubKey;
      privateKeyEnc = await keyService.encryptPrivateKey(privKey);
    }
    final presharedKey = await keyService.generatePresharedKey();

    // Get next available IP address
    String assignedIp;
    try {
      assignedIp = await clientRepo.getNextAvailableIp(serverConfig.ipSubnet);
    } catch (e) {
      return DeviceProvisionResult.failure(
        errorCode: 'CAPACITY_EXCEEDED',
        errorMessage: 'VPN capacity reached. Contact administrator.',
      );
    }

    // Get user for device name
    final user = await userRepo.getById(userId);
    final deviceName = deviceInfo.hostname ??
        '${user?.name ?? user?.email ?? 'User'}\'s Device';

    // Calculate key expiry if enabled (TODO: get from device_settings)
    // For now, keys don't expire by default
    DateTime? keyExpiresAt;

    // Determine approval status (TODO: check device_settings for approval_required)
    // For now, auto-approve all devices
    const approvalStatus = 'auto_approved';

    // Use upsert to handle race conditions
    final result = await clientRepo.upsertUserDevice(
      userId: userId,
      hardwareId: deviceInfo.hardwareId,
      name: deviceName,
      platform: deviceInfo.platform,
      platformVersion: deviceInfo.platformVersion,
      clientVersion: deviceInfo.clientVersion,
      publicKey: publicKey,
      privateKeyEnc: privateKeyEnc,
      presharedKey: presharedKey,
      assignedIp: assignedIp,
      allowedIps: ['0.0.0.0/0'], // Allow all traffic through VPN
      keyExpiresAt: keyExpiresAt,
      approvalStatus: approvalStatus,
    );

    // Generate config if requested and device is approved
    String? config;
    if (generateConfig && result.client.isApproved) {
      config = await _generateWireGuardConfig(result.client);
    }

    return DeviceProvisionResult.success(
      device: result.client,
      isNewDevice: result.isNew,
      wireguardConfig: config,
    );
  }

  /// Regenerate keys for a device with expired keys.
  /// For client-key devices, [newPublicKey] must be provided (from re-login).
  Future<DeviceProvisionResult> _regenerateKeysForDevice(
    Client device,
    bool generateConfig, {
    String? newPublicKey,
  }) async {
    String publicKey;
    String privateKeyEnc;

    if (device.privateKeyEnc.isEmpty) {
      // Client-key model: server doesn't hold the private key
      if (newPublicKey == null) {
        // No fresh key provided (e.g. config refresh, not a login)
        return DeviceProvisionResult.failure(
          errorCode: 'CLIENT_KEY_EXPIRED',
          errorMessage:
              'Device keys have expired. Please sign in again to generate new keys.',
        );
      }
      // Validate the new public key
      try {
        final keyBytes = base64.decode(newPublicKey);
        if (keyBytes.length != 32) {
          return DeviceProvisionResult.failure(
            errorCode: 'INVALID_PUBLIC_KEY',
            errorMessage: 'Invalid public key: must be 32 bytes (X25519)',
          );
        }
      } catch (e) {
        return DeviceProvisionResult.failure(
          errorCode: 'INVALID_PUBLIC_KEY',
          errorMessage: 'Invalid public key: not valid base64',
        );
      }
      // Accept the fresh client-provided key
      publicKey = newPublicKey;
      privateKeyEnc = '';
    } else {
      // Server-key model: generate new keypair server-side
      final (privKey, pubKey) = await keyService.generateKeyPair();
      publicKey = pubKey;
      privateKeyEnc = await keyService.encryptPrivateKey(privKey);
    }

    final presharedKey = await keyService.generatePresharedKey();

    // Calculate new key expiry (TODO: get from device_settings)
    DateTime? keyExpiresAt;

    final updatedDevice = await clientRepo.updateKeysAndResetExpiry(
      device.id,
      publicKey: publicKey,
      privateKeyEnc: privateKeyEnc,
      presharedKey: presharedKey,
      keyExpiresAt: keyExpiresAt,
    );

    if (updatedDevice == null) {
      return DeviceProvisionResult.failure(
        errorCode: 'KEY_REGENERATION_FAILED',
        errorMessage: 'Failed to regenerate device keys',
      );
    }

    // Sync updated peer to VPN daemon (remove old key, add new key)
    if (vpnDaemonClient != null) {
      try {
        if (!vpnDaemonClient!.isConnected) {
          await vpnDaemonClient!.connect();
        }
        // Remove old peer and add new one with updated key
        try {
          await vpnDaemonClient!.removePeer(device.publicKey);
        } catch (_) {} // Old peer might not exist
        await vpnDaemonClient!.addPeer(
          publicKey: updatedDevice.publicKey,
          allowedIps: ['${updatedDevice.assignedIp}/32'],
          presharedKey: updatedDevice.presharedKey,
        );
        _log.info('Synced updated peer key to VPN daemon: ${updatedDevice.id}');
      } catch (e) {
        _log.warning('Could not sync updated peer to VPN daemon: $e');
      }
    }

    // Generate config if requested
    String? config;
    if (generateConfig && updatedDevice.isApproved) {
      config = await _generateWireGuardConfig(updatedDevice);
    }

    return DeviceProvisionResult.success(
      device: updatedDevice,
      isNewDevice: false,
      wireguardConfig: config,
    );
  }

  /// Generate WireGuard configuration for a device
  Future<String?> _generateWireGuardConfig(Client device) async {
    try {
      final serverConfig = await serverConfigRepo.get();
      if (serverConfig == null) return null;

      // Build config
      final config = StringBuffer();
      config.writeln('[Interface]');

      // Include private key only if server-generated (non-empty)
      // When client provides its own public key, privateKeyEnc is empty
      if (device.privateKeyEnc.isNotEmpty) {
        final privateKey = await keyService.decryptPrivateKey(device.privateKeyEnc);
        config.writeln('PrivateKey = $privateKey');
      }
      config.writeln('Address = ${device.assignedIp}/32');

      if (serverConfig.dnsServers != null && serverConfig.dnsServers!.isNotEmpty) {
        config.writeln('DNS = ${serverConfig.dnsServers!.join(', ')}');
      }

      config.writeln('MTU = ${serverConfig.mtu}');

      config.writeln();
      config.writeln('[Peer]');
      config.writeln('PublicKey = ${serverConfig.publicKey}');

      if (device.presharedKey != null) {
        config.writeln('PresharedKey = ${device.presharedKey}');
      }

      config.writeln('AllowedIPs = ${device.allowedIps.join(', ')}');
      config.writeln('Endpoint = ${serverConfig.endpoint}');
      config.writeln('PersistentKeepalive = 25');

      return config.toString();
    } catch (e) {
      _log.warning('Failed to generate WireGuard config: $e');
      return null;
    }
  }
}
