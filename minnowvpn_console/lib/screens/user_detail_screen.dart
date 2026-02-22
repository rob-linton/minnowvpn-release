import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../config/theme.dart';
import '../providers/users_provider.dart';
import '../models/client.dart';

class UserDetailScreen extends ConsumerWidget {
  final String userId;

  const UserDetailScreen({super.key, required this.userId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userAsync = ref.watch(userDetailProvider(userId));

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go('/users'),
        ),
        title: const Text('User Details'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () => ref.refresh(userDetailProvider(userId)),
          ),
        ],
      ),
      body: userAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: AppTheme.error),
              const SizedBox(height: 16),
              Text('Error loading user: $error'),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => ref.refresh(userDetailProvider(userId)),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (user) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header card with status
              _HeaderCard(user: user, onRefresh: () => ref.refresh(userDetailProvider(userId))),
              const SizedBox(height: 24),

              // Info sections
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Account info
                    Expanded(child: _AccountInfoCard(user: user)),
                    const SizedBox(width: 16),
                    // Security info
                    Expanded(child: _SecurityInfoCard(user: user)),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // User's devices
              _UserDevicesCard(userId: userId),
              const SizedBox(height: 24),

              // Danger zone
              _DangerZoneCard(user: user),
            ],
          ),
        ),
      ),
    );
  }
}

// Header card with status and actions
class _HeaderCard extends ConsumerWidget {
  final User user;
  final VoidCallback onRefresh;

  const _HeaderCard({required this.user, required this.onRefresh});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _getStatusColor(user.status).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.person,
                size: 48,
                color: _getStatusColor(user.status),
              ),
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        user.displayName,
                        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                      const SizedBox(width: 12),
                      _buildStatusChip(context, user.status),
                      if (user.isLocked) ...[
                        const SizedBox(width: 8),
                        _buildLockChip(context),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    user.email,
                    style: TextStyle(color: Colors.grey[400]),
                  ),
                ],
              ),
            ),
            // Actions
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: () => _showEditDialog(context, ref),
                  icon: const Icon(Icons.edit),
                  label: const Text('Edit'),
                ),
                const SizedBox(width: 8),
                if (user.isLocked)
                  FilledButton.icon(
                    onPressed: () => _unlockUser(context, ref),
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Unlock'),
                    style: FilledButton.styleFrom(backgroundColor: AppTheme.warning),
                  )
                else if (user.status == 'active')
                  FilledButton.icon(
                    onPressed: () => _confirmDisable(context, ref),
                    icon: const Icon(Icons.block),
                    label: const Text('Disable'),
                    style: FilledButton.styleFrom(backgroundColor: AppTheme.warning),
                  )
                else
                  FilledButton.icon(
                    onPressed: () => _enableUser(context, ref),
                    icon: const Icon(Icons.check_circle),
                    label: const Text('Enable'),
                    style: FilledButton.styleFrom(backgroundColor: AppTheme.connected),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusChip(BuildContext context, String status) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: _getStatusColor(status).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: _getStatusColor(status),
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildLockChip(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lock, size: 12, color: AppTheme.error),
          const SizedBox(width: 4),
          Text(
            'LOCKED',
            style: TextStyle(
              color: AppTheme.error,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'active':
        return AppTheme.connected;
      case 'disabled':
        return AppTheme.disconnected;
      case 'pending':
        return AppTheme.warning;
      default:
        return Colors.grey;
    }
  }

  void _showEditDialog(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) => _EditUserDialog(user: user, onSaved: onRefresh),
    );
  }

  void _enableUser(BuildContext context, WidgetRef ref) async {
    await ref.read(usersProvider.notifier).enableUser(user.id);
    onRefresh();
  }

  void _unlockUser(BuildContext context, WidgetRef ref) async {
    await ref.read(usersProvider.notifier).unlockUser(user.id);
    onRefresh();
  }

  void _confirmDisable(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disable User'),
        content: Text(
          'Are you sure you want to disable "${user.displayName}"?\n\n'
          'This will immediately revoke all active sessions and prevent login.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(context).pop();
              await ref.read(usersProvider.notifier).disableUser(user.id);
              onRefresh();
            },
            style: FilledButton.styleFrom(backgroundColor: AppTheme.warning),
            child: const Text('Disable'),
          ),
        ],
      ),
    );
  }
}

