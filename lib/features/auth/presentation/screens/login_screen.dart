import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

import '../providers/auth_providers.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(authNotifierProvider.notifier).clearState();
    });
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleSignIn() async {
    if (!_formKey.currentState!.validate()) return;

    await ref.read(authNotifierProvider.notifier).signIn(
          _emailController.text.trim(),
          _passwordController.text,
        );
  }

  /// Opens a pushed auth screen (sign-up, forgot password). They share
  /// [authNotifierProvider] with this screen, which stays mounted underneath,
  /// so clear their result on the way back instead of showing it here. Clear
  /// this screen's result before pushing too: the pushed screen's own
  /// post-frame clear comes a frame late, and its first frame (mid
  /// transition) would show this screen's error banner.
  Future<void> _pushAuthScreen(String location) async {
    ref.read(authNotifierProvider.notifier).clearState();
    await context.push(location);
    if (mounted) ref.read(authNotifierProvider.notifier).clearState();
  }

  Future<void> _handleResendConfirmation() async {
    final email = _emailController.text.trim();
    if (email.isEmpty) {
      context.showErrorToast('Enter your email above first.');
      return;
    }

    final sent = await ref
        .read(authNotifierProvider.notifier)
        .resendConfirmationEmail(email);

    if (!mounted) return;

    if (sent) {
      context.showSuccessToast('Confirmation email sent. Check your inbox.');
    } else {
      context.showErrorToast(
        ref.read(authNotifierProvider).error ?? 'Failed to resend',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authNotifierProvider);
    final isLoading = authState.isLoading;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(height: 60),

                  Image.asset(
                    'assets/logo/logo_transparent.png',
                    width: 96,
                    height: 96,
                    fit: BoxFit.contain,
                    semanticLabel: 'Travelino logo',
                  ),
                  const SizedBox(height: 28),

                  Text(
                    'Welcome back',
                    style: theme.textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Sign in to continue your journeys',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 40),

                  TextFormField(
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      hintText: 'Email',
                      prefixIcon: Icon(Icons.mail_outline_rounded, size: 20),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Please enter your email';
                      }
                      if (!value.contains('@')) {
                        return 'Please enter a valid email';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _passwordController,
                    obscureText: _obscurePassword,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _handleSignIn(),
                    decoration: InputDecoration(
                      hintText: 'Password',
                      prefixIcon:
                          const Icon(Icons.lock_outline_rounded, size: 20),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: () =>
                            setState(() => _obscurePassword = !_obscurePassword),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please enter your password';
                      }
                      return null;
                    },
                  ),

                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => _pushAuthScreen('/forgot-password'),
                      child: const Text('Forgot password?'),
                    ),
                  ),

                  if (authState.hasError || authState.needsEmailConfirmation) ...[
                    _buildErrorBanner(theme, authState, isLoading),
                    const SizedBox(height: 8),
                  ],

                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton(
                      onPressed: isLoading ? null : _handleSignIn,
                      child: isLoading
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Sign In'),
                    ),
                  ),
                  const SizedBox(height: 28),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        "Don't have an account?",
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      TextButton(
                        onPressed: () => _pushAuthScreen('/signup'),
                        child: const Text('Sign Up'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner(
      ThemeData theme, AuthState authState, bool isLoading) {
    final colorScheme = theme.colorScheme;
    final isConfirm = authState.needsEmailConfirmation;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isConfirm
            ? colorScheme.primaryContainer.withAlpha(80)
            : colorScheme.errorContainer.withAlpha(80),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(
            authState.error ?? 'Something went wrong',
            style: theme.textTheme.bodySmall?.copyWith(
              color: isConfirm ? colorScheme.primary : colorScheme.error,
            ),
            textAlign: TextAlign.center,
          ),
          if (isConfirm) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: isLoading ? null : _handleResendConfirmation,
              child: const Text('Resend confirmation email'),
            ),
          ],
        ],
      ),
    );
  }
}
