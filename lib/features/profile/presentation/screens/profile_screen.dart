import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/profile/presentation/widgets/vehicle_card.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _uploadingAvatar = false;

  Future<void> _pickAndUploadAvatar() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;

    final bytes = await picked.readAsBytes();
    final ext = picked.name.split('.').last.toLowerCase();

    setState(() => _uploadingAvatar = true);
    try {
      await ref
          .read(profileNotifierProvider.notifier)
          .uploadAvatar(bytes, ext);
      if (mounted) {
        context.showSuccessToast('Photo updated');
      }
    } catch (e) {
      if (mounted) {
        context.showErrorToast('Could not upload photo');
      }
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final profileAsync = ref.watch(currentProfileProvider);
    final vehiclesAsync = ref.watch(vehiclesProvider);
    final themeMode = ref.watch(themeProvider);
    final tripsAsync = ref.watch(recentTripsProvider);
    final profileCurrency = ref.watch(profileCurrencyProvider);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: profileAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded,
                  size: 48, color: colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text('Failed to load profile',
                  style: theme.textTheme.bodyLarge),
            ],
          ),
        ),
        data: (profile) {
          final displayName = profile?.displayName ?? 'Traveler';
          final email = user?.email ?? '';
          final initial =
              displayName.isNotEmpty ? displayName[0].toUpperCase() : '?';

          final trips = tripsAsync.valueOrNull ?? [];
          final totalTrips = trips.length;
          final completedTrips =
              trips.where((t) => t.status == 'completed').length;

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              // User info
              const SizedBox(height: 16),
              Center(
                child: Stack(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: colorScheme.primary.withAlpha(100),
                          width: 2.5,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: CircleAvatar(
                          radius: 38,
                          backgroundColor: colorScheme.primaryContainer,
                          backgroundImage: profile?.avatarUrl != null
                              ? NetworkImage(profile!.avatarUrl!)
                              : null,
                          child: _uploadingAvatar
                              ? const CircularProgressIndicator(strokeWidth: 2)
                              : profile?.avatarUrl == null
                                  ? Text(
                                      initial,
                                      style: theme.textTheme.headlineMedium?.copyWith(
                                        color: colorScheme.onPrimaryContainer,
                                      ),
                                    )
                                  : null,
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: GestureDetector(
                        onTap: _uploadingAvatar ? null : _pickAndUploadAvatar,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: colorScheme.primary,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colorScheme.surface,
                              width: 2,
                            ),
                          ),
                          child: Icon(
                            Icons.camera_alt,
                            size: 13,
                            color: colorScheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    displayName,
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: Icon(Icons.edit_rounded, size: 16, color: colorScheme.onSurfaceVariant),
                    tooltip: 'Edit name',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showEditNameDialog(context, ref, displayName),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Center(
                child: Text(
                  email,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Stats row
              Row(
                children: [
                  Expanded(
                    child: _StatCard(
                      label: 'Trips',
                      value: '$totalTrips',
                      icon: Icons.map_outlined,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _StatCard(
                      label: 'Completed',
                      value: '$completedTrips',
                      icon: Icons.check_circle_outline_rounded,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),

              // Vehicles section
              _SectionHeader(
                title: 'Vehicles',
                action: 'Manage',
                onAction: () => context.push('/vehicles'),
              ),
              const SizedBox(height: 8),
              vehiclesAsync.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (_, _) => Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Could not load vehicles',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                ),
                data: (vehicles) {
                  if (vehicles.isEmpty) {
                    return _EmptySection(
                      icon: Icons.directions_car_outlined,
                      message: 'No vehicles added',
                      actionLabel: 'Add Vehicle',
                      onAction: () => context.push('/vehicles/add'),
                    );
                  }

                  return Column(
                    children: vehicles
                        .take(3)
                        .map((v) => VehicleCard(
                              vehicle: v,
                              isPreferred:
                                  v.id == profile?.preferredVehicleId,
                              onTap: () =>
                                  context.push('/vehicles/${v.id}/edit'),
                            ))
                        .toList(),
                  );
                },
              ),
              const SizedBox(height: 28),

              // Appearance
              _SectionHeader(title: 'Appearance'),
              const SizedBox(height: 8),
              _AppearanceSelector(
                themeMode: themeMode,
                onChanged: (mode) =>
                    ref.read(themeProvider.notifier).state = mode,
              ),
              const SizedBox(height: 32),

              // Preferences
              _SectionHeader(title: 'Preferences'),
              const SizedBox(height: 8),
              _CurrencySelector(
                currentCode: profileCurrency,
                onChanged: (code) => ref.read(profileCurrencyProvider.notifier).setCurrency(code),
              ),
              const SizedBox(height: 32),

              _SectionHeader(title: 'About'),
              const SizedBox(height: 8),
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(Icons.privacy_tip_outlined, size: 20, color: colorScheme.onSurfaceVariant),
                      title: const Text('Privacy Policy'),
                      trailing: const Icon(Icons.open_in_new, size: 16),
                      onTap: () => _launchUrl('https://travelino.app/privacy'),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(Icons.description_outlined, size: 20, color: colorScheme.onSurfaceVariant),
                      title: const Text('Terms of Service'),
                      trailing: const Icon(Icons.open_in_new, size: 16),
                      onTap: () => _launchUrl('https://travelino.app/terms'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),

              const SizedBox(height: 12),
              // Sign out
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colorScheme.error.withAlpha(60),
                  ),
                ),
                child: ListTile(
                  onTap: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Sign Out'),
                        content: const Text('Are you sure you want to sign out?'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Cancel'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: Theme.of(ctx).colorScheme.error,
                            ),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Sign Out'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true) {
                      ref.read(authNotifierProvider.notifier).signOut();
                    }
                  },
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  leading: Icon(Icons.logout_rounded, color: colorScheme.error, size: 20),
                  title: Text(
                    'Sign Out',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colorScheme.error.withAlpha(40),
                  ),
                ),
                child: ListTile(
                  onTap: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Delete Account'),
                        content: const Text(
                          'This will permanently delete your account and all trips. '
                          'This cannot be undone.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Cancel'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: Theme.of(ctx).colorScheme.error,
                            ),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Delete Account'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true) {
                      ref.read(authNotifierProvider.notifier).deleteAccount();
                    }
                  },
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  leading: Icon(Icons.delete_forever_rounded, color: colorScheme.error, size: 20),
                  title: Text(
                    'Delete Account',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              const SizedBox(height: 32),
            ],
          );
        },
      ),
    );
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null) {
      try {
        final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!launched) {
          final launchedFallback = await launchUrl(uri, mode: LaunchMode.platformDefault);
          if (!launchedFallback && mounted) {
            context.showErrorToast('Could not open link');
          }
        }
      } catch (_) {
        if (mounted) {
          context.showErrorToast('Could not open link');
        }
      }
    }
  }

  void _showEditNameDialog(
    BuildContext context,
    WidgetRef ref,
    String currentName,
  ) {
    final controller = TextEditingController(text: currentName);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Display Name'),
        content: TextField(
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Your name'),
          textCapitalization: TextCapitalization.words,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final name = controller.text.trim();
              if (name.isEmpty) return;
              Navigator.of(ctx).pop();
              try {
                await ref
                    .read(profileNotifierProvider.notifier)
                    .updateDisplayName(name);
                if (context.mounted) {
                  context.showSuccessToast('Profile updated');
                }
              } catch (e) {
                if (context.mounted) {
                  context.showErrorToast('Failed to update: $e');
                }
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ).then((_) => controller.dispose());
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(50),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: colorScheme.primary),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    this.action,
    this.onAction,
  });

  final String title;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        if (action != null)
          TextButton(
            onPressed: onAction,
            child: Text(action!),
          ),
      ],
    );
  }
}

