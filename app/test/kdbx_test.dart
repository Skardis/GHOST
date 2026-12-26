import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/keepass/kdbx_crypto.dart';
import 'package:ghost_app/keepass/kdbx_reader.dart';
import 'package:ghost_app/keepass/keepass_client.dart';

const _sig = [0x03, 0xD9, 0xA2, 0x9A, 0x67, 0xFB, 0x4B, 0xB5];
const _cipherAes = [
  0x31, 0xC1, 0xF2, 0xE6, 0xBF, 0x71, 0x43, 0x50,
  0xBE, 0x58, 0x05, 0x21, 0x6A, 0xFC, 0x5A, 0xFF,
];
const _cipherChaCha = [
  0xD6, 0x03, 0x8A, 0x2B, 0x8B, 0x6F, 0x4C, 0xB5,
  0xA5, 0x24, 0x33, 0x9A, 0x31, 0xDB, 0xB5, 0x9A,
];
const _kdfArgon2d = [
  0xEF, 0x63, 0x6D, 0xDF, 0x8C, 0x29, 0x44, 0x4B,
  0x91, 0xF7, 0xA9, 0xA4, 0x03, 0xE3, 0x0A, 0x0C,
];
const _kdfArgon2id = [
  0x9E, 0x29, 0x8B, 0x19, 0x56, 0xDB, 0x47, 0x73,
  0xB2, 0x3D, 0xFC, 0x3E, 0xC6, 0xF0, 0xA1, 0xE6,
];

void _addHeaderFieldV3(BytesBuilder out, int id, List<int> data) {
  out.addByte(id);
  final len = ByteData(2)..setUint16(0, data.length, Endian.little);
  out.add(len.buffer.asUint8List());
  out.add(data);
}

void _addHeaderFieldV4(BytesBuilder out, int id, List<int> data) {
  out.addByte(id);
  final len = ByteData(4)..setUint32(0, data.length, Endian.little);
  out.add(len.buffer.asUint8List());
  out.add(data);
}

void _addVdEntry(BytesBuilder out, int type, String name, List<int> val) {
  final nb = utf8.encode(name);
  out.addByte(type);
  out.add((ByteData(4)..setUint32(0, nb.length, Endian.little)).buffer.asUint8List());
  out.add(nb);
  out.add((ByteData(4)..setUint32(0, val.length, Endian.little)).buffer.asUint8List());
  out.add(val);
}

Uint8List _u32le(int v) =>
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();

Uint8List _u64le(int v) =>
    (ByteData(8)..setUint64(0, v, Endian.little)).buffer.asUint8List();

String _protectSalsa(Salsa20Stream s, String plain) =>
    base64Encode(s.process(Uint8List.fromList(utf8.encode(plain))));

String _protectChaCha(ChaCha20Stream c, String plain) =>
    base64Encode(c.process(Uint8List.fromList(utf8.encode(plain))));

