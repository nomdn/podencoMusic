import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_lame/flutter_lame.dart';

import 'audio_transcode_base.dart';

/// 音频容器识别。
enum _AudioKind { wav, mp3, unknown }

/// 解码/编码统一用的 WAV 布局。只认 PCM（格式 1）和 IEEE float（格式 3），
/// 多声道只支持 1 / 2 路 —— 塞壬的资源全是这两种。
class _WavLayout {
  const _WavLayout({
    required this.format,
    required this.channels,
    required this.sampleRate,
    required this.bitsPerSample,
    required this.dataOffset,
    required this.dataLength,
  });

  final int format;
  final int channels;
  final int sampleRate;
  final int bitsPerSample;
  final int dataOffset;
  final int dataLength;

  int get bytesPerSample => bitsPerSample ~/ 8;
  int get frameBytes => bytesPerSample * channels;
}

/// WAV ↔ MP3 互转。
///
/// 两个方向都靠随包编译的 LAME：编码用 dart_lame 的 `LameMp3Encoder`，
/// 解码用 LAME 自带的 mpglib（`hip_decode_*`，dart_lame 没有绑定，这里
/// 自己 lookup）。
class AudioTranscode {
  /// MP3 码率。320 太占地方，128 对不起无损源，256 是折中。
  static const int _mp3BitRate = 256;

  /// 一次喂给解码器的字节数。
  ///
  /// 别贪大：`hip_decode_headers` 每次会把内部缓冲里**积压的所有帧**
  /// 一次性吐出来。喂 64KB 时第二次调用可能吐出上百帧、几万样本，
  /// 直接把输出缓冲写爆（实测能打崩进程）。4KB ≈ 5 帧，输出样本数
  /// 稳定在几千，配上 [_maxDecodeSamples] 的余量很安全。
  static const int _decodeChunkBytes = 4 * 1024;

  /// 解码输出缓冲：每个声道预留的样本数。
  ///
  /// 4KB 输入最多解出 5~6 帧（每帧 1152 样本），这里留了十倍余量。
  static const int _maxDecodeSamples = 16384;

  static bool get isSupported {
    if (kIsWeb) return false;
    return Platform.isAndroid ||
        Platform.isWindows ||
        Platform.isLinux ||
        Platform.isMacOS;
  }

