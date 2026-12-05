// 本机用来向 adbd 认证的 RSA 密钥（相当于自己实现了一遍 ~/.android/adbkey）。
//
// adbd 会发来一个 20 字节 token，要求用私钥对它做 RSA PKCS#1 v1.5 签名，
// 签名时把 token 当作 SHA-1 摘要。如果 adbd 还不认识这把 key，就要把公钥
// 按 Android 自定义的 `RSAPublicKey` 结构发送：
//
//   uint32 modulus_size_words   （RSA-2048 为 64）
//   uint32 n0inv                （-1 / n[0] mod 2^32）
//   uint8  modulus[256]         小端
//   uint8  rr[256]              R^2 mod n，R = 2^2048，小端
//   uint32 exponent
//
// 整体 base64 后再拼上 " user@host\0"。

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

class AdbKey {
  AdbKey._(this.modulus, this.exponent, this.privateExponent);

  final BigInt modulus;
  final BigInt exponent;
  final BigInt privateExponent;

  // 只有真正需要发公钥时才做格式转换，并缓存结果。
  late final Uint8List androidPublicKey = _buildAndroidPublicKey();

  /// 读取已保存的私钥；文件缺失或内容损坏时重新生成一把 RSA-2048 并落盘。
  static Future<AdbKey> loadOrCreate(File file) async {
    if (await file.exists()) {
      try {
        final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        return AdbKey._(
          _fromBytes(base64Decode(json['n'] as String)),
          _fromBytes(base64Decode(json['e'] as String)),
          _fromBytes(base64Decode(json['d'] as String)),
        );
      } catch (_) {}
    }
    final key = _generate();
    await file.writeAsString(jsonEncode({
      'n': base64Encode(_toBytes(key.modulus)),
      'e': base64Encode(_toBytes(key.exponent)),
      'd': base64Encode(_toBytes(key.privateExponent)),
    }), flush: true);
    // 权限收紧到 0600：私钥只允许当前用户读写。
    await _chmod(file, 0x180); // 0600
    return key;
  }

  static Future<void> _chmod(File file, int mode) async {
    if (Platform.isWindows) return;
    try {
      await Process.run('chmod', [mode.toRadixString(8), file.path]);
    } catch (_) {}
  }

  static AdbKey _generate() {
    final random = FortunaRandom();
    final seed = Uint8List.fromList(List<int>.generate(32, (_) => Random.secure().nextInt(256)));
    random.seed(KeyParameter(seed));

    final generator = RSAKeyGenerator()
      ..init(ParametersWithRandom(
        RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
        random,
      ));
    final pair = generator.generateKeyPair();
    final publicKey = pair.publicKey as RSAPublicKey;
    final privateKey = pair.privateKey as RSAPrivateKey;
    return AdbKey._(publicKey.modulus!, publicKey.publicExponent!, privateKey.privateExponent!);
  }

  /// 对 adbd 的 AUTH token 签名（token 本身就是 SHA-1 摘要）。
  Uint8List signToken(Uint8List token) {
    final size = (modulus.bitLength + 7) >> 3;
    const sha1Info = [0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e, 0x03, 0x02, 0x1a, 0x05, 0x00, 0x04, 0x14];
    final digestInfo = Uint8List.fromList([...sha1Info, ...token]);
    // 手工拼 PKCS#1 v1.5 编码：0x00 0x01 FF..FF 0x00 || DigestInfo。
    // pointycastle 无法直接对“已是摘要”的输入签名，所以自己完成这一步。
    final paddingLength = size - 3 - digestInfo.length;

    final em = Uint8List(size);
    em[0] = 0x00;
    em[1] = 0x01;
    for (var i = 0; i < paddingLength; i++) {
      em[2 + i] = 0xff;
    }
    em[2 + paddingLength] = 0x00;
    em.setRange(3 + paddingLength, size, digestInfo);

    final signature = _fromBytes(em).modPow(privateExponent, modulus);
    return _toFixedBytes(signature, size);
  }

  /// 把 BigInt 形式的密钥转成 Android 的 wire 结构；n0inv 与 rr 是 Montgomery 预计算值，
  /// adbd 用它们在运行时快速做模幂运算。
  Uint8List _buildAndroidPublicKey() {
    const words = 64;
    final two32 = BigInt.one << 32;
    final mask32 = two32 - BigInt.one;

    final n0 = modulus & mask32;
    final inverse = n0.modInverse(two32);
    final n0inv = (two32 - inverse) % two32;
    final rr = (BigInt.one << (2 * 2048)) % modulus;

    final out = BytesBuilder();
    void put32(BigInt value) {
      final v = (value & mask32).toInt();
      out.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
    }

    put32(BigInt.from(words));
    put32(n0inv);
    out.add(_toLittleEndian(modulus, 256));
    out.add(_toLittleEndian(rr, 256));
    put32(exponent);

    final encoded = base64Encode(out.toBytes());
    final comment = ' droidshell@${Platform.localHostname}';
    return Uint8List.fromList([...utf8.encode(encoded + comment), 0]);
  }

  // MARK: BigInt 与字节互转

  static BigInt _fromBytes(Uint8List bytes) {
    if (bytes.isEmpty) return BigInt.zero;
    final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return BigInt.parse(hex, radix: 16);
  }

  static Uint8List _toBytes(BigInt value) {
    if (value == BigInt.zero) return Uint8List.fromList([0]);
    var hex = value.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static Uint8List _toFixedBytes(BigInt value, int length) {
    final raw = _toBytes(value);
    if (raw.length >= length) return Uint8List.fromList(raw.sublist(raw.length - length));
    final out = Uint8List(length);
    out.setRange(length - raw.length, length, raw);
    return out;
  }

  static Uint8List _toLittleEndian(BigInt value, int length) {
    final big = _toFixedBytes(value, length);
    return Uint8List.fromList(big.reversed.toList());
  }
}