Future<Uint8List> _buildKdbx3({
  required String password,
}) async {
  final masterSeed = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final transformSeed = Uint8List.fromList(List.generate(32, (i) => i + 33));
  final iv = Uint8List.fromList(List.generate(16, (i) => i + 65));
  final protectedKey = Uint8List.fromList(List.generate(32, (i) => i + 81));
  final startBytes = Uint8List.fromList(List.generate(32, (i) => i + 113));
  const rounds = 10;

  final salsaKey = computeSha256(protectedKey);
  final salsa = Salsa20Stream(salsaKey, kdbxSalsa20Iv);

  final pHistory = _protectSalsa(salsa, 'old-secret');
  final pRecycle = _protectSalsa(salsa, 'deleted-secret');
  final pGitHub = _protectSalsa(salsa, 'gh-super-secret');

  final xml = '''<?xml version="1.0" encoding="utf-8"?>
<KeePassFile>
  <Meta>
    <RecycleBinEnabled>true</RecycleBinEnabled>
    <RecycleBinUuid>RECYCLEBINUUID12</RecycleBinUuid>
  </Meta>
  <Root>
    <Group>
      <UUID>ROOTUUID12345678</UUID>
      <Entry>
        <UUID>HISTENTRY1234567</UUID>
        <String><Key>Title</Key><Value>ActiveWithHistory</Value></String>
        <String><Key>UserName</Key><Value>alice</Value></String>
        <String><Key>Password</Key><Value Protected="True">$pHistory</Value></String>
        <History>
          <Entry>
            <String><Key>Title</Key><Value>ActiveWithHistoryOld</Value></String>
            <String><Key>Password</Key><Value Protected="True">$pRecycle</Value></String>
          </Entry>
        </History>
      </Entry>
      <Group>
        <UUID>RECYCLEBINUUID12</UUID>
        <Entry>
          <UUID>TRASHENTRY123456</UUID>
          <String><Key>Title</Key><Value>DeletedItem</Value></String>
          <String><Key>Password</Key><Value>plain-trash</Value></String>
        </Entry>
      </Group>
      <Entry>
        <UUID>GITHUBENTRY12345</UUID>
        <String><Key>Title</Key><Value>GitHub</Value></String>
        <String><Key>UserName</Key><Value>dev@example.com</Value></String>
        <String><Key>Password</Key><Value Protected="True">$pGitHub</Value></String>
        <String><Key>URL</Key><Value>https://github.com</Value></String>
      </Entry>
    </Group>
  </Root>
</KeePassFile>''';

  final compressed = Uint8List.fromList(gzip.encode(utf8.encode(xml)));
  final hashed = BytesBuilder()
    ..add(_u32le(0))
    ..add(computeSha256(compressed))
    ..add(_u32le(compressed.length))
    ..add(compressed)
    ..add(_u32le(1))
    ..add(Uint8List(32))
    ..add(_u32le(0));

  final plainPayload = BytesBuilder()
    ..add(startBytes)
    ..add(hashed.toBytes());

  final composite = buildCompositeKey(password: password);
  final transformed = await aesKdfTransform(composite, transformSeed, rounds);
  final masterKey = computeSha256([...masterSeed, ...transformed]);

  final aes = const DartAesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);
  final encBox = await aes.encrypt(
    plainPayload.toBytes(),
    secretKey: SecretKey(masterKey),
    nonce: iv,
  );

  final out = BytesBuilder()
    ..add(_sig)
    ..add([0x01, 0x00, 0x03, 0x00]); // KDBX 3.1
  _addHeaderFieldV3(out, 2, _cipherAes);
  _addHeaderFieldV3(out, 3, _u32le(1));
  _addHeaderFieldV3(out, 4, masterSeed);
  _addHeaderFieldV3(out, 5, transformSeed);
  _addHeaderFieldV3(out, 6, _u64le(rounds));
  _addHeaderFieldV3(out, 7, iv);
  _addHeaderFieldV3(out, 8, protectedKey);
  _addHeaderFieldV3(out, 9, startBytes);
  _addHeaderFieldV3(out, 10, _u32le(2)); // Salsa20
  _addHeaderFieldV3(out, 0, [0x0D, 0x0A, 0x0D, 0x0A]);
  out.add(encBox.cipherText);
  return out.toBytes();
}

