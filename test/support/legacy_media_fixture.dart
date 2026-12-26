import 'dart:convert';
import 'dart:io';

import 'recovery_fakes.dart' show joinPath;

/// Portable legacy (v0.1.0) retained-candidate fixture.
///
/// Provenance (recorded in private evidence): generated from clean v0.1.0
/// runtime (HEAD 48cb764...) by recovering a pending request, retaining the
/// candidate, then copying the resulting journal/media/source root. The fixture
/// bytes are embedded here so tests do not depend on machine paths or external
/// evidence folders. Before use, bytes are verified by SHA-256.
class LegacyMediaFixture {
  LegacyMediaFixture._();

  static const String candidateId = 'id_0';
  static const String requestId = 'req_legacy';
  static const String relativePath =
      'objects/3a1fa17ae1de63d115a4d2dadb1705de.media';
  static const int length = 68;
  static const String ownerId = '31fae54a7a7c880bb8a310959a9a8ef4';

  static const Map<String, String> _filesB64 = <String, String>{
    'journal/journal.json': 'eyJzY2hlbWFWZXJzaW9uIjoxLCJnZW5lcmF0aW9uIjo0LCJyZXF1ZXN0cyI6W3siaWQiOiJyZXFfbGVnYWN5Iiwic291cmNlIjoiZ2FsbGVyeSIsImNvbnRleHQiOnsia2V5IjoiZHJhZnQvcmVxX2xlZ2FjeSIsIm1ldGFkYXRhIjp7fX0sInJlcXVlc3RlZEF0IjoiMjAyNi0xMi0yMFQxMjowMDowMC4wMDBaIiwiZXhwaXJlc0F0IjoiMjAyNi0xMi0yMVQxMjowMDowMC4wMDBaIiwic3RhdHVzIjoicGVuZGluZyIsImNsb3NlZEF0IjpudWxsfV0sImNhbmRpZGF0ZXMiOlt7ImlkIjoiaWRfMCIsInJlY292ZXJlZEF0IjoiMjAyNi0xMi0yMFQxMjozMDowMC4wMDBaIiwib3V0Y29tZSI6ImNhbmRpZGF0ZSIsImNvbnRleHRzIjpbeyJyZXF1ZXN0SWQiOiJyZXFfbGVnYWN5IiwiY29udGV4dCI6eyJrZXkiOiJkcmFmdC9yZXFfbGVnYWN5IiwibWV0YWRhdGEiOnt9fSwicmVxdWVzdGVkQXQiOiIyMDI2LTEyLTIwVDEyOjAwOjAwLjAwMFoiLCJleHBpcmVzQXQiOiIyMDI2LTEyLTIxVDEyOjAwOjAwLjAwMFoifV0sImNvcHlTdGF0ZSI6ImNvbXBsZXRlIiwibWVkaWEiOnsicmVsYXRpdmVQYXRoIjoib2JqZWN0cy8zYTFmYTE3YWUxZGU2M2QxMTVhNGQyZGFkYjE3MDVkZS5tZWRpYSIsImxlbmd0aCI6Njh9LCJyZXNvbHV0aW9uIjoicmV0YWluZWQiLCJyZXNvbHZlZEF0IjoiMjAyNi0xMi0yMFQxMjozMDowMC4wMDBaIiwiYWNjZXB0ZWRSZXF1ZXN0SWQiOm51bGx9XX0=',
    'journal/journal.json.bak': 'eyJzY2hlbWFWZXJzaW9uIjoxLCJnZW5lcmF0aW9uIjozLCJyZXF1ZXN0cyI6W3siaWQiOiJyZXFfbGVnYWN5Iiwic291cmNlIjoiZ2FsbGVyeSIsImNvbnRleHQiOnsia2V5IjoiZHJhZnQvcmVxX2xlZ2FjeSIsIm1ldGFkYXRhIjp7fX0sInJlcXVlc3RlZEF0IjoiMjAyNi0xMi0yMFQxMjowMDowMC4wMDBaIiwiZXhwaXJlc0F0IjoiMjAyNi0xMi0yMVQxMjowMDowMC4wMDBaIiwic3RhdHVzIjoicGVuZGluZyIsImNsb3NlZEF0IjpudWxsfV0sImNhbmRpZGF0ZXMiOlt7ImlkIjoiaWRfMCIsInJlY292ZXJlZEF0IjoiMjAyNi0xMi0yMFQxMjozMDowMC4wMDBaIiwib3V0Y29tZSI6ImNhbmRpZGF0ZSIsImNvbnRleHRzIjpbeyJyZXF1ZXN0SWQiOiJyZXFfbGVnYWN5IiwiY29udGV4dCI6eyJrZXkiOiJkcmFmdC9yZXFfbGVnYWN5IiwibWV0YWRhdGEiOnt9fSwicmVxdWVzdGVkQXQiOiIyMDI2LTEyLTIwVDEyOjAwOjAwLjAwMFoiLCJleHBpcmVzQXQiOiIyMDI2LTEyLTIxVDEyOjAwOjAwLjAwMFoifV0sImNvcHlTdGF0ZSI6ImNvbXBsZXRlIiwibWVkaWEiOnsicmVsYXRpdmVQYXRoIjoib2JqZWN0cy8zYTFmYTE3YWUxZGU2M2QxMTVhNGQyZGFkYjE3MDVkZS5tZWRpYSIsImxlbmd0aCI6Njh9LCJyZXNvbHV0aW9uIjoidW5yZXNvbHZlZCIsInJlc29sdmVkQXQiOm51bGwsImFjY2VwdGVkUmVxdWVzdElkIjpudWxsfV19',
    'media/objects/3a1fa17ae1de63d115a4d2dadb1705de.media': 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    'media/owner.id': 'MzFmYWU1NGE3YTdjODgwYmI4YTMxMDk1OWE5YThlZjQ=',
  };

