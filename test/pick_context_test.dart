import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';

void main() {
  group('PickContext key', () {
    test('accepts a one-character key', () {
      expect(PickContext(key: 'a').key, 'a');
    });

    test('accepts a key at the maximum length', () {
      final String key = 'k' * PickContext.maxKeyLength;
      expect(PickContext(key: key).key, key);
    });

    test('rejects an empty key', () {
      expect(
        () => PickContext(key: ''),
        throwsA(isA<InvalidPickContextException>()),
      );
    });

    test('rejects a key one character over the maximum', () {
      expect(
        () => PickContext(key: 'k' * (PickContext.maxKeyLength + 1)),
        throwsA(isA<InvalidPickContextException>()),
      );
    });

    test('rejects text that is not well-formed UTF-16', () {
      expect(
        () => PickContext(key: '\uD800'),
        throwsA(isA<InvalidPickContextException>()),
      );
    });
  });

  group('PickContext metadata bounds', () {
    test('defaults to empty metadata', () {
      expect(PickContext(key: 'draft').metadata, isEmpty);
    });

    test('accepts metadata exactly at the byte limit', () {
      final String value = 'a' * (PickContext.maxMetadataBytes - 8);
      expect(
        () => PickContext(key: 'k', metadata: <String, Object?>{'k': value}),
        returnsNormally,
      );
    });

    test('rejects metadata one byte over the limit', () {
      final String value = 'a' * (PickContext.maxMetadataBytes - 7);
      expect(
        () => PickContext(key: 'k', metadata: <String, Object?>{'k': value}),
        throwsA(isA<InvalidPickContextException>()),
      );
    });

    test('accepts metadata at the maximum nesting depth', () {
      Map<String, Object?> value = <String, Object?>{'leaf': true};
      for (int i = 1; i < PickContext.maxMetadataDepth; i++) {
        value = <String, Object?>{'next': value};
      }
      expect(() => PickContext(key: 'k', metadata: value), returnsNormally);
    });

    test('rejects metadata one level over the nesting depth', () {
      Map<String, Object?> value = <String, Object?>{'leaf': true};
      for (int i = 0; i < PickContext.maxMetadataDepth; i++) {
        value = <String, Object?>{'next': value};
      }
      expect(
        () => PickContext(key: 'k', metadata: value),
        throwsA(isA<InvalidPickContextException>()),
      );
    });
  });

  group('PickContext metadata values', () {
    test('accepts JSON scalars, lists and maps', () {
      expect(
        () => PickContext(
          key: 'k',
          metadata: <String, Object?>{
            'null': null,
            'bool': true,
            'int': 1,
            'double': 1.5,
            'string': 'text',
            'list': <Object?>[1, 'two', null],
            'map': <String, Object?>{'nested': false},
          },
        ),
        returnsNormally,
      );
    });

    test('rejects non-finite numbers', () {
      for (final double value in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expect(
          () => PickContext(key: 'k', metadata: <String, Object?>{'n': value}),
          throwsA(isA<InvalidPickContextException>()),
          reason: '$value must be rejected',
        );
      }
    });

    test('rejects values that are not JSON-compatible', () {
      final List<Object?> values = <Object?>[
        DateTime.utc(2026),
        Object(),
        <Object?>[1, DateTime.utc(2026)],
        <String, Object?>{'nested': Object()},
      ];
      for (final Object? value in values) {
        expect(
          () => PickContext(key: 'k', metadata: <String, Object?>{'v': value}),
          throwsA(isA<InvalidPickContextException>()),
          reason: '${value.runtimeType} must be rejected',
        );
      }
    });

    test('rejects cycles', () {
      final Map<String, Object?> cyclic = <String, Object?>{};
      cyclic['self'] = cyclic;
      expect(
        () => PickContext(key: 'k', metadata: cyclic),
        throwsA(isA<InvalidPickContextException>()),
      );

      final List<Object?> cyclicList = <Object?>[];
      cyclicList.add(cyclicList);
      expect(
        () => PickContext(
          key: 'k',
          metadata: <String, Object?>{'list': cyclicList},
        ),
        throwsA(isA<InvalidPickContextException>()),
      );
    });

    test('accepts a shared value that is not a cycle', () {
      final Map<String, Object?> shared = <String, Object?>{'a': 1};
      expect(
        () => PickContext(
          key: 'k',
          metadata: <String, Object?>{'one': shared, 'two': shared},
        ),
        returnsNormally,
      );
    });

    test('accepts well-formed surrogate pairs', () {
      expect(
        () =>
            PickContext(key: '😀', metadata: <String, Object?>{'emoji': '😀'}),
        returnsNormally,
      );
    });

    test('rejects text that is not well-formed UTF-16', () {
      for (final String value in <String>['\uDC00', '\uD800a']) {
        expect(
          () => PickContext(key: 'k', metadata: <String, Object?>{'v': value}),
          throwsA(isA<InvalidPickContextException>()),
        );
      }
    });

    test('rejects nested object keys that are not strings', () {
      expect(
        () => PickContext(
          key: 'k',
          metadata: <String, Object?>{
            'nested': <Object?, Object?>{1: 'value'},
          },
        ),
        throwsA(isA<InvalidPickContextException>()),
      );
    });

    test('rejects object keys that are not well-formed text', () {
      final Map<Object?, Object?> raw = <Object?, Object?>{'\uD800': 'value'};
      expect(
        () => PickContext(key: 'k', metadata: raw.cast<String, Object?>()),
        throwsA(isA<InvalidPickContextException>()),
      );
    });
  });

  group('PickContext immutability', () {
    test('deep-copies metadata from the caller', () {
      final Map<String, Object?> nestedMap = <String, Object?>{'a': 1};
      final List<Object?> nestedList = <Object?>[nestedMap];
      final Map<String, Object?> input = <String, Object?>{'list': nestedList};

      final PickContext context = PickContext(key: 'k', metadata: input);
      nestedMap['a'] = 2;
      nestedList.add('extra');
      input['other'] = true;

      expect(context.metadata, <String, Object?>{
        'list': <Object?>[
          <String, Object?>{'a': 1},
        ],
      });
    });

    test('exposes read-only metadata at every level', () {
      final PickContext context = PickContext(
        key: 'k',
        metadata: <String, Object?>{
          'map': <String, Object?>{
            'list': <Object?>[1],
          },
        },
      );

      expect(() => context.metadata['x'] = 1, throwsUnsupportedError);
      final Map<String, Object?> map =
          context.metadata['map']! as Map<String, Object?>;
      expect(() => map['x'] = 1, throwsUnsupportedError);
      final List<Object?> list = map['list']! as List<Object?>;
      expect(() => list.add(2), throwsUnsupportedError);
    });
  });

  group('PickContext value semantics', () {
    test('is equal when key and metadata are equal', () {
      final PickContext a = PickContext(
        key: 'k',
        metadata: <String, Object?>{
          'nested': <Object?>[
            <String, Object?>{'x': 1},
          ],
        },
      );
      final PickContext b = PickContext(
        key: 'k',
        metadata: <String, Object?>{
          'nested': <Object?>[
            <String, Object?>{'x': 1},
          ],
        },
      );

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(PickContext(key: 'other')));
      expect(
        a,
        isNot(
          PickContext(
            key: 'k',
            metadata: <String, Object?>{
              'nested': <Object?>[
                <String, Object?>{'x': 2},
              ],
            },
          ),
        ),
      );
    });
  });

  group('PickContext privacy', () {
    const String secret = 'super-secret-token';

    test('does not include metadata values in toString', () {
      final PickContext context = PickContext(
        key: 'k',
        metadata: <String, Object?>{'token': secret},
      );
      expect(context.toString(), isNot(contains(secret)));
    });

    test('does not include metadata values in validation errors', () {
      try {
        PickContext(
          key: 'k',
          metadata: <String, Object?>{
            'nested': <String, Object?>{
              'token': secret,
              'bad': DateTime.utc(2026),
            },
          },
        );
        fail('expected InvalidPickContextException');
      } on InvalidPickContextException catch (error) {
        expect(error.toString(), isNot(contains(secret)));
      }
    });
  });
}
