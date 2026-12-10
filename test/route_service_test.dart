import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:comboio/services/route_service.dart';

void main() {
  test('nearestOnRoute projeta o alvo no segmento e mede ao longo da rota', () {
    // Rota reta ao longo do equador, ~1,1 km por trecho.
    const points = [LatLng(0, 0), LatLng(0, 0.01), LatLng(0, 0.02)];

    // Alvo ~111 m ao norte do meio do segundo trecho.
    final info = nearestOnRoute(points, const LatLng(0.001, 0.015));

    expect(info.distanceMeters, closeTo(111, 15));
    expect(info.nearestPoint.latitude, closeTo(0, 0.0001));
    expect(info.nearestPoint.longitude, closeTo(0.015, 0.0001));
    // 0,015° de longitude no equador ≈ 1669 m ao longo da rota.
    expect(info.alongMeters, closeTo(1669, 30));
    // 0,02° de longitude no equador ≈ 2226 m de rota no total.
    expect(info.totalMeters, closeTo(2226, 40));
  });

  test('nearestOnRoute usa a extremidade quando o alvo passa do fim', () {
    const points = [LatLng(0, 0), LatLng(0, 0.01)];

    final info = nearestOnRoute(points, const LatLng(0.001, 0.02));

    expect(info.nearestPoint.longitude, closeTo(0.01, 0.0001));
    expect(info.alongMeters, closeTo(info.totalMeters, 1));
    expect(info.distanceMeters, greaterThan(1000));
  });

  test('rota vazia devolve distância infinita', () {
    final info = nearestOnRoute(const [], const LatLng(1, 2));
    expect(info.distanceMeters, double.infinity);
  });
}