  /// 把 [inputPath] 转成 [outputPath]。格式由两者的扩展名推断，
  /// 容器不对会抛 [TranscodeException]。
  static Future<String> convert(
    String inputPath, {
    required String outputPath,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final input = File(inputPath);
    if (!await input.exists()) {
      throw const TranscodeException('源文件不存在，无法转换');
    }
    final lower = outputPath.toLowerCase();
    final kind = await _sniff(input);

    if (kind == _AudioKind.wav && lower.endsWith('.mp3')) {
      await _wavToMp3(
        input,
        File(outputPath),
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    } else if (kind == _AudioKind.mp3 && lower.endsWith('.wav')) {
      await _mp3ToWav(
        input,
        File(outputPath),
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    } else {
      throw TranscodeException(
        '不支持的转换：${kind.name.toUpperCase()} → ${outputPath.split('.').last.toUpperCase()}',
      );
    }
    return outputPath;
  }

  // ── 识别 ────────────────────────────────────────────────

  static Future<_AudioKind> _sniff(File file) async {
    final raf = await file.open();
    try {
      final head = await raf.read(12);
      if (head.length >= 12 &&
          head[0] == 0x52 && // R
          head[1] == 0x49 && // I
          head[2] == 0x46 && // F
          head[3] == 0x46 && // F
          head[8] == 0x57 && // W
          head[9] == 0x41 && // A
          head[10] == 0x56 && // V
          head[11] == 0x45) {
        // E
        return _AudioKind.wav;
      }
      if (head.length >= 3 &&
          head[0] == 0x49 && // I
          head[1] == 0x44 && // D
          head[2] == 0x33) {
        // 3
        return _AudioKind.mp3;
      }
      // 有的 MP3 没有 ID3，直接是帧同步字 0xFFEx
      if (head.length >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0) {
        return _AudioKind.mp3;
      }
      return _AudioKind.unknown;
    } finally {
      await raf.close();
    }
  }

  // ── WAV → MP3 ───────────────────────────────────────────

  static Future<void> _wavToMp3(
    File input,
    File output, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final layout = await _readWavLayout(input);
    if (layout.channels < 1 || layout.channels > 2) {
      throw TranscodeException('不支持 ${layout.channels} 声道的 WAV');
    }
    if (layout.sampleRate < 8000 || layout.sampleRate > 192000) {
      throw TranscodeException('不支持的采样率：${layout.sampleRate}');
    }

    final encoder = LameMp3Encoder(
      numChannels: layout.channels,
      sampleRate: layout.sampleRate,
      bitRate: _mp3BitRate,
    );
    final raf = await input.open();
    final sink = output.openWrite();

    try {
      // 32k 帧 ≈ 0.7 秒，转出来的 Float64 两块共 512KB，内存友好
      const chunkFrames = 32768;
      final totalFrames = layout.dataLength ~/ layout.frameBytes;
      var doneFrames = 0;

      await raf.setPosition(layout.dataOffset);
      while (doneFrames < totalFrames) {
        if (isCancelled?.call() ?? false) {
          throw const TranscodeException('已取消');
        }
        final want = math.min(chunkFrames, totalFrames - doneFrames);
        final bytes = await raf.read(want * layout.frameBytes);
        if (bytes.length < layout.frameBytes) break;

        final frames = bytes.length ~/ layout.frameBytes;
        final pcm = _pcmToFloat(bytes, layout, frames);
        final encoded = await encoder.encodeDouble(
          leftChannel: pcm.$1,
          rightChannel: layout.channels > 1 ? pcm.$2 : null,
        );
        if (encoded.isNotEmpty) sink.add(encoded);

        doneFrames += frames;
        if (totalFrames > 0) {
          onProgress?.call(doneFrames / totalFrames);
        }
      }

      final tail = await encoder.flush();
      if (tail.isNotEmpty) sink.add(tail);
      await sink.flush();
    } finally {
      await sink.close();
      await raf.close();
      await encoder.close();
    }
  }

  /// RIFF 里捞 `fmt ` 和 `data`。顺手把块链走完，碰到不认识的就跳过。
  static Future<_WavLayout> _readWavLayout(File file) async {
    final total = await file.length();
    final raf = await file.open();
    try {
      await raf.setPosition(0);
      final head = await raf.read(12);
      if (head.length < 12 ||
          String.fromCharCodes(head.sublist(0, 4)) != 'RIFF' ||
          String.fromCharCodes(head.sublist(8, 12)) != 'WAVE') {
        throw const TranscodeException('不是合法的 WAV 文件');
      }

      int? format;
      int? channels;
      int? sampleRate;
      int? bits;
      var offset = 12;

      while (offset + 8 <= total) {
        await raf.setPosition(offset);
        final header = await raf.read(8);
        if (header.length < 8) break;
        final id = String.fromCharCodes(header.sublist(0, 4));
        final size = ByteData.sublistView(
          header,
          4,
          8,
        ).getUint32(0, Endian.little);

        if (id == 'fmt ') {
          final body = await raf.read(math.min(size, 40));
          if (body.length < 16) {
            throw const TranscodeException('WAV 的 fmt 块损坏');
          }
          final bd = ByteData.sublistView(body);
          format = bd.getUint16(0, Endian.little);
          channels = bd.getUint16(2, Endian.little);
          sampleRate = bd.getUint32(4, Endian.little);
          bits = bd.getUint16(14, Endian.little);
          // WAVE_FORMAT_EXTENSIBLE：真格式藏在 subformat GUID 的头两字节
          if (format == 0xFFFE && body.length >= 26) {
            format = bd.getUint16(24, Endian.little);
          }
        } else if (id == 'data') {
          if (format == null ||
              channels == null ||
              sampleRate == null ||
              bits == null) {
            throw const TranscodeException('WAV 缺少 fmt 块');
          }
          if (format != 1 && format != 3) {
            throw TranscodeException('不支持的 WAV 编码（format=$format）');
          }
          if (!const {8, 16, 24, 32}.contains(bits)) {
            throw TranscodeException('不支持的位深：$bits');
          }
          return _WavLayout(
            format: format,
            channels: channels,
            sampleRate: sampleRate,
            bitsPerSample: bits,
            dataOffset: offset + 8,
            dataLength: math.min(size, total - offset - 8),
          );
        }

        offset += 8 + size + (size & 1);
      }
      throw const TranscodeException('WAV 里找不到 data 块');
    } finally {
      await raf.close();
    }
  }

  /// PCM → 左右声道的 [-1, 1] 浮点。LAME 的 `lame_encode_buffer_ieee_double`
  /// 就吃这个范围。
  static (Float64List, Float64List) _pcmToFloat(
    Uint8List bytes,
    _WavLayout layout,
    int frames,
  ) {
    final left = Float64List(frames);
    final right = Float64List(frames);
    final bd = ByteData.sublistView(bytes);
    final bps = layout.bytesPerSample;
    final frameBytes = layout.frameBytes;

    for (var i = 0; i < frames; i++) {
      final base = i * frameBytes;
      left[i] = _sample(bd, base, layout);
      if (layout.channels > 1) {
        right[i] = _sample(bd, base + bps, layout);
      }
    }
    return (left, right);
  }

  static double _sample(ByteData bd, int offset, _WavLayout layout) {
    switch (layout.bitsPerSample) {
      case 8:
        // 8 位 WAV 是无符号的
        return (bd.getUint8(offset) - 128) / 128.0;
      case 16:
        return bd.getInt16(offset, Endian.little) / 32768.0;
      case 24:
        final b0 = bd.getUint8(offset);
        final b1 = bd.getUint8(offset + 1);
        final b2 = bd.getUint8(offset + 2);
        var value = b0 | (b1 << 8) | (b2 << 16);
        if ((value & 0x800000) != 0) value -= 0x1000000;
        return value / 8388608.0;
      case 32:
        if (layout.format == 3) {
          return bd.getFloat32(offset, Endian.little).clamp(-1.0, 1.0);
        }
        return bd.getInt32(offset, Endian.little) / 2147483648.0;
      default:
        throw TranscodeException('不支持的位深：${layout.bitsPerSample}');
    }
  }

  // ── MP3 → WAV ───────────────────────────────────────────

  static Future<void> _mp3ToWav(
    File input,
    File output, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final DynamicLibrary library;
    try {
      library = lameLoader.load();
    } catch (e) {
      throw TranscodeException('MP3 解码库不可用：$e');
    }

    final Pointer<Void> Function() hipInit;
    final int Function(Pointer<Void>) hipExit;
    final int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      int,
      Pointer<Int16>,
      Pointer<Int16>,
      Pointer<_Mp3Data>,
    )
    hipDecode;
    try {
      hipInit = library
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'hip_decode_init',
          );
      hipExit = library
          .lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
            'hip_decode_exit',
          );
      hipDecode = library.lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Uint8>,
          IntPtr,
          Pointer<Int16>,
          Pointer<Int16>,
          Pointer<_Mp3Data>,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Uint8>,
          int,
          Pointer<Int16>,
          Pointer<Int16>,
          Pointer<_Mp3Data>,
        )
      >('hip_decode_headers');
    } catch (e) {
      throw TranscodeException('这个平台的 LAME 没有解码器：$e');
    }

