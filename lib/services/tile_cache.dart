import 'package:flutter/foundation.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:path_provider/path_provider.dart';

/// Chave do CARTO passada no build: `--dart-define=CARTO_KEY=...`.
const String cartoKey = String.fromEnvironment('CARTO_KEY');

const String _osmTileTemplate =
    'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

/// Zooms baixados pelo download offline da rota. Acima disso o mapa usa o
/// tile do zoom 15 ampliado (ex.: modo primeira pessoa no zoom 17).
const int offlineMinZoom = 8;
const int offlineMaxZoom = 15;

const int _tileCacheMaxBytes = 450 * 1024 * 1024;

/// Tiles em cache são considerados válidos por bastante tempo, para serem
/// servidos direto do disco quando o 4G cair (sem tentar a rede antes).
const Duration tileFreshAge = Duration(days: 180);

bool get usingCarto => cartoKey.isNotEmpty;

String cartoTileTemplate(String style) =>
    'https://basemaps.cartocdn.com/rastertiles/$style/{z}/{x}/{y}@2x.png'
    '?key=$cartoKey';

/// Uma camada de tiles do mapa: estilo, template de URL e um fallback opcional
/// (usado, por exemplo, pelo modo primeira pessoa claro, que cai para o
/// `voyager` normal quando o `voyager_nolabels` não está em cache offline).
class MapTileLayerSpec {
  const MapTileLayerSpec({
    required this.style,
    required this.urlTemplate,
    this.fallbackUrlTemplate,
  });

  final String style;
  final String urlTemplate;
  final String? fallbackUrlTemplate;

  bool get isCarto => style != 'osm';
}

/// Camadas usadas para desenhar o mapa no tema ([dark]) e modo ([labels])
/// atuais.
List<MapTileLayerSpec> mapTileLayersFor({
  required bool dark,
  required bool labels,
}) {
  if (!usingCarto) {
    return const [
      MapTileLayerSpec(style: 'osm', urlTemplate: _osmTileTemplate),
    ];
  }
  if (!dark) {
    if (labels) {
      return [
        MapTileLayerSpec(
          style: 'voyager',
          urlTemplate: cartoTileTemplate('voyager'),
        ),
      ];
    }
    // Primeira pessoa no tema claro: sem rótulos girando, mas com fallback
    // para o voyager (que é o que o download offline baixa).
    return [
      MapTileLayerSpec(
        style: 'voyager_nolabels',
        urlTemplate: cartoTileTemplate('voyager_nolabels'),
        fallbackUrlTemplate: cartoTileTemplate('voyager'),
      ),
    ];
  }
  if (!labels) {
    return [
      MapTileLayerSpec(
        style: 'dark_nolabels',
        urlTemplate: cartoTileTemplate('dark_nolabels'),
      ),
    ];
  }
  return [
    MapTileLayerSpec(
      style: 'dark_nolabels',
      urlTemplate: cartoTileTemplate('dark_nolabels'),
    ),
    MapTileLayerSpec(
      style: 'dark_only_labels',
      urlTemplate: cartoTileTemplate('dark_only_labels'),
    ),
  ];
}

/// Camadas que o download offline da rota precisa baixar para o tema atual.
///
/// - Tema claro: só `voyager` (o modo primeira pessoa usa fallback para ele).
/// - Tema escuro: `dark_nolabels` (base e primeira pessoa) + `dark_only_labels`.
List<MapTileLayerSpec> offlineTileLayersFor({required bool dark}) {
  if (!usingCarto) {
    return mapTileLayersFor(dark: dark, labels: true);
  }
  if (dark) {
    return [
      MapTileLayerSpec(
        style: 'dark_nolabels',
        urlTemplate: cartoTileTemplate('dark_nolabels'),
      ),
      MapTileLayerSpec(
        style: 'dark_only_labels',
        urlTemplate: cartoTileTemplate('dark_only_labels'),
      ),
    ];
  }
  return [
    MapTileLayerSpec(
      style: 'voyager',
      urlTemplate: cartoTileTemplate('voyager'),
    ),
  ];
}

/// Configura o cache persistente de tiles do flutter_map em um diretório que
/// o Android não limpa automaticamente (ao contrário do diretório de cache).
///
/// Precisa ser chamado uma vez no bootstrap, antes de qualquer mapa carregar
/// tiles, para que o `NetworkTileProvider` padrão use esta instância.
Future<void> initMapTileCache() async {
  if (kIsWeb) return;
  try {
    final directory = await getApplicationSupportDirectory();
    BuiltInMapCachingProvider.getOrCreateInstance(
      cacheDirectory: directory.path,
      maxCacheSize: _tileCacheMaxBytes,
      overrideFreshAge: tileFreshAge,
    );
  } catch (_) {
    // Se não der para usar o diretório persistente, o flutter_map segue com o
    // cache padrão (diretório de cache do app).
  }
}
