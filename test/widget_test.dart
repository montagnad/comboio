import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:comboio/models.dart';

void main() {
  test('membro com velocidade baixa fica marcado como parado', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final member = Member(
      uid: 'a',
      name: 'Dani',
      color: 0xFF2962FF,
      position: const LatLng(38.7, -9.1),
      heading: 0,
      speedKmh: 0.5,
      battery: 70,
      lastSeen: now,
      connected: true,
    );

    expect(member.status(), MemberStatus.stopped);
    expect(
      member.copyWith(lastSeen: now - 180001).status(),
      MemberStatus.offline,
    );
  });

  test('sessão sobrevive a uma rodada de json', () {
    const session = Session(
      tripId: 'trip-1',
      uid: 'user-1',
      name: 'Dani',
      color: 0xFF2962FF,
      isOwner: true,
    );

    final restored = Session.fromStorage(session.toStorage());
    expect(restored, isNotNull);
    expect(restored!.tripId, 'trip-1');
    expect(restored.name, 'Dani');
    expect(restored.isOwner, isTrue);
  });
}
