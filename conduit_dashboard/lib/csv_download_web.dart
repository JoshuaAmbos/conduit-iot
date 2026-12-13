// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:convert';
import 'dart:html' as html;

void _triggerDownload(String filename, List<int> bytes, String mimeType) {
  final html.Blob blob = html.Blob([bytes], mimeType);
  final String url = html.Url.createObjectUrlFromBlob(blob);
  html.AnchorElement(href: url)
    ..setAttribute('download', filename)
    ..click();
  html.Url.revokeObjectUrl(url);
}

void downloadCsvFile(String filename, String content) {
  _triggerDownload(filename, utf8.encode(content), 'text/csv;charset=utf-8;');
}

void downloadPdfFile(String filename, List<int> bytes) {
  _triggerDownload(filename, bytes, 'application/pdf');
}
