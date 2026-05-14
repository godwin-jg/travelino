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
  });

  final PlacesService placesService;
  final void Function(String name, String placeId, double? lat, double? lng)
      onPlaceSelected;
  final String hintText;
  final bool showLocationButton;
  final VoidCallback? onUseMyLocation;
  /// When true, renders without its own background/border/shadow (embedded in a parent card).
  final bool flat;

  @override
  State<PlaceSearchBar> createState() => _PlaceSearchBarState();
}

class _PlaceSearchBarState extends State<PlaceSearchBar> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _layerLink = LayerLink();

  OverlayEntry? _overlayEntry;
  List<Map<String, dynamic>> _suggestions = [];
  Timer? _debounce;
  String _sessionToken = const Uuid().v4();
  bool _isLoading = false;
  bool _hasError = false;
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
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

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    _lastQuery = query;

    if (query.length < 2) {
      _removeOverlay();
      setState(() { _suggestions = []; _hasError = false; });
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;

      setState(() { _isLoading = true; _hasError = false; });

      try {
        final results = await widget.placesService.autocomplete(
          query: query,
          sessionToken: _sessionToken,
        );

        if (!mounted) return;

        setState(() {
          _suggestions = results;
          _isLoading = false;
        });

        _showOverlay();
      } catch (_) {
        if (mounted) {
          setState(() { _isLoading = false; _hasError = true; _suggestions = []; });
          _showOverlay();
        }
      }
    });
  }

  void _showOverlay() {
    _removeOverlay();

    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final size = renderBox.size;

    _overlayEntry = OverlayEntry(
      builder: (context) {
        final colorScheme = Theme.of(context).colorScheme;
        final theme = Theme.of(context);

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
        } else if (_suggestions.isEmpty && _lastQuery.length >= 2) {
          content = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(children: [
              Icon(Icons.search_off_rounded, size: 18, color: colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Text('No results for "$_lastQuery"',
                  style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
            ]),
          );
        } else if (_suggestions.isEmpty) {
          return const SizedBox.shrink();
        } else {
          content = ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 4),
            shrinkWrap: true,
            itemCount: _suggestions.length,
            itemBuilder: (context, index) {
              final place = _suggestions[index];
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

        return Positioned(
          width: size.width,
          child: CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            offset: Offset(0, size.height + 4),
            child: Material(
              elevation: 6,
              color: colorScheme.surface,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: content,
              ),
            ),
          ),
        );
      },
    );

    Overlay.of(context).insert(_overlayEntry!);
  }

  Future<void> _onSuggestionTapped(Map<String, dynamic> place) async {
    _removeOverlay();

    final placeId = place['place_id'] as String? ?? '';
    final description = place['description'] as String? ?? '';

    _controller.text = description;
    _focusNode.unfocus();

    double? lat;
    double? lng;

    try {
      final details =
          await widget.placesService.getPlaceDetails(placeId: placeId);
      final geometry = details['geometry'] as Map<String, dynamic>?;
      final location = geometry?['location'] as Map<String, dynamic>?;
      lat = (location?['lat'] as num?)?.toDouble();
      lng = (location?['lng'] as num?)?.toDouble();
    } catch (_) {}

    _sessionToken = const Uuid().v4();

    widget.onPlaceSelected(description, placeId, lat, lng);
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return CompositedTransformTarget(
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
          onTapOutside: (_) {
            _focusNode.unfocus();
            _removeOverlay();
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
                          _controller.clear();
                          _removeOverlay();
                          setState(() => _suggestions = []);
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
    );
  }
}
