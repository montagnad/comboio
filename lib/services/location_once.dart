import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

/// Pega uma posição única, para pré-visualizar rotas na tela de entrada antes
/// de iniciar o rastreamento contínuo. Retorna `null` se o GPS estiver
/// desligado, a permissão for negada ou não houver posição a tempo.
Future<LatLng?> currentLatLng() async {
  if (!await Geolocator.isLocationServiceEnabled()) return null;
  var permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    permission = await Geolocator.requestPermission();
  }
  if (permission == LocationPermission.denied ||
      permission == LocationPermission.deniedForever) {
    return null;
  }
  try {
    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 8),
      ),
    );
    return LatLng(position.latitude, position.longitude);
  } catch (_) {
    final last = await Geolocator.getLastKnownPosition();
    return last == null ? null : LatLng(last.latitude, last.longitude);
  }
}
