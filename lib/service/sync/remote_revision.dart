import 'package:anx_reader/models/remote_file.dart';

bool sameRemote(RemoteFile? expected, RemoteFile? actual) {
  if (expected == null || actual == null) return expected == actual;
  return expected.mTime != null &&
      expected.mTime == actual.mTime &&
      expected.size == actual.size &&
      expected.eTag == actual.eTag;
}

bool remoteChanged(RemoteFile remote, DateTime? last, String? tag) =>
    last == null || remote.mTime != last || (tag != null && tag != remote.eTag);
