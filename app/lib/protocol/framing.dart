import 'dart:typed_data';

class GhostFraming {
  static const int maxMsgLen = 1536;
  static const int flagStart = 0x01;
  static const int flagEnd = 0x02;

  /// Splits [msg] into BLE chunks of at most [maxChunkLen] bytes.
  static List<Uint8List> encodeChunks(Uint8List msg, int maxChunkLen) {
    if (msg.isEmpty) {
      throw ArgumentError('Cannot frame empty message');
    }
    if (msg.length > maxMsgLen) {
      throw ArgumentError('Message exceeds maxMsgLen ($maxMsgLen)');
    }
    if (maxChunkLen < 5) {
      throw ArgumentError('maxChunkLen must be >= 5');
    }

    final chunks = <Uint8List>[];
    final firstCap = maxChunkLen - 4;
    final contCap = maxChunkLen - 2;

    var offset = 0;
    var seq = 0;

    final firstTake = msg.length < firstCap ? msg.length : firstCap;
    final isSingle = firstTake == msg.length;
    final firstFlags = flagStart | (isSingle ? flagEnd : 0);

    final first = Uint8List(4 + firstTake);
    first[0] = firstFlags;
    first[1] = seq;
    first[2] = msg.length & 0xFF;
    first[3] = (msg.length >> 8) & 0xFF;
    first.setRange(4, 4 + firstTake, msg, 0);
    chunks.add(first);

    offset += firstTake;
    seq = (seq + 1) & 0xFF;

    while (offset < msg.length) {
      final remaining = msg.length - offset;
      final take = remaining < contCap ? remaining : contCap;
      final isEnd = offset + take == msg.length;

      final chunk = Uint8List(2 + take);
      chunk[0] = isEnd ? flagEnd : 0;
      chunk[1] = seq;
      chunk.setRange(2, 2 + take, msg, offset);
      chunks.add(chunk);

      offset += take;
      seq = (seq + 1) & 0xFF;
    }

    return chunks;
  }
}

class ChunkReassembler {
  final Uint8List _buf = Uint8List(GhostFraming.maxMsgLen);
  int _expectedTotal = 0;
  int _written = 0;
  int _nextSeq = 0;
  bool _active = false;

  void reset() {
    _buf.fillRange(0, _written, 0);
    _expectedTotal = 0;
    _written = 0;
    _nextSeq = 0;
    _active = false;
  }

  /// Feeds one BLE notification chunk. Returns completed message bytes or null.
  Uint8List? feed(List<int> chunk) {
    if (chunk.length < 2) {
      reset();
      throw const FormatException('Invalid chunk header');
    }

    final flags = chunk[0];
    final seq = chunk[1];
    final isStart = (flags & GhostFraming.flagStart) != 0;
    final isEnd = (flags & GhostFraming.flagEnd) != 0;

    late final int payloadOffset;
    if (isStart) {
      if (chunk.length < 5 || seq != 0) {
        reset();
        throw const FormatException('Invalid START chunk');
      }
      reset();
      final totalLen = chunk[2] | (chunk[3] << 8);
      if (totalLen == 0 || totalLen > GhostFraming.maxMsgLen) {
        throw const FormatException('Invalid total_len');
      }
      _expectedTotal = totalLen;
      _written = 0;
      _nextSeq = 1;
      _active = true;
      payloadOffset = 4;
    } else {
      if (!_active) {
        throw const FormatException('Unexpected continuation chunk');
      }
      if (seq != _nextSeq) {
        reset();
        throw const FormatException('Bad chunk sequence number');
      }
      _nextSeq = (_nextSeq + 1) & 0xFF;
      payloadOffset = 2;
    }

    final payloadLen = chunk.length - payloadOffset;
    if (payloadLen <= 0 || _written + payloadLen > _expectedTotal) {
      reset();
      throw const FormatException('Chunk overflow');
    }

    _buf.setRange(_written, _written + payloadLen, chunk, payloadOffset);
    _written += payloadLen;

    if (isEnd) {
      if (_written != _expectedTotal) {
        reset();
        throw const FormatException('Chunk length mismatch');
      }
      final result = Uint8List.fromList(_buf.sublist(0, _written));
      reset();
      return result;
    }

    return null;
  }
}