class _EmptySection extends StatelessWidget {
  const _EmptySection({
    required this.icon,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(40),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Icon(icon, size: 36, color: colorScheme.onSurfaceVariant),
          const SizedBox(height: 10),
          Text(message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  )),
          const SizedBox(height: 12),
          TextButton(
            onPressed: onAction,
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

class _AppearanceSelector extends StatelessWidget {
  const _AppearanceSelector({
    required this.themeMode,
    required this.onChanged,
  });

  final ThemeMode themeMode;
  final void Function(ThemeMode) onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _ThemePill(
          icon: Icons.brightness_auto_rounded,
          label: 'System',
          isSelected: themeMode == ThemeMode.system,
          onTap: () => onChanged(ThemeMode.system),
        ),
        const SizedBox(width: 8),
        _ThemePill(
          icon: Icons.light_mode_rounded,
          label: 'Light',
          isSelected: themeMode == ThemeMode.light,
          onTap: () => onChanged(ThemeMode.light),
        ),
        const SizedBox(width: 8),
        _ThemePill(
          icon: Icons.dark_mode_rounded,
          label: 'Dark',
          isSelected: themeMode == ThemeMode.dark,
          onTap: () => onChanged(ThemeMode.dark),
        ),
      ],
    );
  }
}

const _currencyNames = <String, String>{
  'INR': 'Indian Rupee',
  'USD': 'US Dollar',
  'EUR': 'Euro',
  'GBP': 'British Pound',
  'JPY': 'Japanese Yen',
  'CNY': 'Chinese Yuan',
  'AUD': 'Australian Dollar',
  'CAD': 'Canadian Dollar',
  'SGD': 'Singapore Dollar',
  'AED': 'UAE Dirham',
  'THB': 'Thai Baht',
  'IDR': 'Indonesian Rupiah',
  'MYR': 'Malaysian Ringgit',
  'PHP': 'Philippine Peso',
  'VND': 'Vietnamese Dong',
  'LKR': 'Sri Lankan Rupee',
  'NPR': 'Nepalese Rupee',
  'BDT': 'Bangladeshi Taka',
  'PKR': 'Pakistani Rupee',
  'CHF': 'Swiss Franc',
  'SEK': 'Swedish Krona',
  'NOK': 'Norwegian Krone',
  'DKK': 'Danish Krone',
  'NZD': 'New Zealand Dollar',
  'ZAR': 'South African Rand',
  'BRL': 'Brazilian Real',
  'MXN': 'Mexican Peso',
  'TRY': 'Turkish Lira',
  'KRW': 'South Korean Won',
  'HKD': 'Hong Kong Dollar',
  'TWD': 'Taiwan Dollar',
  'EGP': 'Egyptian Pound',
  'SAR': 'Saudi Riyal',
  'RUB': 'Russian Ruble',
};

