import 'dart:math';
import 'dart:typed_data';

abstract class SectorStore {
  Future<Uint8List> readSector(int lba);
  Future<void> writeSector(int lba, Uint8List sector512);
}

class MemorySectorStore implements SectorStore {
  MemorySectorStore(this.totalSectors)
      : _sectors = List<Uint8List?>.filled(totalSectors, null);

  final int totalSectors;
  final List<Uint8List?> _sectors;

  @override
  Future<Uint8List> readSector(int lba) async {
    if (lba < 0 || lba >= totalSectors) {
      throw RangeError.range(lba, 0, totalSectors - 1);
    }
    return Uint8List.fromList(_sectors[lba] ?? Uint8List(512));
  }

  @override
  Future<void> writeSector(int lba, Uint8List sector512) async {
    if (lba < 0 || lba >= totalSectors) {
      throw RangeError.range(lba, 0, totalSectors - 1);
    }
    if (sector512.length != 512) {
      throw ArgumentError('Sector must be 512 bytes');
    }
    _sectors[lba] = Uint8List.fromList(sector512);
  }
}

enum FatType { fat12, fat16, fat32 }

class FatFileEntry {
  const FatFileEntry({
    required this.name,
    required this.shortNameBytes,
    required this.size,
    required this.firstCluster,
    required this.dirSlotStart,
    required this.dirSlotCount,
    required this.isDirectory,
  });

  final String name;
  final Uint8List shortNameBytes;
  final int size;
  final int firstCluster;
  final int dirSlotStart;
  final int dirSlotCount;
  final bool isDirectory;
}

class _BpbInfo {
  const _BpbInfo({
    required this.fatType,
    required this.bytesPerSec,
    required this.secPerClus,
    required this.rsvdSecCnt,
    required this.numFats,
    required this.rootEntCnt,
    required this.totSec,
    required this.fatSz,
    required this.rootCluster,
    required this.firstDataSector,
    required this.firstRootDirSector,
    required this.rootDirSectors,
    required this.clusterCount,
  });

  final FatType fatType;
  final int bytesPerSec;
  final int secPerClus;
  final int rsvdSecCnt;
  final int numFats;
  final int rootEntCnt;
  final int totSec;
  final int fatSz;
  final int rootCluster;
  final int firstDataSector;
  final int firstRootDirSector;
  final int rootDirSectors;
  final int clusterCount;

  int get clusterBytes => bytesPerSec * secPerClus;

  int firstSectorOfCluster(int cluster) =>
      firstDataSector + (cluster - 2) * secPerClus;

  int get eofMarker => switch (fatType) {
        FatType.fat12 => 0x0FFF,
        FatType.fat16 => 0xFFFF,
        FatType.fat32 => 0x0FFFFFFF,
      };
}

class FatVolume {
  FatVolume(this.store);

  final SectorStore store;
  final Map<int, Uint8List> _cache = {};
  final Set<int> _dirty = {};
  _BpbInfo? _bpb;

  Future<Uint8List> _getSec(int lba) async {
    final hit = _cache[lba];
    if (hit != null) return hit;
    final loaded = await store.readSector(lba);
    _cache[lba] = loaded;
    return loaded;
  }

  Future<void> _putSec(int lba, Uint8List data) async {
    _cache[lba] = Uint8List.fromList(data);
    _dirty.add(lba);
  }

  Future<void> flush() async {
    final sorted = _dirty.toList()..sort();
    for (final lba in sorted) {
      final sec = _cache[lba];
      if (sec != null) {
        await store.writeSector(lba, sec);
      }
    }
    _dirty.clear();
  }

  void clearCache() {
    _cache.clear();
    _dirty.clear();
    _bpb = null;
  }

