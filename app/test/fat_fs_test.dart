import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/storage/fat_fs.dart';
import 'package:ghost_app/storage/wifi_bridge_client.dart';

void main() {
  group('FatVolume FAT12 & FAT32', () {
    test('Formats 1.5MB FAT12, writes 8.3 & LFN files, reads back, and deletes',
        () async {
      final store = MemorySectorStore(3072);
      final vol = await FatVolume.formatFat12(store, totalSectors: 3072);

      final bpb = await vol.mount();
      expect(bpb.fatType, FatType.fat12);

      final keyBytes = Uint8List.fromList(
        List<int>.generate(2500, (i) => (i * 19 + 7) & 0xFF),
      );
      await vol.writeFile('id_ed25519', keyBytes);

      final pdfBytes = Uint8List.fromList(
        List<int>.generate(4096, (i) => (i ^ 0x5A) & 0xFF),
      );
      await vol.writeFile('my_school_report_2026.pdf', pdfBytes);

      final vol2 = FatVolume(store);
      final files = await vol2.listRootFiles();
      expect(files.length, 2);
      expect(files.map((f) => f.name).toSet(), {
        'id_ed25519',
        'my_school_report_2026.pdf',
      });

      final keyEntry = files.firstWhere((f) => f.name == 'id_ed25519');
      expect(await vol2.readFile(keyEntry), keyBytes);

      final pdfEntry =
          files.firstWhere((f) => f.name == 'my_school_report_2026.pdf');
      expect(await vol2.readFile(pdfEntry), pdfBytes);

      await vol2.deleteFile(keyEntry);
      final afterDelete = await FatVolume(store).listRootFiles();
      expect(afterDelete.length, 1);
      expect(afterDelete.first.name, 'my_school_report_2026.pdf');
    });

    test('Formats 64MB FAT32 over FileSectorStore with random-access writes',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('ghost_fat32_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final imgFile = File('${tempDir.path}/bridge.img');
      final store = FileSectorStore(imgFile, 131072);
      final vol = await FatVolume.formatFat32(store, totalSectors: 131072);

      final bpb = await vol.mount();
      expect(bpb.fatType, FatType.fat32);

      final payload = Uint8List.fromList(
        List<int>.generate(12000, (i) => (i * 31 + 3) & 0xFF),
      );
      await vol.writeFile('Presentation Slides Final.pptx', payload);
      await store.close();

      final store2 = FileSectorStore(imgFile, 131072);
      final vol2 = FatVolume(store2);
      final files = await vol2.listRootFiles();
      expect(files.length, 1);
      expect(files.first.name, 'Presentation Slides Final.pptx');
      expect(files.first.size, payload.length);
      expect(await vol2.readFile(files.first), payload);

      await vol2.deleteFile(files.first);
      expect(await FatVolume(store2).listRootFiles(), isEmpty);
      await store2.close();
    });
  });
}
