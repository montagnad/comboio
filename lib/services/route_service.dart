import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class RouteStep {
  final String type;
  final String modifier;
  final String name;
  final LatLng location;
  final double distanceMeters;
  final double durationSeconds;
  final int? exit;

  const RouteStep({
    required this.type,
    required this.modifier,
    required this.name,
    required this.location,
    required this.distanceMeters,
    required this.durationSeconds,
    this.exit,
  });

  String get instruction {
    final road = name.trim().isEmpty ? null : name.trim();
    final turn = _turnText;
    switch (type) {
      case 'depart':
        return road != null ? 'Siga pela $road' : 'Siga em frente';
      case 'arrive':
        return 'Chegue ao destino';
      case 'roundabout':
      case 'rotary':
        final exitText = exit == null ? '' : ' e pegue a $exitª saída';
        return 'Na rotatória$exitText${road != null ? ' na $road' : ''}';
      case 'merge':
        return 'Entre${road != null ? ' na $road' : ''}';
      case 'fork':
        return 'Mantenha-se $_sideText${road != null ? ' na $road' : ''}';
      case 'new name':
      case 'continue':
        return road != null ? 'Continue na $road' : 'Siga em frente';
      case 'end of road':
        return 'No fim da rua, $turn${road != null ? ' na $road' : ''}';
      case 'turn':
      case 'ramp':
      case 'on ramp':
      case 'off ramp':
        return '${_capitalize(turn)}${road != null ? ' na $road' : ''}';
      default:
        return road != null ? 'Siga na $road' : 'Siga em frente';
    }
  }

  String get _turnText => switch (modifier) {
    'left' => 'vire à esquerda',
    'right' => 'vire à direita',
    'slight left' => 'vire levemente à esquerda',
    'slight right' => 'vire levemente à direita',
    'sharp left' => 'vire acentuadamente à esquerda',
    'sharp right' => 'vire acentuadamente à direita',
    'uturn' => 'faça o retorno',
    _ => 'siga em frente',
  };

  String get _sideText => switch (modifier) {
    'left' => 'à esquerda',
    'right' => 'à direita',
    'slight left' => 'levemente à esquerda',
    'slight right' => 'levemente à direita',
    _ => 'em frente',
  };

  static String _capitalize(String value) =>
      value.isEmpty ? value : '${value[0].toUpperCase()}${value.substring(1)}';
}

class RouteInfo {
  final List<LatLng> points;
  final double distanceMeters;
  final double durationSeconds;
  final List<RouteStep> steps;

  /// Distância acumulada de cada ponto da polilinha, em metros.
  final List<double> cumulative;

  const RouteInfo({
    required this.points,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.steps,
    required this.cumulative,
  });

  String get summary {
    final km = distanceMeters / 1000;
    final hours = durationSeconds ~/ 3600;
    final minutes = ((durationSeconds % 3600) / 60).round();
    final time = hours > 0
        ? '${hours}h${minutes.toString().padLeft(2, '0')}'
        : '$minutes min';
    return '${km.toStringAsFixed(0)} km • $time';
  }
}

/// Rota rodoviária pelo OSRM (dados OpenStreetMap, sem chave de API).
/// Guarda um cache curto para não repetir requisições a cada atualização de GPS.
class RouteService {
  static const _userAgent = 'comboio-app/1.0 (com.comboio.comboio)';
  static const _maxAge = Duration(minutes: 5);
  static const _maxDrift = 3000.0;

  final http.Client _client = http.Client();
  RouteInfo? _cached;
  LatLng? _cachedFrom;
  LatLng? _cachedTo;
  DateTime _cachedAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool _isFresh(LatLng from, LatLng to, DateTime now) {
    final cached = _cached;
    if (cached == null || _cachedFrom == null || _cachedTo == null) {
      return false;
    }
    if (now.difference(_cachedAt) > _maxAge) {
      return false;
    }
    if (_distance(_cachedTo!, to) > 100) {
      return false;
    }
    return _distance(_cachedFrom!, from) < _maxDrift;
  }

  Future<RouteInfo?> fetch(LatLng from, LatLng to) async {
    final now = DateTime.now();
    if (_isFresh(from, to, now)) return _cached;

    try {
      final path =
          '/route/v1/driving/${from.longitude},${from.latitude};${to.longitude},${to.latitude}';
      final uri = Uri.https('router.project-osrm.org', path, {
        'overview': 'full',
        'geometries': 'geojson',
        'steps': 'true',
      });
      final response = await _client
          .get(uri, headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return _cached;
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      if (decoded['code'] != 'Ok') return _cached;
      final routes = (decoded['routes'] as List?) ?? const [];
      if (routes.isEmpty) return _cached;

      final route = routes.first as Map<String, dynamic>;
      final coordinates =
          (((route['geometry'] as Map?)?['coordinates']) as List?) ?? const [];
      final points = coordinates.whereType<List>().map((pair) {
        return LatLng((pair[1] as num).toDouble(), (pair[0] as num).toDouble());
      }).toList();
      if (points.isEmpty) return _cached;

      final cumulative = <double>[0];
      for (var i = 1; i < points.length; i++) {
        cumulative.add(cumulative.last + _distance(points[i - 1], points[i]));
      }

      final steps = <RouteStep>[];
      final legs = (route['legs'] as List?) ?? const [];
      for (final leg in legs.whereType<Map<String, dynamic>>()) {
        final legSteps = (leg['steps'] as List?) ?? const [];
        for (final raw in legSteps.whereType<Map<String, dynamic>>()) {
          final maneuver = Map<String, dynamic>.from(
            maneuverOf(raw) ?? const {},
          );
          final location = (maneuver['location'] as List?) ?? const [0.0, 0.0];
          steps.add(
            RouteStep(
              type: maneuver['type'] as String? ?? 'continue',
              modifier: maneuver['modifier'] as String? ?? '',
              name: raw['name'] as String? ?? '',
              location: LatLng(
                (location[1] as num).toDouble(),
                (location[0] as num).toDouble(),
              ),
              distanceMeters: (raw['distance'] as num?)?.toDouble() ?? 0,
              durationSeconds: (raw['duration'] as num?)?.toDouble() ?? 0,
              exit: maneuver['exit'] is num
                  ? (maneuver['exit'] as num).toInt()
                  : null,
            ),
          );
        }
      }

      _cached = RouteInfo(
        points: points,
        distanceMeters: (route['distance'] as num?)?.toDouble() ?? 0,
        durationSeconds: (route['duration'] as num?)?.toDouble() ?? 0,
        steps: steps,
        cumulative: cumulative,
      );
      _cachedFrom = from;
      _cachedTo = to;
      _cachedAt = now;
      return _cached;
    } catch (_) {
      // Sem rede: mantemos a rota anterior, se houver.
      return _cached;
    }
  }

  static Map<String, dynamic>? maneuverOf(Map<String, dynamic> step) {
    final maneuver = step['maneuver'];
    return maneuver is Map ? Map<String, dynamic>.from(maneuver) : null;
  }

  static double _distance(LatLng a, LatLng b) =>
      const Distance().as(LengthUnit.Meter, a, b);
}
