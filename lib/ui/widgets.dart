import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../services/tile_cache.dart';

/// Realça tiles escuros do CARTO por um fator multiplicativo, sem offset:
/// o fundo continua escuro, mas ruas e textos ganham contraste.
TileBuilder _brightenTile(double factor) {
  return (context, tileWidget, tile) => ColorFiltered(
    colorFilter: ColorFilter.matrix(<double>[
      factor,
      0,
      0,
      0,
      0,
      0,
      factor,
      0,
      0,
      0,
      0,
      0,
      factor,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ]),
    child: tileWidget,
  );
}

TileBuilder? _tileBuilderFor(MapTileLayerSpec spec, {required bool dark}) {
  if (!usingCarto) {
    // Sem CARTO, escurece o tile claro do OSM em vez de exibi-lo claro.
    return dark ? darkModeTileBuilder : null;
  }
  if (!dark) return null;
  if (spec.style == 'dark_only_labels') return _brightenTile(1.4);
  if (spec.style == 'dark_nolabels') return _brightenTile(1.3);
  return null;
}

/// [labels] falso usa os tiles do CARTO sem texto — usado no modo primeira
/// pessoa, porque tiles raster giram os rótulos junto com o mapa.
///
/// No modo escuro os rótulos do `dark_all` são cinza sobre fundo quase
/// preto e ficam ilegíveis; por isso montamos a base sem texto (`dark_nolabels`,
/// realce leve) com a camada só de rótulos (`dark_only_labels`, realce maior)
/// por cima, em vez de realçar o tile completo.
///
/// [maxNativeZoom] limita o zoom máximo buscado na rede; usado quando o app
/// está offline para ampliar os tiles do zoom 15 já baixados em vez de pedir
/// tiles novos (que ficariam em branco).
List<Widget> buildTileLayers({
  bool labels = true,
  bool dark = false,
  int? maxNativeZoom,
}) {
  final specs = mapTileLayersFor(dark: dark, labels: labels);
  return [
    for (final spec in specs)
      TileLayer(
        urlTemplate: spec.urlTemplate,
        fallbackUrl: spec.fallbackUrlTemplate,
        userAgentPackageName: 'com.comboio.comboio',
        maxZoom: spec.isCarto ? 20 : 19,
        maxNativeZoom: maxNativeZoom ?? 19,
        tileBuilder: _tileBuilderFor(spec, dark: dark),
      ),
  ];
}

class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(999),
        boxShadow: const [
          BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 1)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: Colors.white),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class ColorPicker extends StatelessWidget {
  const ColorPicker({
    super.key,
    required this.colors,
    required this.selected,
    required this.onSelected,
  });

  final List<int> colors;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      children: colors.map((value) {
        final color = Color(value);
        final active = value == selected;
        return Semantics(
          selected: active,
          child: GestureDetector(
            onTap: () => onSelected(value),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 48,
              height: 42,
              decoration: BoxDecoration(
                color: active
                    ? color.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: active ? color : Colors.transparent,
                  width: 2,
                ),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(Icons.directions_car, color: color, size: 32),
                  if (active)
                    Positioned(
                      right: 1,
                      top: 1,
                      child: CircleAvatar(
                        radius: 8,
                        backgroundColor: color,
                        child: const Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 11,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// Créditos exigidos pelos provedores dos tiles do mapa. Com o CARTO
/// configurado, ele também precisa ser citado; sem chave, só o OSM.
String get mapAttribution =>
    usingCarto ? '© OpenStreetMap · © CARTO' : '© OpenStreetMap';

/// Créditos discretos sobre o mapa. Coloque dentro de um [Stack] que
/// contenha o mapa.
class MapAttribution extends StatelessWidget {
  const MapAttribution({super.key, this.alignment = Alignment.bottomRight});

  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Align(
      alignment: alignment,
      child: IgnorePointer(
        child: Container(
          margin: const EdgeInsets.all(6),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: (dark ? Colors.black : Colors.white).withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            mapAttribution,
            style: TextStyle(
              fontSize: 9,
              color: dark ? Colors.white70 : Colors.black87,
            ),
          ),
        ),
      ),
    );
  }
}

/// Ícone de bateria coerente com o nível (0–100) informado por cada carro.
IconData batteryIconFor(int? level) {
  if (level == null) return Icons.battery_unknown;
  if (level >= 95) return Icons.battery_full;
  if (level >= 80) return Icons.battery_6_bar;
  if (level >= 65) return Icons.battery_5_bar;
  if (level >= 50) return Icons.battery_4_bar;
  if (level >= 35) return Icons.battery_3_bar;
  if (level >= 20) return Icons.battery_2_bar;
  if (level >= 10) return Icons.battery_1_bar;
  return Icons.battery_alert;
}

const memberColors = <int>[
  0xFF2962FF, // azul
  0xFF00A86B, // verde
  0xFFE65100, // laranja
  0xFFC2185B, // rosa
  0xFF7B1FA2, // roxo
  0xFF00838F, // ciano
];