Future<Uint8List> _buildKdbx4({
  required String? password,
  Uint8List? keyFileBytes,
  required bool useArgon2id,
  required bool useChaChaOuter,
  required String xmlBody,
  required Uint8List protectedKey,
}) async {
  final masterSeed = Uint8List.fromList(List.generate(32, (i) => (i * 3) & 0xFF));
  final salt = Uint8List.fromList(List.generate(32, (i) => (i * 7 + 5) & 0xFF));
  final iv = Uint8List.fromList(
    List.generate(useChaChaOuter ? 12 : 16, (i) => (i * 11 + 2) & 0xFF),
  );
  const memKiB = 64;
  const iterations = 2;
  const parallelism = 1;
  const version = 0x13;

  final vd = BytesBuilder()..add([0x00, 0x01]); // VariantDictionary 1.0
  _addVdEntry(vd, 0x42, r'$UUID', useArgon2id ? _kdfArgon2id : _kdfArgon2d);
  _addVdEntry(vd, 0x42, 'S', salt);
  _addVdEntry(vd, 0x04, 'P', _u32le(parallelism));
  _addVdEntry(vd, 0x05, 'M', _u64le(memKiB * 1024));
  _addVdEntry(vd, 0x05, 'I', _u64le(iterations));
  _addVdEntry(vd, 0x04, 'V', _u32le(version));
  vd.addByte(0);

  final hdr = BytesBuilder()
    ..add(_sig)
    ..add([0x00, 0x00, 0x04, 0x00]); // KDBX 4.0
  _addHeaderFieldV4(hdr, 2, useChaChaOuter ? _cipherChaCha : _cipherAes);
  _addHeaderFieldV4(hdr, 3, _u32le(1)); // GZip
  _addHeaderFieldV4(hdr, 4, masterSeed);
  _addHeaderFieldV4(hdr, 7, iv);
  _addHeaderFieldV4(hdr, 11, vd.toBytes());
  _addHeaderFieldV4(hdr, 0, [0x0D, 0x0A, 0x0D, 0x0A]);
  final headerBytes = hdr.toBytes();

  final innerHdr = BytesBuilder();
  _addHeaderFieldV4(innerHdr, 1, _u32le(3)); // ChaCha20 inner stream
  _addHeaderFieldV4(innerHdr, 2, protectedKey);
  _addHeaderFieldV4(innerHdr, 0, const []);
  final innerPayload = BytesBuilder()
    ..add(innerHdr.toBytes())
    ..add(utf8.encode(xmlBody));
  final compressedInner = Uint8List.fromList(gzip.encode(innerPayload.toBytes()));

  final composite = buildCompositeKey(password: password, keyFileBytes: keyFileBytes);
  final transformed = await argon2KdfTransform(
    argon2id: useArgon2id,
    compositeKey: composite,
    salt: salt,
    memoryKiB: memKiB,
    iterations: iterations,
    parallelism: parallelism,
    version: version,
  );
  final masterKey = computeSha256([...masterSeed, ...transformed]);
  final hmacKey = computeSha512([...masterSeed, ...transformed, 0x01]);

  Uint8List cipherBytes;
  if (useChaChaOuter) {
    cipherBytes = ChaCha20Stream(masterKey, iv).process(compressedInner);
  } else {
    final aes = const DartAesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);
    final box = await aes.encrypt(
      compressedInner,
      secretKey: SecretKey(masterKey),
      nonce: iv,
    );
    cipherBytes = Uint8List.fromList(box.cipherText);
  }

  Uint8List blockKey(int idx) {
    return computeSha512([..._u64le(idx), ...hmacKey]);
  }

  final headerHash = computeSha256(headerBytes);
  final headerHmac = computeHmacSha256(blockKey(-1), headerBytes);

  final block0Msg = [..._u64le(0), ..._u32le(cipherBytes.length), ...cipherBytes];
  final block0Hmac = computeHmacSha256(blockKey(0), block0Msg);
  final endMsg = [..._u64le(1), ..._u32le(0)];
  final endHmac = computeHmacSha256(blockKey(1), endMsg);

  final out = BytesBuilder()
    ..add(headerBytes)
    ..add(headerHash)
    ..add(headerHmac)
    ..add(block0Hmac)
    ..add(_u32le(cipherBytes.length))
    ..add(cipherBytes)
    ..add(endHmac)
    ..add(_u32le(0));
  return out.toBytes();
}

