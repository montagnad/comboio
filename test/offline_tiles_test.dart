import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';

import 'package:comboio/services/offline_route_downloader.dart';
import 'package:comboio/services/tile_cache.dart';

class _MemoryTileCache implements MapCachingProvider {
  final Map<String, CachedMapTile> tiles = {};

  @override
  bool get isSupported => true;

  @override
  Future<CachedMapTile?> getTile(String url) async => tiles[url];

  @override
  Future<void> putTile({
    required String url,
    required CachedMapTileMetadata metadata,
    Uint8List? bytes,
  }) async {
    tiles[url] = (bytes: bytes ?? Uint8List(0), metadata: metadata);
  }
}

void main() {
  test('latLngToTile converge para o padrão Web Mercator', () {
    expect(latLngToTile(const LatLng(0, 0), 1), (x: 1, y: 1));
    expect(latLngToTile(const LatLng(0, 0), 2), (x: 2, y: 2));
    // Perto do polo norte fica no topo (y = 0); longitude -180 na esquerda.
    expect(latLngToTile(const LatLng(85, -180), 2), (x: 0, y: 0));
    // Perto do polo sul fica na base (y = 2^z - 1).
    expect(latLngToTile(const LatLng(-85, 0), 2), (x: 2, y: 3));
  });

  test('resolveTileUrl substitui z, x e y', () {
    expect(
      resolveTileUrl('https://x/{z}/{x}/{y}.png', 15, 123, 456),
      'https://x/15/123/456.png',
    );
    final carto = cartoTileTemplate('voyager');
    expect(carto, contains('/voyager/{z}/{x}/{y}@2x.png'));
  });

  test('routeTileCoordinates cobre a rota com margem de 1 tile', () {
    // ~11 km para o norte, em linha reta.
    const route = [LatLng(0, 0), LatLng(0.1, 0)];
    final tiles = routeTileCoordinates(route, minZoom: 10, maxZoom: 12);

    // Um conjunto sem duplicatas e com os três zooms.
    expect(tiles.length, tiles.toSet().length);
    for (final zoom in [10, 11, 12]) {
      expect(tiles.where((t) => t.$1 == zoom), isNotEmpty);
    }

    // Cada amostra adiciona um bloco 3x3 no zoom 12; a rota de ~11 km passa
    // por alguns tiles, então o total fica bem abaixo de um exagero.
    expect(tiles.where((t) => t.$1 == 12).length, greaterThan(9));
    expect(tiles.where((t) => t.$1 == 12).length, lessThan(300));

    final start = latLngToTile(route.first, 12);
    expect(tiles, contains((12, start.x, start.y)));
    final end = latLngToTile(route.last, 12);
    expect(tiles, contains((12, end.x, end.y)));
  });

  test('ponto único gera o tile central e os 8 vizinhos por zoom', () {
    final tiles = routeTileCoordinates(
      const [LatLng(0, 0)],
      minZoom: 10,
      maxZoom: 10,
    );
    expect(tiles.length, 9);
  });

  test('plan e download gravam tiles no cache e pulam o que já existe', () async {
    const route = [LatLng(0, 0), LatLng(0.02, 0)];
    final cache = _MemoryTileCache();
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      return http.Response.bytes([1, 2, 3, 4], 200);
    });
    final downloader = OfflineRouteDownloader(client: client, cache: cache);
    addTearDown(downloader.dispose);

    final plan = await downloader.plan(routePoints: route, dark: false);
    expect(plan.pendingTiles, plan.totalTiles);
    expect(plan.pendingTiles, greaterThan(0));

    var progressCalls = 0;
    final result = await downloader.download(
      plan,
      onProgress: (done, failed) => progressCalls++,
    );

    expect(result.cancelled, isFalse);
    expect(result.failed, 0);
    expect(result.downloaded, plan.pendingTiles);
    expect(cache.tiles.length, plan.totalTiles);
    expect(requested.length, plan.pendingTiles);
    expect(progressCalls, plan.pendingTiles);
    expect(
      cache.tiles.values.every((tile) => !tile.metadata.isStale),
      isTrue,
    );

    // Planejar de novo não encontra mais nada para baixar.
    final secondPlan = await downloader.plan(routePoints: route, dark: false);
    expect(secondPlan.pendingTiles, 0);
    expect(secondPlan.cachedTiles, secondPlan.totalTiles);
    expect(secondPlan.upToDate, isTrue);
  });

  test('download conta falhas e continua os demais tiles', () async {
    const route = [LatLng(0, 0), LatLng(0, 0.01)];
    final cache = _MemoryTileCache();
    final okClient = MockClient((request) async {
      return http.Response.bytes([9, 9], 200);
    });
    final probe = OfflineRouteDownloader(client: okClient, cache: _MemoryTileCache());
    final samplePlan = await probe.plan(routePoints: route, dark: false);
    probe.dispose();
    final failingUrl = samplePlan.pendingUrls.first;

    final client = MockClient((request) async {
      if (request.url.toString() == failingUrl) {
        return http.Response('not found', 404);
      }
      return http.Response.bytes([7, 7], 200);
    });
    final downloader = OfflineRouteDownloader(client: client, cache: cache);
    addTearDown(downloader.dispose);

    final plan = await downloader.plan(routePoints: route, dark: false);
    final result = await downloader.download(plan);

    expect(result.failed, 1);
    expect(result.downloaded, plan.pendingTiles - 1);
    expect(cache.tiles.containsKey(failingUrl), isFalse);
  });
}
