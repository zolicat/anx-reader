import 'package:freezed_annotation/freezed_annotation.dart';
part 'sync_status.freezed.dart';

@freezed
abstract class SyncStatusModel with _$SyncStatusModel {
  const factory SyncStatusModel({
    required Set<int> localOnly,
    required Set<int> remoteOnly,
    required Set<int> both,
    required Set<int> nonExistent,
    required Set<int> downloading,
    required Set<int> uploading,
  }) = _SyncStatusModel;
}
