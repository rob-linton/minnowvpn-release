import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../config/theme.dart';
import '../providers/clients_provider.dart';
import '../providers/features_provider.dart';
import '../services/api_service.dart';

/// Sort options for clients within groups
enum ClientSortOption {
  name('Name'),
  lastSeen('Last Seen'),
  transferUp('Transfer (Upload)'),
  transferDown('Transfer (Download)');

  final String label;
  const ClientSortOption(this.label);
}

class ClientsScreen extends ConsumerStatefulWidget {
  const ClientsScreen({super.key});

  @override
  ConsumerState<ClientsScreen> createState() => _ClientsScreenState();
}

class _ClientsScreenState extends ConsumerState<ClientsScreen> {
  final _searchController = TextEditingController();
  String _statusFilter = 'all';
  ClientSortOption _sortOption = ClientSortOption.name;
  Timer? _debounceTimer;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final groupedAsync = ref.watch(groupedClientsProvider);
    final featuresAsync = ref.watch(featuresProvider);
    final userAuthEnabled = featuresAsync.valueOrNull?.userAuthEnabled ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Clients'),
        actions: [
          FilledButton.icon(
            onPressed: () => _showCreateClientDialog(context),
            icon: const Icon(Icons.add),
            label: const Text('Add Client'),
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
                  child: TextField(
                    controller: _searchController,
                    decoration: const InputDecoration(
                      hintText: 'Search clients...',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) {
                      _debounceTimer?.cancel();
                      _debounceTimer = Timer(const Duration(milliseconds: 300), () {
                        ref.read(clientsProvider.notifier).search(value);
                      });
                    },
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 160,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: _statusFilter,
                    decoration: const InputDecoration(
                      labelText: 'Status',
                    ),
                    items: const [
                      DropdownMenuItem(value: 'all', child: Text('All')),
                      DropdownMenuItem(value: 'active', child: Text('Active')),
                      DropdownMenuItem(value: 'disabled', child: Text('Disabled')),
                      DropdownMenuItem(value: 'pending', child: Text('Pending')),
                    ],
                    onChanged: (value) {
                      setState(() => _statusFilter = value ?? 'all');
                      ref.read(clientsProvider.notifier).filterByStatus(value);
                    },
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 160,
                  child: DropdownButtonFormField<ClientSortOption>(
                    isExpanded: true,
                    initialValue: _sortOption,
                    decoration: const InputDecoration(
                      labelText: 'Sort by',
                    ),
                    items: ClientSortOption.values.map((opt) =>
                      DropdownMenuItem(value: opt, child: Text(opt.label)),
                    ).toList(),
                    onChanged: (value) {
                      setState(() => _sortOption = value ?? ClientSortOption.name);
                    },
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Refresh',
                  onPressed: () {
                    ref.read(clientsProvider.notifier).refresh();
                  },
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Grouped client cards
            Expanded(
              child: groupedAsync.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (error, stack) => Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.error_outline, size: 48, color: AppTheme.error),
                      const SizedBox(height: 16),
                      Text('Error loading clients: $error'),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () => ref.read(clientsProvider.notifier).refresh(),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
                data: (grouped) {
                  final allGroups = <ClientGroup>[
                    ...grouped.userGroups,
                    if (grouped.unassigned.clients.isNotEmpty) grouped.unassigned,
                  ];

                  if (allGroups.isEmpty) {
                    return const Center(
                      child: Text('No clients found', style: TextStyle(color: Colors.grey)),
                    );
                  }

                  return ListView.builder(
                    itemCount: allGroups.length,
                    itemBuilder: (context, index) {
                      final group = allGroups[index];
                      final isUnassigned = group.userId == null;
                      return _ClientGroupCard(
                        group: group,
                        isUnassigned: isUnassigned,
                        sortOption: _sortOption,
                        userAuthEnabled: userAuthEnabled,
                        onEditClient: (client) => _showEditClientDialog(context, client),
                        onDownloadConfig: (id) => _downloadConfig(id),
                        onShowQrCode: (id) => _showQrCode(context, id),
                        onToggleStatus: (client) => _toggleClientStatus(client),
                        onDeleteClient: (client) => _confirmDelete(context, client),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showCreateClientDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => const CreateClientDialog(),
    );
  }

  void _showEditClientDialog(BuildContext context, Client client) {
    showDialog(
      context: context,
      builder: (context) => EditClientDialog(client: client),
    );
  }

  void _downloadConfig(String clientId) {
    ref.read(clientsProvider.notifier).downloadConfig(clientId);
  }

  void _showQrCode(BuildContext context, String clientId) {
    showDialog(
      context: context,
      builder: (context) => QrCodeDialog(clientId: clientId),
    );
  }

  void _toggleClientStatus(Client client) {
    if (client.status == 'active') {
      ref.read(clientsProvider.notifier).disableClient(client.id);
    } else {
      ref.read(clientsProvider.notifier).enableClient(client.id);
    }
  }

  void _confirmDelete(BuildContext context, Client client) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Client'),
        content: Text('Are you sure you want to delete "${client.name}"? This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(context).pop();
              try {
                await ref.read(clientsProvider.notifier).deleteClient(client.id);
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Failed to delete client: $e'),
                      backgroundColor: AppTheme.error,
                    ),
                  );
                }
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

// ═══════════════════════════════════════════════════════════════════
// CLIENT GROUP CARD
// ═══════════════════════════════════════════════════════════════════

class _ClientGroupCard extends StatelessWidget {
  final ClientGroup group;
  final bool isUnassigned;
  final ClientSortOption sortOption;
  final bool userAuthEnabled;
  final void Function(Client) onEditClient;
  final void Function(String) onDownloadConfig;
  final void Function(String) onShowQrCode;
  final void Function(Client) onToggleStatus;
  final void Function(Client) onDeleteClient;

  const _ClientGroupCard({
    required this.group,
    required this.isUnassigned,
    required this.sortOption,
    required this.userAuthEnabled,
    required this.onEditClient,
    required this.onDownloadConfig,
    required this.onShowQrCode,
    required this.onToggleStatus,
    required this.onDeleteClient,
  });

  List<ClientWithBandwidth> get _sortedClients {
    final clients = List<ClientWithBandwidth>.from(group.clients);
    switch (sortOption) {
      case ClientSortOption.name:
        clients.sort((a, b) => a.client.name.toLowerCase().compareTo(b.client.name.toLowerCase()));
      case ClientSortOption.lastSeen:
        clients.sort((a, b) {
          final aTime = a.client.lastSeenAt ?? DateTime(2000);
          final bTime = b.client.lastSeenAt ?? DateTime(2000);
          return bTime.compareTo(aTime); // Most recent first
        });
      case ClientSortOption.transferUp:
        clients.sort((a, b) => b.bytesSent.compareTo(a.bytesSent));
      case ClientSortOption.transferDown:
        clients.sort((a, b) => b.bytesReceived.compareTo(a.bytesReceived));
    }
    return clients;
  }

  @override
  Widget build(BuildContext context) {
    final sorted = _sortedClients;

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Group header
          _buildGroupHeader(context),
          // Client rows table
          if (sorted.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 24,
                horizontalMargin: 12,
                headingRowHeight: 40,
                dataRowMinHeight: 48,
                dataRowMaxHeight: 56,
                showCheckboxColumn: false,
                columns: const [
                  DataColumn(label: Text('Status')),
                  DataColumn(label: Text('Name')),
                  DataColumn(label: Text('IP Address')),
                  DataColumn(label: Text('Last Seen')),
                  DataColumn(label: Text('Transfer')),
                  DataColumn(label: Text('Actions')),
                ],
                rows: sorted.map((cwb) => _buildClientRow(context, cwb)).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGroupHeader(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      ),
      child: Row(
        children: [
          Icon(
            isUnassigned ? Icons.devices : Icons.person,
            size: 20,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          // User name (clickable if user auth enabled and has userId)
          if (!isUnassigned && userAuthEnabled && group.userId != null)
            InkWell(
              onTap: () => context.go('/users/${group.userId}'),
              child: Text(
                group.displayName,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                  color: theme.colorScheme.primary,
                  decoration: TextDecoration.underline,
                  decorationColor: theme.colorScheme.primary,
                ),
              ),
            )
          else
            Text(
              isUnassigned ? 'Unassigned Devices' : group.displayName,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
          // Email (if different from name)
          if (!isUnassigned && group.userEmail != null && group.userEmail != group.userName) ...[
            const SizedBox(width: 8),
            Text(
              '(${group.userEmail})',
              style: TextStyle(fontSize: 12, color: Colors.grey[500]),
            ),
          ],
          const SizedBox(width: 12),
          // Device count / limit
          _buildDeviceCountBadge(theme),
          const Spacer(),
          // Total bandwidth
          if (group.totalBytesSent > 0 || group.totalBytesReceived > 0)
            Text(
              'Total: ${_formatTransfer(group.totalBytesSent, group.totalBytesReceived)}',
              style: TextStyle(fontSize: 12, color: Colors.grey[500]),
            ),
        ],
      ),
    );
  }

  Widget _buildDeviceCountBadge(ThemeData theme) {
    final count = group.deviceCount;
    final limit = group.deviceLimit;
    final atLimit = limit != null && count >= limit;
    final nearLimit = limit != null && count >= (limit * 0.8).ceil();

    final color = atLimit
        ? AppTheme.error
        : nearLimit
            ? AppTheme.warning
            : Colors.grey[500]!;

    final text = limit != null ? '$count / $limit devices' : '$count device${count == 1 ? '' : 's'}';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w500),
      ),
    );
  }

  DataRow _buildClientRow(BuildContext context, ClientWithBandwidth cwb) {
    final client = cwb.client;

    return DataRow(
      onSelectChanged: (_) => context.go('/clients/${client.id}'),
      cells: [
        // Status + Online badge
        DataCell(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _StatusWithAlertIndicator(
                clientId: client.id,
                statusColor: client.status == 'active'
                    ? (cwb.isOnline ? AppTheme.connected : Colors.grey)
                    : _getStatusColor(client.status),
              ),
              const SizedBox(width: 6),
              _OnlineBadge(isOnline: cwb.isOnline),
            ],
          ),
        ),
        // Name with platform icon
        DataCell(
          Row(
            children: [
              Icon(
                _platformIcon(client.platform),
                size: 16,
                color: Colors.grey[500],
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(client.name, style: const TextStyle(fontWeight: FontWeight.w500)),
                    if (client.description != null)
                      Text(
                        client.description!,
                        style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // IP Address
        DataCell(Text(client.assignedIp)),
        // Last Seen
        DataCell(Text(_formatLastSeen(client.lastSeenAt))),
        // Transfer
        DataCell(
          cwb.isOnline && (cwb.bytesSent > 0 || cwb.bytesReceived > 0)
              ? Text(
                  _formatTransfer(cwb.bytesSent, cwb.bytesReceived),
                  style: const TextStyle(fontSize: 12),
                )
              : Text('\u2014', style: TextStyle(color: Colors.grey[400])),
        ),
        // Actions
        DataCell(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 18),
                tooltip: 'Edit',
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () => onEditClient(client),
              ),
              IconButton(
                icon: const Icon(Icons.download, size: 18),
                tooltip: 'Download Config',
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () => onDownloadConfig(client.id),
              ),
              IconButton(
                icon: const Icon(Icons.qr_code, size: 18),
                tooltip: 'Show QR Code',
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () => onShowQrCode(client.id),
              ),
              IconButton(
                icon: Icon(
                  client.status == 'active' ? Icons.block : Icons.check_circle,
                  size: 18,
                ),
                tooltip: client.status == 'active' ? 'Disable' : 'Enable',
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () => onToggleStatus(client),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 18),
                tooltip: 'Delete',
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () => onDeleteClient(client),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static Color _getStatusColor(String status) {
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

  static String _formatLastSeen(DateTime? lastSeen) {
    if (lastSeen == null) return 'Never';

    final now = DateTime.now();
    final diff = now.difference(lastSeen);

    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';

    return '${lastSeen.month}/${lastSeen.day}/${lastSeen.year}';
  }

  static String _formatTransfer(int bytesSent, int bytesReceived) {
    return '\u2191${DashboardStats.formatBytes(bytesSent)} \u2193${DashboardStats.formatBytes(bytesReceived)}';
  }

  static IconData _platformIcon(String? platform) {
    if (platform == null) return Icons.devices;
    final p = platform.toLowerCase();
    if (p.contains('mac') || p.contains('ios') || p.contains('apple')) return Icons.laptop_mac;
    if (p.contains('win')) return Icons.desktop_windows;
    if (p.contains('linux')) return Icons.computer;
    if (p.contains('android')) return Icons.phone_android;
    return Icons.devices;
  }
}

// ═══════════════════════════════════════════════════════════════════
// ONLINE BADGE
// ═══════════════════════════════════════════════════════════════════

class _OnlineBadge extends StatelessWidget {
  final bool isOnline;

  const _OnlineBadge({required this.isOnline});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isOnline
            ? AppTheme.connected.withValues(alpha: 0.1)
            : Colors.grey.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        isOnline ? 'Online' : 'Offline',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w500,
          color: isOnline ? AppTheme.connected : Colors.grey,
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// DIALOGS (unchanged)
// ═══════════════════════════════════════════════════════════════════

// Create Client Dialog
class CreateClientDialog extends ConsumerStatefulWidget {
  const CreateClientDialog({super.key});

  @override
  ConsumerState<CreateClientDialog> createState() => _CreateClientDialogState();
}

class _CreateClientDialogState extends ConsumerState<CreateClientDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _userEmailController = TextEditingController();
  bool _isLoading = false;

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _userEmailController.dispose();
    super.dispose();
  }

  Future<void> _createClient() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      await ref.read(clientsProvider.notifier).createClient(
        name: _nameController.text.trim(),
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        userEmail: _userEmailController.text.trim().isEmpty
            ? null
            : _userEmailController.text.trim(),
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error creating client: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create New Client'),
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
                  labelText: 'Name *',
                  hintText: 'e.g., laptop-john',
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Name is required';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _descriptionController,
                decoration: const InputDecoration(
                  labelText: 'Description',
                  hintText: 'Optional description',
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _userEmailController,
                decoration: const InputDecoration(
                  labelText: 'User Email',
                  hintText: 'user@example.com',
                ),
                keyboardType: TextInputType.emailAddress,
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
          onPressed: _isLoading ? null : _createClient,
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

// Edit Client Dialog
class EditClientDialog extends ConsumerStatefulWidget {
  final Client client;

  const EditClientDialog({super.key, required this.client});

  @override
  ConsumerState<EditClientDialog> createState() => _EditClientDialogState();
}

class _EditClientDialogState extends ConsumerState<EditClientDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _userEmailController;
  bool _isLoading = false;

  bool get _isUserOwned => widget.client.userId != null;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.client.name);
    _descriptionController = TextEditingController(text: widget.client.description ?? '');
    _userEmailController = TextEditingController(text: widget.client.userEmail ?? '');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _userEmailController.dispose();
    super.dispose();
  }

  Future<void> _updateClient() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      await ref.read(clientsProvider.notifier).updateClient(
        widget.client.id,
        name: _nameController.text.trim(),
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        userEmail: _isUserOwned
            ? null
            : (_userEmailController.text.trim().isEmpty
                ? null
                : _userEmailController.text.trim()),
      );
      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Client updated successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error updating client: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Client'),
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
                  labelText: 'Name *',
                  hintText: 'e.g., laptop-john',
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Name is required';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _descriptionController,
                decoration: const InputDecoration(
                  labelText: 'Description',
                  hintText: 'Optional description',
                ),
              ),
              // Only show email field for unassigned devices —
              // user-owned devices get their email from the user record
              if (!_isUserOwned) ...[
                const SizedBox(height: 16),
                TextFormField(
                  controller: _userEmailController,
                  decoration: const InputDecoration(
                    labelText: 'User Email',
                    hintText: 'user@example.com',
                  ),
                  keyboardType: TextInputType.emailAddress,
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
          onPressed: _isLoading ? null : _updateClient,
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

// QR Code Dialog
class QrCodeDialog extends ConsumerWidget {
  final String clientId;

  const QrCodeDialog({super.key, required this.clientId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qrAsync = ref.watch(clientQrCodeProvider(clientId));

    return AlertDialog(
      title: const Text('Configuration QR Code'),
      content: SizedBox(
        width: 300,
        height: 300,
        child: qrAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, stack) => Center(
            child: Text('Error loading QR code: $error'),
          ),
          data: (qrData) => Center(
            child: Image.memory(qrData),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

// Status indicator with security alert icon
class _StatusWithAlertIndicator extends ConsumerWidget {
  final String clientId;
  final Color statusColor;

  const _StatusWithAlertIndicator({
    required this.clientId,
    required this.statusColor,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alertsAsync = ref.watch(clientSecurityAlertsProvider(clientId));

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: statusColor,
            shape: BoxShape.circle,
          ),
        ),
        alertsAsync.when(
          loading: () => const SizedBox.shrink(),
          error: (_, _) => const SizedBox.shrink(),
          data: (alerts) {
            if (!alerts.hasAlerts) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Tooltip(
                message: '${alerts.alertCount} security alert${alerts.alertCount > 1 ? 's' : ''} - Click to view',
                child: InkWell(
                  onTap: () {
                    context.go('/logs?tab=audit&resource_type=client&resource_id=$clientId&event_type=HOSTNAME_MISMATCH');
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: AppTheme.warning,
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