  static Future<FatVolume> formatFat12(
    SectorStore store, {
    int totalSectors = 3072,
    String label = 'GHOST VAULT',
  }) async {
    final vol = FatVolume(store);
    final sec = Uint8List(512);
    final bd = ByteData.sublistView(sec);
    sec.setRange(0, 3, [0xEB, 0x3C, 0x90]);
    _writeAscii(sec, 3, 'GHOST   ', 8);
    bd.setUint16(11, 512, Endian.little);
    sec[13] = 2; // 1 KB clusters
    bd.setUint16(14, 1, Endian.little);
    sec[16] = 2;
    bd.setUint16(17, 224, Endian.little);
    bd.setUint16(19, totalSectors, Endian.little);
    sec[21] = 0xF8;
    bd.setUint16(22, 5, Endian.little);
    bd.setUint16(24, 63, Endian.little);
    bd.setUint16(26, 16, Endian.little);
    sec[36] = 0x80;
    sec[38] = 0x29;
    bd.setUint32(39, 0x47485354, Endian.little);
    _writeAscii(sec, 43, label, 11);
    _writeAscii(sec, 54, 'FAT12   ', 8);
    sec[510] = 0x55;
    sec[511] = 0xAA;
    await vol._putSec(0, sec);

    final fat0 = Uint8List(512);
    fat0[0] = 0xF8;
    fat0[1] = 0xFF;
    fat0[2] = 0xFF;
    final zeros = Uint8List(512);
    for (var lba = 1; lba <= 10; lba++) {
      await vol._putSec(lba, (lba == 1 || lba == 6) ? fat0 : zeros);
    }

    final root0 = Uint8List(512);
    _writeAscii(root0, 0, label, 11);
    root0[11] = 0x08;
    await vol._putSec(11, root0);
    for (var lba = 12; lba <= 24; lba++) {
      await vol._putSec(lba, zeros);
    }
    await vol.flush();
    vol.clearCache();
    await vol.mount();
    return vol;
  }

  static Future<FatVolume> formatFat32(
    SectorStore store, {
    required int totalSectors,
    String label = 'GHOST DRIVE',
  }) async {
    // Use 4 KB clusters (8 sectors) for 128-512 MB or 1 KB (2 sectors) for 64 MB so clusters >= 65525.
    final secPerClus = totalSectors >= 524288 ? 8 : (totalSectors >= 262144 ? 4 : 1);
    const rsvdSecCnt = 32;
    const numFats = 2;
    const bytesPerSec = 512;

    // Approximate FAT32 size: (totSec - rsvd) / ((bytesPerSec * secPerClus / 4) + numFats)
    final tmpVal1 = totalSectors - rsvdSecCnt;
    final tmpVal2 = ((256 * secPerClus) + numFats) ~/ 2;
    final fatSz = (tmpVal1 + tmpVal2 - 1) ~/ tmpVal2;

    final vol = FatVolume(store);
    final sec = Uint8List(512);
    final bd = ByteData.sublistView(sec);
    sec.setRange(0, 3, [0xEB, 0x58, 0x90]);
    _writeAscii(sec, 3, 'GHOST   ', 8);
    bd.setUint16(11, bytesPerSec, Endian.little);
    sec[13] = secPerClus;
    bd.setUint16(14, rsvdSecCnt, Endian.little);
    sec[16] = numFats;
    bd.setUint16(17, 0, Endian.little);
    bd.setUint16(19, 0, Endian.little);
    sec[21] = 0xF8;
    bd.setUint16(22, 0, Endian.little);
    bd.setUint16(24, 63, Endian.little);
    bd.setUint16(26, 255, Endian.little);
    bd.setUint32(32, totalSectors, Endian.little);
    bd.setUint32(36, fatSz, Endian.little);
    bd.setUint16(42, 0, Endian.little);
    bd.setUint32(44, 2, Endian.little); // Root cluster = 2
    bd.setUint16(48, 1, Endian.little); // FSInfo = 1
    bd.setUint16(50, 6, Endian.little); // Backup boot = 6
    sec[64] = 0x80;
    sec[66] = 0x29;
    bd.setUint32(67, 0x47485354, Endian.little);
    _writeAscii(sec, 71, label, 11);
    _writeAscii(sec, 82, 'FAT32   ', 8);
    sec[510] = 0x55;
    sec[511] = 0xAA;
    await vol._putSec(0, sec);
    await vol._putSec(6, sec);

    // FSInfo sector
    final fsInfo = Uint8List(512);
    final fbd = ByteData.sublistView(fsInfo);
    fbd.setUint32(0, 0x41615252, Endian.little);
    fbd.setUint32(484, 0x61417272, Endian.little);
    fbd.setUint32(488, 0xFFFFFFFF, Endian.little);
    fbd.setUint32(492, 3, Endian.little);
    fsInfo[510] = 0x55;
    fsInfo[511] = 0xAA;
    await vol._putSec(1, fsInfo);
    await vol._putSec(7, fsInfo);

    // Zero reserved sectors
    final zeros = Uint8List(512);
    for (var s = 2; s < rsvdSecCnt; s++) {
      if (s == 6 || s == 7) continue;
      await vol._putSec(s, zeros);
    }

    // FAT1 & FAT2 initial entries: 0=0x0FFFFFF8, 1=0x0FFFFFFF, 2=0x0FFFFFFF (root dir)
    final fat0 = Uint8List(512);
    final fatBd = ByteData.sublistView(fat0);
    fatBd.setUint32(0, 0x0FFFFFF8, Endian.little);
    fatBd.setUint32(4, 0x0FFFFFFF, Endian.little);
    fatBd.setUint32(8, 0x0FFFFFFF, Endian.little);
    for (var f = 0; f < numFats; f++) {
      final base = rsvdSecCnt + f * fatSz;
      await vol._putSec(base, fat0);
      for (var s = 1; s < fatSz; s++) {
        await vol._putSec(base + s, zeros);
      }
    }

    // Root directory cluster (cluster 2)
    final dataStart = rsvdSecCnt + numFats * fatSz;
    final root0 = Uint8List(512);
    _writeAscii(root0, 0, label, 11);
    root0[11] = 0x08;
    await vol._putSec(dataStart, root0);
    for (var s = 1; s < secPerClus; s++) {
      await vol._putSec(dataStart + s, zeros);
    }

    await vol.flush();
    vol.clearCache();
    await vol.mount();
    return vol;
  }

