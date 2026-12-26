import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Windows: tum sistemin TCP sayaclari -> [gonderilen segment, yeniden iletilen segment].
/// Surec baslatmadan (konsol penceresi acmadan) iphlpapi.dll uzerinden okunur.
/// Windows disinda veya hata olursa null doner.
List<int>? readTcpStats() {
  if (!Platform.isWindows) return null;
  final buf = calloc<Uint32>(15); // MIB_TCPSTATS = 15 adet DWORD
  try {
    final lib = DynamicLibrary.open('iphlpapi.dll');
    final fn = lib.lookupFunction<Uint32 Function(Pointer<Uint32>),
        int Function(Pointer<Uint32>)>('GetTcpStatistics');
    if (fn(buf) != 0) return null;
    final sent = buf[10]; // dwOutSegs
    final retr = buf[11]; // dwRetransSegs
    if (retr > sent) return null;
    return [sent, retr];
  } catch (_) {
    return null;
  } finally {
    calloc.free(buf);
  }
}
