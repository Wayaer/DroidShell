// 轻量 ADB 客户端：直接通过 TCP 与 guest 内的 adbd 讲二进制线协议，
// 既不启动 adb server，也不依赖 adb 可执行文件。
//
// 每条消息 = 24 字节小端头 + 负载：
//   command, arg0, arg1, data_length, data_check（负载字节和）, magic（command ^ 0xffffffff）
//
// 握手：CNXN -> [AUTH token -> AUTH signature | AUTH public key] -> CNXN
// 数据流：OPEN(local, 0, "service\0") -> OKAY(remote, local) -> WRTE/OKAY ... -> CLSE
//
// 与 native 层、QEMU 的分工：QEMU 只负责把宿主端口转发到 guest 的 5555，
// 这里拿到的是已经能直连 adbd 的 TCP socket。

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:droidshell/core/adb/adb_key.dart';

class AdbError implements Exception {
  AdbError(this.message);

  final String message;

  @override
  String toString() => message;
}

class _AdbMessage {
  _AdbMessage(this.command, this.arg0, this.arg1, this.payload);

  final int command;
  final int arg0;
  final int arg1;
  final Uint8List payload;
}

class AdbConnection {
  AdbConnection._(this.host, this.port, this._key);

  // 命令字是四字符代码按小端写入的整数：0x4e584e43 即 "CNXN"。
  static const int _cmdCnxn = 0x4e584e43;
  static const int _cmdAuth = 0x48545541;
  static const int _cmdOpen = 0x4e45504f;
  static const int _cmdOkay = 0x59414b4f;
  static const int _cmdClse = 0x45534c43;
  static const int _cmdWrte = 0x45545257;
  static const int _cmdStls = 0x534c5453;

  // ADB 协议版本固定为 0x01000001；单帧上限先按本端 256 KB 声明，握手后取双方较小值。
  static const int _version = 0x01000001;
  static const int localMaxData = 256 * 1024;

  final String host;
  final int port;
  final AdbKey? _key;

  Socket? _socket;
  StreamSubscription<Uint8List>? _subscription;
  final List<int> _buffer = [];
  final Map<int, AdbStream> _streams = {};
  int _nextLocalId = 1;
  bool _closed = false;
  bool _inHandshake = true;
  final Queue<_AdbMessage> _handshakeQueue = Queue();
  Completer<void>? _handshakeWake;
  int remoteMaxData = 256 * 1024;
  String banner = '';

  void Function()? onClose;

  static Future<AdbConnection> connect({
    String host = '127.0.0.1',
    required int port,
    AdbKey? key,
    Duration timeout = const Duration(seconds: 5),
    Duration authorizationTimeout = Duration.zero,
  }) async {
    final connection = AdbConnection._(host, port, key);
    try {
      connection._socket = await Socket.connect(host, port, timeout: timeout);
    } catch (error) {
      throw AdbError('Could not connect to Android: $error');
    }
    connection._socket!.setOption(SocketOption.tcpNoDelay, true);
    // 握手期间的消息由 _parse 先塞进队列，交给 _handshake 单线程消费；
    // 握手结束后同一份解析逻辑直接分发给各个 stream。
    connection._subscription = connection._socket!.listen(
      connection._onData,
      onDone: connection._onClosed,
      onError: (_) => connection._onClosed(),
      cancelOnError: true,
    );
    // Socket 同时也是 IOSink：对端（QEMU 被强杀时的 hostfwd）断开会让写入失败，
    // 错误是挂在 done 这个 Future 上的。没有人监听它，Dart 就会把它当成未处理的
    // 异步异常打到控制台（"Unhandled Exception: SocketException: Connection reset
    // by peer"）。这里主动接住；真正的断开仍由上面的 onError/onDone 走 _onClosed。
    unawaited(connection._socket!.done.catchError((Object _) {}));
    try {
      await connection._handshake(authorizationTimeout);
    } catch (_) {
      connection.close();
      rethrow;
    }
    return connection;
  }

  int get maxPayload => min(remoteMaxData, localMaxData);
  bool get isConnected => !_closed && _socket != null;

