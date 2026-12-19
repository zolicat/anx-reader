import 'dart:async';
import 'dart:io';

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/theme.dart';
import 'package:anx_reader/enums/sync_direction.dart';
import 'package:anx_reader/enums/sync_trigger.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/current_reading_state.dart';
import 'package:anx_reader/page/home_page.dart';
import 'package:anx_reader/page/iap_page.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/providers/chapter_content_bridge.dart';
import 'package:anx_reader/providers/current_reading.dart';
import 'package:anx_reader/providers/sync.dart';
import 'package:anx_reader/providers/iap.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/toc_search.dart';
import 'package:anx_reader/service/convert_to_epub/txt/convert_from_txt.dart';
import 'package:anx_reader/service/md5_service.dart';
import 'package:anx_reader/service/source_download.dart';
import 'package:anx_reader/service/sync/shop_sync.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:anx_reader/utils/webView/anx_headless_webview.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/page/reading_page.dart';
import 'package:anx_reader/utils/import_book.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/utils/webView/gererate_url.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'book_player/book_player_server.dart';

final allowBookExtensions = ["epub", "mobi", "azw3", "fb2", "txt", "pdf"];

/// The picker and share handler can both supply original files. Keep them intact.
Future<void> importBookList(
    List<File> fileList, BuildContext context, WidgetRef ref,
    {bool deleteAfterImport = false}) async {
  List<File> supportedFiles = fileList.where((file) {
    return allowBookExtensions
        .contains(file.path.split('.').last.toLowerCase());
  }).toList();

  List<File> unsupportedFiles = fileList.where((file) {
    return !allowBookExtensions
        .contains(file.path.split('.').last.toLowerCase());
  }).toList();

  try {
    await _checkDuplicatesAndShowDialog(
        supportedFiles, unsupportedFiles, fileList, context, ref);
  } finally {
    if (deleteAfterImport) {
      for (final file in fileList) {
        await SourceDownload.discard(file);
      }
    }
  }
}

Future<void> _checkDuplicatesAndShowDialog(
    List<File> supportedFiles,
    List<File> unsupportedFiles,
    List<File> fileList,
    BuildContext context,
    WidgetRef ref) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(L10n.of(context).md5Calculating),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(L10n.of(context).md5Calculating),
            ],
          ),
        )),
  );

  final duplicateFiles = <File>[];
  final uniqueFiles = <File>[];
  final duplicateInfo = <String, String>{};
  final hashes = <String, String?>{};
  try {
    final filePaths = supportedFiles.map((f) => f.path).toList();
    final checkResults = await MD5Service.checkImportFiles(filePaths);

    final firstNames = <String, String>{};
    for (int i = 0; i < supportedFiles.length; i++) {
      final file = supportedFiles[i];
      final result = checkResults[i];
      final hash = result.md5;
      hashes[file.path] = hash;

      if (result.isDuplicate) {
        duplicateFiles.add(file);
        duplicateInfo[file.path] = result.duplicateBook?.title ??
            firstNames[hash] ??
            path.basename(file.path);
      } else {
        uniqueFiles.add(file);
        if (hash != null) firstNames[hash] = path.basename(file.path);
      }
    }
  } catch (e) {
    AnxLog.severe('MD5 check failed: $e');
    uniqueFiles.addAll(supportedFiles);
  } finally {
    if (navigator.mounted) navigator.pop();
  }
  if (!context.mounted) return;
  await _showImportDialog(uniqueFiles, duplicateFiles, duplicateInfo, hashes,
      unsupportedFiles, fileList, ref);
}

