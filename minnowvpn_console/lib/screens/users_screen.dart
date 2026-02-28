import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:data_table_2/data_table_2.dart';

import '../config/theme.dart';
import '../providers/features_provider.dart';
import '../providers/users_provider.dart';

class UsersScreen extends ConsumerStatefulWidget {
  const UsersScreen({super.key});

  @override
  ConsumerState<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends ConsumerState<UsersScreen> {
  final _searchController = TextEditingController();
  String _statusFilter = 'all';
  Timer? _debounceTimer;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final featuresAsync = ref.watch(featuresProvider);
    final userAuthEnabled = featuresAsync.whenOrNull(data: (f) => f.userAuthEnabled) ?? false;

    // Show message if user auth feature is disabled
    if (!featuresAsync.isLoading && !userAuthEnabled) {
      return Scaffold(
        appBar: AppBar(title: const Text('Users')),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.people_outline, size: 64, color: Colors.grey[600]),
              const SizedBox(height: 16),
              Text(
                'User Management Unavailable',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                'Enable User Authentication in Settings → Feature Flags to manage VPN users.',
                style: TextStyle(color: Colors.grey[600]),
              ),
            ],
          ),
        ),
      );
    }

    final usersAsync = ref.watch(usersProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Users'),
        actions: [
          FilledButton.icon(
            onPressed: () => _showCreateUserDialog(context),
            icon: const Icon(Icons.add),
            label: const Text('Add User'),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            // Filters row
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _searchController,
                    decoration: const InputDecoration(
                      hintText: 'Search users...',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) {
                      // Debounce search to prevent excessive API calls
                      _debounceTimer?.cancel();
                      _debounceTimer = Timer(const Duration(milliseconds: 300), () {
                        ref.read(usersProvider.notifier).search(value);
                      });
                    },
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 200,
                  child: DropdownButtonFormField<String>(
                    initialValue: _statusFilter,
                    decoration: const InputDecoration(
                      labelText: 'Status',
                    ),
                    items: const [
                      DropdownMenuItem(value: 'all', child: Text('All')),
                      DropdownMenuItem(value: 'active', child: Text('Active')),
                      DropdownMenuItem(value: 'pending', child: Text('Pending')),
                      DropdownMenuItem(value: 'disabled', child: Text('Disabled')),
                      DropdownMenuItem(value: 'locked', child: Text('Locked')),
                    ],
                    onChanged: (value) {
                      setState(() => _statusFilter = value ?? 'all');
                      ref.read(usersProvider.notifier).filterByStatus(value);
                    },
                  ),
                ),
                const SizedBox(width: 16),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Refresh',
                  onPressed: () {
                    ref.read(usersProvider.notifier).refresh();
                  },
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Data table
            Expanded(
              child: Card(
                child: usersAsync.when(
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (error, stack) => Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.error_outline, size: 48, color: AppTheme.error),
                        const SizedBox(height: 16),
                        Text('Error loading users: $error'),
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: () => ref.read(usersProvider.notifier).refresh(),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                  data: (users) => MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: DataTable2(
                      columnSpacing: 12,
                      horizontalMargin: 12,
                      minWidth: 900,
                      dataRowColor: WidgetStateProperty.resolveWith<Color?>((states) {
                        if (states.contains(WidgetState.hovered)) {
                          return Theme.of(context).colorScheme.primary.withValues(alpha: 0.08);
                        }
                        return null;
                      }),
                      columns: const [
                        DataColumn2(label: Text('Status'), size: ColumnSize.S),
                        DataColumn2(label: Text('Email'), size: ColumnSize.L),
                        DataColumn2(label: Text('Name'), size: ColumnSize.M),
                        DataColumn2(label: Text('Devices'), size: ColumnSize.S),
                        DataColumn2(label: Text('SSO'), size: ColumnSize.S),
                        DataColumn2(label: Text('Last Login'), size: ColumnSize.M),
                        DataColumn2(label: Text('Actions'), size: ColumnSize.L),
                      ],
                      rows: users.map((user) {
                        return DataRow2(
                          onTap: () => context.go('/users/${user.id}'),
                          cells: [
                            DataCell(_UserStatusIndicator(user: user)),
                            DataCell(Text(user.email)),
                            DataCell(Text(user.name ?? '-')),
                            DataCell(Text('${user.deviceCount} / ${user.deviceLimit}')),
                            DataCell(_SsoProviderBadge(provider: user.ssoProvider)),
                            DataCell(Text(_formatLastLogin(user.lastLoginAt))),
                            DataCell(
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (user.status == 'active')
                                    IconButton(
                                      icon: const Icon(Icons.block, size: 18),
                                      tooltip: 'Disable',
                                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                      padding: EdgeInsets.zero,
                                      onPressed: () => _confirmDisable(context, user),
                                    )
                                  else if (user.status == 'disabled' || user.status == 'pending')
                                    IconButton(
                                      icon: const Icon(Icons.check_circle, size: 18),
                                      tooltip: 'Enable',
                                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                      padding: EdgeInsets.zero,
                                      onPressed: () => _enableUser(user),
                                    ),
                                  if (user.isLocked)
                                    IconButton(
                                      icon: const Icon(Icons.lock_open, size: 18),
                                      tooltip: 'Unlock',
                                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                      padding: EdgeInsets.zero,
                                      onPressed: () => _unlockUser(user),
                                    ),
                                  IconButton(
                                    icon: const Icon(Icons.logout, size: 18),
                                    tooltip: 'Logout All Sessions',
                                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                    padding: EdgeInsets.zero,
                                    onPressed: () => _confirmLogoutAll(context, user),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, size: 18),
                                    tooltip: 'Delete',
                                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                    padding: EdgeInsets.zero,
                                    onPressed: () => _confirmDelete(context, user),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatLastLogin(DateTime? lastLogin) {
    if (lastLogin == null) return 'Never';

    final now = DateTime.now();
    final diff = now.difference(lastLogin);

    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';

    return '${lastLogin.month}/${lastLogin.day}/${lastLogin.year}';
  }

  void _showCreateUserDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => const CreateUserDialog(),
    );
  }

  void _enableUser(User user) {
    ref.read(usersProvider.notifier).enableUser(user.id);
  }

  void _unlockUser(User user) {
    ref.read(usersProvider.notifier).unlockUser(user.id);
  }

  void _confirmDisable(BuildContext context, User user) {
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
            onPressed: () {
              ref.read(usersProvider.notifier).disableUser(user.id);
              Navigator.of(context).pop();
            },
            style: FilledButton.styleFrom(backgroundColor: AppTheme.warning),
            child: const Text('Disable'),
          ),
        ],
      ),
    );
  }

  void _confirmLogoutAll(BuildContext context, User user) {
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
            onPressed: () {
              ref.read(usersProvider.notifier).logoutAllSessions(user.id);
              Navigator.of(context).pop();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('All sessions revoked')),
              );
            },
            child: const Text('Logout All'),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(BuildContext context, User user) {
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
            onPressed: () {
              ref.read(usersProvider.notifier).deleteUser(user.id);
              Navigator.of(context).pop();
            },
            style: FilledButton.styleFrom(backgroundColor: AppTheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}

// User status indicator with lock icon
class _UserStatusIndicator extends StatelessWidget {
  final User user;

  const _UserStatusIndicator({required this.user});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: _getStatusColor(user.status),
            shape: BoxShape.circle,
          ),
        ),
        if (user.isLocked)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Tooltip(
              message: 'Account locked until ${_formatLockedUntil(user.lockedUntil)}',
              child: Icon(
                Icons.lock,
                size: 16,
                color: AppTheme.error,
              ),
            ),
          ),
      ],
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

  String _formatLockedUntil(DateTime? lockedUntil) {
    if (lockedUntil == null) return 'Unknown';
    final diff = lockedUntil.difference(DateTime.now());
    if (diff.inMinutes < 1) return 'less than a minute';
    if (diff.inMinutes < 60) return '${diff.inMinutes} minutes';
    return '${diff.inHours} hours';
  }
}

