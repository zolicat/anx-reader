import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'book_sources.dart';
import 'sync/shop_sync.dart';

enum SourceOutcome { added, duplicate, trashed }

class SourceReceipt {
  final SourceOutcome outcome;
  final String digest;
  final String title;
  final ValueListenable<ShopSyncState>? sync;
  final VoidCallback? retry;
  const SourceReceipt(this.outcome, this.digest,
      {this.title = '', this.sync, this.retry});
}

class SourceDownload {
  static Future<bool> validate(String path) async {
    final file = File(path);
    final size = await file.length();
    if (size == 0 || size > SourceRequest.maxEpub) return false;
    final ext = p.extension(path).toLowerCase();
    if (ext == '.epub') return SourceRequest.isEpub(await file.readAsBytes());
    if (ext == '.txt') {
      final bytes = await file.readAsBytes();
      final plain = utf8.decode(bytes, allowMalformed: true).trim();
      return plain.isNotEmpty &&
          !plain.contains('\x00') &&
          !RegExp(r'^(<\s*(!doctype|html|head|script|body|\?xml)|[{\[])',
                  caseSensitive: false)
              .hasMatch(plain);
    }
    // Only EPUB and TXT need the entire body for format validation.
    final stream = await file.open();
    try {
      final head = latin1.decode(await stream.read(4096));
      var tail = head;
      if (size > 4096 && (ext == '.pdf' || ext == '.fb2')) {
        await stream.setPosition(size - 4096);
        tail = latin1.decode(await stream.read(4096));
      }
      switch (ext) {
        case '.pdf':
          return head.startsWith('%PDF-') && tail.contains('%%EOF');
        case '.azw3':
        case '.mobi':
          return size > 78 && head.substring(60, 68) == 'BOOKMOBI';
        case '.fb2':
          return RegExp(r'<FictionBook[\s>]').hasMatch(head) &&
              tail.contains('</FictionBook>') &&
              !head.contains('<!DOCTYPE');
        default:
          return false;
      }
    } finally {
      await stream.close();
    }
  }

  static Future<void> discard(File file) async {
    try {
      if (await file.exists()) await file.delete();
      if (p.basename(file.parent.path).startsWith('anx-source-')) {
        await file.parent.delete();
      }
    } on FileSystemException {
      // The importer or the OS can remove temporary files first.
    }
  }

  static Future<SourceReceipt> run(
    File file, {
    required Future<String?> Function(String) digest,
    required Future<SourceOutcome?> Function(String) lookup,
    required Future<void> Function(File, String) save,
  }) async {
    try {
      if (!await compute(validate, file.path)) throw const FormatException();
      final hash = await digest(file.path);
      if (hash == null || hash.isEmpty) throw const FormatException();
      final found = await lookup(hash);
      if (found != null) return SourceReceipt(found, hash);
      await save(file, hash);
      return SourceReceipt(SourceOutcome.added, hash);
    } finally {
      await discard(file);
    }
  }
}
