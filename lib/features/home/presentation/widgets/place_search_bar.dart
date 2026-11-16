import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:travelino/core/services/places_service.dart';

class PlaceSearchBar extends StatefulWidget {
  const PlaceSearchBar({
    super.key,
    required this.placesService,
    required this.onPlaceSelected,
    this.hintText = 'Search places...',
    this.showLocationButton = false,
    this.onUseMyLocation,
    this.flat = false,
    this.onClear,
    this.textInputAction = TextInputAction.search,
    this.onSubmitted,
    this.initialText,
  });

  final PlacesService placesService;
  final void Function(String name, String placeId, double? lat, double? lng)
      onPlaceSelected;
  final String hintText;
  final bool showLocationButton;
  final VoidCallback? onUseMyLocation;
  /// When true, renders without its own background/border/shadow (embedded in a parent card).
  final bool flat;
  final VoidCallback? onClear;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmitted;
  final String? initialText;

  @override
  State<PlaceSearchBar> createState() => _PlaceSearchBarState();
}

class _PlaceSearchBarState extends State<PlaceSearchBar> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _layerLink = LayerLink();

  OverlayEntry? _overlayEntry;
  final ValueNotifier<List<Map<String, dynamic>>?> _suggestionsNotifier = ValueNotifier(null);
  Timer? _debounce;

  /// Autocomplete session token. Google bills the keystroke requests of a
  /// session as one unit only when the session is closed by a Place Details
  /// call carrying the same token, so it is sent with both and rotated after
  /// a successful pick or when the search is cleared/abandoned.
  String _sessionToken = const Uuid().v4();
  bool _sessionUsed = false;

  /// Incremented per autocomplete request; stale responses are dropped.
  int _requestId = 0;

  /// The query the current [_suggestionsNotifier] value belongs to.
  String? _suggestionsQuery;
  bool _isLoading = false;
  bool _hasError = false;
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    _controller.text = widget.initialText ?? '';
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant PlaceSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialText != oldWidget.initialText) {
      _controller.text = widget.initialText ?? '';
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _removeOverlay();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus) {
      _removeOverlay();
    }
  }

  void _rotateSession() {
    _sessionToken = const Uuid().v4();
    _sessionUsed = false;
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    _lastQuery = query;

    if (query.length < 2) {
      // Invalidate any in-flight request and treat the search as abandoned.
      _requestId++;
      if (_sessionUsed) _rotateSession();
      _removeOverlay();
      setState(() { _isLoading = false; _hasError = false; });
      _suggestionsNotifier.value = null;
      _suggestionsQuery = null;
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      final requestId = ++_requestId;

      setState(() { _isLoading = true; _hasError = false; });
      _showOverlay(); // Show overlay in loading state or with previous results

      try {
        _sessionUsed = true;
        final results = await widget.placesService.autocomplete(
          query: query,
          sessionToken: _sessionToken,
        );

        // Drop out-of-order responses (an older, slower query finishing
        // after a newer one) and responses for text that has since changed.
        if (!mounted ||
            requestId != _requestId ||
            query != _controller.text) {
          return;
        }

        setState(() { _isLoading = false; });
        _suggestionsQuery = query;
        _suggestionsNotifier.value = results;
      } catch (_) {
        if (mounted && requestId == _requestId) {
          setState(() { _isLoading = false; _hasError = true; });
          _suggestionsQuery = null;
          _suggestionsNotifier.value = [];
        }
      }
    });
  }

  void _showOverlay() {
    if (_overlayEntry != null) {
      _overlayEntry!.markNeedsBuild();
      return;
    }

    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final size = renderBox.size;

    _overlayEntry = OverlayEntry(
      builder: (context) {
        final colorScheme = Theme.of(context).colorScheme;
        final theme = Theme.of(context);

        return Positioned(
          width: size.width,
          child: CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            offset: Offset(0, size.height + 4),
            child: TapRegion(
              groupId: _focusNode,
              child: Material(
                elevation: 6,
                color: colorScheme.surface,
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ValueListenableBuilder<List<Map<String, dynamic>>?>(
                  valueListenable: _suggestionsNotifier,
                  builder: (context, suggestions, child) {
                    Widget content;
                    if (_hasError) {
                      content = Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        child: Row(children: [
                          Icon(Icons.error_outline, size: 18, color: colorScheme.error),
                          const SizedBox(width: 8),
                          Text('Search failed. Check your connection.',
                              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.error)),
                        ]),
                      );
                    } else if (suggestions == null && _isLoading) {
                       content = const Padding(
                         padding: EdgeInsets.symmetric(vertical: 16),
                         child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
                       );
                    } else if (suggestions != null && suggestions.isEmpty && _lastQuery.length >= 2) {
                      content = Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        child: Row(children: [
                          Icon(Icons.search_off_rounded, size: 18, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 8),
                          Text('No results for "$_lastQuery"',
                              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
                        ]),
                      );
                    } else if (suggestions == null || suggestions.isEmpty) {
                      return const SizedBox.shrink();
                    } else {
                      content = ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        shrinkWrap: true,
                        itemCount: suggestions.length,
                        itemBuilder: (context, index) {
                          final place = suggestions[index];
                          final mainText = place['structured_formatting']?['main_text'] as String? ??
                              place['description'] as String? ?? '';
                          final secondaryText = place['structured_formatting']?['secondary_text'] as String? ?? '';

                          return InkWell(
                            onTap: () => _onSuggestionTapped(place),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Icon(Icons.location_on_outlined, color: colorScheme.primary, size: 20),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          mainText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontWeight: FontWeight.w500),
                                        ),
                                        if (secondaryText.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            secondaryText,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall?.copyWith(
                                              color: colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      );
                    }
                    return content;
                  },
                ),
                ),
              ),
            ),
          ),
        );
      },
    );

    Overlay.of(context).insert(_overlayEntry!);
  }


  /// Resolves the picked suggestion's coordinates and reports it. Only calls
  /// [PlaceSearchBar.onPlaceSelected] once lat/lng are known; on failure the
  /// typed text is restored and the session kept, so a retry stays in the
  /// same billing session.
  Future<void> _onSuggestionTapped(Map<String, dynamic> place) async {
    // A pending debounce would otherwise fire after the pick, re-open the
    // overlay and start a new autocomplete session.
    _debounce?.cancel();
    // Also tags this pick: a newer pick or search makes its result stale.
    final pick = ++_requestId;
    _removeOverlay();

    final placeId = place['place_id'] as String? ?? '';
    final description = place['description'] as String? ?? '';
    final typedText = _controller.text;

    _controller.text = description;
    _focusNode.unfocus();
    setState(() { _isLoading = true; _hasError = false; });

    double? lat;
    double? lng;

    if (placeId.isNotEmpty) {
      try {
        final details = await widget.placesService.getPlaceDetails(
          placeId: placeId,
          fields: PlaceFields.location,
          sessionToken: _sessionToken,
        );
        final geometry = details['geometry'] as Map<String, dynamic>?;
        final location = geometry?['location'] as Map<String, dynamic>?;
        lat = (location?['lat'] as num?)?.toDouble();
        lng = (location?['lng'] as num?)?.toDouble();
      } catch (_) {}
    }

    // A slower Details for an earlier pick must not override a later pick
    // (or restore stale text over it); the newer request owns the bar now.
    if (!mounted || pick != _requestId) return;
    setState(() { _isLoading = false; });

    if (lat == null || lng == null) {
      _controller.text = typedText;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text("Couldn't load that place. Try again.")),
      );
      return;
    }

    _rotateSession();
    widget.onPlaceSelected(description, placeId, lat, lng);
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return TapRegion(
      groupId: _focusNode,
      onTapOutside: (_) {
        _focusNode.unfocus();
        _removeOverlay();
      },
      child: CompositedTransformTarget(
        link: _layerLink,
      child: Container(
        decoration: widget.flat
            ? null
            : BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withAlpha(80),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: colorScheme.outline.withAlpha(50),
                ),
                boxShadow: [
                  BoxShadow(
                    color: colorScheme.shadow.withAlpha(12),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
        child: TextField(
          controller: _controller,
          focusNode: _focusNode,
          onChanged: _onSearchChanged,
          textInputAction: widget.textInputAction,
          onSubmitted: (val) async {
            _debounce?.cancel();
            if (widget.onSubmitted != null) {
              widget.onSubmitted!(val);
              return;
            }
            final cached = _suggestionsNotifier.value;
            // Only reuse suggestions that belong to exactly this text.
            if (_suggestionsQuery == val && cached != null && cached.isNotEmpty) {
              _onSuggestionTapped(cached.first);
            } else if (val.trim().isNotEmpty) {
              final requestId = ++_requestId;
              setState(() { _isLoading = true; });
              try {
                _sessionUsed = true;
                final results = await widget.placesService.autocomplete(
                  query: val,
                  sessionToken: _sessionToken,
                );
                if (!mounted || requestId != _requestId) return;
                setState(() { _isLoading = false; });
                if (results.isNotEmpty) {
                  _onSuggestionTapped(results.first);
                }
              } catch (_) {
                if (mounted && requestId == _requestId) {
                  setState(() { _isLoading = false; });
                }
              }
            }
          },
          style: Theme.of(context).textTheme.bodyLarge,
          decoration: InputDecoration(
            hintText: widget.hintText,
            prefixIcon: Icon(
              Icons.search_rounded,
              color: colorScheme.primary,
            ),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 44,
              minHeight: 44,
            ),
            suffixIcon: _isLoading
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : _controller.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 20),
                        onPressed: () {
                          _debounce?.cancel();
                          _requestId++;
                          _controller.clear();
                          _lastQuery = '';
                          _removeOverlay();
                          _suggestionsNotifier.value = null;
                          _suggestionsQuery = null;
                          // Clearing abandons the search: start a new session.
                          _rotateSession();
                          widget.onClear?.call();
                        },
                        style: IconButton.styleFrom(
                          minimumSize: const Size(40, 40),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      )
                    : widget.showLocationButton
                        ? IconButton(
                            icon: Icon(
                              Icons.my_location_rounded,
                              color: colorScheme.primary,
                              size: 28,
                            ),
                            onPressed: () =>
                                widget.onUseMyLocation?.call(),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(56, 56),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          )
                        : null,
            suffixIconConstraints: const BoxConstraints(
              minWidth: 56,
              minHeight: 56,
            ),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 16,
            ),
          ),
        ),
      ),
      ),
    );
  }
}