  Future<_BpbInfo> mount() async {
    if (_bpb != null) return _bpb!;
    final sec0 = await _getSec(0);
    if (sec0[510] != 0x55 || sec0[511] != 0xAA) {
      throw const FormatException('Missing FAT boot signature');
    }
    final bd = ByteData.sublistView(sec0);
    final bytesPerSec = bd.getUint16(11, Endian.little);
    final secPerClus = sec0[13];
    final rsvdSecCnt = bd.getUint16(14, Endian.little);
    final numFats = sec0[16];
    final rootEntCnt = bd.getUint16(17, Endian.little);
    final totSec16 = bd.getUint16(19, Endian.little);
    final fatSz16 = bd.getUint16(22, Endian.little);
    final totSec32 = bd.getUint32(32, Endian.little);
    final fatSz32 = bd.getUint32(36, Endian.little);
    final rootCluster = bd.getUint32(44, Endian.little);

    if (bytesPerSec != 512 || secPerClus == 0 || numFats == 0) {
      throw const FormatException('Unsupported FAT geometry');
    }

    final fatSz = fatSz16 != 0 ? fatSz16 : fatSz32;
    final totSec = totSec16 != 0 ? totSec16 : totSec32;
    final rootDirSectors = ((rootEntCnt * 32) + (bytesPerSec - 1)) ~/ bytesPerSec;
    final firstRootDirSector = rsvdSecCnt + (numFats * fatSz);
    final firstDataSector = firstRootDirSector + rootDirSectors;
    final dataSec = totSec - firstDataSector;
    final clusterCount = dataSec ~/ secPerClus;

    final fatType = clusterCount < 4085
        ? FatType.fat12
        : (clusterCount < 65525 ? FatType.fat16 : FatType.fat32);

    _bpb = _BpbInfo(
      fatType: fatType,
      bytesPerSec: bytesPerSec,
      secPerClus: secPerClus,
      rsvdSecCnt: rsvdSecCnt,
      numFats: numFats,
      rootEntCnt: rootEntCnt,
      totSec: totSec,
      fatSz: fatSz,
      rootCluster: rootCluster < 2 ? 2 : rootCluster,
      firstDataSector: firstDataSector,
      firstRootDirSector: firstRootDirSector,
      rootDirSectors: rootDirSectors,
      clusterCount: clusterCount,
    );
    return _bpb!;
  }