Future<void> _showImportDialog(
  List<File> uniqueFiles,
  List<File> duplicateFiles,
  Map<String, String> duplicateInfo,
  Map<String, String?> hashes,
  List<File> unsupportedFiles,
  List<File> fileList,
  WidgetRef ref,
) async {
  BuildContext context = navigatorKey.currentContext!;

  Widget bookItem(
    String filePath,
    Widget icon, {
    bool isDuplicate = false,
    String? duplicateTitle,
    String? errorMessage,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: icon,
            ),
            Expanded(
              child: Text(
                path.basename(filePath),
                style: TextStyle(
                  fontWeight: FontWeight.w300,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (errorMessage != null)
              IconButton(
                icon: const Icon(Icons.info_outline, size: 16),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text(L10n.of(context).commonError),
                      content: SelectableText(errorMessage),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(L10n.of(context).commonOk),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
        if (isDuplicate && duplicateTitle != null)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 2),
            child: Text(
              L10n.of(context).duplicateOf(duplicateTitle),
              style: const TextStyle(
                fontSize: 12,
                color: Colors.grey,
              ),
            ),
          ),
        if (errorMessage != null)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 2),
            child: Text(
              'Error: ${errorMessage.length > 50 ? "${errorMessage.substring(0, 50)}..." : errorMessage}',
              style: const TextStyle(
                fontSize: 12,
                color: Colors.red,
              ),
            ),
          ),
      ],
    );
  }

  bool skipDuplicates = true;
  String currentHandlingFile = '';
  final errorFiles = <String>{};
  bool finished = false;
  bool importing = false;
  final errorMessages = <String, String>{};

  await showDialog(
      context: context,
      builder: (BuildContext context) {
        return StatefulBuilder(builder: (context, setState) {
          final dialog = AlertDialog(
            title: Text(L10n.of(context).importNBooksSelected(fileList.length)),
            contentPadding: const EdgeInsets.all(16),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(L10n.of(context)
                      .importSupportTypes(allowBookExtensions.join(' / '))),

                  const SizedBox(height: 10),

                  // show unique files
                  for (var file in uniqueFiles)
                    file.path == currentHandlingFile
                        ? bookItem(
                            file.path,
                            Container(
                              padding: const EdgeInsets.all(3),
                              width: 20,
                              height: 20,
                              child: const CircularProgressIndicator(),
                            ))
                        : bookItem(
                            file.path,
                            errorFiles.contains(file.path)
                                ? const Icon(Icons.error)
                                : const Icon(Icons.done),
                            errorMessage: errorFiles.contains(file.path)
                                ? errorMessages[file.path]
                                : null,
                          ),

                  // show unsupported files
                  if (unsupportedFiles.isNotEmpty) ...[
                    Divider(),
                    SizedBox(height: 10),
                    Text(L10n.of(context)
                        .importNBooksNotSupport(unsupportedFiles.length))
                  ],
                  for (var file in unsupportedFiles)
                    bookItem(file.path, const Icon(Icons.error)),

                  // show duplicate files
                  if (duplicateFiles.isNotEmpty) ...[
                    Divider(),
                    const SizedBox(height: 10),
                    Text(L10n.of(context).duplicateFile),
                  ],
                  for (var file in duplicateFiles)
                    if (skipDuplicates)
                      bookItem(
                        file.path,
                        const Icon(Icons.double_arrow_rounded),
                        isDuplicate: true,
                        duplicateTitle: duplicateInfo[file.path],
                      )
                    else
                      file.path == currentHandlingFile
                          ? bookItem(
                              file.path,
                              Container(
                                padding: const EdgeInsets.all(3),
                                width: 20,
                                height: 20,
                                child: const CircularProgressIndicator(),
                              ),
                              isDuplicate: true,
                              duplicateTitle: duplicateInfo[file.path],
                            )
                          : bookItem(
                              file.path,
                              errorFiles.contains(file.path)
                                  ? const Icon(Icons.error)
                                  : const Icon(Icons.done),
                              isDuplicate: true,
                              duplicateTitle: duplicateInfo[file.path],
                              errorMessage: errorFiles.contains(file.path)
                                  ? errorMessages[file.path]
                                  : null,
                            ),

                  // select skip duplicates
                  if (duplicateFiles.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Checkbox(
                          value: skipDuplicates,
                          onChanged: importing || finished
                              ? null
                              : (value) {
                                  setState(() {
                                    skipDuplicates = value ?? true;
                                  });
                                },
                        ),
                        Expanded(
                          child: Text(L10n.of(context).skipDuplicateFiles),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              if (!finished)
                TextButton(
                  onPressed: importing ? null : () => Navigator.pop(context),
                  child: Text(L10n.of(context).commonCancel),
                ),
              if (uniqueFiles.isNotEmpty ||
                  (duplicateFiles.isNotEmpty && !skipDuplicates))
                TextButton(
                    onPressed: importing
                        ? null
                        : () async {
                            if (importing) return;
                            if (finished) {
                              Navigator.of(context).pop('dialog');
                              return;
                            }

                            setState(() => importing = true);
                            List<File> filesToImport = [...uniqueFiles];
                            if (!skipDuplicates) {
                              filesToImport.addAll(duplicateFiles);
                            }

                            for (var file in filesToImport) {
                              AnxToast.show(path.basename(file.path));
                              setState(() {
                                currentHandlingFile = file.path;
                              });
                              try {
                                await importBook(file, md5: hashes[file.path]);
                              } catch (e, stackTrace) {
                                AnxLog.severe(
                                    'Failed to import ${file.path}: $e');
                                AnxLog.severe('Stack trace: $stackTrace');
                                errorFiles.add(file.path);
                                errorMessages[file.path] = e.toString();
                              }
                              if (!context.mounted) return;
                              setState(() => currentHandlingFile = '');
                            }

                            setState(() {
                              importing = false;
                              finished = true;
                            });
                            if (filesToImport.length == errorFiles.length) {
                              return;
                            }
                            ref.invalidate(bookListProvider);
                            ref.read(syncProvider.notifier).syncData(
                                SyncDirection.upload, ref,
                                trigger: SyncTrigger.auto);
                          },
                    child: Text(finished
                        ? L10n.of(context).commonOk
                        : L10n.of(context).importImportNBooks(
                            uniqueFiles.length +
                                (skipDuplicates ? 0 : duplicateFiles.length) -
                                errorFiles.length))),
            ],
          );
          return PopScope(canPop: !importing, child: dialog);
        });
      });
}

