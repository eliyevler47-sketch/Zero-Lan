import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'models.dart';

/// Kaynak dosya okunamadı (kurtarma modu kapalıyken).
class SourceReadException implements Exception {
  SourceReadException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class RawReader {
  Future<Uint8List> read(int offset, int length);
  Future<void> close();
}

// ---------------------------------------------------------------------------
// Normal (önbellekli) okuyucu
// ---------------------------------------------------------------------------

class IoReader implements RawReader {
  IoReader._(this._raf);
  final RandomAccessFile _raf;

  static Future<IoReader> open(String path) async =>
      IoReader._(await File(path).open());

  @override
  Future<Uint8List> read(int offset, int length) async {
    await _raf.setPosition(offset);
    final out = BytesBuilder(copy: false);
    var got = 0;
    while (got < length) {
      final b = await _raf.read(length - got);
      if (b.isEmpty) break;
      out.add(b);
      got += b.length;
    }
    return out.takeBytes();
  }

  @override
  Future<void> close() async {
    try {
      await _raf.close();
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// Windows önbelleksiz okuyucu (FILE_FLAG_NO_BUFFERING), ayrı isolate içinde
// ---------------------------------------------------------------------------

typedef _CreateFileN = IntPtr Function(
    Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr);
typedef _CreateFileD = int Function(
    Pointer<Utf16>, int, int, Pointer<Void>, int, int, int);
typedef _ReadFileN = Int32 Function(
    IntPtr, Pointer<Void>, Uint32, Pointer<Uint32>, Pointer<Void>);
typedef _ReadFileD = int Function(
    int, Pointer<Void>, int, Pointer<Uint32>, Pointer<Void>);
typedef _SeekN = Int32 Function(IntPtr, Int64, Pointer<Int64>, Uint32);
typedef _SeekD = int Function(int, int, Pointer<Int64>, int);
typedef _CloseN = Int32 Function(IntPtr);
typedef _CloseD = int Function(int);
typedef _AllocN = Pointer<Void> Function(Pointer<Void>, IntPtr, Uint32, Uint32);
typedef _AllocD = Pointer<Void> Function(Pointer<Void>, int, int, int);
typedef _FreeN = Int32 Function(Pointer<Void>, IntPtr, Uint32);
typedef _FreeD = int Function(Pointer<Void>, int, int);
typedef _ErrN = Uint32 Function();
typedef _ErrD = int Function();

class _WinFile {
  _WinFile(String path, this.cap) {
    final k = DynamicLibrary.open('kernel32.dll');
    final create = k.lookupFunction<_CreateFileN, _CreateFileD>('CreateFileW');
    final alloc = k.lookupFunction<_AllocN, _AllocD>('VirtualAlloc');
    _read = k.lookupFunction<_ReadFileN, _ReadFileD>('ReadFile');
    _seek = k.lookupFunction<_SeekN, _SeekD>('SetFilePointerEx');
    _close = k.lookupFunction<_CloseN, _CloseD>('CloseHandle');
    _free = k.lookupFunction<_FreeN, _FreeD>('VirtualFree');
    _err = k.lookupFunction<_ErrN, _ErrD>('GetLastError');

    final p = path.toNativeUtf16();
    try {
      // GENERIC_READ, SHARE_READ|WRITE|DELETE, OPEN_EXISTING,
      // FILE_FLAG_NO_BUFFERING | FILE_FLAG_SEQUENTIAL_SCAN
      _h = create(p, 0x80000000, 7, nullptr, 3, 0x20000000 | 0x08000000, 0);
    } finally {
      malloc.free(p);
    }
    if (_h == -1 || _h == 0) throw Exception('CreateFileW hata kodu ${_err()}');
    // MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE -> sayfa hizalı bellek
    _buf = alloc(nullptr, cap, 0x3000, 0x04);
    if (_buf == nullptr) {
      _close(_h);
      throw Exception('VirtualAlloc başarısız');
    }
    _got = calloc<Uint32>();
  }

  final int cap;
  late int _h;
  late Pointer<Void> _buf;
  late Pointer<Uint32> _got;
  late _ReadFileD _read;
  late _SeekD _seek;
  late _CloseD _close;
  late _FreeD _free;
  late _ErrD _err;

  Uint8List read(int off, int len) {
    final aOff = off & ~4095;
    final head = off - aOff;
    final aLen = (head + len + 4095) & ~4095;
    if (aLen > cap) throw Exception('arabellek yetersiz');
    if (_seek(_h, aOff, nullptr, 0) == 0) {
      throw Exception('SetFilePointerEx hata kodu ${_err()}');
    }
    if (_read(_h, _buf, aLen, _got, nullptr) == 0) {
      throw Exception('ReadFile hata kodu ${_err()}');
    }
    final n = _got.value;
    final avail = max(0, min(len, n - head));
    if (avail == 0) return Uint8List(0);
    final view = _buf.cast<Uint8>().asTypedList(n);
    return Uint8List.fromList(Uint8List.sublistView(view, head, head + avail));
  }

  void close() {
    _close(_h);
    _free(_buf, 0, 0x8000); // MEM_RELEASE
    calloc.free(_got);
  }
}

_WinFile? _tryOpen(String path, int cap, SendPort ready) {
  try {
    return _WinFile(path, cap);
  } catch (e) {
    ready.send(<Object?>['err', '$e']);
    return null;
  }
}

void _winWorker(List<Object?> init) {
  final path = init[0] as String;
  final cap = init[1] as int;
  final ready = init[2] as SendPort;
  final file = _tryOpen(path, cap, ready);
  if (file == null) return;
  final cmd = ReceivePort();
  ready.send(<Object?>['ok', cmd.sendPort]);
  cmd.listen((dynamic m) {
    final msg = m as List<Object?>;
    if (msg[0] == 'close') {
      file.close();
      cmd.close();
      return;
    }
    final off = msg[0] as int;
    final len = msg[1] as int;
    final reply = msg[2] as SendPort;
    try {
      final data = file.read(off, len);
      reply.send(<Object?>[true, TransferableTypedData.fromList([data])]);
    } catch (e) {
      reply.send(<Object?>[false, '$e']);
    }
  });
}

class WinReader implements RawReader {
  WinReader._(this._cmd);
  final SendPort _cmd;

  static Future<WinReader> open(String path, int cap) async {
    final rp = ReceivePort();
    await Isolate.spawn(_winWorker, <Object?>[path, cap, rp.sendPort]);
    final first = await rp.first.timeout(const Duration(seconds: 10)) as List<Object?>;
    rp.close();
    if (first[0] != 'ok') throw Exception(first[1]);
    return WinReader._(first[1] as SendPort);
  }

  @override
  Future<Uint8List> read(int offset, int length) async {
    final reply = ReceivePort();
    _cmd.send(<Object?>[offset, length, reply.sendPort]);
    final m = await reply.first as List<Object?>;
    reply.close();
    if (m[0] == true) {
      return (m[1] as TransferableTypedData).materialize().asUint8List();
    }
    throw FileSystemException('${m[1]}');
  }

  @override
  Future<void> close() async {
    _cmd.send(<Object?>['close']);
  }
}

/// Tanılama için: istenirse önbelleksiz, olmazsa sessizce normal okuyucu.
Future<RawReader> openRawReader(String path, int cap, bool unbuffered) async {
  if (unbuffered && Platform.isWindows) {
    try {
      return await WinReader.open(path, cap);
    } catch (_) {}
  }
  return IoReader.open(path);
}

// ---------------------------------------------------------------------------
// Derin okuma hattı: HDD dostu, yavaş blok tespitli
// ---------------------------------------------------------------------------

class BlockReader {
  BlockReader({
    required this.path,
    required this.size,
    this.start = 0,
    this.block = 2 << 20, // 2 MiB: büyük paketlerde daha az sistem çağrısı
    this.depth = 2, // HDD'de kafa hareketini sınırlı tut
    this.rescue = false,
    this.unbuffered = false,
    this.slowTimeout = const Duration(seconds: 30),
    this.log,
  }) : _total = ((size - start) + block - 1) ~/ block;

  final String path;
  final int size, start, block, depth;
  final bool rescue, unbuffered;
  final Duration slowTimeout;
  final void Function(String)? log;
  final int _total;

  String mode = 'normal';
  int bytesRead = 0;
  int skippedBytes = 0;
  final List<String> slowRanges = [];

  final _ready = <int, Uint8List>{};
  int _next = 0; // tüketicinin beklediği blok
  int _nextRead = 0; // okunmak üzere atanacak sonraki blok
  bool _closed = false;
  Object? _error;
  Completer<void>? _data;
  Completer<void>? _space;
  final _waitClock = Stopwatch();

  /// Tüketicinin (ağ) veri beklediği toplam süre (mikrosaniye).
  int waitedMicros() => _waitClock.elapsedMicroseconds;

  void dispose() {
    _closed = true;
    _signalSpace();
    _signalData();
  }

  Future<void> _waitData() {
    _data = Completer<void>();
    return _data!.future;
  }

  void _signalData() {
    final c = _data;
    _data = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  Future<void> _waitSpace() {
    _space ??= Completer<void>();
    return _space!.future;
  }

  void _signalSpace() {
    final c = _space;
    _space = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _open() async {
    final cap = block + 8192;
    final readers = <RawReader>[];
    var useWin = unbuffered && Platform.isWindows;
    if (useWin) {
      try {
        for (var i = 0; i < depth; i++) {
          readers.add(await WinReader.open(path, cap));
        }
        // Doğrulama: ilk blok iki yolla da aynı mı?
        final n = min(block, size - start);
        final a = await readers[0].read(start, n);
        final io = await IoReader.open(path);
        final b = await io.read(start, n);
        await io.close();
        if (!_same(a, b)) throw Exception('doğrulama farkı');
        mode = 'önbelleksiz';
      } catch (e) {
        log?.call('Önbelleksiz okuma kullanılamadı ($e) — normal okumaya geçildi');
        for (final r in readers) {
          await r.close();
        }
        readers.clear();
        useWin = false;
      }
    }
    if (!useWin) {
      mode = 'normal';
      for (var i = 0; i < depth; i++) {
        readers.add(await IoReader.open(path));
      }
    }
    for (final r in readers) {
      unawaited(_worker(r));
    }
  }

  Future<void> _worker(RawReader r) async {
    try {
      while (!_closed) {
        if (_nextRead >= _total) break;
        if (_nextRead - _next >= depth + 4) {
          await _waitSpace();
          continue;
        }
        final i = _nextRead++;
        final off = start + i * block;
        final len = min(block, size - off);
        Uint8List data;
        try {
          data = await _readBlock(r, off, len);
        } catch (e) {
          _error ??= e;
          _signalData();
          break;
        }
        if (_closed) break;
        _ready[i] = data;
        _signalData();
      }
    } finally {
      await r.close();
    }
  }

  Future<Uint8List> _readBlock(RawReader r, int off, int len) async {
    for (var attempt = 1;; attempt++) {
      final sw = Stopwatch()..start();
      try {
        final fut = r.read(off, len);
        final b = rescue ? await fut.timeout(slowTimeout) : await fut;
        sw.stop();
        if (b.length != len) {
          throw FileSystemException('Dosya beklenenden kısa', path);
        }
        bytesRead += len;
        if (sw.elapsedMilliseconds > 1500) {
          slowRanges.add('${fmtBytes(off)} (+${fmtBytes(len)}) ${sw.elapsedMilliseconds} ms');
          log?.call('Yavaş blok @${fmtBytes(off)}: ${sw.elapsedMilliseconds} ms');
        }
        return b;
      } on TimeoutException {
        sw.stop();
        log?.call('Okuma zaman aşımı @${fmtBytes(off)} (${sw.elapsedMilliseconds} ms)');
        if (!rescue) {
          throw SourceReadException(
              'Kaynak disk okuması zaman aşımına uğradı @${fmtBytes(off)}. '
              'Kurtarma modunu açarak çok yavaş kısımları atlayabilirsiniz.');
        }
        return _rescueBlock(r, off, len);
      } on FileSystemException catch (e) {
        sw.stop();
        if (_closed) rethrow;
        log?.call('Okuma hatası @${fmtBytes(off)} (deneme $attempt): ${e.message}');
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
          continue;
        }
        if (!rescue) {
          throw SourceReadException(
              'Kaynak disk okunamadı @${fmtBytes(off)}: ${e.message}. '
              'Kurtarma modunu açarak okunamayan kısımları atlayabilirsiniz.');
        }
        return _rescueBlock(r, off, len);
      }
    }
  }

  Future<Uint8List> _rescueBlock(RawReader r, int off, int len) async {
    const piece = 64 << 10;
    final out = Uint8List(len);
    var pos = 0;
    while (pos < len) {
      final n = min(piece, len - pos);
      Uint8List? got;
      for (var k = 0; k < 2 && got == null; k++) {
        try {
          final b = await r.read(off + pos, n).timeout(const Duration(seconds: 5));
          if (b.length == n) got = b;
        } on TimeoutException {
          log?.call('Kurtarma: parça zaman aşımı @${fmtBytes(off + pos)}');
        } on FileSystemException {
          log?.call('Kurtarma: parça okunamadı @${fmtBytes(off + pos)}');
        }
      }
      if (got != null) {
        out.setRange(pos, pos + n, got);
        bytesRead += n;
      } else {
        skippedBytes += n;
        log?.call('Okunamayan bölge atlandı: ${fmtBytes(off + pos)} (+${fmtBytes(n)})');
      }
      pos += n;
    }
    return out;
  }

  /// Blokları sırayla verir; arkada eşzamanlı okur.
  Stream<Uint8List> stream() async* {
    try {
      await _open();
      while (_next < _total) {
        final i = _next;
        Uint8List? data = _ready.remove(i);
        if (data == null) {
          _waitClock.start();
          try {
            while (data == null) {
              if (_error != null) throw _error!;
              if (_closed) return;
              await _waitData();
              data = _ready.remove(i);
            }
          } finally {
            _waitClock.stop();
          }
        }
        _next++;
        _signalSpace();
        yield data!;
      }
    } finally {
      dispose();
    }
  }
}
