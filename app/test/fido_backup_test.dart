import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/models/fido_drive.dart';
import 'package:ghost_app/protocol/fido_backup.dart';

void main() {
  test('FidoBackupCrypto roundtrips encrypted master secret and passkeys', () async {
    final masterSecret = Uint8List.fromList(List.generate(32, (i) => (i * 7 + 3) & 0xFF));
    final cred = FidoResidentCred(
      slot: 4,
      rpIdHash: Uint8List.fromList(List.filled(32, 0xAB)),
      credNonce: Uint8List.fromList(List.filled(16, 0xCD)),
      userId: Uint8List.fromList([1, 2, 3, 4]),
      rpId: 'github.com',
      userName: 'skardis',
    );

    final encrypted = await FidoBackupCrypto.encryptBackup(
      masterSecret: masterSecret,
      signCounter: 42,
      creds: [cred],
      passphrase: 'correct-horse-battery-staple',
    );

    final bundle = await FidoBackupCrypto.decryptBackup(
      fileBytes: encrypted,
      passphrase: 'correct-horse-battery-staple',
    );

    expect(bundle.masterSecret, masterSecret);
    expect(bundle.signCounter, 42);
    expect(bundle.creds.length, 1);
    expect(bundle.creds.first.rpId, 'github.com');
    expect(bundle.creds.first.userName, 'skardis');
    expect(bundle.creds.first.credNonce, cred.credNonce);

    await expectLater(
      FidoBackupCrypto.decryptBackup(
        fileBytes: encrypted,
        passphrase: 'wrong-passphrase',
      ),
      throwsFormatException,
    );
  });
}