Future<SourceReceipt> importSourceBook(
  File file, {
  required ValueListenable<ShopSyncState> Function(Book, {required bool retry})
      sync,
  BookDao? books,
  Future<void> Function(File, String)? importFile,
}) async {
  final dao = books ?? bookDao;
  late Book local;
  final receipt = await SourceDownload.run(
    file,
    digest: MD5Service.calculateFileMd5,
    lookup: (hash) async {
      final match = await dao.getBookByMd5(hash);
      if (match == null) return null;
      if (match.isDeleted) return SourceOutcome.trashed;
      // A synced metadata entry may not yet have a local file. saveBook
      // restores the payload on the existing row, preserving progress.
      if (!await File(match.fileFullPath).exists()) return null;
      local = match;
      return SourceOutcome.duplicate;
    },
    save: (book, hash) async {
      if (importFile == null) {
        await importBook(book, md5: hash);
      } else {
        await importFile(book, hash);
      }
      final saved = await dao.getBookByMd5(hash);
      if (saved == null ||
          saved.isDeleted ||
          !await File(saved.fileFullPath).exists()) {
        throw const FileSystemException();
      }
      local = saved;
    },
  );
  if (receipt.outcome == SourceOutcome.trashed) return receipt;
  // The file is already safe on the shelf even if cloud setup fails.
  try {
    return SourceReceipt(receipt.outcome, receipt.digest,
        title: local.title,
        sync: sync(local, retry: false),
        retry: () => sync(local, retry: true));
  } catch (_) {
    return SourceReceipt(receipt.outcome, receipt.digest,
        title: local.title, sync: ValueNotifier(ShopSyncState.failed));
  }
}

Future<void> importBook(File file, {String? md5}) async {
  md5 ??= await MD5Service.calculateFileMd5(file.path);

  if (path.extension(file.path).toLowerCase() == '.txt') {
    final tempFile = await convertFromTxt(file);
    try {
      await getBookMetadata(tempFile, md5: md5);
    } finally {
      if (await tempFile.exists()) await tempFile.delete();
    }
    return;
  }

  await getBookMetadata(file, md5: md5);
}

Future<void> pushToReadingPage(
  WidgetRef ref,
  BuildContext context,
  Book book, {
  String? cfi,
  String? heroTag,
}) async {
  if (book.isDeleted) {
    AnxToast.show(L10n.of(context).bookDeleted);
    return;
  }

  if (!File(book.fileFullPath).existsSync()) {
    ref.read(syncProvider.notifier).downloadBook(book);
    return;
  }

  if (EnvVar.enableInAppPurchase) {
    final iapAsync = ref.read(iapProvider);
    final isFeatureAvailable = iapAsync.maybeWhen(
      data: (state) => state.isFeatureAvailable,
      orElse: () => ref.read(iapProvider.notifier).cachedFeatureAvailable(),
    );

    if (!isFeatureAvailable) {
      Navigator.of(context).push(
        CupertinoPageRoute(
          builder: (context) => const IAPPage(),
        ),
      );
      return;
    }
  }
  ref.read(aiChatProvider.notifier).clear();
  final initialThemes = await themeDao.selectThemes();
  ref.read(currentReadingProvider.notifier).start(
        CurrentReadingState(
          book: book,
          cfi: cfi,
        ),
      );

  final currentReading = ref.read(currentReadingProvider.notifier);
  final chapterContentBridge = ref.read(chapterContentBridgeProvider.notifier);
  final tocSearch = ref.read(tocSearchProvider.notifier);

  await Navigator.push(
    navigatorKey.currentContext!,
    CupertinoPageRoute(
      builder: (c) => ReadingPage(
        key: readingPageKey,
        book: book,
        cfi: cfi,
        initialThemes: initialThemes,
        heroTag: heroTag,
      ),
    ),
  ).then((_) {
    AnxLog.info('ReadingPage: poped: ${book.title}');
    currentReading.finish();
    chapterContentBridge.state = null;
    tocSearch.clear();
    AnxLog.info('Pop successfully ReadingPage: ${book.title}');
  });
}

void updateBookRating(Book book, double rating) {
  book.rating = rating;
  bookDao.updateBook(book);
}

Future<void> resetBookCover(Book book) async {
  final file = File(book.fileFullPath);
  if (!await file.exists()) return;
  try {
    await getBookMetadata(file, book: book);
  } catch (error) {
    AnxLog.warning('Cover recovery failed for book ${book.id}: $error');
  }
}