  Future<List<FatFileEntry>> listRootFiles() async {
    final bpb = await mount();
    final slots = await _readRootDirectorySlots(bpb);
    final entries = <FatFileEntry>[];
    final lfnParts = <int, String>{};
    var lfnStart = -1;

    for (var i = 0; i < slots.length; i++) {
      final raw = slots[i];
      final first = raw[0];
      if (first == 0x00) break; // End of directory
      if (first == 0xE5) {
        lfnParts.clear();
        lfnStart = -1;
        continue;
      }
      final attr = raw[11];
      if (attr == 0x0F) {
        // VFAT LFN entry
        final ord = first & 0x1F;
        if ((first & 0x40) != 0) {
          lfnParts.clear();
          lfnStart = i;
        }
        lfnParts[ord] = _decodeLfnPart(raw);
        continue;
      }
      if ((attr & 0x08) != 0) {
        // Volume ID
        lfnParts.clear();
        lfnStart = -1;
        continue;
      }

      String name;
      if (lfnParts.isNotEmpty) {
        final keys = lfnParts.keys.toList()..sort();
        name = keys.map((k) => lfnParts[k]!).join();
      } else {
        name = _decodeShortName(raw);
      }

      final bd = ByteData.sublistView(raw);
      final hiCluster = bpb.fatType == FatType.fat32
          ? bd.getUint16(20, Endian.little)
          : 0;
      final loCluster = bd.getUint16(26, Endian.little);
      final firstCluster = (hiCluster << 16) | loCluster;
      final size = bd.getUint32(28, Endian.little);
      final slotStart = lfnStart >= 0 ? lfnStart : i;
      final slotCount = (i - slotStart) + 1;

      entries.add(
        FatFileEntry(
          name: name,
          shortNameBytes: Uint8List.fromList(raw.sublist(0, 11)),
          size: size,
          firstCluster: firstCluster,
          dirSlotStart: slotStart,
          dirSlotCount: slotCount,
          isDirectory: (attr & 0x10) != 0,
        ),
      );
      lfnParts.clear();
      lfnStart = -1;
    }

    return entries;
  }

  Future<Uint8List> readFile(FatFileEntry entry) async {
    if (entry.isDirectory || entry.size == 0 || entry.firstCluster < 2) {
      return Uint8List(0);
    }
    final bpb = await mount();
    final out = BytesBuilder(copy: false);
    var remaining = entry.size;
    var cluster = entry.firstCluster;
    var guard = 0;

    while (remaining > 0 && cluster >= 2 && guard < bpb.clusterCount + 4) {
      guard += 1;
      final startSec = bpb.firstSectorOfCluster(cluster);
      for (var s = 0; s < bpb.secPerClus && remaining > 0; s++) {
        final sec = await _getSec(startSec + s);
        final take = min(remaining, bpb.bytesPerSec);
        out.add(sec.sublist(0, take));
        remaining -= take;
      }
      final next = await _readFatEntry(bpb, cluster);
      if (_isEof(bpb, next)) break;
      cluster = next;
    }
    return out.takeBytes();
  }

  Future<void> writeFile(String filename, Uint8List data) async {
    final bpb = await mount();
    final existing = await listRootFiles();
    for (final e in existing) {
      if (e.name.toLowerCase() == filename.toLowerCase()) {
        await deleteFile(e, flushImmediately: false);
      }
    }

    // Refresh existing short names after deletion
    final refreshed = await listRootFiles();
    final usedShort = refreshed.map((e) => String.fromCharCodes(e.shortNameBytes)).toSet();

    // Allocate cluster chain
    final clustersNeeded =
        data.isEmpty ? 0 : (data.length + bpb.clusterBytes - 1) ~/ bpb.clusterBytes;
    final allocated = <int>[];
    if (clustersNeeded > 0) {
      var candidate = 2;
      while (allocated.length < clustersNeeded) {
        if (candidate >= bpb.clusterCount + 2) {
          throw StateError('Not enough free space on drive');
        }
        final val = await _readFatEntry(bpb, candidate);
        if (val == 0) {
          allocated.add(candidate);
        }
        candidate += 1;
      }
      for (var i = 0; i < allocated.length; i++) {
        final next = (i + 1 < allocated.length) ? allocated[i + 1] : bpb.eofMarker;
        await _writeFatEntry(bpb, allocated[i], next);
      }
      var offset = 0;
      for (final clus in allocated) {
        final baseSec = bpb.firstSectorOfCluster(clus);
        for (var s = 0; s < bpb.secPerClus; s++) {
          final sec = Uint8List(512);
          if (offset < data.length) {
            final take = min(512, data.length - offset);
            sec.setRange(0, take, data, offset);
            offset += take;
          }
          await _putSec(baseSec + s, sec);
        }
      }
    }

    // Build 8.3 + LFN directory entries
    final short11 = _makeUniqueShortName(filename, usedShort);
    final isPlain83 = _isStrictShortName(filename);
    final rawEntries = <Uint8List>[];
    if (!isPlain83) {
      rawEntries.addAll(_buildLfnEntries(filename, short11));
    }

    final dirEntry = Uint8List(32);
    dirEntry.setRange(0, 11, short11);
    dirEntry[11] = 0x20; // ARCHIVE
    final firstCluster = allocated.isEmpty ? 0 : allocated.first;
    final dbd = ByteData.sublistView(dirEntry);
    dbd.setUint16(20, (firstCluster >> 16) & 0xFFFF, Endian.little);
    dbd.setUint16(26, firstCluster & 0xFFFF, Endian.little);
    dbd.setUint32(28, data.length, Endian.little);
    rawEntries.add(dirEntry);

    await _insertRootDirEntries(bpb, rawEntries);
    await flush();
  }

