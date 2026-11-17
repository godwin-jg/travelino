import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/billing/presentation/providers/billing_providers.dart';
import 'package:travelino/features/billing/presentation/widgets/pro_profile_tile.dart';
import 'package:travelino/features/collaboration/data/collaboration_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/journal/data/photo_sanitizer.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/profile/presentation/widgets/vehicle_card.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/core/ui/widgets/privacy_settings_tiles.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _uploadingAvatar = false;
  bool _deletingAccount = false;

  Future<void> _pickAndUploadAvatar() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 85,
      // Skips the photo-library metadata request on iOS. It does NOT strip
      // EXIF (image_picker_android ignores it): ProfileRepository.uploadAvatar
      // removes GPS and other metadata before the public upload.
      requestFullMetadata: false,
    );
    if (picked == null || !mounted) return;

    setState(() => _uploadingAvatar = true);
    try {
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      await ref.read(profileNotifierProvider.notifier).uploadAvatar(bytes);
      if (mounted) {
        context.showSuccessToast('Photo updated');
      }
    } catch (e) {
      debugPrint('Avatar upload failed: $e');
      if (mounted) {
        context.showErrorToast(e is UnsupportedPhotoException
            ? e.toString()
            : 'Could not upload photo');
      }
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _signOut() async {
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
    if (confirmed != true || !mounted) return;

    final notifier = ref.read(authNotifierProvider.notifier);
    await notifier.signOut();
    // On success the router has already moved to /login.
    if (!mounted) return;
    final authState = ref.read(authNotifierProvider);
    if (authState.hasError) {
      context.showErrorToast(authState.error ?? 'Could not sign out.');
    }
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account'),
        content: const Text(
          'This permanently deletes your account and its data, including '
          'your trips, journal entries and photos, and vehicles. '
          'This cannot be undone.\n\n'
          'If you subscribe to Travelino Pro, deleting your account does not '
          'cancel the subscription. Cancel it first in Google Play → '
          'Payments & subscriptions.',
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
    if (confirmed != true || !mounted) return;

    // Signing out makes the router leave this screen, possibly before the
    // call returns, so grab what's needed afterwards up front.
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    final notifier = ref.read(authNotifierProvider.notifier);

    setState(() => _deletingAccount = true);
    try {
      await notifier.deleteAccount();
    } catch (e) {
      debugPrint('Account deletion failed: $e');
      if (mounted) {
        setState(() => _deletingAccount = false);
        context.showErrorToast(
          'Could not delete your account. Please check your connection and '
          'try again.',
        );
      }
      return;
    }

    messenger.showSnackBar(
      const SnackBar(
        content: Text('Your account and data have been deleted.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    router.go('/login');
  }

  Future<void> _showJoinTripDialog() async {
    final code = await showDialog<String>(
      context: context,
      builder: (_) => const _JoinTripDialog(),
    );
    if (code == null || !mounted) return;
    context.push('/trip/join/${Uri.encodeComponent(code)}');
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final profileAsync = ref.watch(currentProfileProvider);
    final vehiclesAsync = ref.watch(vehiclesProvider);
    final themeMode = ref.watch(themeProvider);
    // Uncapped totals of owned + joined trips (recentTripsProvider stops at 20).
    final tripStats = ref.watch(tripStatsProvider).valueOrNull;
    final profileCurrency = ref.watch(profileCurrencyProvider);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final body = profileAsync.when(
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
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => ref.invalidate(currentProfileProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (profile) {
          final displayName = profile?.displayName ?? 'Traveler';
          final email = user?.email ?? '';
          final initial =
              displayName.isNotEmpty ? displayName[0].toUpperCase() : '?';

          final totalTrips = tripStats?.total ?? 0;
          final completedTrips = tripStats?.completed ?? 0;

          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(vehiclesProvider);
              ref.invalidate(currentProfileProvider);
              ref.invalidate(tripStatsProvider);
              ref.read(entitlementsProvider.notifier).refresh();
              ref.read(quotaStatusProvider.notifier).refresh();
              try {
                await ref.read(currentProfileProvider.future);
              } catch (_) {
                // The error state (with Retry) renders instead.
              }
            },
            child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Container(
                  width: double.infinity,
                  padding: EdgeInsets.only(
                    top: MediaQuery.paddingOf(context).top + 40,
                    bottom: 40,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        colorScheme.primaryContainer.withAlpha(120),
                        colorScheme.tertiaryContainer.withAlpha(60),
                        colorScheme.surface,
                      ],
                    ),
                  ),
                  child: Column(
                    children: [
                      Stack(
                        children: [
                          Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: colorScheme.primary.withAlpha(40),
                                  blurRadius: 20,
                                  spreadRadius: 5,
                                ),
                              ],
                            ),
                            child: CircleAvatar(
                              radius: 48,
                              backgroundColor: colorScheme.surfaceContainerHighest,
                              backgroundImage: profile?.avatarUrl != null
                                  ? NetworkImage(profile!.avatarUrl!)
                                  : null,
                              child: _uploadingAvatar
                                  ? const CircularProgressIndicator(strokeWidth: 2)
                                  : profile?.avatarUrl == null
                                      ? Text(
                                          initial,
                                          style: theme.textTheme.headlineLarge?.copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        )
                                      : null,
                            ),
                          ),
                          Positioned(
                            bottom: 0,
                            right: 0,
                            child: GestureDetector(
                              onTap: _uploadingAvatar ? null : _pickAndUploadAvatar,
                              child: Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: colorScheme.primary,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: colorScheme.surface,
                                    width: 2.5,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withAlpha(40),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: Icon(
                                  Icons.camera_alt,
                                  size: 16,
                                  color: colorScheme.onPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            displayName,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.5,
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            icon: Icon(Icons.edit_rounded, size: 18, color: colorScheme.onSurfaceVariant),
                            tooltip: 'Edit name',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _showEditNameDialog(context, ref, displayName),
                          ),
                        ],
                      ),
                      Text(
                        email,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    const SizedBox(height: 12),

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
              const SizedBox(height: 16),

              // Plan, today's AI trip plans, and the way to Pro (/pro).
              const ProProfileTile(),

              // Shared trips: invite links aren't tappable in most chat
              // apps, so invitees can type the code in here instead.
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Icon(Icons.group_add_outlined, size: 22, color: colorScheme.primary),
                  title: const Text('Join a trip with a code'),
                  subtitle: const Text('Got an invite code from a friend?'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _showJoinTripDialog,
                ),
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

              _SectionHeader(title: 'Privacy'),
              const SizedBox(height: 8),
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                clipBehavior: Clip.antiAlias,
                child: const Column(
                  children: [
                    AnalyticsOptOutTile(),
                    Divider(height: 1),
                    NotificationRemindersTile(),
                    // Google's consent choices for ads, when UMP requires
                    // the entry point (GDPR, US state regulations).
                    AdPrivacyOptionsTile(leadingDivider: true),
                  ],
                ),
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

              // Sign out & Delete (Danger Zone)
              _SectionHeader(title: 'Danger Zone', isDanger: true),
              const SizedBox(height: 8),
              Card(
                elevation: 0,
                color: colorScheme.errorContainer.withAlpha(60),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    ListTile(
                      onTap: _signOut,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                      leading: Icon(Icons.logout_rounded, color: colorScheme.error, size: 22),
                      title: Text(
                        'Sign Out',
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: colorScheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Divider(height: 1, color: colorScheme.error.withAlpha(20)),
                    ListTile(
                      onTap: _deletingAccount ? null : _deleteAccount,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                      leading: Icon(Icons.delete_forever_rounded, color: colorScheme.error, size: 22),
                      title: Text(
                        'Delete Account',
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: colorScheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 48),
                  ]),
                ),
              ),
            ],
            ),
          );
        },
      );

    return PopScope(
      canPop: !_deletingAccount,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        body: Stack(
          fit: StackFit.expand,
          children: [
            body,
            if (_deletingAccount) ...[
              const ModalBarrier(dismissible: false, color: Colors.black45),
              Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text('Deleting your account…', style: theme.textTheme.bodyLarge),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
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
                debugPrint('Display name update failed: $e');
                if (context.mounted) {
                  context.showErrorToast('Could not update your name. Please try again.');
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

/// Asks for a trip invite code. Pops with the normalized code, or null.
class _JoinTripDialog extends StatefulWidget {
  const _JoinTripDialog();

  @override
  State<_JoinTripDialog> createState() => _JoinTripDialogState();
}

class _JoinTripDialogState extends State<_JoinTripDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? get _code => CollaborationRepository.parseShareCode(_controller.text);

  void _submit() {
    final code = _code;
    if (code != null) Navigator.pop(context, code);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Join a trip'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Enter the invite code the trip owner shared with you. '
            'You can also paste their whole invite message.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.go,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
            onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            decoration: const InputDecoration(
              hintText: 'Invite code',
              prefixIcon: Icon(Icons.vpn_key_outlined, size: 20),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _code == null ? null : _submit,
          child: const Text('Join'),
        ),
      ],
    );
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
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(50),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(80)),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withAlpha(5),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colorScheme.primary.withAlpha(20),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 24, color: colorScheme.primary),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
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
    this.isDanger = false,
  });

  final String title;
  final String? action;
  final VoidCallback? onAction;
  final bool isDanger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title.toUpperCase(),
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              color: isDanger ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (action != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                action!,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
        ],
      ),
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
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(50),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(80)),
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
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(50),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withAlpha(80)),
      ),
      child: Row(
        children: [
          _ThemePill(
            icon: Icons.brightness_auto_rounded,
            label: 'System',
            isSelected: themeMode == ThemeMode.system,
            onTap: () => onChanged(ThemeMode.system),
          ),
          const SizedBox(width: 4),
          _ThemePill(
            icon: Icons.light_mode_rounded,
            label: 'Light',
            isSelected: themeMode == ThemeMode.light,
            onTap: () => onChanged(ThemeMode.light),
          ),
          const SizedBox(width: 4),
          _ThemePill(
            icon: Icons.dark_mode_rounded,
            label: 'Dark',
            isSelected: themeMode == ThemeMode.dark,
            onTap: () => onChanged(ThemeMode.dark),
          ),
        ],
      ),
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
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withAlpha(50),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: colorScheme.outlineVariant.withAlpha(80)),
          boxShadow: [
            BoxShadow(
              color: colorScheme.shadow.withAlpha(5),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: colorScheme.primary.withAlpha(20),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.account_balance_wallet_rounded,
                  size: 22, color: colorScheme.primary),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Home Currency',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '$symbol  $currentCode · $name',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 24, color: colorScheme.onSurfaceVariant.withAlpha(150)),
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
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: isSelected ? colorScheme.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: colorScheme.shadow.withAlpha(10),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    )
                  ]
                : [],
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
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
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
