import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models.dart';
import '../services/place_search.dart';
import '../services/route_service.dart';
import 'widgets.dart';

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
    this.confirmOnMap = true,
    required this.onSelected,
  });

  final String label;
  final String? hint;
  final String? initialValue;
  final TextEditingController? controller;

  /// Ao tocar num resultado, abre [PlaceConfirmScreen] com o endereço
  /// completo e o ponto no mapa; só devolve o resultado se o usuário
  /// confirmar com "É aqui mesmo".
  final bool confirmOnMap;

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
  bool _noResults = false;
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
    _search.close();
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
      if (_results.isNotEmpty || _searching || _noResults) {
        setState(() {
          _results = const [];
          _searching = false;
          _noResults = false;
        });
      }
      return;
    }
    setState(() {
      _searching = true;
      _noResults = false;
    });
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      final id = ++_requestId;
      final results = await _search.search(term, near: widget.near);
      if (!mounted || id != _requestId) return;
      setState(() {
        _results = results;
        _searching = false;
        _noResults = results.isEmpty;
      });
    });
  }

  Future<void> _select(PlaceResult result) async {
    if (widget.confirmOnMap) {
      final confirmed = await Navigator.of(context).push<PlaceResult>(
        MaterialPageRoute(builder: (_) => PlaceConfirmScreen(result: result)),
      );
      if (!mounted || confirmed == null) return;
      result = confirmed;
    }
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
        if (_noResults)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Nenhum endereço encontrado para essa busca — '
              'toque no mapa para marcar o local manualmente.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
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

/// Tela de confirmação do local escolhido na busca: endereço completo e
/// o ponto no mapa. Devolve o [PlaceResult] somente se o usuário tocar
/// em "É aqui mesmo"; "Escolher outro" retorna null.
class PlaceConfirmScreen extends StatelessWidget {
  const PlaceConfirmScreen({super.key, required this.result});

  final PlaceResult result;

  String get _fullAddress {
    if (result.address.isNotEmpty) return result.address;
    return [
      result.title,
      if (result.subtitle.isNotEmpty && result.subtitle != result.title)
        result.subtitle,
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Confirmar local')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  options: MapOptions(
                    initialCenter: result.position,
                    initialZoom: 16,
                  ),
                  children: [
                    ...buildTileLayers(
                      dark: Theme.of(context).brightness == Brightness.dark,
                    ),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: result.position,
                          width: 44,
                          height: 44,
                          alignment: Alignment.bottomCenter,
                          child: Icon(
                            Icons.place,
                            color: scheme.error,
                            size: 40,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const MapAttribution(),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'É aqui mesmo?',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _fullAddress,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  '${result.position.latitude.toStringAsFixed(5)}, '
                  '${result.position.longitude.toStringAsFixed(5)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    child: const Text('Escolher outro'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => Navigator.pop(context, result),
                    icon: const Icon(Icons.check),
                    label: const Text('É aqui mesmo'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