  Future<void> _handshake(Duration authorizationTimeout) async {
    // 先自报版本与能力（shell_v2/cmd/stat_v2…），payload 必须以 \0 结尾，否则 adbd 会拒绝。
    _send(_cmdCnxn, _version, localMaxData,
        Uint8List.fromList(utf8.encode('host::features=shell_v2,cmd,stat_v2,ls_v2,fixed_push_mkdir\u0000')));

    var signed = false;
    var sentPublicKey = false;
    while (true) {
      final message = await _nextHandshakeMessage(Duration(seconds: 5));
      switch (message.command) {
        case _cmdCnxn:
          // 对端接受连接：arg1 是对端单帧上限，封顶 1 MB 防被异常值拖垮内存。
          remoteMaxData = min(message.arg1, 1024 * 1024);
          banner = utf8.decode(message.payload, allowMalformed: true);
          _inHandshake = false;
          while (_handshakeQueue.isNotEmpty) {
            _dispatch(_handshakeQueue.removeFirst());
          }
          return;
        case _cmdAuth when message.arg0 == 1:
          // adbd 发来 20 字节 token：先用本地私钥签名；若它还不认识这个 key，
          // 再发公钥并等用户在 Android 的授权弹窗上点“允许”，这就是 AUTH 的两步。
          final key = _key;
          if (key == null) throw AdbError('Android has not allowed this computer yet.');
          if (!signed) {
            signed = true;
            _send(_cmdAuth, 2, 0, key.signToken(message.payload));
          } else if (!sentPublicKey) {
            sentPublicKey = true;
            _send(_cmdAuth, 3, 0, key.androidPublicKey);
            // 需要用户交互时只有 caller 显式给了等待时间才会继续等第二条 CNXN。
            if (authorizationTimeout <= Duration.zero) {
              throw AdbError('Android has not allowed this computer yet.');
            }
          } else {
            throw AdbError('Android has not allowed this computer yet.');
          }
        case _cmdStls:
          // 本应用连的是明文端口（58526/回退端口），不实现 TLS 升级。
          throw AdbError('TLS is not supported on this port.');
        default:
          throw AdbError('Unexpected command during handshake: 0x${message.command.toRadixString(16)}');
      }
    }
  }

  /// 阻塞直到握手队列里有消息：数据到达时 _parse 会 complete 这里的 Completer。
  Future<_AdbMessage> _nextHandshakeMessage(Duration timeout) async {
    while (_handshakeQueue.isEmpty && !_closed) {
      _handshakeWake = Completer<void>();
      try {
        await _handshakeWake!.future.timeout(timeout);
      } on TimeoutException {
        throw AdbError('Android did not answer in time (handshake).');
      } finally {
        _handshakeWake = null;
      }
    }
    if (_closed) throw AdbError('The connection to Android closed.');
    return _handshakeQueue.removeFirst();
  }

  Future<AdbStream> openStream(String service, {Duration timeout = const Duration(seconds: 10)}) async {
    if (_closed) throw AdbError('The connection to Android closed.');
    // localId 由本端分配，对端的 remoteId 要等 OKAY 回来才知道，之后 WRTE 两者都要带上。
    final localId = _nextLocalId++;
    final stream = AdbStream._(this, localId, service);
    _streams[localId] = stream;
    _send(_cmdOpen, localId, 0, Uint8List.fromList([...utf8.encode(service), 0]));
    try {
      await stream._opened.future.timeout(timeout);
    } on TimeoutException {
      _streams.remove(localId);
      throw AdbError('Android did not answer in time (opening $service).');
    }
    return stream;
  }

  /// 执行一条 shell 命令并读回全部输出（走 `exec:` 服务，不经过 shell 服务的分帧）。
  Future<Uint8List> exec(String command, {Duration timeout = const Duration(seconds: 60)}) async {
    final stream = await openStream('exec:$command');
    try {
      return await stream.readToEnd(timeout: timeout);
    } finally {
      stream.close();
    }
  }

  Future<String> execString(String command, {Duration timeout = const Duration(seconds: 60)}) async {
    return utf8.decode(await exec(command, timeout: timeout), allowMalformed: true).trim();
  }

  Future<String> execWithInput(String command, Uint8List input, {Duration timeout = const Duration(seconds: 300)}) async {
    final stream = await openStream('exec:$command');
    try {
      await stream.write(input);
      final output = await stream.readToEnd(timeout: timeout);
      return utf8.decode(output, allowMalformed: true).trim();
    } finally {
      stream.close();
    }
  }