    final hip = hipInit();
    if (hip == nullptr) {
      throw const TranscodeException('MP3 解码器初始化失败');
    }

    // 1152 = MPEG1 Layer III 单帧样本数，但 hip_decode_headers 可能一次
    // 吐多帧，缓冲按 _maxDecodeSamples 来（见常量注释）
    final pcmLeft = calloc<Int16>(_maxDecodeSamples);
    final pcmRight = calloc<Int16>(_maxDecodeSamples);
    final info = calloc<Uint8>(64).cast<_Mp3Data>();
    final buffer = calloc<Uint8>(_decodeChunkBytes);

    final total = await input.length();
    final raf = await input.open();
    final out = await output.open(mode: FileMode.write);

    var channels = 2;
    var sampleRate = 44100;
    var dataBytes = 0;
    var received = 0;
    var errors = 0;

    try {
      // 先写占位头，解完再回来补长度和实际采样参数
      await out.writeFrom(_wavHeader(sampleRate, channels, 0));

      while (true) {
        if (isCancelled?.call() ?? false) {
          throw const TranscodeException('已取消');
        }
        final chunk = await raf.read(_decodeChunkBytes);
        if (chunk.isEmpty) break;
        received += chunk.length;
        buffer.asTypedList(chunk.length).setAll(0, chunk);

        final frames = hipDecode(
          hip,
          buffer,
          chunk.length,
          pcmLeft,
          pcmRight,
          info,
        );

        if (frames > 0) {
          final parsed = info.ref;
          if (parsed.samplerate > 0) sampleRate = parsed.samplerate;
          if (parsed.stereo > 0) channels = parsed.stereo == 1 ? 1 : 2;

          final count = math.min(frames, _maxDecodeSamples);
          final pcm = Uint8List(count * channels * 2);
          final bd = ByteData.sublistView(pcm);
          final left = pcmLeft.asTypedList(_maxDecodeSamples);
          final right = pcmRight.asTypedList(_maxDecodeSamples);
          for (var i = 0; i < count; i++) {
            bd.setInt16(i * channels * 2, left[i], Endian.little);
            if (channels == 2) {
              bd.setInt16(i * channels * 2 + 2, right[i], Endian.little);
            }
          }
          await out.writeFrom(pcm);
          dataBytes += pcm.length;
        } else if (frames < 0) {
          errors++;
          if (errors > 8) {
            throw const TranscodeException('MP3 解码失败：数据损坏');
          }
        }

        if (total > 0) onProgress?.call(received / total);
      }

      await out.setPosition(0);
      await out.writeFrom(_wavHeader(sampleRate, channels, dataBytes));
      await out.flush();
    } finally {
      await out.close();
      await raf.close();
      calloc.free(pcmLeft);
      calloc.free(pcmRight);
      calloc.free(info);
      calloc.free(buffer);
      hipExit(hip);
    }
  }

  /// 44 字节的标准 PCM WAV 头。
  static Uint8List _wavHeader(int sampleRate, int channels, int dataBytes) {
    final bytes = Uint8List(44);
    final bd = ByteData.sublistView(bytes);
    final byteRate = sampleRate * channels * 2;
    bytes.setAll(0, 'RIFF'.codeUnits);
    bd.setUint32(4, 36 + dataBytes, Endian.little);
    bytes.setAll(8, 'WAVE'.codeUnits);
    bytes.setAll(12, 'fmt '.codeUnits);
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little); // PCM
    bd.setUint16(22, channels, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, byteRate, Endian.little);
    bd.setUint16(32, channels * 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    bytes.setAll(36, 'data'.codeUnits);
    bd.setUint32(40, dataBytes, Endian.little);
    return bytes;
  }
}

/// `mp3data_struct` 的前 7 个 int 字段。只读 stereo / samplerate，
/// 后面的 `unsigned long nsamp` 在 LLP64 / LP64 上宽度不同，索性不声明 ——
/// 缓冲区按 64 字节分配，不会写越界。
final class _Mp3Data extends Struct {
  @Int32()
  external int headerParsed;

  @Int32()
  external int stereo;

  @Int32()
  external int samplerate;

  @Int32()
  external int bitrate;

  @Int32()
  external int mode;

  @Int32()
  external int modeExt;

  @Int32()
  external int framesize;
}
