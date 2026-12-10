import 'dart:convert';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../models.dart';

class PlaceResult {
  final String title;
  final String subtitle;

  /// Endereço completo, para exibir na tela de confirmação do local.
  final String address;
  final LatLng position;
  final StopType suggestedType;

  const PlaceResult({
    required this.title,
    required this.subtitle,
    this.address = '',
    required this.position,
    required this.suggestedType,
  });
}

/// Busca de lugares sem chave de API.
///
/// Nominatim vem primeiro: mede ~0,5s contra dezenas de segundos do Photon
/// (que estourava o timeout em toda busca, atrasando os resultados).
/// Photon fica como fallback para POIs que o Nominatim não devolve.
/// Nenhum dos dois deve ser chamado mais de uma vez por segundo — o widget de busca
/// aplica debounce de 250 ms. Um único cliente HTTP é reutilizado (conexão
/// keep-alive) e os resultados são cacheados por termo, para não repetir
/// a ida à rede ao corrigir/apagar texto.
class PlaceSearch {
  static const _userAgent = 'comboio-app/1.0 (com.comboio.comboio)';
  static const _headers = {
    'User-Agent': _userAgent,
    'Accept': 'application/json',
  };

  final http.Client _client = http.Client();
  final Map<String, List<PlaceResult>> _cache = {};

  void close() => _client.close();

  Future<List<PlaceResult>> search(String query, {LatLng? near}) async {
    final term = query.trim();
    if (term.length < 3) return const [];

    final cacheKey =
        '${term.toLowerCase()}|${near == null ? '-' : '${near.latitude.toStringAsFixed(1)},${near.longitude.toStringAsFixed(1)}'}';
    final cached = _cache[cacheKey];
    if (cached != null) return cached;

    // Endereço colado completo (complemento, CEP, país) costuma não
    // geocodificar; tenta versões simplificadas em sequência antes de
    // desistir — a última é só a cidade, para o usuário ajustar o pino.
    var results = await _searchNominatim(term, near);
    if (results.isEmpty) {
      // OSM não tem toda rua/endereço do Brasil; o Geocoder do Android
      // (backend do Google na maioria dos aparelhos) costuma resolver.
      results = await _searchPlatform(term);
    }
    if (results.isEmpty) {
      for (final variant in _simplifiedQueries(term)) {
        results = await _searchNominatim(variant, near);
        if (results.isNotEmpty) break;
      }
    }
    if (results.isEmpty) {
      results = await _searchPhoton(term, near);
    }
    if (results.isNotEmpty) {
      if (_cache.length >= 50) _cache.remove(_cache.keys.first);
      _cache[cacheKey] = results;
    }
    return results;
  }

  /// Variações progressivamente mais simples de um endereço colado:
  /// sem CEP → rua + cidade → só a cidade.
  static List<String> _simplifiedQueries(String term) {
    final parts =
        term.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (parts.length < 2) return const [];
    final cep = RegExp(r'\b\d{5}-?\d{3}\b');
    final withoutCep = parts
        .map((p) => p.replaceAll(cep, '').trim())
        .where((p) => p.isNotEmpty)
        .toList();
    final candidates = <String>[
      if (withoutCep.join(', ') != term) withoutCep.join(', '),
      if (parts.length >= 3) '${parts.first}, ${parts[2]}',
      if (parts.length >= 3) parts[2],
    ];
    final seen = <String>{term.toLowerCase()};
    return candidates
        .where((c) => seen.add(c.toLowerCase()))
        .toList();
  }

  static const _platformChannel = MethodChannel('comboio/geocode');

  /// Geocodificação do sistema (canal nativo em MainActivity). Qualquer
  /// falha — sem backend, sem rede, plugin ausente — volta lista vazia
  /// e o fluxo segue para as variantes do Nominatim.
  Future<List<PlaceResult>> _searchPlatform(String term) async {
    try {
      final raw = await _platformChannel
          .invokeListMethod<dynamic>('fromLocationName', {
            'query': term,
            'maxResults': 6,
            'locale': 'pt-BR',
          })
          .timeout(const Duration(seconds: 6));
      if (raw == null) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map(_platformResult)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  PlaceResult _platformResult(Map<dynamic, dynamic> data) {
    final lines =
        (data['addressLines'] as List<dynamic>? ?? const [])
            .whereType<String>()
            .toList();
    final full = lines.join(', ');
    final thoroughfare = data['thoroughfare'] as String?;
    final sub = data['subThoroughfare'] as String?;
    final feature = data['featureName'] as String?;
    final streetLine = [
      if (thoroughfare != null && thoroughfare.isNotEmpty) thoroughfare,
      if (sub != null && sub.isNotEmpty) sub,
    ].join(', ');
    final title = streetLine.isNotEmpty
        ? streetLine
        : (feature ?? (full.isNotEmpty ? full.split(',').first : 'Local selecionado'));
    final locality = [
      data['locality'] as String?,
      data['adminArea'] as String?,
    ].where((p) => p != null && p.isNotEmpty).join(', ');
    return PlaceResult(
      title: title,
      subtitle: locality.isEmpty ? title : locality,
      address: full.isNotEmpty ? full : [title, if (locality.isNotEmpty) locality].join(', '),
      position: LatLng(
        (data['latitude'] as num).toDouble(),
        (data['longitude'] as num).toDouble(),
      ),
      suggestedType: StopType.custom,
    );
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
      final response = await _client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 4));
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

    final addressParts = <String>{
      if (name != null && name.isNotEmpty) name,
      if (street != null && street.isNotEmpty)
        '$street${house != null ? ', $house' : ''}',
      if (city != null && city.isNotEmpty) city,
      if (state != null && state.isNotEmpty) state,
      if (p['postcode'] != null) p['postcode'] as String,
      if (p['country'] != null) p['country'] as String,
    };

    return PlaceResult(
      title: title,
      subtitle: subtitle.isEmpty ? title : subtitle,
      address: addressParts.join(', '),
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
      final response = await _client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return const [];

      final decoded = jsonDecode(utf8.decode(response.bodyBytes)) as List;
      return decoded.whereType<Map<String, dynamic>>().map((item) {
        final full = item['display_name'] as String? ?? 'Local selecionado';
        final parts = full.split(',').map((e) => e.trim()).toList();
        final title = parts.take(2).join(', ');
        return PlaceResult(
          title: title,
          subtitle: parts.skip(2).join(', '),
          address: full,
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
