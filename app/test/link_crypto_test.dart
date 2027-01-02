import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/hid/keymap.dart';
import 'package:ghost_app/link/link_crypto.dart';
import 'package:ghost_app/link/link_models.dart';

void main() {
  test('Ed25519 identity and symmetric Safety Number', () async {
    final idA = await LinkIdentity.fromSeed(List<int>.filled(32, 0x11));
    final idB = await LinkIdentity.fromSeed(List<int>.filled(32, 0x22));

    expect(idA.publicKeyBytes.length, 32);
    expect(idB.publicKeyBytes.length, 32);

    final snAB = await LinkIdentity.computeSafetyNumber(
      idA.publicKeyBase64,
      idB.publicKeyBase64,
    );
    final snBA = await LinkIdentity.computeSafetyNumber(
      idB.publicKeyBase64,
      idA.publicKeyBase64,
    );
    expect(snAB.sas6, snBA.sas6);
    expect(snAB.hex8, snBA.hex8);
    expect(snAB.sas6.length, 6);
  });

  test('Full E2EE signed handshake, Blind-Type framing, and anti-replay', () async {
    final hostId = await LinkIdentity.fromSeed(List<int>.filled(32, 0x33));
    final clientId = await LinkIdentity.fromSeed(List<int>.filled(32, 0x44));
    const sid = 'sess-12345';

    final hostSess = await LinkE2eeSession.create(
      sessionId: sid,
      role: LinkRole.host,
      identity: hostId,
    );
    final clientSess = await LinkE2eeSession.create(
      sessionId: sid,
      role: LinkRole.client,
      identity: clientId,
    );

    final hostHello = await hostSess.buildHelloEnvelope();
    final clientHello = await clientSess.buildHelloEnvelope();

    final sasHost = await hostSess.processPeerHello(
      clientHello,
      expectedPeerPublicKey: clientId.publicKeyBase64,
    );
    final sasClient = await clientSess.processPeerHello(
      hostHello,
      expectedPeerPublicKey: hostId.publicKeyBase64,
    );

    expect(sasHost, sasClient);
    expect(hostSess.isReady, isTrue);
    expect(clientSess.isReady, isTrue);

    // Client pre-encodes HID keystrokes and encrypts them
    final encoded = HidKeymap.encodeText('Secret123!', BuiltInLayouts.usQwerty, pressEnter: true);
    final rawPayload = LinkE2eeSession.encodeTypeKeystrokes(
      encoded.keystrokes,
      delayMs: 14,
    );
    final frame1 = await clientSess.encryptEnvelope(
      LinkMsgType.typeKeystrokes,
      rawPayload,
    );
    zeroizeBytes(rawPayload);
    expect(rawPayload.every((b) => b == 0), isTrue);

    // Host decrypts and extracts HID keystrokes without any plaintext UTF-8 string
    final dec1 = await hostSess.decryptEnvelope(frame1);
    expect(dec1.msgType, LinkMsgType.typeKeystrokes);
    final typed = LinkE2eeSession.decodeTypeKeystrokes(dec1.payload);
    expect(typed.delayMs, 14);
    expect(typed.keystrokes, encoded.keystrokes);
    zeroizeBytes(dec1.payload);
    expect(dec1.payload.every((b) => b == 0), isTrue);

    // Replay of frame1 must fail
    await expectLater(hostSess.decryptEnvelope(frame1), throwsStateError);

    // Host sends encrypted ACK back to client
    final ackPayload = LinkE2eeSession.encodeAck(dec1.counter, LinkAckStatus.ok, 'Typed');
    final ackFrame = await hostSess.encryptEnvelope(LinkMsgType.ack, ackPayload);
    final decAck = await clientSess.decryptEnvelope(ackFrame);
    expect(decAck.msgType, LinkMsgType.ack);
    final ack = LinkE2eeSession.decodeAck(decAck.payload);
    expect(ack.reqCounter, dec1.counter);
    expect(ack.status, LinkAckStatus.ok);
    expect(ack.detail, 'Typed');

    hostSess.dispose();
    clientSess.dispose();
  });

  test('MitM tampered signature and key pinning rejection', () async {
    final hostId = await LinkIdentity.fromSeed(List<int>.filled(32, 0x55));
    final clientId = await LinkIdentity.fromSeed(List<int>.filled(32, 0x66));
    final attackerId = await LinkIdentity.fromSeed(List<int>.filled(32, 0x77));

    final hostSess = await LinkE2eeSession.create(
      sessionId: 'sess-mitm',
      role: LinkRole.host,
      identity: hostId,
    );
    final attackerSess = await LinkE2eeSession.create(
      sessionId: 'sess-mitm',
      role: LinkRole.client,
      identity: attackerId,
    );

    final attackerHello = await attackerSess.buildHelloEnvelope();
    await expectLater(
      hostSess.processPeerHello(
        attackerHello,
        expectedPeerPublicKey: clientId.publicKeyBase64,
      ),
      throwsStateError,
    );

    // Tampered signature byte
    final badSigBytes = b64UrlDecode(attackerHello['sig'] as String);
    badSigBytes[0] ^= 0xFF;
    final tamperedHello = {
      ...attackerHello,
      'sig': b64UrlNoPad(badSigBytes),
    };
    await expectLater(
      hostSess.processPeerHello(tamperedHello),
      throwsStateError,
    );
  });

  test('TYPE_KEYSTROKES rejects oversized batch > 512', () {
    final tooMany = List<HidKeystroke>.filled(513, const HidKeystroke(0, 0x04));
    expect(
      () => LinkE2eeSession.encodeTypeKeystrokes(tooMany, delayMs: 12),
      throwsArgumentError,
    );

    final spoofed = Uint8List.fromList([12, 0x01, 0x02]); // count = 513
    expect(
      () => LinkE2eeSession.decodeTypeKeystrokes(spoofed),
      throwsFormatException,
    );
  });

  test('LinkDeepLink round-trip and bare code parsing', () {
    const link = LinkDeepLink(
      code: 'ABCD-EFGH',
      serverUrl: 'https://relay.example.com',
      hostPublicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    );
    final uriStr = link.toUri().toString();
    expect(uriStr.startsWith('ghost://link?'), isTrue);

    final parsed = LinkDeepLink.tryParse(uriStr)!;
    expect(parsed.code, 'ABCD-EFGH');
    expect(parsed.serverUrl, 'https://relay.example.com');
    expect(parsed.hostPublicKey, 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');

    final bare = LinkDeepLink.tryParse('abcd efgh')!;
    expect(bare.code, 'ABCD-EFGH');
    expect(bare.serverUrl, isNull);
  });

  test('TYPE_TEXT payload roundtrip with UTF-8 diacritics and size limit', () {
    final payload = LinkE2eeSession.encodeTypeText(
      'Příliš žluťoučký kůň',
      pressEnter: true,
      delayMs: 20,
    );
    final decoded = LinkE2eeSession.decodeTypeText(payload);
    expect(decoded.text, 'Příliš žluťoučký kůň');
    expect(decoded.pressEnter, isTrue);
    expect(decoded.delayMs, 20);

    expect(
      () => LinkE2eeSession.encodeTypeText('a' * 4100),
      throwsArgumentError,
    );
  });

  test('CONSUMER_KEY and MOUSE_REPORT payload roundtrip', () {
    final media = LinkE2eeSession.encodeConsumerKey(0x00CD);
    expect(LinkE2eeSession.decodeConsumerKey(media), 0x00CD);
    final volUp = LinkE2eeSession.encodeConsumerKey(0x00E9);
    expect(LinkE2eeSession.decodeConsumerKey(volUp), 0x00E9);

    final mouse = LinkE2eeSession.encodeMouseReport(
      buttons: 0x05,
      dx: -42,
      dy: 17,
      wheel: -3,
      pan: 8,
    );
    final decoded = LinkE2eeSession.decodeMouseReport(mouse);
    expect(decoded.buttons, 0x05);
    expect(decoded.dx, -42);
    expect(decoded.dy, 17);
    expect(decoded.wheel, -3);
    expect(decoded.pan, 8);
  });

  test('LinkCapabilities backward compatibility and LinkDevice parsing', () {
    final legacy = LinkCapabilities.fromJson({
      'v': 1,
      'scopes': ['type'],
      'dongleName': 'GHOST-1234',
      'usbReady': true,
      'defaultLayout': 'us',
    });
    expect(legacy.directInputReady, isFalse);
    expect(legacy.platform, 'unknown');
    expect(legacy.supportsText, isFalse);
    expect(legacy.permissionNote, isNull);

    const full = LinkCapabilities(
      version: 2,
      scopes: ['type', 'text', 'media', 'mouse'],
      dongleName: 'MacBook',
      usbReady: false,
      defaultLayout: 'cz_qwertz',
      directInputReady: true,
      platform: 'macos',
      supportsText: true,
      supportsMedia: true,
      supportsMouse: true,
      permissionNote: 'Accessibility required',
    );
    final roundtrip = LinkCapabilities.fromJson(full.toJson());
    expect(roundtrip.directInputReady, isTrue);
    expect(roundtrip.platform, 'macos');
    expect(roundtrip.supportsText, isTrue);
    expect(roundtrip.supportsMedia, isTrue);
    expect(roundtrip.supportsMouse, isTrue);
    expect(roundtrip.permissionNote, 'Accessibility required');

    final dev = LinkDevice.fromJson({
      'id': 'dev-1',
      'name': 'Work PC',
      'platform': 'linux',
      'publicKey': 'pk',
      'allowDirectInput': true,
      'online': true,
      'hosting': false,
      'directInputReady': true,
      'lastSeenAt': 100,
      'createdAt': 50,
    });
    expect(dev.isDesktop, isTrue);
    expect(dev.canReceiveCommands, isTrue);
    final offline = dev.copyWith(online: false);
    expect(offline.canReceiveCommands, isFalse);
  });
}
