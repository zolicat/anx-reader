import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cover cache groups nearby physical widths without rounding down', () {
    expect(BookCover.decodeWidth(100, 3), 320);
    expect(BookCover.decodeWidth(103, 3), 320);
    expect(BookCover.decodeWidth(128, 2), 256);
    expect(BookCover.decodeWidth(double.infinity, 2), isNull);
    expect(BookCover.decodeWidth(0, 2), isNull);
  });
}
