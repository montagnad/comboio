import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../models.dart';
import '../services/place_search.dart';
import '../services/route_service.dart';

/// Campo de texto com busca de lugares (Photon + Nominatim) e debounce.
/// Ao selecionar um resultado, devolve o ponto no mapa e o tipo sugerido.
class PlaceSearchField extends StatefulWidget {
  const PlaceSearchField({
    super.key,
    required this.label,
    this.hint,
    this.initialValue,
    this.controller,
    this.near,
    this.routePoints,
    required this.onSelected,
  });

  final String label;
  final String? hint;
  final String? initialValue;
  final TextEditingController? controller;

  /// Posição usada para priorizar resultados próximos.
  final LatLng? near;

  /// Geometria da rota atual: cada resultado ganha o selo "na rota" ou a
  /// distância até a pista mais próxima.
  final List<LatLng>? routePoints;
  final ValueChanged<PlaceResult> onSelected;

  @override
  State<PlaceSearchField> createState() => _PlaceSearchFieldState();
}

class _PlaceSearchFieldState extends State<PlaceSearchField> {
  late final TextEditingController _controller;
  late final bool _ownsController;
  final PlaceSearch _search = PlaceSearch();
  List<PlaceResult> _results = const [];
  bool _searching = false;
  Timer? _debounce;
  bool _ignoringChanges = false;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller =
        widget.controller ??
        TextEditingController(text: widget.initialValue ?? '');
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.removeListener(_onTextChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  TextEditingController get controller => _controller;

  void _onTextChanged() {
    if (_ignoringChanges) return;
    _debounce?.cancel();
    final term = _controller.text.trim();
    if (term.length < 3) {
      if (_results.isNotEmpty || _searching) {
        setState(() {
          _results = const [];
          _searching = false;
        });
      }
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      final id = ++_requestId;
      final results = await _search.search(term, near: widget.near);
      if (!mounted || id != _requestId) return;
      setState(() {
        _results = results;
        _searching = false;
      });
    });
  }

  void _select(PlaceResult result) {
    _ignoringChanges = true;
    _controller.text = result.title;
    _ignoringChanges = false;
    setState(() {
      _results = const [];
      _searching = false;
    });
    widget.onSelected(result);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _controller,
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.hint,
            prefixIcon: const Icon(Icons.search),
            border: const OutlineInputBorder(),
            suffixIcon: _searching
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : null,
          ),
        ),
        if (_results.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            constraints: const BoxConstraints(maxHeight: 216),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: _results.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final result = _results[index];
                return ListTile(
                  dense: true,
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(
                      context,
                    ).colorScheme.primaryContainer,
                    child: Icon(
                      result.suggestedType == StopType.custom
                          ? Icons.place
                          : _iconFor(result.suggestedType),
                      size: 18,
                    ),
                  ),
                  title: Text(
                    result.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    result.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: _routeBadge(result),
                  onTap: () => _select(result),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget? _routeBadge(PlaceResult result) {
    final route = widget.routePoints;
    if (route == null || route.length < 2) return null;
    final distance = nearestOnRoute(route, result.position).distanceMeters;
    final onRoute = distance <= kOnRouteThresholdMeters;
    final color = onRoute ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00);
    final text = onRoute
        ? 'na rota • ${_fmt(distance)}'
        : '${_fmt(distance)} da rota';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            onRoute ? Icons.check_circle : Icons.route,
            size: 12,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  static String _fmt(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    final km = meters / 1000;
    return km >= 10
        ? '${km.round()} km'
        : '${km.toStringAsFixed(1).replaceAll('.', ',')} km';
  }

  static IconData _iconFor(StopType type) => switch (type) {
    StopType.restroom => Icons.wc,
    StopType.food => Icons.restaurant,
    StopType.fuel => Icons.local_gas_station,
    StopType.custom => Icons.place,
  };
}
