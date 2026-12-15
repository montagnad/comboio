import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:comboio/services/position_filter.dart';

/// Desloca para o norte `meters` metros a partir da origem.
LatLng north(double meters) => LatLng(meters / 111320.0, 0);

void main() {
  test('primeira amostra é aceita mesmo com precisão ruim', () {
    final filter = PositionFilter();
    final t0 = DateTime(2026, 1, 1, 12);

    final fix = filter.add(
      position: north(0),
      accuracy: 80,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0,
    );

    expect(fix, isNotNull);
    expect(fix!.accuracy, 80);
    expect(fix.moving, isFalse);
    expect(fix.heading, -1);

    // Depois da primeira, precisão pior que 35 m é descartada.
    final bad = filter.add(
      position: north(5),
      accuracy: 50,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0.add(const Duration(seconds: 1)),
    );
    expect(bad, isNull);
  });

  test('parado congela a posição e ignora o jitter do GPS', () {
    final filter = PositionFilter();
    final t0 = DateTime(2026, 1, 1, 12);
    filter.add(
      position: north(0),
      accuracy: 8,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0,
    );

    final jitter = [-6.0, 7.0, -4.0, 9.0, 3.0];
    for (var i = 0; i < jitter.length; i++) {
      final fix = filter.add(
        position: north(jitter[i]),
        accuracy: 8,
        speedMs: 0,
        heading: 0,
        hasHeading: false,
        at: t0.add(Duration(seconds: i + 1)),
      );
      expect(fix, isNotNull);
      expect(fix!.moving, isFalse);
      expect(fix.position.latitude, closeTo(0, 1e-12));
      expect(fix.position.longitude, closeTo(0, 1e-12));
    }
  });

  test('andando suaviza o deslocamento com média adaptativa', () {
    final filter = PositionFilter();
    final t0 = DateTime(2026, 1, 1, 12);
    filter.add(
      position: north(0),
      accuracy: 8,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0,
    );

    // 40 km/h ≈ 11,1 m/s.
    const speedMs = 40 / 3.6;
    final first = filter.add(
      position: north(11.1),
      accuracy: 8,
      speedMs: speedMs,
      heading: 0,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 1)),
    )!;
    expect(first.moving, isTrue);
    // alpha ≈ 0,65: fica entre a origem e a amostra crua.
    final firstMeters = first.position.latitude * 111320.0;
    expect(firstMeters, greaterThan(5));
    expect(firstMeters, lessThan(9));

    final second = filter.add(
      position: north(22.2),
      accuracy: 8,
      speedMs: speedMs,
      heading: 0,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 2)),
    )!;
    final secondMeters = second.position.latitude * 111320.0;
    expect(secondMeters, greaterThan(firstMeters));
    expect(secondMeters, lessThan(22.2));
  });

  test('rejeita salto fisicamente impossível', () {
    final filter = PositionFilter();
    final t0 = DateTime(2026, 1, 1, 12);
    filter.add(
      position: north(0),
      accuracy: 8,
      speedMs: 11,
      heading: 0,
      hasHeading: true,
      at: t0,
    );
    final before = filter.add(
      position: north(11),
      accuracy: 8,
      speedMs: 11,
      heading: 0,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 1)),
    )!;

    final jump = filter.add(
      position: north(5000),
      accuracy: 8,
      speedMs: 11,
      heading: 0,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 2)),
    );
    expect(jump, isNull);

    final next = filter.add(
      position: north(22),
      accuracy: 8,
      speedMs: 11,
      heading: 0,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 2)),
    )!;
    expect(
      next.position.latitude,
      greaterThanOrEqualTo(before.position.latitude),
    );
  });

  test('histerese evita oscilar entre parado e andando', () {
    final filter = PositionFilter();
    final t0 = DateTime(2026, 1, 1, 12);
    filter.add(
      position: north(0),
      accuracy: 8,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0,
    );

    // 2 km/h fica na zona morta: ainda parado.
    var fix = filter.add(
      position: north(0.5),
      accuracy: 8,
      speedMs: 2 / 3.6,
      heading: 0,
      hasHeading: false,
      at: t0.add(const Duration(seconds: 1)),
    )!;
    expect(fix.moving, isFalse);

    // 5 km/h entra em movimento.
    fix = filter.add(
      position: north(2),
      accuracy: 8,
      speedMs: 5 / 3.6,
      heading: 0,
      hasHeading: false,
      at: t0.add(const Duration(seconds: 2)),
    )!;
    expect(fix.moving, isTrue);

    // 2 km/h ainda mantém movimento (histerese).
    fix = filter.add(
      position: north(3),
      accuracy: 8,
      speedMs: 2 / 3.6,
      heading: 0,
      hasHeading: false,
      at: t0.add(const Duration(seconds: 3)),
    )!;
    expect(fix.moving, isTrue);

    // Duas amostras bem devagar consecutivas voltam para parado.
    fix = filter.add(
      position: north(3),
      accuracy: 8,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0.add(const Duration(seconds: 4)),
    )!;
    expect(fix.moving, isTrue);
    fix = filter.add(
      position: north(3),
      accuracy: 8,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0.add(const Duration(seconds: 5)),
    )!;
    expect(fix.moving, isFalse);
  });

  test('suaviza o rumo só quando há rumo válido e velocidade', () {
    final filter = PositionFilter();
    final t0 = DateTime(2026, 1, 1, 12);
    filter.add(
      position: north(0),
      accuracy: 8,
      speedMs: 0,
      heading: 0,
      hasHeading: false,
      at: t0,
    );

    var fix = filter.add(
      position: north(11),
      accuracy: 8,
      speedMs: 11,
      heading: 90,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 1)),
    )!;
    expect(fix.heading, closeTo(90, 0.01));

    fix = filter.add(
      position: north(22),
      accuracy: 8,
      speedMs: 11,
      heading: 180,
      hasHeading: true,
      at: t0.add(const Duration(seconds: 2)),
    )!;
    // delta de +90° com alpha 0,4 → 126°.
    expect(fix.heading, closeTo(126, 0.5));
  });
}