// Account info card
class _AccountInfoCard extends StatelessWidget {
  final User user;

  const _AccountInfoCard({required this.user});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Account Information',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            _buildInfoRow(context, 'ID', user.id, copyable: true),
            _buildInfoRow(context, 'Email', user.email, copyable: true),
            _buildInfoRow(context, 'Name', user.name ?? '-'),
            _buildInfoRow(context, 'Status', user.status),
            _buildInfoRow(context, 'Device Limit', '${user.deviceLimit}'),
            _buildInfoRow(context, 'Devices Used', '${user.deviceCount}'),
            _buildInfoRow(context, 'Created', _formatDateTime(user.createdAt)),
            if (user.expiresAt != null)
              _buildInfoRow(context, 'Expires', _formatDateTime(user.expiresAt!)),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow(BuildContext context, String label, String value, {bool copyable = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(color: Colors.grey[500]),
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    value,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
                if (copyable && value != '-')
                  IconButton(
                    icon: const Icon(Icons.copy, size: 16),
                    tooltip: 'Copy',
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: value));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Copied to clipboard')),
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatDateTime(DateTime dt) {
    return '${dt.month}/${dt.day}/${dt.year} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }
}

// Security info card
class _SecurityInfoCard extends StatelessWidget {
  final User user;

  const _SecurityInfoCard({required this.user});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Security Information',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            _buildInfoRow(context, 'SSO Provider', user.ssoProvider ?? '-'),
            _buildInfoRow(context, 'Email Verified', user.emailVerifiedAt != null ? 'Yes' : 'No'),
            _buildInfoRow(context, 'Failed Logins', '${user.failedLoginAttempts}'),
            _buildInfoRow(
              context,
              'Account Locked',
              user.isLocked ? 'Yes (until ${_formatDateTime(user.lockedUntil!)})' : 'No',
              isWarning: user.isLocked,
            ),
            _buildInfoRow(context, 'Last Login', _formatLastLogin(user.lastLoginAt)),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow(BuildContext context, String label, String value, {bool isWarning = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(color: Colors.grey[500]),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: isWarning ? AppTheme.error : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatDateTime(DateTime dt) {
    return '${dt.month}/${dt.day}/${dt.year} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  String _formatLastLogin(DateTime? lastLogin) {
    if (lastLogin == null) return 'Never';

    final now = DateTime.now();
    final diff = now.difference(lastLogin);

    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';

    return _formatDateTime(lastLogin);
  }
}

// User devices card
class _UserDevicesCard extends ConsumerWidget {
  final String userId;

  const _UserDevicesCard({required this.userId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devicesAsync = ref.watch(userDevicesProvider(userId));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'User Devices',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            devicesAsync.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (error, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(Icons.error_outline, size: 32, color: AppTheme.error),
                      const SizedBox(height: 8),
                      Text(
                        'Error loading devices: $error',
                        style: TextStyle(color: Colors.grey[500]),
                      ),
                    ],
                  ),
                ),
              ),
              data: (devices) => devices.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          children: [
                            Icon(Icons.devices, size: 48, color: Colors.grey[700]),
                            const SizedBox(height: 16),
                            Text(
                              'No devices registered',
                              style: TextStyle(color: Colors.grey[500]),
                            ),
                          ],
                        ),
                      ),
                    )
                  : Column(
                      children: devices.map((device) => _buildDeviceItem(context, device)).toList(),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceItem(BuildContext context, Client device) {
    return InkWell(
      onTap: () => context.go('/clients/${device.id}'),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: _getStatusColor(device.status),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.name,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                  Text(
                    '${device.assignedIp} • ${device.platform ?? 'Unknown platform'}',
                    style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                  ),
                ],
              ),
            ),
            Text(
              _formatLastSeen(device.lastSeenAt),
              style: TextStyle(fontSize: 12, color: Colors.grey[500]),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, color: Colors.grey),
          ],
        ),
      ),
    );
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'active':
        return AppTheme.connected;
      case 'disabled':
        return AppTheme.disconnected;
      case 'pending':
        return AppTheme.warning;
      default:
        return Colors.grey;
    }
  }

  String _formatLastSeen(DateTime? lastSeen) {
    if (lastSeen == null) return 'Never';

    final now = DateTime.now();
    final diff = now.difference(lastSeen);

    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';

    return '${lastSeen.month}/${lastSeen.day}/${lastSeen.year}';
  }
}

