// 解压 ZIP：用于 Android 镜像包与分片 APK 包。

import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

class ZipExtractor {
  /// 解压 [zip] 里的全部文件到 [destination]，返回解出的文件列表。
  /// 用流式读写，几 GB 的镜像也不会一次性读进内存。
  static Future<List<File>> extract(File zip, Directory destination,
      {void Function(double progress)? progress}) async {
    if (!destination.existsSync()) {
      await destination.create(recursive: true);
    }
    final input = InputFileStream(zip.path);
    try {
      final archive = ZipDecoder().decodeStream(input);
      final files = archive.where((entry) => entry.isFile).toList();
      final extracted = <File>[];
      var done = 0;
      for (final entry in files) {
        final output = File(p.join(destination.path, entry.name));
        await output.parent.create(recursive: true);
        final stream = OutputFileStream(output.path);
        try {
          entry.writeContent(stream);
        } finally {
          stream.close();
        }
        extracted.add(output);
        done++;
        progress?.call(files.isEmpty ? 1 : done / files.length);
      }
      return extracted;
    } finally {
      input.close();
    }
  }
}