  static const Map<String, String> _sha256 = <String, String>{
    'journal/journal.json':
        '50b61995dfc323131282be95a88de1d7b6541ff96bdb1b22baa802728c287be5',
    'journal/journal.json.bak':
        '454eb6eb8cac8c72897687f021edcd27acfe737e2691cbb1201c4d1f10e9575a',
    'media/objects/3a1fa17ae1de63d115a4d2dadb1705de.media':
        '431ced6916a2a21a156e38701afe55bbd7f88969fbbfc56d7fe099d47f265460',
    'media/owner.id':
        'a0d65476bc18bb8854bd860a0d07e03178a61eece9190d0fffb5af66c9a7c5f2',
  };

  static final List<int> pngBytes = base64Decode(
    _filesB64['media/objects/3a1fa17ae1de63d115a4d2dadb1705de.media']!,
  );

  /// Materializes fixture into [root] (journal/media/source dirs). Verifies
  /// SHA-256 before writing.
  static void materialize(Directory root) {
    for (final entry in _filesB64.entries) {
      final bytes = base64Decode(entry.value);
      final actual = _sha256Hex(bytes);
      final expected = _sha256[entry.key];
      if (actual != expected) {
        throw StateError('fixture hash mismatch for ${entry.key}');
      }
      final file = File(joinPath(root.path, entry.key));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes, flush: true);
    }
    // Minimal source file used by fixture metadata (not required by reads).
    final source = File(joinPath(root.path, 'source/single.png'));
    source.parent.createSync(recursive: true);
    source.writeAsBytesSync(pngBytes, flush: true);
  }

  static String _sha256Hex(List<int> bytes) {
    // Minimal SHA-256 (FIPS 180-4) for fixture integrity checks; no extra dep.
    const k = <int>[
      0x428a2f98,
      0x71374491,
      0xb5c0fbcf,
      0xe9b5dba5,
      0x3956c25b,
      0x59f111f1,
      0x923f82a4,
      0xab1c5ed5,
      0xd807aa98,
      0x12835b01,
      0x243185be,
      0x550c7dc3,
      0x72be5d74,
      0x80deb1fe,
      0x9bdc06a7,
      0xc19bf174,
      0xe49b69c1,
      0xefbe4786,
      0x0fc19dc6,
      0x240ca1cc,
      0x2de92c6f,
      0x4a7484aa,
      0x5cb0a9dc,
      0x76f988da,
      0x983e5152,
      0xa831c66d,
      0xb00327c8,
      0xbf597fc7,
      0xc6e00bf3,
      0xd5a79147,
      0x06ca6351,
      0x14292967,
      0x27b70a85,
      0x2e1b2138,
      0x4d2c6dfc,
      0x53380d13,
      0x650a7354,
      0x766a0abb,
      0x81c2c92e,
      0x92722c85,
      0xa2bfe8a1,
      0xa81a664b,
      0xc24b8b70,
      0xc76c51a3,
      0xd192e819,
      0xd6990624,
      0xf40e3585,
      0x106aa070,
      0x19a4c116,
      0x1e376c08,
      0x2748774c,
      0x34b0bcb5,
      0x391c0cb3,
      0x4ed8aa4a,
      0x5b9cca4f,
      0x682e6ff3,
      0x748f82ee,
      0x78a5636f,
      0x84c87814,
      0x8cc70208,
      0x90befffa,
      0xa4506ceb,
      0xbef9a3f7,
      0xc67178f2,
    ];
    int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;
    final msg = <int>[...bytes, 0x80];
    while (msg.length % 64 != 56) {
      msg.add(0);
    }
    final bitLen = bytes.length * 8;
    for (var i = 56; i >= 0; i -= 8) {
      msg.add((bitLen >> i) & 0xff);
    }
    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;
    final w = List<int>.filled(64, 0);
    for (var o = 0; o < msg.length; o += 64) {
      for (var i = 0; i < 16; i++) {
        final j = o + i * 4;
        w[i] =
            ((msg[j] << 24) |
                (msg[j + 1] << 16) |
                (msg[j + 2] << 8) |
                msg[j + 3]) &
            0xffffffff;
      }
      for (var i = 16; i < 64; i++) {
        final s0 =
            rotr(w[i - 15], 7) ^
            rotr(w[i - 15], 18) ^
            ((w[i - 15] >> 3) & 0x1fffffff);
        final s1 =
            rotr(w[i - 2], 17) ^
            rotr(w[i - 2], 19) ^
            ((w[i - 2] >> 10) & 0x3fffff);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }
      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;
      for (var i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e) & g);
        final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }
      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }
    String hex(int v) => v.toRadixString(16).padLeft(8, '0');
    return hex(h0) +
        hex(h1) +
        hex(h2) +
        hex(h3) +
        hex(h4) +
        hex(h5) +
        hex(h6) +
        hex(h7);
  }
}
