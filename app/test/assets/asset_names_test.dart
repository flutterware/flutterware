import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_app/src/assets/generate/asset_names.dart';

void main() {
  group('memberName', () {
    // Every row is a file or folder name as designers write them, and the
    // getter a reader should be able to guess from it.
    const cases = {
      'home': 'home',
      'Arrow_Back_outlined': 'arrowBackOutlined',
      'card-front': 'cardFront',
      'navbar home': 'navbarHome',
      "it's": 'its',
      'don\u2019t': 'dont',
      'Source Serif 4': 'sourceSerif4',
      // Acronyms are one word.
      'DMSans': 'dmSans',
      'HTMLParser': 'htmlParser',
      'myID': 'myId',
      'PDFs': 'pdfs',
      'B2B': 'b2b',
      'iOS': 'iOs',
      // A digit stays with the word it is written against.
      'logo_2x': 'logo2x',
      'icon@3x': 'icon3x',
      'onboarding_1': 'onboarding1',
      'step1_done': 'step1Done',
      'iPhone12Pro': 'iPhone12Pro',
      'wifi_5G': 'wifi5g',
      'ic_24dp_home': 'ic24dpHome',
      'H264Decoder': 'h264Decoder',
      // Two numbers would run together.
      'x86_64': 'x86_64',
      'v1.2': 'v1_2',
      // What Dart would refuse.
      '3d_view': r'$3dView',
      '2024': r'$2024',
      'default': r'$default',
      'class': r'$class',
      'import': r'$import',
      'hash_code': r'$hashCode',
      'toString': r'$toString',
      '___': r'$unnamed',
      // Accents are dropped rather than the letters carrying them.
      'café': 'cafe',
      'Crème brûlée': 'cremeBrulee',
    };
    for (var MapEntry(key: name, value: expected) in cases.entries) {
      test('"$name" is $expected', () {
        expect(memberName(name), expected);
      });
    }
  });

  test('a class name part is upper camel case with numbers run together', () {
    expect(typeNamePart('navbar'), 'Navbar');
    expect(typeNamePart('bottom-sheet'), 'BottomSheet');
    expect(typeNamePart('x86_64'), 'X8664');
    expect(typeNamePart('2.0'), '20');
  });

  group('uniqueNames', () {
    test('files that differ only by extension both take the long name', () {
      expect(
        uniqueNames([
          ['logo', 'logoPng'],
          ['logo', 'logoSvg'],
        ]),
        ['logoPng', 'logoSvg'],
      );
    });

    test('a folder keeps its name over a file of the same name', () {
      expect(
        uniqueNames([
          ['icons'],
          ['icons', 'iconsJson'],
        ]),
        ['icons', 'iconsJson'],
      );
    });

    test('a file with no rival keeps the short name', () {
      expect(
        uniqueNames([
          ['logo', 'logoPng'],
          ['mark', 'markSvg'],
        ]),
        ['logo', 'mark'],
      );
    });

    test('names that still clash are numbered, in order', () {
      expect(
        uniqueNames([
          ['myIcon', 'myIconPng'],
          ['myIcon', 'myIconPng'],
        ]),
        ['myIconPng', 'myIconPng2'],
      );
    });
  });
}