// Danger zone card
class _DangerZoneCard extends ConsumerWidget {
  final User user;

  const _DangerZoneCard({required this.user});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Card(
      color: AppTheme.error.withValues(alpha: 0.05),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Danger Zone',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: AppTheme.error,
                  ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Logout All Sessions'),
                      Text(
                        'Immediately invalidate all active sessions. User will need to log in again.',
                        style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                      ),
                    ],
                  ),
                ),
                OutlinedButton(
                  onPressed: () => _confirmLogoutAll(context, ref),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.warning,
                  ),
                  child: const Text('Logout All'),
                ),
              ],
            ),
            const Divider(height: 32),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Delete User'),
                      Text(
                        'Permanently delete this user. Devices will become unassigned. This action cannot be undone.',
                        style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                      ),
                    ],
                  ),
                ),
                FilledButton(
                  onPressed: () => _confirmDelete(context, ref),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.error,
                  ),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _confirmLogoutAll(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Logout All Sessions'),
        content: Text(
          'This will immediately invalidate all sessions for "${user.displayName}".\n\n'
          'They will need to log in again on all devices.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(context).pop();
              await ref.read(usersProvider.notifier).logoutAllSessions(user.id);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('All sessions revoked')),
                );
              }
            },
            child: const Text('Logout All'),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete User'),
        content: Text(
          'Are you sure you want to delete "${user.displayName}"?\n\n'
          'This will:\n'
          '- Revoke all active sessions\n'
          '- Remove the user account\n'
          '- User\'s devices will become unassigned\n\n'
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(context).pop();
              await ref.read(usersProvider.notifier).deleteUser(user.id);
              if (context.mounted) {
                context.go('/users');
              }
            },
            style: FilledButton.styleFrom(backgroundColor: AppTheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}

// Edit user dialog
class _EditUserDialog extends ConsumerStatefulWidget {
  final User user;
  final VoidCallback onSaved;

  const _EditUserDialog({required this.user, required this.onSaved});

  @override
  ConsumerState<_EditUserDialog> createState() => _EditUserDialogState();
}

class _EditUserDialogState extends ConsumerState<_EditUserDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _deviceLimitController;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.user.name ?? '');
    _deviceLimitController = TextEditingController(text: widget.user.deviceLimit.toString());
  }

  @override
  void dispose() {
    _nameController.dispose();
    _deviceLimitController.dispose();
    super.dispose();
  }

  Future<void> _updateUser() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      await ref.read(usersProvider.notifier).updateUser(
            widget.user.id,
            name: _nameController.text.trim().isEmpty ? null : _nameController.text.trim(),
            deviceLimit: int.tryParse(_deviceLimitController.text),
          );
      if (mounted) {
        Navigator.of(context).pop();
        widget.onSaved();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('User updated successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error updating user: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit User'),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'John Doe',
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _deviceLimitController,
                decoration: const InputDecoration(
                  labelText: 'Device Limit',
                  hintText: '5',
                ),
                keyboardType: TextInputType.number,
                validator: (value) {
                  if (value == null || value.isEmpty) return null;
                  final limit = int.tryParse(value);
                  if (limit == null || limit < 1 || limit > 100) {
                    return 'Must be between 1 and 100';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isLoading ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _isLoading ? null : _updateUser,
          child: _isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save'),
        ),
      ],
    );
  }
}
