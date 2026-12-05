// adb 的文件同步协议（`sync:` 服务）：推送文件、查询远端文件是否已存在。
//
//   STAT <path>               -> STAT mode:u32 size:u32 mtime:u32
//   SEND <path>,<mode>   然后 DATA <len> <bytes>... DONE <mtime>  -> OKAY | FAIL <msg>
//   QUIT
//
// 与 adb_connection 的边界：这里只负责 sync 服务的报文格式，
// 底层 OPEN/WRTE/OKAY 的流控制全部交给 AdbConnection 与 AdbStream。

import 'dart:io';
import 'dart:typed_data';

import 'package:droidshell/core/adb/adb_connection.dart';

class RemoteFile {
  const RemoteFile(this.mode, this.size, this.modified);

  final int mode;
  final int size;
  final int modified;

  bool get exists => mode != 0;
}

extension AdbSync on AdbConnection {
  Future<RemoteFile> stat(String path) async {
    final stream = await openStream('sync:');
    try {
      await stream.write(_request('STAT', Uint8List.fromList(path.codeUnits)));
      // STAT 回复固定 16 字节：4 字节标识 + mode/size/mtime 各 4 字节小端。
      final reply = await stream.readExactly(16, timeout: const Duration(seconds: 15));
      if (String.fromCharCodes(reply.sublist(0, 4)) != 'STAT') {
        throw AdbError('Unexpected STAT reply.');
      }
      await stream.write(_header('QUIT', 0));
      return RemoteFile(_le32(reply, 4), _le32(reply, 8), _le32(reply, 12));
    } finally {
      stream.close();
    }
  }

  Future<void> pushData(Uint8List data, String remotePath, {int mode = 0x1a4}) async {
    await _push(remotePath, mode, (send) async {
      var offset = 0;
      while (offset < data.length) {
        final end = offset + 64 * 1024 < data.length ? offset + 64 * 1024 : data.length;
        await send(data.sublist(offset, end));
        offset = end;
      }
    });
  }

  Future<void> pushFile(File file, String remotePath,
      {int mode = 0x1a4, void Function(double)? progress}) async {
    final total = await file.length();
    await _push(remotePath, mode, (send) async {
      var sent = 0;
      await for (final chunk in file.openRead()) {
        await send(Uint8List.fromList(chunk));
        sent += chunk.length;
        progress?.call(total == 0 ? 1 : sent / total);
      }
    });
  }

  Future<void> _push(String remotePath, int mode, Future<void> Function(Future<void> Function(Uint8List)) body) async {
    final stream = await openStream('sync:');
    try {
      // 0x8000 是 sync 协议里“普通文件”的标志位，mode 本身按八进制写在路径后面。
      final spec = '$remotePath,${(0x8000 | mode).toRadixString(8)}';
      await stream.write(_request('SEND', Uint8List.fromList(spec.codeUnits)));
      await body((chunk) async {
        await stream.write(_request('DATA', chunk));
      });
      // DONE 要带文件 mtime（秒），adbd 用它设置目标文件的修改时间。
      await stream.write(_header('DONE', DateTime.now().millisecondsSinceEpoch ~/ 1000));
      final reply = await stream.readExactly(8, timeout: const Duration(seconds: 60));
      final id = String.fromCharCodes(reply.sublist(0, 4));
      if (id == 'FAIL') {
        final length = _le32(reply, 4);
        final message = await stream.readExactly(length, timeout: const Duration(seconds: 5));
        throw AdbError(String.fromCharCodes(message));
      }
      if (id != 'OKAY') throw AdbError('Unexpected SEND reply: $id');
      await stream.write(_header('QUIT', 0));
    } finally {
      stream.close();
    }
  }

  static Uint8List _request(String id, Uint8List payload) {
    final header = _header(id, payload.length);
    return Uint8List.fromList([...header, ...payload]);
  }

  static Uint8List _header(String id, int value) {
    final out = Uint8List(8);
    out.setRange(0, 4, id.codeUnits);
    final view = ByteData.sublistView(out);
    view.setUint32(4, value & 0xffffffff, Endian.little);
    return out;
  }

  static int _le32(Uint8List data, int offset) {
    return data[offset] | data[offset + 1] << 8 | data[offset + 2] << 16 | data[offset + 3] << 24;
  }
}