  Future<void> deleteFile(
    FatFileEntry entry, {
    bool flushImmediately = true,
  }) async {
    final bpb = await mount();
    var cluster = entry.firstCluster;
    var guard = 0;
    while (cluster >= 2 && guard < bpb.clusterCount + 4) {
      guard += 1;
      final next = await _readFatEntry(bpb, cluster);
      await _writeFatEntry(bpb, cluster, 0);
      if (_isEof(bpb, next)) break;
      cluster = next;
    }

    for (var s = 0; s < entry.dirSlotCount; s++) {
      final slotIdx = entry.dirSlotStart + s;
      await _writeRootDirSlot(bpb, slotIdx, Uint8List(32)..[0] = 0xE5);
    }

    if (flushImmediately) {
      await flush();
    }
  }

  Future<List<Uint8List>> _readRootDirectorySlots(_BpbInfo bpb) async {
    final sectors = await _rootDirSectorList(bpb);
    final out = <Uint8List>[];
    for (final lba in sectors) {
      final sec = await _getSec(lba);
      for (var off = 0; off < 512; off += 32) {
        out.add(Uint8List.fromList(sec.sublist(off, off + 32)));
      }
    }
    return out;
  }

  Future<void> _writeRootDirSlot(_BpbInfo bpb, int slotIdx, Uint8List entry32) async {
    final sectors = await _rootDirSectorList(bpb);
    final secIdx = slotIdx ~/ 16;
    final off = (slotIdx % 16) * 32;
    if (secIdx >= sectors.length) {
      throw StateError('Root directory full');
    }
    final sec = Uint8List.fromList(await _getSec(sectors[secIdx]));
    sec.setRange(off, off + 32, entry32);
    await _putSec(sectors[secIdx], sec);
  }

  Future<void> _insertRootDirEntries(_BpbInfo bpb, List<Uint8List> items) async {
    var slots = await _readRootDirectorySlots(bpb);
    final needed = items.length;

    var runStart = -1;
    var runLen = 0;
    for (var i = 0; i < slots.length; i++) {
      final b0 = slots[i][0];
      if (b0 == 0x00 || b0 == 0xE5) {
        if (runStart < 0) runStart = i;
        runLen += 1;
        if (runLen >= needed) break;
      } else {
        runStart = -1;
        runLen = 0;
      }
    }

    if (runLen < needed && bpb.fatType == FatType.fat32) {
      // Extend FAT32 root directory by another cluster
      var lastCluster = bpb.rootCluster;
      while (true) {
        final next = await _readFatEntry(bpb, lastCluster);
        if (_isEof(bpb, next) || next < 2) break;
        lastCluster = next;
      }
      var newClus = 2;
      while (newClus < bpb.clusterCount + 2) {
        if (await _readFatEntry(bpb, newClus) == 0) break;
        newClus += 1;
      }
      if (newClus >= bpb.clusterCount + 2) {
        throw StateError('Disk full');
      }
      await _writeFatEntry(bpb, lastCluster, newClus);
      await _writeFatEntry(bpb, newClus, bpb.eofMarker);
      final base = bpb.firstSectorOfCluster(newClus);
      final zeros = Uint8List(512);
      for (var s = 0; s < bpb.secPerClus; s++) {
        await _putSec(base + s, zeros);
      }
      slots = await _readRootDirectorySlots(bpb);
      runStart = slots.length - (bpb.secPerClus * 16);
      runLen = bpb.secPerClus * 16;
    }

    if (runLen < needed || runStart < 0) {
      throw StateError('Root directory full');
    }

    for (var i = 0; i < items.length; i++) {
      await _writeRootDirSlot(bpb, runStart + i, items[i]);
    }
  }