String _hexEncode(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

void main() {
  test('FIPS 197 AES-256 single-block vector', () {
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final pt = Uint8List.fromList([
      0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
      0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
    ]);
    final ct = Aes256Block(key).encryptBlock(pt);
    expect(
      _hexEncode(ct),
      '8EA2B7CA516745BFEAFC49904B496089',
    );
  });

  test('KDBX 3.1 decrypts, skips History & Recycle Bin without desyncing Salsa20', () async {
    final bytes = await _buildKdbx3(password: 'correct-horse');
    expect(KdbxReader.isValidKdbxHeader(bytes), isTrue);

    final client = KeepassClient();
    final items = await client.unlockWithCredentials(
      kdbxBytes: bytes,
      password: 'correct-horse',
    );

    expect(items.length, 2);
    expect(items[0].name, 'ActiveWithHistory');
    expect(items[0].password, 'old-secret');
    expect(items[1].name, 'GitHub');
    expect(items[1].password, 'gh-super-secret');
    expect(items[1].uris, ['https://github.com']);
  });

  test('KDBX 4.0 Argon2id + ChaCha20 parses all 3 KeePass TOTP formats', () async {
    final protectedKey = Uint8List.fromList(List.generate(64, (i) => i + 9));
    final h = computeSha512(protectedKey);
    final chacha = ChaCha20Stream(
      Uint8List.fromList(h.sublist(0, 32)),
      Uint8List.fromList(h.sublist(32, 44)),
    );
    final p1 = _protectChaCha(chacha, 'pw-one');
    final otp1 = _protectChaCha(
      chacha,
      'otpauth://totp/One?secret=JBSWY3DPEHPK3PXP&digits=6&period=30',
    );
    final p2 = _protectChaCha(chacha, 'pw-two');
    final seed2 = _protectChaCha(chacha, 'GEZDGNBVGY3TQOJQ');
    final p3 = _protectChaCha(chacha, 'pw-three');
    final b32_3 = _protectChaCha(chacha, 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');

    final xml = '''<?xml version="1.0" encoding="utf-8"?>
<KeePassFile>
  <Meta><RecycleBinEnabled>false</RecycleBinEnabled></Meta>
  <Root>
    <Group>
      <Entry>
        <UUID>1</UUID>
        <String><Key>Title</Key><Value>Alpha</Value></String>
        <String><Key>Password</Key><Value Protected="True">$p1</Value></String>
        <String><Key>otp</Key><Value Protected="True">$otp1</Value></String>
      </Entry>
      <Entry>
        <UUID>2</UUID>
        <String><Key>Title</Key><Value>Beta</Value></String>
        <String><Key>Password</Key><Value Protected="True">$p2</Value></String>
        <String><Key>TOTP Seed</Key><Value Protected="True">$seed2</Value></String>
        <String><Key>TOTP Settings</Key><Value>30;S</Value></String>
      </Entry>
      <Entry>
        <UUID>3</UUID>
        <String><Key>Title</Key><Value>Gamma</Value></String>
        <String><Key>Password</Key><Value Protected="True">$p3</Value></String>
        <String><Key>TimeOtp-Secret-Base32</Key><Value Protected="True">$b32_3</Value></String>
        <String><Key>TimeOtp-Length</Key><Value>8</Value></String>
        <String><Key>TimeOtp-Period</Key><Value>60</Value></String>
        <String><Key>TimeOtp-Algorithm</Key><Value>HMAC-SHA-256</Value></String>
      </Entry>
    </Group>
  </Root>
</KeePassFile>''';

    final bytes = await _buildKdbx4(
      password: 'vault-password',
      useArgon2id: true,
      useChaChaOuter: true,
      xmlBody: xml,
      protectedKey: protectedKey,
    );

    final client = KeepassClient();
    final items = await client.unlockWithCredentials(
      kdbxBytes: bytes,
      password: 'vault-password',
    );
    expect(items.length, 3);
    expect(items[0].totp, startsWith('otpauth://totp/One?'));
    expect(items[1].totp, 'steam://GEZDGNBVGY3TQOJQ');
    expect(items[2].totp, contains('algorithm=SHA256'));
    expect(items[2].totp, contains('digits=8'));
    expect(items[2].totp, contains('period=60'));

    // Biometric composite key roundtrip & lock
    final bioKey = client.exportCompositeKeyBase64();
    expect(bioKey, isNotNull);
    client.lock();
    expect(client.isUnlocked, isFalse);
    expect(client.logins, isEmpty);

    final restored = await client.unlockWithCompositeKey(
      kdbxBytes: bytes,
      compositeKeyBase64: bioKey!,
    );
    expect(restored.length, 3);
    expect(client.isUnlocked, isTrue);
  });

  test('KDBX 4.0 Argon2d + AES-CBC + XML v2.0 keyfile (keyfile-only)', () async {
    final keyBytes = Uint8List.fromList(List.generate(32, (i) => 0xA0 + (i & 0x0F)));
    final keyHashHex = _hexEncode(computeSha256(keyBytes).sublist(0, 4));
    final keyFileXml = utf8.encode('''<?xml version="1.0" encoding="UTF-8"?>
<KeyFile>
  <Meta><Version>2.0</Version></Meta>
  <Key><Data Hash="$keyHashHex">${_hexEncode(keyBytes)}</Data></Key>
</KeyFile>''');

    final protectedKey = Uint8List.fromList(List.generate(64, (i) => 200 - i));
    final h = computeSha512(protectedKey);
    final chacha = ChaCha20Stream(
      Uint8List.fromList(h.sublist(0, 32)),
      Uint8List.fromList(h.sublist(32, 44)),
    );
    final p = _protectChaCha(chacha, 'keyfile-secret');

    final xml = '''<?xml version="1.0" encoding="utf-8"?>
<KeePassFile>
  <Meta><RecycleBinEnabled>false</RecycleBinEnabled></Meta>
  <Root><Group>
    <Entry>
      <UUID>kf1</UUID>
      <String><Key>Title</Key><Value>Server</Value></String>
      <String><Key>Password</Key><Value Protected="True">$p</Value></String>
    </Entry>
  </Group></Root>
</KeePassFile>''';

    final bytes = await _buildKdbx4(
      password: null,
      keyFileBytes: Uint8List.fromList(keyFileXml),
      useArgon2id: false,
      useChaChaOuter: false,
      xmlBody: xml,
      protectedKey: protectedKey,
    );

    final client = KeepassClient();
    final items = await client.unlockWithCredentials(
      kdbxBytes: bytes,
      password: '',
      keyFileBytes: Uint8List.fromList(keyFileXml),
    );
    expect(items.length, 1);
    expect(items.first.name, 'Server');
    expect(items.first.password, 'keyfile-secret');

    await expectLater(
      client.unlockWithCredentials(kdbxBytes: bytes, password: 'wrong'),
      throwsA(isA<KdbxInvalidCredentialsException>()),
    );
  });
}
