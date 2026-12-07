import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../models.dart';

class PlaceResult {
  final String title;
  final String subtitle;
  final LatLng position;
  final StopType suggestedType;

  const PlaceResult({
    required this.title,
    required this.subtitle,
    required this.position,
    required this.suggestedType,
  });
}

/// Busca de lugares sem chave de API.
///
/// Photon (OpenStreetMap) tem boa cobertura de POIs no Brasil e é usado primeiro.
/// Nominatim entra como fallback para endereços estruturados (ex.: endereço do Airbnb).
/// Nenhum dos dois deve ser chamado mais de uma vez por segundo — o widget de busca
/// aplica debounce de 450 ms.
class PlaceSearch {
  static const _userAgent = 'comboio-app/1.0 (com.comboio.comboio)';

  Future<List<PlaceResult>> search(String query, {LatLng? near}) async {
    final term = query.trim();
    if (term.length < 3) return const [];

    final photon = await _searchPhoton(term, near);
    if (photon.isNotEmpty) return photon;
    return _searchNominatim(term, near);
  }

  Future<List<PlaceResult>> _searchPhoton(String term, LatLng? near) async {
    try {
      final uri = Uri.https('photon.komoot.io', '/api/', {
        'q': term,
        'limit': '6',
        if (near != null) ...{
          'lat': near.latitude.toStringAsFixed(5),
          'lon': near.longitude.toStringAsFixed(5),
          'location_bias_scale': '0.3',
        },
      });
      final response = await http
          .get(
            uri,
            headers: {'User-Agent': _userAgent, 'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return const [];

      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final features = (decoded['features'] as List?) ?? const [];
      return features
          .whereType<Map<String, dynamic>>()
          .map(_photonResult)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  PlaceResult _photonResult(Map<String, dynamic> feature) {
    final p = Map<String, dynamic>.from(
      feature['properties'] as Map? ?? const {},
    );
    final coords =
        (feature['geometry']?['coordinates'] as List?) ?? const [0, 0];
    final lng = (coords[0] as num).toDouble();
    final lat = (coords[1] as num).toDouble();

    final name = p['name'] as String?;
    final street = p['street'] as String?;
    final house = p['housenumber'] as String?;
    final city =
        p['city'] as String? ?? p['town'] as String? ?? p['village'] as String?;
    final state = p['state'] as String?;

    final title =
        name ??
        (street != null
            ? '$street${house != null ? ', $house' : ''}'
            : city ?? 'Local selecionado');
    final subtitle = [
      if (street != null && name != null)
        '$street${house != null ? ', $house' : ''}',
      city,
      state,
    ].where((part) => part != null && part.isNotEmpty).join(', ');

    return PlaceResult(
      title: title,
      subtitle: subtitle.isEmpty ? title : subtitle,
      position: LatLng(lat, lng),
      suggestedType: _typeFrom(
        p['osm_key'] as String?,
        p['osm_value'] as String?,
      ),
    );
  }

  Future<List<PlaceResult>> _searchNominatim(String term, LatLng? near) async {
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'format': 'jsonv2',
        'q': term,
        'limit': '6',
        'accept-language': 'pt',
        'countrycodes': 'br',
        if (near != null)
          'viewbox': [
            (near.longitude - 2).toStringAsFixed(4),
            (near.latitude + 2).toStringAsFixed(4),
            (near.longitude + 2).toStringAsFixed(4),
            (near.latitude - 2).toStringAsFixed(4),
          ].join(','),
      });
      final response = await http
          .get(
            uri,
            headers: {'User-Agent': _userAgent, 'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return const [];

      final decoded = jsonDecode(utf8.decode(response.bodyBytes)) as List;
      return decoded.whereType<Map<String, dynamic>>().map((item) {
        final full = item['display_name'] as String? ?? 'Local selecionado';
        final parts = full.split(',').map((e) => e.trim()).toList();
        final title = parts.take(2).join(', ');
        return PlaceResult(
          title: title,
          subtitle: parts.skip(2).join(', '),
          position: LatLng(
            double.parse(item['lat'] as String),
            double.parse(item['lon'] as String),
          ),
          suggestedType: _typeFrom(
            item['category'] as String?,
            item['type'] as String?,
          ),
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  static StopType _typeFrom(String? key, String? value) {
    final joined = '${key ?? ''} ${value ?? ''}'.toLowerCase();
    if (joined.contains('fuel') || joined.contains('gas_station')) {
      return StopType.fuel;
    }
    if (joined.contains('toilet')) return StopType.restroom;
    if (joined.contains('restaurant') ||
        joined.contains('fast_food') ||
        joined.contains('cafe') ||
        joined.contains('bar')) {
      return StopType.food;
    }
    return StopType.custom;
  }
}