  Future<List<int>> _rootDirSectorList(_BpbInfo bpb) async {
    if (bpb.fatType != FatType.fat32) {
      return [
        for (var i = 0; i < bpb.rootDirSectors; i++) bpb.firstRootDirSector + i
      ];
    }
    final out = <int>[];
    var clus = bpb.rootCluster;
    var guard = 0;
    while (clus >= 2 && guard < 128) {
      guard += 1;
      final base = bpb.firstSectorOfCluster(clus);
      for (var s = 0; s < bpb.secPerClus; s++) {
        out.add(base + s);
      }
      final next = await _readFatEntry(bpb, clus);
      if (_isEof(bpb, next)) break;
      clus = next;
    }
    return out;
  }

  bool _isEof(_BpbInfo bpb, int val) => switch (bpb.fatType) {
        FatType.fat12 => val >= 0x0FF8,
        FatType.fat16 => val >= 0xFFF8,
        FatType.fat32 => val >= 0x0FFFFFF8,
      };

  Future<int> _readFatEntry(_BpbInfo bpb, int cluster) async {
    final fatOffset = switch (bpb.fatType) {
      FatType.fat12 => cluster + (cluster ~/ 2),
      FatType.fat16 => cluster * 2,
      FatType.fat32 => cluster * 4,
    };
    final secNum = bpb.rsvdSecCnt + (fatOffset ~/ 512);
    final entOff = fatOffset % 512;
    final sec0 = await _getSec(secNum);

    if (bpb.fatType == FatType.fat12) {
      final b0 = sec0[entOff];
      final b1 = (entOff + 1 < 512) ? sec0[entOff + 1] : (await _getSec(secNum + 1))[0];
      final val16 = b0 | (b1 << 8);
      return cluster.isOdd ? (val16 >> 4) : (val16 & 0x0FFF);
    } else if (bpb.fatType == FatType.fat16) {
      return ByteData.sublistView(sec0).getUint16(entOff, Endian.little);
    } else {
      return ByteData.sublistView(sec0).getUint32(entOff, Endian.little) & 0x0FFFFFFF;
    }
  }

  Future<void> _writeFatEntry(_BpbInfo bpb, int cluster, int value) async {
    final fatOffset = switch (bpb.fatType) {
      FatType.fat12 => cluster + (cluster ~/ 2),
      FatType.fat16 => cluster * 2,
      FatType.fat32 => cluster * 4,
    };
    final relSec = fatOffset ~/ 512;
    final entOff = fatOffset % 512;

    for (var f = 0; f < bpb.numFats; f++) {
      final secNum = bpb.rsvdSecCnt + f * bpb.fatSz + relSec;
      final sec0 = Uint8List.fromList(await _getSec(secNum));
      if (bpb.fatType == FatType.fat12) {
        final v = value & 0x0FFF;
        if (entOff + 1 < 512) {
          var cur = sec0[entOff] | (sec0[entOff + 1] << 8);
          cur = cluster.isOdd ? ((cur & 0x000F) | (v << 4)) : ((cur & 0xF000) | v);
          sec0[entOff] = cur & 0xFF;
          sec0[entOff + 1] = (cur >> 8) & 0xFF;
          await _putSec(secNum, sec0);
        } else {
          final sec1 = Uint8List.fromList(await _getSec(secNum + 1));
          var cur = sec0[511] | (sec1[0] << 8);
          cur = cluster.isOdd ? ((cur & 0x000F) | (v << 4)) : ((cur & 0xF000) | v);
          sec0[511] = cur & 0xFF;
          sec1[0] = (cur >> 8) & 0xFF;
          await _putSec(secNum, sec0);
          await _putSec(secNum + 1, sec1);
        }
      } else if (bpb.fatType == FatType.fat16) {
        ByteData.sublistView(sec0).setUint16(entOff, value & 0xFFFF, Endian.little);
        await _putSec(secNum, sec0);
      } else {
        final bd = ByteData.sublistView(sec0);
        final prev = bd.getUint32(entOff, Endian.little) & 0xF0000000;
        bd.setUint32(entOff, prev | (value & 0x0FFFFFFF), Endian.little);
        await _putSec(secNum, sec0);
      }
    }
  }
}

