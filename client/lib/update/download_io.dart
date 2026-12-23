// The native side of releases: downloading an asset to a file and unpacking a
// tarball with the system tools. Kept apart from `release_source.dart` (pure
// HTTPS listing) so the update notices stay portable.
import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'release_source.dart';

/// A [ReleaseSource] that can also download an asset to a file.
abstract class ReleaseDownloader implements ReleaseSource {
  /// Downloads [url] into [dest], replacing it.
  Future<void> download(Uri url, File dest);
}

/// Downloads [url] into [dest] using [client]; throws [ReleaseSourceException]
/// on a non-200 status and lets the per-chunk timeout turn a stalled connection
/// into a failure instead of an update that never ends.
Future<void> _download(http.Client client, Duration timeout, Uri url, File dest) async {
  final request = http.Request('GET', url);
  final response = await client.send(request).timeout(timeout);
  if (response.statusCode != 200) {
    throw ReleaseSourceException('$url answered ${response.statusCode}', uri: url);
  }
  if (dest.existsSync()) dest.deleteSync();
  final sink = dest.openWrite();
  try {
    await sink.addStream(response.stream.timeout(timeout));
  } finally {
    await sink.close();
  }
}

/// [GithubReleaseSource] with the download step: what the updater uses.
class GithubReleaseDownloader implements ReleaseDownloader {
  final GithubReleaseSource _listing;
  final http.Client _client;
  final Duration _timeout;

  GithubReleaseDownloader(String repo, {http.Client? client, Duration timeout = const Duration(seconds: 10)})
      : _listing = GithubReleaseSource(repo, client: client, timeout: timeout),
        _client = client ?? http.Client(),
        _timeout = timeout;

  @override
  Future<ReleaseInfo?> latestStable() => _listing.latestStable();

  @override
  Future<List<int>> fetchBytes(Uri url) => _listing.fetchBytes(url);

  @override
  Future<void> download(Uri url, File dest) => _download(_client, _timeout, url, dest);
}

/// Downloads part of a [GithubReleaseSource] (the network side of the release
/// listing) to [dest]. Used by tests and tools that hold the listing itself.
extension GithubReleaseDownload on GithubReleaseSource {
  Future<void> download(Uri url, File dest) => _download(client, timeout, url, dest);
}

/// Unpacks a release package.
abstract class ArchiveExtractor {
  /// Extracts the gzip-compressed tar [archive] into the existing directory
  /// [destination]; throws on failure.
  Future<void> extract(File archive, Directory destination);
}

/// Extracts with the system `tar` (always present on a Linux desktop; GNU tar
/// already refuses absolute and `..` member paths).
class TarExtractor implements ArchiveExtractor {
  const TarExtractor();

  @override
  Future<void> extract(File archive, Directory destination) async {
    final result = await Process.run('tar', ['-xzf', archive.path, '-C', destination.path]);
    if (result.exitCode != 0) {
      throw FileSystemException('tar failed (${result.exitCode}): ${result.stderr}', archive.path);
    }
  }
}
