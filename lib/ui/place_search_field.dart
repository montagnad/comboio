import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../models.dart';
import '../services/place_search.dart';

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
    required this.onSelected,
  });

  final String label;
  final String? hint;
  final String? initialValue;
  final TextEditingController? controller;

  /// Posição usada para priorizar resultados próximos.
  final LatLng? near;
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
                  onTap: () => _select(result),
                );
              },
            ),
          ),
      ],
    );
  }

  static IconData _iconFor(StopType type) => switch (type) {
    StopType.restroom => Icons.wc,
    StopType.food => Icons.restaurant,
    StopType.fuel => Icons.local_gas_station,
    StopType.custom => Icons.place,
  };
}