void _writeAscii(Uint8List dst, int offset, String value, int len) {
  for (var i = 0; i < len; i++) {
    dst[offset + i] = i < value.length ? value.codeUnitAt(i) & 0x7F : 0x20;
  }
}

String _decodeShortName(Uint8List raw) {
  final base = String.fromCharCodes(raw.sublist(0, 8)).trimRight();
  final ext = String.fromCharCodes(raw.sublist(8, 11)).trimRight();
  return ext.isEmpty ? base : '$base.$ext';
}

String _decodeLfnPart(Uint8List raw) {
  const offsets = [
    1, 3, 5, 7, 9,
    14, 16, 18, 20, 22, 24,
    28, 30,
  ];
  final units = <int>[];
  final bd = ByteData.sublistView(raw);
  for (final off in offsets) {
    final ch = bd.getUint16(off, Endian.little);
    if (ch == 0x0000 || ch == 0xFFFF) break;
    units.add(ch);
  }
  return String.fromCharCodes(units);
}

int _shortNameChecksum(Uint8List short11) {
  var sum = 0;
  for (var i = 0; i < 11; i++) {
    sum = (((sum & 1) << 7) + (sum >> 1) + short11[i]) & 0xFF;
  }
  return sum;
}

List<Uint8List> _buildLfnEntries(String filename, Uint8List short11) {
  final checksum = _shortNameChecksum(short11);
  final units = filename.codeUnits;
  final totalParts = (units.length + 12) ~/ 13;
  const offsets = [
    1, 3, 5, 7, 9,
    14, 16, 18, 20, 22, 24,
    28, 30,
  ];

  final out = <Uint8List>[];
  for (var seq = totalParts; seq >= 1; seq--) {
    final entry = Uint8List(32);
    entry[0] = seq == totalParts ? (0x40 | seq) : seq;
    entry[11] = 0x0F;
    entry[13] = checksum;
    final bd = ByteData.sublistView(entry);
    final baseIdx = (seq - 1) * 13;
    for (var j = 0; j < 13; j++) {
      final idx = baseIdx + j;
      final codeUnit = idx < units.length
          ? units[idx]
          : (idx == units.length ? 0x0000 : 0xFFFF);
      bd.setUint16(offsets[j], codeUnit, Endian.little);
    }
    out.add(entry);
  }
  return out;
}

bool _isStrictShortName(String name) {
  if (name.isEmpty) return false;
  final parts = name.split('.');
  if (parts.length > 2) return false;
  final base = parts[0];
  final ext = parts.length == 2 ? parts[1] : '';
  if (base.isEmpty || base.length > 8 || ext.length > 3) return false;
  final validRe = RegExp(r'^[A-Z0-9_\-\$#!%&(){}@~^]+$');
  return validRe.hasMatch(base) && (ext.isEmpty || validRe.hasMatch(ext));
}

Uint8List _makeUniqueShortName(String name, Set<String> usedShort) {
  final dot = name.lastIndexOf('.');
  var rawBase = (dot > 0 ? name.substring(0, dot) : name)
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9_]'), '');
  var rawExt = (dot > 0 && dot + 1 < name.length ? name.substring(dot + 1) : '')
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9_]'), '');
  if (rawBase.isEmpty) rawBase = 'FILE';
  if (rawExt.length > 3) rawExt = rawExt.substring(0, 3);

  for (var n = 1; n < 9999; n++) {
    final suffix = (rawBase.length <= 8 && _isStrictShortName(name) && n == 1)
        ? ''
        : '~$n';
    final maxBase = 8 - suffix.length;
    final basePart =
        rawBase.length > maxBase ? rawBase.substring(0, maxBase) : rawBase;
    final fullBase = '$basePart$suffix'.padRight(8, ' ');
    final fullExt = rawExt.padRight(3, ' ');
    final candidate = '$fullBase$fullExt';
    if (!usedShort.contains(candidate)) {
      return Uint8List.fromList(candidate.codeUnits);
    }
  }
  return Uint8List.fromList('GHOST~1 BIN'.codeUnits);
}