  Future<String> execWithFile(String command, File file,
      {Duration timeout = const Duration(seconds: 600), void Function(double)? progress}) async {
    final stream = await openStream('exec:$command');
    try {
      final total = max(await file.length(), 1);
      var sent = 0;
      await for (final chunk in file.openRead()) {
        await stream.write(Uint8List.fromList(chunk));
        sent += chunk.length;
        progress?.call(min(sent / total, 1));
      }
      final output = await stream.readToEnd(timeout: timeout);
      return utf8.decode(output, allowMalformed: true).trim();
    } finally {
      stream.close();
    }
  }

  void close() {
    if (_closed) return;
    // 先置位再逐个唤醒 stream，避免关闭过程中 read() 又挂起等待。
    _closed = true;
    final open = _streams.values.toList();
    _streams.clear();
    _socket?.destroy();
    _socket = null;
    _subscription?.cancel();
    for (final stream in open) {
      stream._remoteClosed();
    }
  }

  // MARK: 读取

  void _onData(Uint8List data) {
    _buffer.addAll(data);
    _parse();
  }

  void _parse() {
    while (_buffer.length >= 24) {
      final header = Uint8List.fromList(_buffer.sublist(0, 24));
      final view = ByteData.sublistView(header);
      final command = view.getUint32(0, Endian.little);
      final magic = view.getUint32(20, Endian.little);
      // magic 必须是 command 的按位取反，对不上说明流已错位，直接断开而不是硬解。
      if ((command ^ 0xffffffff) != magic) {
        _onClosed();
        return;
      }
      final length = view.getUint32(12, Endian.little);
      // 上限用于挡住乱码长度字段，避免一次性分配超大 buffer。
      if (length > 16 * 1024 * 1024) {
        _onClosed();
        return;
      }
      // TCP 可能只送到半个包，剩下等下一次 data 事件继续拼。
      if (_buffer.length < 24 + length) return;
      final payload = Uint8List.fromList(_buffer.sublist(24, 24 + length));
      _buffer.removeRange(0, 24 + length);

      final message = _AdbMessage(command, view.getUint32(4, Endian.little), view.getUint32(8, Endian.little), payload);
      // 握手期只入队不分发，由 _handshake 独占读取，避免两条协程抢同一份消息。
      if (_inHandshake) {
        _handshakeQueue.add(message);
        _handshakeWake?.complete();
      } else {
        _dispatch(message);
      }
    }
  }

  void _dispatch(_AdbMessage message) {
    // adbd 在 OKAY/WRTE/CLSE 里用 arg1 带上“本端的 localId”，凭它找到对应的流。
    final stream = _streams[message.arg1];
    switch (message.command) {
      case _cmdOkay:
        stream?.receivedOkay(message.arg0);
      case _cmdWrte:
        // 收到的数据必须回 OKAY，否则对端会一直停在停等窗口里不再发送。
        // 找不到流说明本端已关闭，回一个 CLSE 让对端收尾。
        if (stream == null) {
          _trySend(_cmdClse, 0, message.arg0, Uint8List(0));
          return;
        }
        stream.receivedData(message.payload);
        _trySend(_cmdOkay, stream.localId, message.arg0, Uint8List(0));
      case _cmdClse:
        if (stream != null) {
          _streams.remove(stream.localId);
          stream._remoteClosed();
        }
    }
  }

  void _onClosed() {
    if (_closed) return;
    _closed = true;
    for (final stream in _streams.values.toList()) {
      stream._remoteClosed();
    }
    _streams.clear();
    _handshakeWake?.complete();
    _subscription?.cancel();
    _subscription = null;
    _socket?.destroy();
    _socket = null;
    onClose?.call();
  }

  // MARK: 写入

  void _send(int command, int arg0, int arg1, Uint8List payload) {
    final socket = _socket;
    if (socket == null || _closed) throw AdbError('The connection to Android closed.');
    final header = Uint8List(24);
    final view = ByteData.sublistView(header);
    view.setUint32(0, command, Endian.little);
    view.setUint32(4, arg0, Endian.little);
    view.setUint32(8, arg1, Endian.little);
    view.setUint32(12, payload.length, Endian.little);
    // data_check 是负载各字节之和（uint32 截断），旧版 adbd 会校验它。
    var checksum = 0;
    for (final byte in payload) {
      checksum = (checksum + byte) & 0xffffffff;
    }
    view.setUint32(16, checksum, Endian.little);
    view.setUint32(20, (command ^ 0xffffffff) & 0xffffffff, Endian.little);
    socket.add(header);
    if (payload.isNotEmpty) socket.add(payload);
  }

