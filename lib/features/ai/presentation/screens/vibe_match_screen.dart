import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/ai_loading_indicator.dart';
import 'package:travelino/features/ai/presentation/widgets/vibe_result_card.dart';

class VibeMatchScreen extends ConsumerStatefulWidget {
  const VibeMatchScreen({
    super.key,
    required this.places,
    this.onAddPlace,
  });

  final List<Map<String, dynamic>> places;
  final void Function(Map<String, dynamic> place)? onAddPlace;

  @override
  ConsumerState<VibeMatchScreen> createState() => _VibeMatchScreenState();
}

class _VibeMatchScreenState extends ConsumerState<VibeMatchScreen>
    with SingleTickerProviderStateMixin {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  late final AnimationController _borderAnim;

  static const _suggestions = [
    'Wes Anderson style',
    'Hidden waterfall',
    'Ancient ruins',
    'Peaceful sunset spot',
    'Local street food',
    'Mountain monastery',
  ];

  @override
  void initState() {
    super.initState();
    _borderAnim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
    _focusNode.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    _borderAnim.dispose();
    super.dispose();
  }

  void _matchVibe() {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    FocusScope.of(context).unfocus();
    ref.read(vibeMatchProvider.notifier).matchVibe(query, widget.places);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final vibeState = ref.watch(vibeMatchProvider);

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(
            title: const Text('Vibe Match'),
            actions: [
              Container(
                margin: const EdgeInsets.only(right: 12),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: colorScheme.tertiaryContainer.withAlpha(120),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.bolt_rounded, size: 14, color: colorScheme.tertiary),
                    const SizedBox(width: 4),
                    Text(
                      'Fast AI',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.tertiary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Describe the vibe you\'re looking for',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  AnimatedBuilder(
                    animation: _borderAnim,
                    builder: (context, child) {
                      final isActive = _focusNode.hasFocus;
                      return Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          gradient: isActive
                              ? SweepGradient(
                                  center: Alignment.center,
                                  startAngle: 0,
                                  endAngle: 6.28,
                                  transform: GradientRotation(
                                    _borderAnim.value * 6.28,
                                  ),
                                  colors: [
                                    colorScheme.primary,
                                    colorScheme.tertiary,
                                    colorScheme.secondary,
                                    colorScheme.primary,
                                  ],
                                )
                              : null,
                          border: isActive
                              ? null
                              : Border.all(
                                  color: colorScheme.outline.withAlpha(60),
                                ),
                        ),
                        padding: const EdgeInsets.all(2),
                        child: child,
                      );
                    },
                    child: TextField(
                      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
                      controller: _controller,
                      focusNode: _focusNode,
                      onSubmitted: (_) => _matchVibe(),
                      textInputAction: TextInputAction.search,
                      style: theme.textTheme.bodyLarge,
                      decoration: InputDecoration(
                        hintText: 'e.g. peaceful, scenic, offbeat village...',
                        prefixIcon: Icon(
                          Icons.auto_awesome_rounded,
                          color: colorScheme.primary.withAlpha(180),
                        ),
                        suffixIcon: _controller.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 20),
                                onPressed: () {
                                  _controller.clear();
                                  setState(() {});
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: colorScheme.surfaceContainerLow,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: _suggestions.map((s) {
                      return ActionChip(
                        label: Text(s),
                        avatar: Icon(Icons.lightbulb_outline_rounded,
                            size: 16, color: colorScheme.primary),
                        onPressed: () {
                          _controller.text = s;
                          setState(() {});
                          _matchVibe();
                        },
                        backgroundColor: colorScheme.surfaceContainerHighest.withAlpha(80),
                        labelStyle: theme.textTheme.labelMedium,
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _controller.text.trim().isNotEmpty ? _matchVibe : null,
                      icon: const Icon(Icons.travel_explore_rounded, size: 18),
                      label: const Text('Match Vibes'),
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
          vibeState.when(
            data: (results) {
              if (results.isEmpty) {
                return const SliverToBoxAdapter(child: SizedBox.shrink());
              }
              return SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList.separated(
                  itemCount: results.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 16),
                  itemBuilder: (context, index) {
                    final item = results[index];
                    // Model output: tolerate "0.8" and stray types.
                    final rawScore = item['score'];
                    final score = rawScore is num
                        ? rawScore.toDouble()
                        : double.tryParse(rawScore?.toString().trim() ?? '');
                    return VibeResultCard(
                      name: item['name']?.toString() ?? '',
                      score: score == null || !score.isFinite
                          ? 0
                          : score.clamp(0.0, 1.0),
                      reason: item['reason']?.toString() ?? '',
                      onAddToTrip: widget.onAddPlace != null
                          ? () => widget.onAddPlace!(item)
                          : null,
                    );
                  },
                ),
              );
            },
            loading: () => const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 60),
                child: Center(
                  child: AILoadingIndicator(
                    messages: [
                      'Feeling the vibes...',
                      'Matching your mood...',
                      'Discovering hidden gems...',
                      'Ranking the best spots...',
                    ],
                  ),
                ),
              ),
            ),
            error: (e, st) => SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
                child: Column(
                  children: [
                    Icon(Icons.error_outline_rounded, size: 48, color: colorScheme.error),
                    const SizedBox(height: 12),
                    Text(
                      'Couldn\'t match vibes',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      e.toString(),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton.tonalIcon(
                      onPressed: _matchVibe,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Try Again'),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 40)),
        ],
      ),
    );
  }
}