class _CurrencySelector extends StatelessWidget {
  const _CurrencySelector({
    required this.currentCode,
    required this.onChanged,
  });

  final String currentCode;
  final void Function(String) onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final symbol = currencySymbol(currentCode);
    final name = _currencyNames[currentCode] ?? currentCode;

    return InkWell(
      onTap: () => _showPicker(context),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withAlpha(50),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(Icons.account_balance_wallet_outlined,
                size: 20, color: colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Home Currency',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '$symbol  $currentCode · $name',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 20, color: colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  void _showPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        minChildSize: 0.4,
        expand: false,
        builder: (context, scrollController) {
          return Column(
            children: [
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.onSurfaceVariant.withAlpha(80),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  'Home Currency',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  children: _currencyNames.entries.map((entry) {
                    final code = entry.key;
                    final name = entry.value;
                    final sym = currencySymbol(code);
                    final isSelected = code == currentCode;
                    final colorScheme = Theme.of(context).colorScheme;
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? colorScheme.primary.withAlpha(20)
                              : colorScheme.surfaceContainerHighest.withAlpha(60),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          sym.trim(),
                          style: TextStyle(
                            fontSize: sym.trim().length > 2 ? 11 : 16,
                            fontWeight: FontWeight.w700,
                            color: isSelected ? colorScheme.primary : colorScheme.onSurface,
                          ),
                        ),
                      ),
                      title: Text(
                        name,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                          color: isSelected ? colorScheme.primary : null,
                        ),
                      ),
                      subtitle: Text(code,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          )),
                      trailing: isSelected
                          ? Icon(Icons.check_rounded, color: colorScheme.primary)
                          : null,
                      onTap: () {
                        onChanged(code);
                        Navigator.of(context).pop();
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ThemePill extends StatelessWidget {
  const _ThemePill({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: isSelected
                ? colorScheme.primary.withAlpha(20)
                : colorScheme.surfaceContainerHighest.withAlpha(40),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? colorScheme.primary.withAlpha(80)
                  : colorScheme.outlineVariant,
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                size: 22,
                color: isSelected
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 6),
              Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                      color: isSelected
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