  /// 尽力而为的发送：连接已断开时静默丢弃，避免关闭路径上二次抛错。
  void _trySend(int command, int arg0, int arg1, Uint8List payload) {
    try {
      _send(command, arg0, arg1, payload);
    } catch (_) {}
  }
}

/// 一条 ADB 流，对应一个服务（如 `exec:<cmd>`、`sync:`）。读写都是异步的，可带超时。
class AdbStream {
  AdbStream._(this._connection, this.localId, this.service);

  final AdbConnection _connection;
  final int localId;
  final String service;

  final List<int> _buffer = [];
  final List<Completer<void>> _waiters = [];
  final Completer<void> _opened = Completer<void>();
  Completer<void>? _ack;
  int remoteId = 0;
  bool _isOpened = false;
  bool _isClosed = false;

  bool get isClosed => _isClosed;

  Future<void> write(Uint8List data) async {
    var offset = 0;
    final chunkSize = _connection.maxPayload;
    // ADB 的流是停等协议：每发一个 WRTE 都要等到对端 OKAY 才能继续，
    // 所以大文件被切成 maxPayload 大小的片段串行推进。
    while (offset < data.length) {
      final end = min(offset + chunkSize, data.length);
      final chunk = Uint8List.fromList(data.sublist(offset, end));
      final current = _ack;
      if (current != null) await current.future;
      if (_isClosed) throw AdbError('The connection to Android closed.');
      _ack = Completer<void>();
      _connection._send(AdbConnection._cmdWrte, localId, remoteId, chunk);
      offset = end;
    }
  }

  /// 读一段数据；返回 null 表示对端已关闭（EOF）。每次没有缓冲数据时挂一个 waiter，
  /// 由 [receivedData]/[_remoteClosed] 统一唤醒。
  Future<Uint8List?> read({int maxLength = 1 << 20, Duration? timeout}) async {
    final deadline = timeout == null ? null : DateTime.now().add(timeout);
    while (_buffer.isEmpty && !_isClosed) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      try {
        if (deadline == null) {
          await waiter.future;
        } else {
          final remaining = deadline.difference(DateTime.now());
          if (remaining <= Duration.zero) throw TimeoutException('read');
          await waiter.future.timeout(remaining);
        }
      } on TimeoutException {
        _waiters.remove(waiter);
        throw AdbError('Android did not answer in time ($service).');
      }
    }
    if (_buffer.isEmpty) return null;
    final count = min(maxLength, _buffer.length);
    final out = Uint8List.fromList(_buffer.sublist(0, count));
    _buffer.removeRange(0, count);
    return out;
  }

  /// 读满 count 字节才返回：sync 协议的回复是定长结构，少读会解错。
  Future<Uint8List> readExactly(int count, {Duration? timeout}) async {
    final out = BytesBuilder();
    final deadline = timeout == null ? null : DateTime.now().add(timeout);
    while (out.length < count) {
      final remaining = deadline?.difference(DateTime.now());
      final chunk = await read(maxLength: count - out.length, timeout: remaining);
      if (chunk == null) throw AdbError('The connection to Android closed.');
      out.add(chunk);
    }
    return out.toBytes();
  }

  Future<Uint8List> readToEnd({Duration? timeout}) async {
    final out = BytesBuilder();
    final deadline = timeout == null ? null : DateTime.now().add(timeout);
    while (true) {
      final remaining = deadline?.difference(DateTime.now());
      if (remaining != null && remaining <= Duration.zero) {
        throw AdbError('Android did not answer in time ($service).');
      }
      final chunk = await read(timeout: remaining);
      if (chunk == null) break;
      out.add(chunk);
    }
    return out.toBytes();
  }

  void close() {
    if (_isClosed) return;
    _isClosed = true;
    _wake();
    _connection._streams.remove(localId);
    if (remoteId != 0) {
      _connection._trySend(AdbConnection._cmdClse, localId, remoteId, Uint8List(0));
    }
  }

  void receivedOkay(int remote) {
    // 第一条 OKAY 才是“流已打开”，之后的 OKAY 都只是上一段 WRTE 的确认。
    if (!_isOpened) {
      _isOpened = true;
      remoteId = remote;
      if (!_opened.isCompleted) _opened.complete();
    } else {
      final ack = _ack;
      _ack = null;
      if (ack != null && !ack.isCompleted) ack.complete();
    }
  }

  void receivedData(Uint8List data) {
    _buffer.addAll(data);
    _wake();
  }

  void _remoteClosed() {
    _isClosed = true;
    _wake();
  }

  void _wake() {
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
  }
}
