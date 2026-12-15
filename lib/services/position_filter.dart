import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Resultado de uma amostra do GPS depois de passar pelo [PositionFilter].
class PositionFix {
  const PositionFix({
    required this.position,
    required this.accuracy,
    required this.speedKmh,
    required this.heading,
    required this.moving,
  });

  final LatLng position;

  /// Precisão horizontal estimada, em metros.
  final double accuracy;

  final double speedKmh;

  /// Rumo em graus (0 = norte), suavizado. Fica `-1` enquanto nenhuma amostra
  /// válida de rumo chegou.
  final double heading;

  final bool moving;
}

/// Filtro leve para o stream de GPS. A ideia é deixar o marcador estável sem
/// esconder movimento real:
///
/// - descarta amostras com precisão pior que [_maxAccuracyMeters] (depois da
///   primeira, que é sempre aceita para não ficar sem posição);
/// - rejeita saltos fisicamente impossíveis;
/// - parado, congela a posição para matar o jitter do GPS;
/// - andando, suaviza o deslocamento com média exponencial adaptativa (quanto
///   pior a precisão, menor o peso da amostra nova);
/// - usa histerese entre parado e andando para não oscilar.
class PositionFilter {
  static const double _maxAccuracyMeters = 35.0;

  /// ~250 km/h: acima disso é salto de GPS, não deslocamento real.
  static const double _maxPlausibleSpeedMs = 70.0;

  static const double _enterMovingKmh = 3.0;
  static const double _exitMovingKmh = 1.0;
  static const double _headingMinSpeedKmh = 6.0;

  LatLng? _position;
  double _accuracy = 20.0;
  double _speedKmh = 0;
  double _heading = -1;
  bool _moving = false;
  int _slowSamples = 0;
  DateTime? _at;

  bool get isMoving => _moving;

  void reset() {
    _position = null;
    _accuracy = 20.0;
    _speedKmh = 0;
    _heading = -1;
    _moving = false;
    _slowSamples = 0;
    _at = null;
  }

  /// Processa uma amostra crua. [speedMs] nulo significa que o aparelho não
  /// informou velocidade (tratamos como parado). Retorna `null` quando a
  /// amostra deve ser ignorada.
  PositionFix? add({
    required LatLng position,
    required double accuracy,
    required double? speedMs,
    required double heading,
    required bool hasHeading,
    required DateTime at,
  }) {
    final effectiveAccuracy = accuracy > 0 ? accuracy : 20.0;
    final speedKmh = speedMs != null && speedMs >= 0
        ? (speedMs * 3.6).clamp(0.0, 300.0).toDouble()
        : 0.0;
    final previous = _position;

    if (previous == null) {
      _position = position;
      _accuracy = effectiveAccuracy;
      _speedKmh = speedKmh;
      _moving = speedKmh >= _enterMovingKmh;
      _applyHeading(
        heading,
        hasHeading: hasHeading,
        speedKmh: speedKmh,
        immediate: true,
      );
      _at = at;
      return _currentFix();
    }

    if (effectiveAccuracy > _maxAccuracyMeters) return null;

    final dtSeconds = at.difference(_at!).inMilliseconds / 1000.0;
    if (dtSeconds <= 0) return null;
    final step = dtSeconds.clamp(0.1, 10.0);
    final distance = _distanceMeters(previous, position);

    // Salto impossível para o tempo decorrido (com folga para o erro do GPS).
    final maxStep =
        _maxPlausibleSpeedMs * step + effectiveAccuracy + _accuracy;
    if (distance > maxStep) return null;

    final stillRadius = _stillRadius(effectiveAccuracy);
    if (_moving) {
      if (speedKmh <= _exitMovingKmh) {
        _slowSamples++;
        if (_slowSamples >= 2) _moving = false;
      } else {
        _slowSamples = 0;
      }
    } else if (speedKmh >= _enterMovingKmh || distance > stillRadius) {
      _moving = true;
      _slowSamples = 0;
    }

    final LatLng next;
    if (!_moving) {
      // Parado: mantém o ponto de repouso para matar o jitter do GPS.
      next = previous;
    } else if (dtSeconds >= 4.0) {
      // Ficou um tempo sem fix (túnel, subsolo etc.): encaixa direto.
      next = position;
    } else {
      final accuracyFactor = (12.0 / effectiveAccuracy.clamp(5.0, 30.0))
          .clamp(0.35, 1.0);
      final alpha = (0.65 * accuracyFactor * step).clamp(0.2, 0.9);
      next = LatLng(
        previous.latitude + (position.latitude - previous.latitude) * alpha,
        previous.longitude + (position.longitude - previous.longitude) * alpha,
      );
    }

    _position = next;
    _accuracy = effectiveAccuracy;
    _speedKmh = speedKmh;
    _applyHeading(
      heading,
      hasHeading: hasHeading,
      speedKmh: speedKmh,
      immediate: false,
    );
    _at = at;
    return _currentFix();
  }

  PositionFix _currentFix() => PositionFix(
    position: _position!,
    accuracy: _accuracy,
    speedKmh: _speedKmh,
    heading: _heading,
    moving: _moving,
  );

  void _applyHeading(
    double heading, {
    required bool hasHeading,
    required double speedKmh,
    required bool immediate,
  }) {
    if (!hasHeading || heading < 0 || speedKmh < _headingMinSpeedKmh) return;
    final normalized = heading % 360;
    if (_heading < 0 || immediate) {
      _heading = normalized;
      return;
    }
    final delta = ((normalized - _heading + 540) % 360) - 180;
    _heading = (_heading + delta * 0.4 + 360) % 360;
  }

  static double _stillRadius(double accuracy) =>
      (accuracy * 2.0).clamp(15.0, 40.0);

  static double _distanceMeters(LatLng a, LatLng b) {
    const earthRadius = 6371000.0;
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLng = (b.longitude - a.longitude) * math.pi / 180;
    final h =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return 2 * earthRadius * math.asin(math.min(1.0, math.sqrt(h)));
  }
}