Future<void> saveBook(
  File file,
  String title,
  String author,
  String description,
  String? md5,
  String cover, {
  BookDao? books,
}) async {
  final dao = books ?? bookDao;
  // Extract original filename (without extension)
  final fileNameWithoutExt = path.basenameWithoutExtension(file.path);

  // Use original filename if title is invalid
  final effectiveTitle =
      (title == 'Unknown' || title.trim().isEmpty) ? fileNameWithoutExt : title;

  final newBookName =
      '${String.fromCharCodes(effectiveTitle.runes.take(20))}-${DateTime.now().microsecondsSinceEpoch}'
          // Strip characters that some WebDAV servers (e.g. Jianguoyun) reject (#989)
          .replaceAll(RegExp(r'[<>:"/\\|?*#%&@$^+=\[\]{}`~;!]'), '_')
          .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '')
          .trim();

  final extension = file.path.split('.').last;

  final dbFilePath = 'file/$newBookName.$extension';
  final filePath = getBasePath(dbFilePath);
  final existing = md5 == null ? null : await dao.getBookByMd5(md5);
  final copied = await file.copy(filePath);
  final coverName = 'cover/$newBookName';
  final dbCoverPath =
      cover.isEmpty ? coverName : await saveImageToLocal(cover, coverName);
  try {
    if (existing != null) {
      await dao.replaceBookFiles(existing.id, dbFilePath,
          dbCoverPath == coverName ? null : dbCoverPath);
      return;
    }
    await dao.insertBook(Book(
        id: -1,
        title: effectiveTitle,
        coverPath: dbCoverPath,
        filePath: dbFilePath,
        lastReadPosition: '',
        readingPercentage: 0,
        author: author,
        isDeleted: false,
        description: description,
        rating: 0.0,
        md5: md5,
        createTime: DateTime.now(),
        updateTime: DateTime.now()));
  } catch (_) {
    if (await copied.exists()) await copied.delete();
    final savedCover = File(getBasePath(dbCoverPath));
    if (await savedCover.exists()) await savedCover.delete();
    rethrow;
  }
}

Future<Map<String, dynamic>> _readMetadata(String uriPath) async {
  final result = Completer<Map<String, dynamic>>();

  String cfi = '';

  String bookUrl = "http://127.0.0.1:${Server().port}$uriPath";

  final importUrl = generateUrl(
    bookUrl,
    cfi,
    importing: true,
  );

  AnxHeadlessWebView webview = AnxHeadlessWebView(
    webViewEnvironment: webViewEnvironment,
    initialUrl: importUrl,
    onWebViewCreated: (controller) {
      controller.addJavaScriptHandler(
        handlerName: 'onMetadata',
        callback: (args) {
          if (result.isCompleted) return;
          if (args.isEmpty || args.first is! Map) {
            result
                .completeError(const FormatException('Invalid book metadata'));
          } else {
            result.complete(Map<String, dynamic>.from(args.first as Map));
          }
        },
      );
    },
    onLoadError: (_, __, code, message) {
      if (!result.isCompleted) {
        result.completeError(StateError('WebView error $code'));
      }
    },
    onConsoleMessage: (controller, message, {required isError}) {
      if (!result.isCompleted && isError) {
        result.completeError(StateError('WebView: $message'));
      }
      AnxLog.info('Webview: $message');
    },
  );

  try {
    // Attach the listener before starting so an early callback is never lost.
    final results = await Future.wait<Object?>([result.future, webview.run()],
            eagerError: true)
        .timeout(const Duration(seconds: 30));
    return results.first! as Map<String, dynamic>;
  } finally {
    if (!result.isCompleted) result.complete({});
    await webview.dispose();
  }
}

Future<void> getBookMetadata(
  File file, {
  Book? book,
  String? md5,
}) async {
  final metadata = await Server().withTempFile(file, _readMetadata);
  if (book != null) {
    final cover = metadata['cover'];
    if (cover is! String || cover.isEmpty) return;
    final name = 'cover/${path.basenameWithoutExtension(book.filePath)}';
    final saved = await saveImageToLocal(cover, name);
    if (saved != name) {
      await bookDao.update(BookDao.table, {'cover_path': saved},
          where: 'id = ?', whereArgs: [book.id]);
    }
    return;
  }
  final author = metadata['author'];
  await saveBook(
    file,
    metadata['title'] ?? 'Unknown',
    author is String
        ? author
        : author is List
            ? author.map((a) => a is String ? a : a['name']).join(', ')
            : 'Unknown',
    metadata['description'] ?? '',
    md5,
    metadata['cover'] ?? '',
  );
  AnxToast.show(L10n.of(navigatorKey.currentContext!).serviceImportSuccess);
}
