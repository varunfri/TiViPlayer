Future<bool> isUpdateDownloaded(String fileName) async => false;

Future<String> downloadAndInstallUpdate({
  required String url,
  required String fileName,
  required void Function(int received, int total) onProgress,
}) async {
  throw UnsupportedError('In-app installer is not supported on Web');
}