// SSO provider badge
class _SsoProviderBadge extends StatelessWidget {
  final String? provider;

  const _SsoProviderBadge({this.provider});

  @override
  Widget build(BuildContext context) {
    if (provider == null) return const Text('-');

    IconData icon;
    String label;
    switch (provider!.toLowerCase()) {
      case 'google':
        icon = Icons.g_mobiledata;
        label = 'Google';
        break;
      case 'azure':
        icon = Icons.cloud;
        label = 'Azure';
        break;
      case 'okta':
        icon = Icons.security;
        label = 'Okta';
        break;
      default:
        icon = Icons.vpn_key;
        label = provider!;
    }

    return Tooltip(
      message: 'Linked via $label SSO',
      child: Icon(icon, size: 18, color: Colors.grey[600]),
    );
  }
}

// Create User Dialog
class CreateUserDialog extends ConsumerStatefulWidget {
  const CreateUserDialog({super.key});

  @override
  ConsumerState<CreateUserDialog> createState() => _CreateUserDialogState();
}

class _CreateUserDialogState extends ConsumerState<CreateUserDialog> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _nameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _deviceLimitController = TextEditingController(text: '5');
  // Invite email not yet implemented - password required for now
  final bool _sendInvite = false;
  bool _isLoading = false;
  bool _obscurePassword = true;

  @override
  void dispose() {
    _emailController.dispose();
    _nameController.dispose();
    _passwordController.dispose();
    _deviceLimitController.dispose();
    super.dispose();
  }

  Future<void> _createUser() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      await ref.read(usersProvider.notifier).createUser(
            email: _emailController.text.trim(),
            name: _nameController.text.trim().isEmpty ? null : _nameController.text.trim(),
            password: _sendInvite ? null : _passwordController.text,
            deviceLimit: int.tryParse(_deviceLimitController.text) ?? 5,
            sendInvite: _sendInvite,
          );
      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('User created')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error creating user: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create New User'),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _emailController,
                decoration: const InputDecoration(
                  labelText: 'Email *',
                  hintText: 'user@example.com',
                ),
                keyboardType: TextInputType.emailAddress,
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Email is required';
                  }
                  if (!value.contains('@') || !value.contains('.')) {
                    return 'Invalid email format';
                  }
                  if (value.length > 254) {
                    return 'Email too long (max 254 characters)';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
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
              const SizedBox(height: 16),
              CheckboxListTile(
                title: const Text('Send invite email'),
                subtitle: const Text('Coming soon - password required for now'),
                value: _sendInvite,
                onChanged: null, // Disabled until invite email is implemented
                contentPadding: EdgeInsets.zero,
              ),
              // Show password field when NOT sending invite
              if (!_sendInvite) ...[
                const SizedBox(height: 8),
                TextFormField(
                  controller: _passwordController,
                  decoration: InputDecoration(
                    labelText: 'Password *',
                    hintText: 'Set initial password',
                    suffixIcon: IconButton(
                      icon: Icon(_obscurePassword ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                  obscureText: _obscurePassword,
                  validator: (value) {
                    if (!_sendInvite) {
                      if (value == null || value.isEmpty) {
                        return 'Password is required';
                      }
                      if (value.length < 8) {
                        return 'Password must be at least 8 characters';
                      }
                      if (value.length > 128) {
                        return 'Password must be at most 128 characters';
                      }
                    }
                    return null;
                  },
                ),
              ],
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
          onPressed: _isLoading ? null : _createUser,
          child: _isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Create'),
        ),
      ],
    );
  }
}
